"""MCP-Server: duenne Fassade vor der REST-API (wie CLI und Apps).

Sicherheitsmodell -- ein Sprachmodell darf Faxe vorbereiten, aber nicht von selbst absenden:

* Lesen (Status, Auftraege, Eingang) ist immer erlaubt.
* ``fax_prepare`` legt einen Auftrag **angehalten** (``held``) an; gesendet wird dabei nie.
* ``fax_release`` (der eigentliche Versand) existiert nur, wenn der Server mit
  ``MYFAX_MCP_ALLOW_RELEASE=1`` gestartet wurde, und verlangt die Zielnummer als Bestaetigung.
* Dateien werden nur aus Verzeichnissen gelesen, die in ``MYFAX_MCP_ROOTS`` (durch ``:`` getrennt)
  stehen. Ohne diese Variable sind nur Textfaxe moeglich.
* Aktenzeichen, Betreff und z. Hd. werden nie ergaenzt oder geraten.
"""
from __future__ import annotations

import os
import sys
from pathlib import Path
from typing import Any

from mcp.server.mcpserver import MCPServer
from mcp.server.mcpserver.exceptions import ToolError

from ..cli.client import ApiError, Client, Unreachable, resolve_context
from ..core.models import normalize_number

INSTRUCTIONS = """MyFax: Faxe vorbereiten, Auftraege und Eingang ansehen.
Regeln: Sende nie ohne ausdrueckliche Anweisung der Nutzerin oder des Nutzers. fax_prepare sendet nicht,
sondern haelt den Auftrag an; zeige danach Empfaenger, Seitenzahl und Warnungen und frage nach.
Erfinde keine Aktenzeichen, Betreffs oder Ansprechpartner; setze sie nur, wenn sie genannt wurden.
Der Sendebericht ist ein Zugangsindiz, kein Zugangsbeweis."""


class ToolFailure(ToolError):
    """Fehler, den das Modell lesen und erklaeren soll (nur ToolError-Text erreicht das Modell)."""


def _roots() -> list[Path]:
    return [Path(p).expanduser().resolve() for p in os.environ.get("MYFAX_MCP_ROOTS", "").split(":") if p.strip()]


def _read_allowed(path: str, roots: list[Path]) -> tuple[str, bytes]:
    if not roots:
        raise ToolFailure("Dateizugriff ist nicht freigegeben (MYFAX_MCP_ROOTS leer). Nur Textfaxe sind moeglich.")
    p = Path(path).expanduser().resolve()
    if not any(p == r or r in p.parents for r in roots):
        raise ToolFailure(f"{p.name}: liegt ausserhalb der freigegebenen Verzeichnisse.")
    if not p.is_file():
        raise ToolFailure(f"Datei {p.name!r} nicht gefunden.")
    return p.name, p.read_bytes()


def _call(fn):
    try:
        return fn()
    except ApiError as e:
        raise ToolFailure(f"Server lehnt ab ({e.status}): {e}") from e
    except Unreachable as e:
        raise ToolFailure(str(e)) from e


def _brief(job: dict[str, Any]) -> dict[str, Any]:
    keys = ("id", "to", "title", "state", "pages", "attempts", "transport", "created", "error", "reason", "scheduled_for")
    return {k: job[k] for k in keys if k in job and job[k] is not None}


