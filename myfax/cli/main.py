"""fax -- Kommandozeile fuer MyFax-Server (lokal oder entfernt, Kontexte wie kubectl).

Exit-Codes:
   0 ok                         12 nie verbunden (besetzt/keine Antwort)
  10 vom Transport abgelehnt    13 Abbruch nach Verbindungsaufbau (Teilfax moeglich)
  11 Server nicht erreichbar    14 Ausgang unklar
  15 Wartezeit (--wait) abgelaufen, Auftrag laeuft weiter
  16 abgebrochen  17 verfallen  20 Eingabefehler  21 nicht angemeldet
"""
from __future__ import annotations

import json
import re
import sys
import time
from pathlib import Path
from typing import Any

import click

from .client import (ApiError, Client, Unreachable, config_path, load_config, resolve_context,
                     save_config)

TERMINAL = {"ok", "failed", "cancelled", "expired", "unknown"}
EXIT_FAIL = {"rejected": 10, "not_connected": 12, "after_connect": 13, "unknown": 14}


def parse_duration(s: str) -> int:
    m = re.fullmatch(r"\s*(\d+)\s*([smhd]?)\s*", s or "")
    if not m:
        raise click.BadParameter(f"ungueltige Dauer {s!r} (z. B. 90s, 20m, 2h)")
    return int(m.group(1)) * {"": 1, "s": 1, "m": 60, "h": 3600, "d": 86400}[m.group(2)]


class State:
    def __init__(self, context: str | None, output: str, server: str | None, token: str | None):
        srv, tok, name = resolve_context(context)
        self.server = server or srv
        self.token = token or tok
        self.context = name
        self.output = output
        self._client: Client | None = None

    @property
    def client(self) -> Client:
        if self._client is None:
            self._client = Client(self.server, self.token)
        return self._client

    def emit(self, data: Any, text: str | None = None) -> None:
        if self.output == "json":
            click.echo(json.dumps(data, indent=2, ensure_ascii=False, default=str))
        else:
            click.echo(text if text is not None else json.dumps(data, indent=2, ensure_ascii=False, default=str))


def fmt_time(ts: float | None) -> str:
    return time.strftime("%Y-%m-%d %H:%M:%S", time.localtime(ts)) if ts else "-"


def job_line(j: dict) -> str:
    extra = f" [{j['phase']}]" if j.get("phase") and j["state"] == "running" else ""
    err = f"  ({j['error']})" if j.get("error") and j["state"] not in ("ok", "queued") else ""
    return (f"{j['id']}  {j['state']:<9}{extra} {fmt_time(j['created'])}  an {j['to']}  "
            f"{j.get('pages') or '?'} S.  {j.get('title', '')}{err}")


def fail(msg: str, code: int) -> None:
    click.echo(f"Fehler: {msg}", err=True)
    sys.exit(code)


def run_api(fn):
    """Dekorator: Client-Fehler in Exit-Codes uebersetzen."""
    def wrapper(*a, **kw):
        try:
            return fn(*a, **kw)
        except Unreachable as e:
            fail(str(e), 11)
        except ApiError as e:
            fail(f"{e} (HTTP {e.status})", 21 if e.status == 401 else 20)
    wrapper.__name__ = fn.__name__
    wrapper.__doc__ = fn.__doc__
    return click.pass_obj(wrapper)


@click.group(context_settings={"help_option_names": ["-h", "--help"]})
@click.option("--context", "-c", default=None, help="Kontext aus der Client-Konfiguration (MYFAX_CONTEXT)")
@click.option("--server", default=None, help="Server-URL (ueberschreibt den Kontext; MYFAX_SERVER)")
@click.option("--token", default=None, help="API-Token (besser: MYFAX_TOKEN oder Kontext)")
@click.option("--output", "-o", type=click.Choice(["text", "json"]), default="text")
@click.pass_context
def cli(ctx: click.Context, context, server, token, output) -> None:
    """MyFax: Faxe senden und verwalten."""
    ctx.obj = State(context, output, server, token)


# -- Kontexte ------------------------------------------------------------------------------

@cli.group("config")
def config_group() -> None:
    """Kontexte verwalten (lokale oder entfernte Server)."""


