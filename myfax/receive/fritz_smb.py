"""Faxeingang der FRITZ!Box: holt empfangene Faxe per SMB aus dem NAS-Ordner der Box.

Die Box legt empfangene Faxe als PDF in ``FRITZ/faxbox`` ihres internen Speichers ab (die
Freigabe heisst wie die Box). Ein Fax gilt erst als fertig, wenn seine Groesse ueber mehrere
Zyklen gleich bleibt UND es aelter als ``write_grace_s`` ist. Die Quelle auf der Box wird nur
geloescht, wenn (a) ``delete_source`` gesetzt ist und (b) die abgelegte Kopie nachweislich
dieselbe SHA-256 hat. Standard: nichts loeschen.

Kopien GESENDETER Faxe legt die Box im selben Ordner mit Praefix ``Send_`` ab. Sie sind kein
Eingang. Standard: ignorieren und auf der Box lassen; ``archive`` legt sie unveraendert in
``<data>/received_sent`` ab.

Portiert aus dem produktiv genutzten Puller der Vorgaengerloesung; die SMB-Schicht
(smbprotocol) ist dieselbe, hier aber nicht gegen eine echte Box getestet.
"""
from __future__ import annotations

import hashlib
import logging
import time
from pathlib import Path
from typing import Any, Protocol

from ..core.service import FaxService
from .names import parse_fax_name

log = logging.getLogger("myfax.inbox")

_SESSION_MARKERS = ("spnegoerror", "no username or password", "failed to authenticate",
                    "status_user_session_deleted", "status_network_session_expired",
                    "status_connection_disconnected", "connection closed", "not currently connected",
                    "no session")
_SESSION_EXC = {"SpnegoError", "SMBAuthenticationError", "LogonFailure", "SMBConnectionClosed",
                "InvalidCredentialError", "CredentialsExpiredError", "ContextExpiredError"}


def is_session_error(exc: BaseException) -> bool:
    names, cause = {type(exc).__name__}, exc
    for _ in range(4):
        cause = getattr(cause, "__cause__", None) or getattr(cause, "__context__", None)
        if cause is None:
            break
        names.add(type(cause).__name__)
    return bool(names & _SESSION_EXC) or any(m in str(exc).lower() for m in _SESSION_MARKERS)


class RemoteFolder(Protocol):
    def list(self, path: str, exts: tuple[str, ...]) -> list[dict[str, Any]]: ...
    def read(self, path: str) -> bytes: ...
    def remove(self, path: str) -> None: ...


class SmbFolder:
    """Eine SMB-Freigabe. Bei toter Sitzung wird jede Operation genau einmal mit frischer
    Anmeldung wiederholt; danach fliegt der Fehler sichtbar nach oben (eine tote Sitzung darf
    nie wie 'Ordner leer' aussehen)."""

    def __init__(self, server: str, share: str, user: str, password: str):
        if not (server and share and user and password):
            raise ValueError("SMB: host, share, user und password sind Pflicht")
        self.server, self.share, self.user, self.password = server, share, user, password
        self._registered = False

    def _smb(self):
        import smbclient           # erst hier: smbprotocol wird nur fuer SMB-Adapter gebraucht
        return smbclient

    def _unc(self, path: str) -> str:
        return "\\".join([f"\\\\{self.server}\\{self.share}", path.strip("\\/")])

    def _ensure(self, force: bool = False) -> None:
        smb = self._smb()
        if self._registered and not force:
            return
        if force:
            try:
                smb.delete_session(self.server)
            except Exception as e:  # noqa: BLE001
                log.debug("delete_session: %s", e)
            log.warning("SMB-Sitzung zu %s wird erneuert", self.server)
        smb.register_session(self.server, username=self.user, password=self.password)
        self._registered = True

    def _op(self, fn, *args):
        self._ensure()
        try:
            return fn(*args)
        except Exception as e:  # noqa: BLE001
            if not is_session_error(e):
                raise
            self._ensure(force=True)
            return fn(*args)

    def list(self, path: str, exts: tuple[str, ...]) -> list[dict[str, Any]]:
        def _do(p):
            try:
                entries = self._smb().scandir(self._unc(p))
            except Exception as e:  # noqa: BLE001
                if is_session_error(e):
                    raise
                return []          # Die Box legt den Ordner erst mit dem ersten Fax an.
            out = []
            for en in entries:
                if en.is_file() and en.name.lower().endswith(exts):
                    st = en.stat()
                    out.append({"name": en.name, "size": st.st_size, "mtime": st.st_mtime})
            return out
        return self._op(_do, path)

    def read(self, path: str) -> bytes:
        def _do(p):
            with self._smb().open_file(self._unc(p), mode="rb") as fh:
                return fh.read()
        return self._op(_do, path)

    def remove(self, path: str) -> None:
        self._op(lambda p: self._smb().remove(self._unc(p)), path)