def build_server(client: Client, *, allow_release: bool = False, roots: list[Path] | None = None) -> MCPServer:
    roots = _roots() if roots is None else roots
    mcp = MCPServer("myfax", instructions=INSTRUCTIONS)

    @mcp.tool(annotations={"readOnlyHint": True})
    def fax_status() -> dict[str, Any]:
        """Zustand des Faxservers: Leitungen, Eingang und Pruefungen (Absendernummer, Token, Box erreichbar)."""
        return _call(lambda: client.json("GET", "/v1/doctor"))

    @mcp.tool(annotations={"readOnlyHint": True})
    def fax_list_jobs(state: str | None = None, to: str | None = None, limit: int = 20) -> list[dict[str, Any]]:
        """Gesendete und wartende Faxe, neueste zuerst. state: queued|held|running|ok|failed|cancelled|expired|unknown."""
        params = {k: v for k, v in {"state": state, "to": to, "limit": min(max(limit, 1), 100)}.items() if v}
        return [_brief(j) for j in _call(lambda: client.json("GET", "/v1/jobs", params=params))]

    @mcp.tool(annotations={"readOnlyHint": True})
    def fax_get_job(job_id: str) -> dict[str, Any]:
        """Ein Auftrag mit seinem Verlauf (Verbindung, Abstimmung, Senden, Ergebnis)."""
        job = _call(lambda: client.json("GET", f"/v1/jobs/{job_id}"))
        events = _call(lambda: client.json("GET", "/v1/events", params={"job_id": job_id, "limit": 200}))
        return {"job": job, "events": [{"time": e.get("ts"), "kind": e.get("kind"), "data": e.get("data")} for e in events]}

    @mcp.tool(annotations={"readOnlyHint": True})
    def fax_list_received(unread_only: bool = False, limit: int = 20) -> list[dict[str, Any]]:
        """Empfangene Faxe (Absender, Seiten, Eingang, gelesen/ungelesen)."""
        params: dict[str, Any] = {"limit": min(max(limit, 1), 100)}
        if unread_only:
            params["ack"] = "false"
        return _call(lambda: client.json("GET", "/v1/received", params=params))

    @mcp.tool()
    def fax_save_received(received_id: str, directory: str) -> dict[str, str]:
        """Ein empfangenes Fax als PDF in ein freigegebenes Verzeichnis speichern."""
        if not roots:
            raise ToolFailure("Dateizugriff ist nicht freigegeben (MYFAX_MCP_ROOTS leer).")
        target = Path(directory).expanduser().resolve()
        if not any(target == r or r in target.parents for r in roots):
            raise ToolFailure("Zielverzeichnis liegt ausserhalb der freigegebenen Verzeichnisse.")
        target.mkdir(parents=True, exist_ok=True)
        data = _call(lambda: client.download(f"/v1/received/{received_id}/file"))
        out = target / f"Fax-empfangen-{received_id[:8]}.pdf"
        if out.exists():
            raise ToolFailure(f"{out.name} existiert bereits; nichts ueberschrieben.")
        out.write_bytes(data)
        return {"saved": str(out)}

    @mcp.tool()
    def fax_mark_received_read(received_id: str) -> dict[str, Any]:
        """Ein empfangenes Fax als gelesen markieren."""
        return _call(lambda: client.json("POST", f"/v1/received/{received_id}/ack"))

    @mcp.tool()
    def fax_prepare(to: str, title: str = "", text: str | None = None, files: list[str] | None = None,
                    cover: str = "auto", cover_subject: str | None = None, cover_ref: str | None = None,
                    cover_attn: str | None = None, cover_note: str | None = None, send_at: str | None = None,
                    not_after: str | None = None, window: str | None = None, profile: str = "default",
                    idempotency_key: str | None = None) -> dict[str, Any]:
        """Fax VORBEREITEN. Sendet nicht: der Auftrag wird angehalten (held) und zeigt Seitenzahl und Warnungen.

        to: Faxnummer. files: PDF/Bild/Text aus freigegebenen Verzeichnissen; text: Textfax.
        cover: auto|force|off. Aktenzeichen (cover_ref), Betreff und z. Hd. nur setzen, wenn sie genannt wurden.
        send_at/not_after: ISO-Zeitpunkt, window: "06:00-22:00"; die Zeitsperre gilt im Server.
        """
        blobs = [_read_allowed(f, roots) for f in (files or [])]
        if not blobs and not text:
            raise ToolFailure("Weder Datei noch Text angegeben.")
        spec: dict[str, Any] = {
            "to": to, "profile": profile, "title": title or (blobs[0][0] if blobs else "Textfax"), "text": text,
            "cover": {"mode": cover, **{k: v for k, v in {"subject": cover_subject, "ref": cover_ref, "attn": cover_attn,
                                                         "note": cover_note}.items() if v}},
            "schedule": {k: v for k, v in {"send_at": send_at, "not_after": not_after, "window": window}.items() if v},
            "hold": True, "idempotency_key": idempotency_key,
        }
        preview = _call(lambda: client.submit({**spec, "dry_run": True, "hold": False}, blobs))
        job = _call(lambda: client.submit(spec, blobs))
        return {
            "job_id": job["id"], "state": job["state"], "to": job["to"], "pages": preview.get("pages"),
            "cover_added": preview.get("cover_added"), "warnings": preview.get("warnings", []),
            "sent": False,
            "next": ("Angehalten, nicht gesendet. Zeige der Nutzerin oder dem Nutzer Empfaenger und Seitenzahl. "
                     + ("Freigabe mit fax_release(job_id, confirm_to=<Nummer>) nach ausdruecklichem Ja."
                        if allow_release else "Freigabe erfolgt ausserhalb dieses Servers (App oder `fax release`).")),
        }

    @mcp.tool()
    def fax_hold(job_id: str) -> dict[str, Any]:
        """Einen wartenden Auftrag anhalten."""
        return _brief(_call(lambda: client.json("POST", f"/v1/jobs/{job_id}/hold")))

    @mcp.tool()
    def fax_cancel(job_id: str) -> dict[str, Any]:
        """Einen noch nicht laufenden Auftrag abbrechen."""
        return _brief(_call(lambda: client.json("POST", f"/v1/jobs/{job_id}/cancel")))

    if allow_release:
        @mcp.tool()
        def fax_release(job_id: str, confirm_to: str) -> dict[str, Any]:
            """Angehaltenen Auftrag zum Versand FREIGEBEN. Nur nach ausdruecklichem Ja der Nutzerin oder des Nutzers.

            confirm_to muss die Zielnummer des Auftrags sein (Schutz vor Verwechslung).
            """
            job = _call(lambda: client.json("GET", f"/v1/jobs/{job_id}"))
            if job.get("state") != "held":
                raise ToolFailure(f"Auftrag ist nicht angehalten (Zustand {job.get('state')}); nichts freigegeben.")
            if normalize_number(confirm_to) != job["to"]:
                raise ToolFailure(f"Bestaetigungsnummer passt nicht zum Auftrag (Ziel {job['to']}); nichts freigegeben.")
            return _brief(_call(lambda: client.json("POST", f"/v1/jobs/{job_id}/release")))

    return mcp


def main() -> None:
    import argparse
    ap = argparse.ArgumentParser(prog="fax-mcp", description="MyFax MCP-Server")
    ap.add_argument("--context", help="Server-Kontext aus ~/.config/myfax/config.yaml")
    ap.add_argument("--transport", choices=["stdio", "streamable-http"], default="stdio")
    ap.add_argument("--allow-release", action="store_true", help="erlaubt fax_release (sonst nur MYFAX_MCP_ALLOW_RELEASE=1)")
    args = ap.parse_args()
    server, token, _ = resolve_context(args.context)
    allow = args.allow_release or os.environ.get("MYFAX_MCP_ALLOW_RELEASE") == "1"
    build_server(Client(server, token), allow_release=allow).run(args.transport)


if __name__ == "__main__":
    sys.exit(main())