@config_group.command("set-context")
@click.argument("name")
@click.option("--server", required=True)
@click.option("--token", default=None)
@click.option("--use", is_flag=True, help="zum aktuellen Kontext machen")
def set_context(name, server, token, use):
    cfg = load_config()
    ctx = (cfg.setdefault("contexts", {})).setdefault(name, {})
    ctx["server"] = server
    if token:
        ctx["token"] = token
    if use or "current-context" not in cfg:
        cfg["current-context"] = name
    save_config(cfg)
    click.echo(f"Kontext {name!r} gespeichert in {config_path()}")


@config_group.command("use-context")
@click.argument("name")
def use_context(name):
    cfg = load_config()
    if name not in (cfg.get("contexts") or {}):
        fail(f"Kontext {name!r} unbekannt", 20)
    cfg["current-context"] = name
    save_config(cfg)
    click.echo(f"Aktueller Kontext: {name}")


@config_group.command("get-contexts")
def get_contexts():
    cfg = load_config()
    cur = cfg.get("current-context")
    for n, c in (cfg.get("contexts") or {}).items():
        click.echo(f"{'*' if n == cur else ' '} {n:<16} {c.get('server')}  {'(Token)' if c.get('token') else '(ohne Token)'}")


@config_group.command("current-context")
@click.pass_obj
def current_context(st: State):
    click.echo(f"{st.context}  {st.server}")


# -- Senden ---------------------------------------------------------------------------------

@cli.command()
@click.argument("files", nargs=-1, type=click.Path(allow_dash=True))
@click.option("--to", "to", multiple=True, required=True, help="Zielnummer (mehrfach = ein Auftrag je Empfaenger)")
@click.option("--alt-number", multiple=True, help="Ersatznummer: wird bei jedem weiteren Versuch abwechselnd probiert")
@click.option("--profile", default="default", show_default=True)
@click.option("--from-number", default=None)
@click.option("--from-name", default=None, help="Absendername fuer das Deckblatt")
@click.option("--transport", default=None)
@click.option("--title", default="")
@click.option("--text", default=None, help="Text als Inhalt (zusaetzlich oder statt Dateien)")
@click.option("--resolution", type=click.Choice(["fine", "standard"]), default=None)
@click.option("--cover", type=click.Choice(["auto", "force", "off"]), default="auto", show_default=True)
@click.option("--cover-subject", default="")
@click.option("--cover-attn", default="", help="z. Hd.")
@click.option("--cover-ref", default="", help="Aktenzeichen (wird nie geraten)")
@click.option("--cover-note", default="")
@click.option("--cover-to-name", default="", help="Empfaengerzeilen, getrennt durch \\n")
@click.option("--no-confidential-notice", is_flag=True)
@click.option("--send-at", default=None, help="ISO 8601; ohne Offset in der Profil-Zeitzone")
@click.option("--not-after", default=None, help="danach verfaellt der Auftrag ungesendet")
@click.option("--window", default=None, help="Sendefenster, z. B. 06:00-22:00")
@click.option("--priority", type=int, default=0)
@click.option("--hold", is_flag=True, help="anlegen, aber nicht senden (spaeter: fax release)")
@click.option("--dry-run", is_flag=True, help="alles vorbereiten, nichts senden und nichts anlegen")
@click.option("--idempotency-key", default=None, help="verhindert Doppelversand bei Wiederholung des Aufrufs")
@click.option("--retry", type=int, default=0, show_default=True, help="zusaetzliche Versuche")
@click.option("--retry-interval", default="20m", show_default=True)
@click.option("--retry-on", multiple=True,
              type=click.Choice(["not_connected", "after_connect", "unknown", "rejected"]),
              help="Standard: nur not_connected. after_connect kann Teilfaxe beim Empfaenger hinterlassen.")