class FritzInbox:
    def __init__(self, service: FaxService, box: RemoteFolder, *, name: str = "fritz-inbox",
                 folder: str = "FRITZ/faxbox", tz: str = "Europe/Berlin", stable_cycles: int = 2,
                 write_grace_s: int = 45, delete_source: bool = False, sent_prefix: str = "Send_",
                 sent_copies: str = "ignore", alert_after_s: int = 3600, now=time.time):
        self.service, self.box, self.name = service, box, name
        self.folder = folder.strip("/\\").replace("/", "\\")
        self.tz, self.stable_cycles, self.write_grace_s = tz, stable_cycles, write_grace_s
        self.delete_source, self.sent_prefix, self.sent_copies = delete_source, sent_prefix or "", sent_copies
        self.alert_after_s, self.now = alert_after_s, now
        self.seen: dict[str, tuple[int, int]] = {}
        self.done: set[tuple[str, int, float]] = set()
        self.stats = {"imported": 0, "deleted": 0, "skipped_sent": 0, "errors": 0}
        self.last_ok: float | None = None
        self.last_error: str | None = None
        self._alerted = False
        self._reported: set[str] = set()
        self._since = now()

    def _is_sent_copy(self, name: str) -> bool:
        return bool(self.sent_prefix) and name.lower().startswith(self.sent_prefix.lower())

    def _stable(self, key: str, f: dict[str, Any]) -> bool:
        size, cycles = self.seen.get(key, (None, 0))
        cycles = cycles + 1 if size == f["size"] else 1
        self.seen[key] = (f["size"], cycles)
        return cycles >= self.stable_cycles and (self.now() - f["mtime"]) >= self.write_grace_s

    def _error(self, key: str, msg: str) -> None:
        self.stats["errors"] += 1
        self.last_error = msg
        if key not in self._reported:          # je Datei nur einmal als Ereignis
            self._reported.add(key)
            self.service.emit(None, "inbox.error", {"adapter": self.name, "file": key, "message": msg[:300]})
        log.error("%s: %s", self.name, msg)

    def _handle(self, f: dict[str, Any]) -> None:
        name = f["name"]
        key = f"{self.folder}\\{name}"
        marker = (name, f["size"], f["mtime"])
        if marker in self.done:
            return
        if self._is_sent_copy(name) and self.sent_copies == "ignore":
            self.stats["skipped_sent"] += 1
            return
        if not self._stable(key, f):
            return
        data = self.box.read(key)
        sha = hashlib.sha256(data).hexdigest()
        if self._is_sent_copy(name):                                   # sent_copies == "archive"
            d = Path(self.service.root) / "received_sent"
            d.mkdir(parents=True, exist_ok=True)
            dest = d / name
            dest.write_bytes(data)
            if hashlib.sha256(dest.read_bytes()).hexdigest() != sha:
                return self._error(key, f"Kopie von {name} weicht ab -- Original bleibt")
        else:
            if data[:5] != b"%PDF-":
                return self._error(key, f"{name} ist keine PDF -- bleibt auf der Box")
            meta = parse_fax_name(name, f["mtime"], self.tz)
            ts = meta["received_at"].timestamp() if meta["received_at"] else None
            try:
                rec = self.service.add_received(
                    data, meta["from_number"], source=self.name,
                    meta={"original_name": name, "received_source": meta["received_source"],
                          "box_path": key},
                    ts=ts, dedupe_key=f"{self.name}:{key}:{sha[:16]}")
            except Exception as e:  # noqa: BLE001
                return self._error(key, f"{name} nicht uebernommen: {e}")
            stored = hashlib.sha256(self.service.received_file(rec.id).read_bytes()).hexdigest()
            if stored != sha:
                return self._error(key, f"abgelegte Kopie von {name} weicht ab (sha {stored[:12]}) -- Original bleibt")
            self.stats["imported"] += 1
        if self.delete_source:
            self.box.remove(key)
            self.stats["deleted"] += 1
            self.seen.pop(key, None)
        else:
            self.done.add(marker)
        self._reported.discard(key)

    def run_cycle(self) -> dict[str, int]:
        before = dict(self.stats)
        try:
            files = self.box.list(self.folder, (".pdf",))
        except Exception as e:  # noqa: BLE001
            self.last_error = f"{type(e).__name__}: {e}"[:300]
            silent = self.now() - (self.last_ok or self._since)
            if silent >= self.alert_after_s and not self._alerted:
                self._alerted = True
                self.service.emit(None, "inbox.unreachable",
                                  {"adapter": self.name, "silent_s": int(silent), "message": self.last_error})
            raise
        self.last_ok = self.now()
        self.last_error = None
        if self._alerted:
            self._alerted = False
            self.service.emit(None, "inbox.recovered", {"adapter": self.name})
        for f in files:
            try:
                self._handle(f)
            except Exception as e:  # noqa: BLE001
                if is_session_error(e):
                    raise
                self._error(f"{self.folder}\\{f['name']}", f"{f['name']}: {type(e).__name__}: {e}")
        return {k: self.stats[k] - before[k] for k in self.stats}

    def status(self) -> dict[str, Any]:
        state = "never" if self.last_ok is None and not self.last_error else ("error" if self.last_error else "ok")
        return {"name": self.name, "type": "fritz_smb", "state": state, "last_ok": self.last_ok,
                "last_error": self.last_error, "stats": dict(self.stats),
                "delete_source": self.delete_source, "sent_copies": self.sent_copies}