@click.option("--notify-url", multiple=True)
@click.option("--notify-secret", default=None, help="HMAC-Secret fuer --notify-url")
@click.option("--notify-file", multiple=True, help="Pfad relativ zu <data>/hooks_out auf dem Server")
@click.option("--notify-cmd", multiple=True, help="Kommando auf dem Server (nur wenn dort erlaubt)")
@click.option("--notify-on", default="ok,failed,expired,unknown", show_default=True)
@click.option("--report", type=click.Choice(["first-page", "separate", "off"]), default="first-page", show_default=True)
@click.option("--tag", multiple=True, help="k=v")
@click.option("--meta-json", default=None)
@click.option("--wait", is_flag=True, help="bis zum Ende warten; Exit-Code spiegelt das Ergebnis")
@click.option("--timeout", default="30m", show_default=True, help="Hoechstdauer fuer --wait")
@run_api
def send(st: State, files, to, alt_number, profile, from_number, from_name, transport, title, text, resolution,
         cover, cover_subject, cover_attn, cover_ref, cover_note, cover_to_name, no_confidential_notice,
         send_at, not_after, window, priority, hold, dry_run, idempotency_key, retry, retry_interval, retry_on,
         notify_url, notify_secret, notify_file, notify_cmd, notify_on, report, tag, meta_json, wait, timeout):
    """Fax senden: fax send brief.pdf --to 040123456"""
    blobs: list[tuple[str, bytes]] = []
    for f in files:
        if f == "-":
            data = sys.stdin.buffer.read()
            blobs.append(("stdin.pdf" if data[:5] == b"%PDF-" else "stdin.txt", data))
        else:
            p = Path(f)
            if not p.is_file():
                fail(f"Datei {f!r} nicht gefunden", 20)
            blobs.append((p.name, p.read_bytes()))
    if not blobs and not text:
        fail("Keine Datei und kein --text angegeben", 20)
    tags = {}
    for t in tag:
        k, sep, v = t.partition("=")
        if not sep:
            fail(f"--tag erwartet k=v, nicht {t!r}", 20)
        tags[k] = v
    on = [x.strip() for x in notify_on.split(",") if x.strip()]
    notify = ([{"type": "url", "target": u, "secret": notify_secret, "on": on} for u in notify_url]
              + [{"type": "file", "target": f, "on": on} for f in notify_file]
              + [{"type": "cmd", "target": c, "on": on} for c in notify_cmd])
    retry_spec: dict[str, Any] = {"max": retry, "interval_s": parse_duration(retry_interval)}
    if retry_on:
        retry_spec["on"] = list(retry_on)
    results = []
    for number in to:
        spec = {
            "to": number, "alt_numbers": list(alt_number), "profile": profile, "from_number": from_number,
            "from_name": from_name, "transport": transport, "title": title or (blobs[0][0] if blobs else ""),
            "text": text, "resolution": resolution,
            "cover": {"mode": cover, "subject": cover_subject, "attn": cover_attn, "ref": cover_ref,
                      "note": cover_note, "to_name": cover_to_name.replace("\\n", "\n"),
                      "confidential": not no_confidential_notice},
            "schedule": {"send_at": send_at, "not_after": not_after, "window": window},
            "retry": retry_spec, "notify": notify, "tags": tags,
            "meta": json.loads(meta_json) if meta_json else {}, "report": report, "priority": priority,
            "hold": hold, "dry_run": dry_run,
            "idempotency_key": f"{idempotency_key}:{number}" if idempotency_key and len(to) > 1 else idempotency_key,
        }
        results.append(st.client.submit(spec, blobs))
    if dry_run:
        text = []
        for r in results:
            text.append(f"Probelauf an {r['to']}: {r['pages']} Seiten (Deckblatt: {'ja' if r['cover_added'] else 'nein'}), "
                        f"~{r['fax_bytes_estimate']} Bytes Faxdaten, Transport {r['transport']}")
            text += [f"  Warnung: {w}" for w in r["warnings"]]
        st.emit(results, "\n".join(text))
        return
    if not wait:
        st.emit(results if len(results) > 1 else results[0],
                "\n".join(job_line(j) for j in results))
        return
    code = 0
    deadline = time.time() + parse_duration(timeout)
    final = []
    for j in results:
        last_phase = None
        while True:
            cur = st.client.json("GET", f"/v1/jobs/{j['id']}")
            if st.output == "text" and cur.get("phase") != last_phase and cur["state"] == "running":
                last_phase = cur.get("phase")
                click.echo(f"  {cur['id']}: {last_phase}", err=True)
            if cur["state"] in TERMINAL:
                break
            if time.time() > deadline:
                final.append(cur)
                click.echo(f"Wartezeit abgelaufen; Auftrag {cur['id']} laeuft weiter", err=True)
                code = max(code, 15)
                break
            time.sleep(1.0)
        if cur["state"] not in TERMINAL:
            continue                                   # Zeitlimit: schon oben vermerkt
        final.append(cur)
        code = max(code, {"ok": 0, "cancelled": 16, "expired": 17, "unknown": 14}.get(
            cur["state"], EXIT_FAIL.get(cur.get("failure_kind") or "unknown", 14)))
    st.emit(final if len(final) > 1 else final[0], "\n".join(job_line(j) for j in final))
    sys.exit(code)


# -- Abfragen und Steuern -------------------------------------------------------------------

@cli.command("status")
@click.argument("job_id")
@run_api
def status(st: State, job_id):
    """Auftrag anzeigen."""
    j = st.client.json("GET", f"/v1/jobs/{job_id}")
    detail = job_line(j)
    if j.get("result"):
        r = j["result"]
        detail += f"\n  Ergebnis: {r.get('reason_text')}, {r.get('duration_s')} s, Versuch {r.get('attempt')}"
    st.emit(j, detail)


@cli.command("list")
@click.option("--state", default=None, help="z. B. queued,running oder failed")
@click.option("--to", default=None)
@click.option("--tag", default=None)
@click.option("--limit", type=int, default=20, show_default=True)
@run_api
def list_(st: State, state, to, tag, limit):
    """Versandprotokoll."""
    params = {k: v for k, v in {"state": state, "to": to, "tag": tag, "limit": limit}.items() if v}
    jobs = st.client.json("GET", "/v1/jobs", params=params)
    st.emit(jobs, "\n".join(job_line(j) for j in jobs) or "(keine Auftraege)")


def _action(name: str, help_: str):
    @cli.command(name, help=help_)
    @click.argument("job_id")
    @run_api
    def _cmd(st: State, job_id):
        j = st.client.json("POST", f"/v1/jobs/{job_id}/{name}")
        st.emit(j, job_line(j))
    return _cmd


_action("hold", "Auftrag zurueckhalten.")
_action("release", "Zurueckgehaltenen Auftrag freigeben.")
_action("cancel", "Wartenden Auftrag abbrechen (laufende nur, wenn der Transport es kann).")


@cli.command()
@click.argument("job_id")
@click.option("--force", is_flag=True, help="auch bei unklarem Ausgang (kann doppelt zustellen)")
@run_api
def resubmit(st: State, job_id, force):
    """Beendeten Auftrag erneut einreichen (aus der aufbereiteten PDF)."""
    j = st.client.json("POST", f"/v1/jobs/{job_id}/resubmit", params={"force": force})
    st.emit(j, job_line(j))


@cli.command()
@click.argument("job_id")
@click.option("--kind", type=click.Choice(["archive", "report", "prepared"]), default="archive", show_default=True)
@click.option("--out", "-O", type=click.Path(), default=None)
@run_api
def get(st: State, job_id, kind, out):
    """PDF holen: archive = Sendebericht + gesendete Fassung."""
    data = st.client.download(f"/v1/jobs/{job_id}/files/{kind}")
    dest = Path(out or f"{job_id}-{kind}.pdf")
    dest.write_bytes(data)
    click.echo(str(dest))


@cli.command()
@click.option("--follow", "-f", is_flag=True)
@click.option("--since", type=int, default=0)
@click.option("--job", default=None)
@run_api
def log(st: State, follow, since, job):
    """Ereignisprotokoll (mit -f: Live-Strom)."""
    def show(ev: dict) -> None:
        if st.output == "json":
            click.echo(json.dumps(ev, ensure_ascii=False))
        else:
            click.echo(f"{ev['id']:>6} {fmt_time(ev['ts'])}  {ev['kind']:<14} {ev.get('job_id') or '-':<12} "
                       f"{json.dumps(ev['data'], ensure_ascii=False)}")
    last = since
    for ev in st.client.json("GET", "/v1/events", params={"since": since, **({"job_id": job} if job else {})}):
        show(ev)
        last = ev["id"]
    if follow:
        try:
            for raw in st.client.stream_events(since=last):
                ev = json.loads(raw)
                if not job or ev.get("job_id") == job:
                    show(ev)
        except KeyboardInterrupt:
            pass


@cli.command()
@run_api
def lines(st: State):
    """Leitungen/Transporte und ihr Zustand."""
    ls = st.client.json("GET", "/v1/lines")
    st.emit(ls, "\n".join(
        f"{ln['name']:<14} {ln['type']:<9} {ln['state']:<12} wartend {ln['queued']}"
        + (f"  laeuft {ln['running_job']}" if ln["running_job"] else "") for ln in ls))


@cli.command()
@run_api
def doctor(st: State):
    """Selbstpruefung des Servers."""
    d = st.client.json("GET", "/v1/doctor")
    text = "\n".join(f"{'OK ' if c['ok'] else 'FEHLER'}  {c['name']}" + (f"  ({c['detail']})" if c.get("detail") else "")
                     for c in d["checks"])
    st.emit(d, text)
    sys.exit(0 if d["ok"] else 1)


@cli.command()
@run_api
def health(st: State):
    """Erreichbarkeit des Servers."""
    h = st.client.json("GET", "/v1/health")
    st.emit(h, f"{st.server}: {h['status']} (Version {h['version']})")


# -- Stammdaten -----------------------------------------------------------------------------

@cli.group()
def profile() -> None:
    """Absenderprofile (Stammdaten)."""


@profile.command("list")
@run_api
def profile_list(st: State):
    ps = st.client.json("GET", "/v1/profiles")
    st.emit(ps, "\n".join(f"{p['name']:<14} {p['number'] or '(keine Nummer)':<16} {p['display_name']}" for p in ps))


@profile.command("show")
@click.argument("name", default="default")
@run_api
def profile_show(st: State, name):
    st.emit(st.client.json("GET", f"/v1/profiles/{name}"))


@profile.command("set")
@click.argument("name", default="default")
@click.option("--number")
@click.option("--display-name")
@click.option("--address-line", multiple=True, help="Absenderzeile fuer das Deckblatt (mehrfach)")
@click.option("--phone")
@click.option("--email")
@click.option("--timezone")
@click.option("--resolution", type=click.Choice(["fine", "standard"]))
@click.option("--transport")
@click.option("--cover-notice", help="Hinweistext unten; '' = keiner")
@run_api
def profile_set(st: State, name, number, display_name, address_line, phone, email, timezone, resolution,
                transport, cover_notice):
    """Profil anlegen oder einzelne Felder aendern."""
    try:
        cur = st.client.json("GET", f"/v1/profiles/{name}")
    except ApiError as e:
        if e.status != 404:
            raise
        cur = {"name": name}
    upd = {"number": number, "display_name": display_name, "phone": phone, "email": email,
           "timezone": timezone, "resolution": resolution, "transport": transport, "cover_notice": cover_notice}
    cur.update({k: v for k, v in upd.items() if v is not None})
    if address_line:
        cur["address_lines"] = list(address_line)
    st.emit(st.client.json("PUT", f"/v1/profiles/{name}", json=cur))


# -- Empfang ----------------------------------------------------------------------------------

@cli.group()
def inbox() -> None:
    """Empfangene Faxe."""


@inbox.command("list")
@click.option("--unread", is_flag=True)
@click.option("--limit", type=int, default=20)
@run_api
def inbox_list(st: State, unread, limit):
    params = {"limit": limit, **({"ack": False} if unread else {})}
    rs = st.client.json("GET", "/v1/received", params=params)
    st.emit(rs, "\n".join(f"{r['id']}  {fmt_time(r['ts'])}  von {r['from_number'] or '?'}  {r['pages']} S."
                          f"{'' if r['ack'] else '  *neu*'}" for r in rs) or "(keine Faxe)")


@inbox.command("get")
@click.argument("rid")
@click.option("--out", "-O", type=click.Path(), default=None)
@run_api
def inbox_get(st: State, rid, out):
    dest = Path(out or f"{rid}.pdf")
    dest.write_bytes(st.client.download(f"/v1/received/{rid}/file"))
    click.echo(str(dest))


@inbox.command("ack")
@click.argument("rid")
@run_api
def inbox_ack(st: State, rid):
    st.emit(st.client.json("POST", f"/v1/received/{rid}/ack"))


def main() -> None:
    cli()


if __name__ == "__main__":
    main()
