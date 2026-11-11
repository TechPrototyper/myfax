"""Service-Schicht = der Operationskatalog.

Alles, was der Server kann, steht hier. REST/OpenAPI, CLI, MCP, App Intents und
AppleScript sind nur Fassaden vor genau diesen Methoden.
"""
from __future__ import annotations

import hashlib
import json
import logging
import threading
import time
import uuid
from pathlib import Path
from typing import Any

from ..render import convert, cover as coverlib, report as reportlib
from ..transports.base import (SendResult, Transport, TransportCancelled, TransportRejected,
                               TransportUnavailable)
from .config import Settings
from .db import Database
from .events import EventBus
from .hooks import HookRunner
from .models import (TERMINAL_STATES, DryRun, Event, FailureKind, Job, JobSpec, JobState, NotifySpec,
                     Phase, Profile, ReceivedFax)
from .schedule import in_window, parse_when, parse_window

log = logging.getLogger("myfax.service")


class ServiceError(Exception):
    status = 400


class NotFound(ServiceError):
    status = 404


class Conflict(ServiceError):
    status = 409


class Invalid(ServiceError):
    status = 422


def _backoff(n: int) -> int:
    return min(60 * 2 ** max(0, min(n - 1, 4)), 600)


class FaxService:
    def __init__(self, settings: Settings, db: Database, transports: dict[str, Transport],
                 bus: EventBus | None = None, clock=time.time, hooks: HookRunner | None = None):
        self.settings = settings
        self.db = db
        self.transports = transports
        self.bus = bus or EventBus()
        self.clock = clock
        self.root = Path(settings.data_dir)
        (self.root / "jobs").mkdir(parents=True, exist_ok=True)
        (self.root / "received").mkdir(parents=True, exist_ok=True)
        self.inboxes: dict[str, Any] = {}
        self._claim_lock = threading.Lock()
        self._cancel: dict[str, threading.Event] = {}
        self.hooks = hooks or HookRunner(settings.hooks, self.root, on_result=self._hook_result)
        for p in settings.profiles:
            prof = Profile(**p)
            if self.db.kv_get(f"profile:{prof.name}") is None:
                self.set_profile(prof)

    # -- Stammdaten ------------------------------------------------------------------

    def profile(self, name: str = "default") -> Profile:
        raw = self.db.kv_get(f"profile:{name}")
        if raw is not None:
            return Profile(**raw)
        if name == "default":
            return Profile(timezone=self.settings.timezone)
        raise NotFound(f"Profil {name!r} unbekannt")

    def set_profile(self, profile: Profile) -> Profile:
        if profile.number:
            from .models import normalize_number
            try:
                profile.number = normalize_number(profile.number)
            except ValueError as e:
                raise Invalid(str(e)) from e
        self.db.kv_set(f"profile:{profile.name}", profile.model_dump())
        return profile

    def list_profiles(self) -> list[Profile]:
        names = [k.split(":", 1)[1] for k in self.db.kv_keys("profile:")]
        if "default" not in names:
            names.insert(0, "default")
        return [self.profile(n) for n in names]

    # -- Ereignisse --------------------------------------------------------------------

    def emit(self, job_id: str | None, kind: str, data: dict[str, Any] | None = None) -> Event:
        ts = self.clock()
        cur = self.db.x("INSERT INTO events(ts,job_id,kind,data) VALUES(?,?,?,?)",
                        (ts, job_id, kind, json.dumps(data or {}, default=str)))
        ev = Event(id=cur.lastrowid, ts=ts, job_id=job_id, kind=kind, data=data or {})
        self.bus.publish(ev.model_dump())
        return ev

    def events(self, since: int = 0, job_id: str | None = None, limit: int = 500) -> list[Event]:
        sql, p = "SELECT * FROM events WHERE id>?", [since]
        if job_id:
            sql, p = sql + " AND job_id=?", p + [job_id]
        rows = self.db.q(sql + " ORDER BY id LIMIT ?", p + [limit])
        return [Event(id=r["id"], ts=r["ts"], job_id=r["job_id"], kind=r["kind"],
                      data=json.loads(r["data"])) for r in rows]

    def _hook_result(self, n: NotifySpec, event: str, ok: bool, msg: str) -> None:
        self.emit(None, "hook.result", {"type": n.type, "event": event, "ok": ok, "message": msg})

    def _notify(self, job_id: str, name: str, extra: dict[str, Any] | None = None) -> None:
        row = self.db.one("SELECT spec FROM jobs WHERE id=?", (job_id,))
        if not row:
            return
        spec = JobSpec.model_validate_json(row["spec"])
        if not spec.notify:
            return
        job = self._job(job_id)
        self.hooks.dispatch(spec.notify, name, {"job": job.model_dump(mode="json"), **(extra or {})})

    # -- Jobs lesen --------------------------------------------------------------------

    def _row_to_job(self, r: dict[str, Any]) -> Job:
        spec = JobSpec.model_validate_json(r["spec"])
        for n in spec.notify:                       # Secrets nie ausgeben
            if n.secret:
                n.secret = "***"
        result = json.loads(r["result"]) if r["result"] else None
        return Job(id=r["id"], created=r["created"], updated=r["updated"], state=JobState(r["state"]),
                   phase=r["phase"], to=r["to_number"], title=r["title"], profile=r["profile"],
                   transport=r["transport"], attempt=r["attempt"], pages=r["pages"], priority=r["priority"],
                   send_at=r["send_at"], not_after=r["not_after"], next_try=r["next_try"],
                   failure_kind=r["failure_kind"], error=r["error"], result=result, spec=spec)

    def _job(self, job_id: str) -> Job:
        r = self.db.one("SELECT * FROM jobs WHERE id=?", (job_id,))
        if not r:
            raise NotFound(f"Auftrag {job_id!r} unbekannt")
        return self._row_to_job(r)

    get = _job

    def list_jobs(self, state: str | None = None, since: float | None = None, to: str | None = None,
                  tag: str | None = None, limit: int = 50, offset: int = 0) -> list[Job]:
        sql, p = "SELECT * FROM jobs WHERE 1=1", []
        if state:
            states = [s.strip() for s in state.split(",") if s.strip()]
            sql += f" AND state IN ({','.join('?' * len(states))})"
            p += states
        if since is not None:
            sql, p = sql + " AND created>=?", p + [since]
        if to:
            sql, p = sql + " AND to_number LIKE ?", p + [f"%{to}%"]
        rows = self.db.q(sql + " ORDER BY created DESC", p)
        jobs = [self._row_to_job(r) for r in rows]
        if tag:
            k, _, v = tag.partition("=")
            jobs = [j for j in jobs if j.spec.tags.get(k) == v or (not v and k in j.spec.tags)]
        return jobs[offset:offset + limit]

    def job_file(self, job_id: str, kind: str) -> Path:
        self._job(job_id)
        names = {"prepared": "prepared.pdf", "archive": "archive.pdf", "report": "report.pdf"}
        if kind not in names:
            raise Invalid(f"unbekannte Datei {kind!r}")
        p = self.root / "jobs" / job_id / names[kind]
        if not p.exists():
            raise NotFound(f"{kind} fuer {job_id} nicht vorhanden")
        return p

    # -- Einreichen ----------------------------------------------------------------------

    def _build_pdf(self, spec: JobSpec, files: list[tuple[str, bytes]], prof: Profile,
                   from_number: str) -> tuple[bytes, bool]:
        inputs = list(files)
        if spec.text:
            inputs.append(("text.txt", spec.text.encode("utf-8")))
        if not inputs:
            raise Invalid("kein Inhalt: Datei(en) oder Text angeben")
        try:
            pdfs = [convert.to_pdf(n, d) for n, d in inputs]
        except convert.ConversionError as e:
            raise Invalid(str(e)) from e
        body = convert.merge(pdfs) if len(pdfs) > 1 else pdfs[0]
        cs = spec.cover
        add = cs.mode == "force" or (
            cs.mode == "auto" and not coverlib.looks_like_cover(convert.first_page_text(body)))
        if not add:
            return body, False
        sender = [spec.from_name] if spec.from_name else (prof.address_lines or
                                                           ([prof.display_name] if prof.display_name else []))
        notice = prof.cover_notice if prof.cover_notice is not None else coverlib.DEFAULT_NOTICE
        if not cs.confidential:
            notice = ""
        c = coverlib.Cover(
            sender=sender, recipient=[x for x in cs.to_name.split("\n") if x.strip()],
            fax_to=spec.to, fax_from=from_number, reference=cs.ref, attn=cs.attn,
            subject=cs.subject or spec.title, pages_total=convert.pdf_pages(body) + 1,
            timezone=prof.timezone, notice=notice, phone=prof.phone, email=prof.email,
            extra=[cs.note] if cs.note else [])
        return convert.prepend(coverlib.render(c), body), True

    def submit(self, spec: JobSpec, files: list[tuple[str, bytes]] | None = None) -> Job | DryRun:
        files = files or []
        prof = self.profile(spec.profile)
        tname = spec.transport or prof.transport or self.settings.default_transport
        if not tname or tname not in self.transports:
            raise Invalid(f"Transport {tname!r} nicht konfiguriert")
        transport = self.transports[tname]
        from_number = spec.from_number or prof.number
        if not from_number:
            raise Invalid("Absendernummer fehlt (Profil oder from_number)")
        resolution = spec.resolution or prof.resolution
        tz = prof.timezone
        try:
            send_at = parse_when(spec.schedule.send_at, tz) if spec.schedule.send_at else None
            not_after = parse_when(spec.schedule.not_after, tz) if spec.schedule.not_after else None
            if spec.schedule.window:
                parse_window(spec.schedule.window)
        except ValueError as e:
            raise Invalid(str(e)) from e
        now = self.clock()
        if not_after is not None and not_after <= (send_at or now):
            raise Invalid("not_after liegt vor dem Sendezeitpunkt")

        if spec.idempotency_key and not spec.dry_run:
            hit = self.db.one("SELECT id FROM jobs WHERE idem_key=?", (spec.idempotency_key,))
            if hit:
                return self._job(hit["id"])

        pdf, cover_added = self._build_pdf(spec, files, prof, from_number)
        try:
            prep = transport.prepare(pdf, resolution)
        except Exception as e:  # noqa: BLE001
            raise Invalid(f"Aufbereitung fuer den Transport fehlgeschlagen: {e}") from e

        warnings = []
        if prep.pages > self.settings.warn_pages:
            warnings.append(f"{prep.pages} Seiten: bei laengeren Sendungen sind Abbrueche beobachtet worden; "
                            f"in Teile von hoechstens {self.settings.warn_pages} Seiten aufteilen erwaegen")
        if prep.wire_bytes > self.settings.warn_bytes:
            warnings.append(f"{prep.wire_bytes} Bytes Faxdaten (Warnschwelle {self.settings.warn_bytes})")

        if spec.dry_run:
            return DryRun(to=spec.to, from_number=from_number, transport=tname, pages=prep.pages,
                          cover_added=cover_added, pdf_bytes=len(pdf), fax_bytes_estimate=prep.wire_bytes,
                          would_send_at=send_at or now, warnings=warnings)

        job_id = uuid.uuid4().hex[:12]
        d = self.root / "jobs" / job_id
        d.mkdir(parents=True)
        (d / "prepared.pdf").write_bytes(pdf)
        (d / "info.json").write_text(json.dumps({"cover_added": cover_added, "pdf_bytes": len(pdf)}))
        state = JobState.held if spec.hold else JobState.queued
        self.db.x(
            """INSERT INTO jobs(id,created,updated,state,to_number,profile,title,transport,pages,priority,
                                send_at,not_after,spec,idem_key)
               VALUES(?,?,?,?,?,?,?,?,?,?,?,?,?,?)""",
            (job_id, now, now, state.value, spec.to, spec.profile, spec.title, tname, prep.pages,
             spec.priority, send_at, not_after, spec.model_dump_json(), spec.idempotency_key))
        self.emit(job_id, "job.submitted", {"state": state.value, "to": spec.to, "pages": prep.pages,
                                            "warnings": warnings})
        self._notify(job_id, "queued")
        return self._job(job_id)

    # -- Steuerung ------------------------------------------------------------------------

    def _set(self, job_id: str, **fields: Any) -> None:
        fields["updated"] = self.clock()
        cols = ", ".join(f"{k}=?" for k in fields)
        self.db.x(f"UPDATE jobs SET {cols} WHERE id=?", [*fields.values(), job_id])

    def hold(self, job_id: str) -> Job:
        j = self._job(job_id)
        if j.state != JobState.queued:
            raise Conflict(f"Auftrag im Zustand {j.state.value} kann nicht zurueckgehalten werden")
        self._set(job_id, state=JobState.held.value)
        self.emit(job_id, "job.state", {"state": "held"})
        return self._job(job_id)

    def release(self, job_id: str) -> Job:
        j = self._job(job_id)
        if j.state != JobState.held:
            raise Conflict(f"Auftrag im Zustand {j.state.value} ist nicht zurueckgehalten")
        self._set(job_id, state=JobState.queued.value)
        self.emit(job_id, "job.state", {"state": "queued"})
        return self._job(job_id)

    def cancel(self, job_id: str) -> Job:
        j = self._job(job_id)
        if j.state in (JobState.queued, JobState.held):
            self._set(job_id, state=JobState.cancelled.value, phase=None)
            self.emit(job_id, "job.finished", {"state": "cancelled"})
            self._notify(job_id, "cancelled")
        elif j.state == JobState.running:
            t = self.transports.get(j.transport or "")
            if t is None or not t.supports_abort:
                raise Conflict("Auftrag laeuft; der Transport unterstuetzt keinen Abbruch waehrend "
                               "der Uebertragung")
            self._cancel.setdefault(job_id, threading.Event()).set()
        else:
            raise Conflict(f"Auftrag ist bereits {j.state.value}")
        return self._job(job_id)

    def resubmit(self, job_id: str, force: bool = False) -> Job:
        """Neuen Auftrag aus der aufbereiteten PDF eines beendeten Auftrags anlegen."""
        j = self._job(job_id)
        if j.state not in TERMINAL_STATES or j.state == JobState.ok:
            raise Conflict(f"Auftrag im Zustand {j.state.value} kann nicht erneut eingereicht werden")
        if j.state == JobState.unknown and not force:
            raise Conflict("Ausgang war unklar; erneutes Senden kann doppelt zustellen (force=true bestaetigt)")
        raw = self.db.one("SELECT spec FROM jobs WHERE id=?", (job_id,))
        spec = JobSpec.model_validate_json(raw["spec"])
        spec.idempotency_key = None
        spec.cover.mode = "off"
        spec.meta = {**spec.meta, "resubmitted_from": job_id}
        pdf = (self.root / "jobs" / job_id / "prepared.pdf").read_bytes()
        new = self.submit(spec, [("prepared.pdf", pdf)])
        assert isinstance(new, Job)
        return new

    # -- Queue / Ausfuehrung --------------------------------------------------------------

    def sweep_expired(self) -> int:
        now = self.clock()
        rows = self.db.q("SELECT id FROM jobs WHERE state IN ('queued','held') AND not_after IS NOT NULL "
                         "AND not_after<?", (now,))
        for r in rows:
            self._set(r["id"], state=JobState.expired.value, phase=None, error="not_after ueberschritten")
            self.emit(r["id"], "job.finished", {"state": "expired"})
            self._notify(r["id"], "expired")
        return len(rows)

    def recover(self) -> int:
        """Nach einem Neustart: Auftraege, die noch 'running' waren, haben unklaren Ausgang
        (das Fax kann ganz, teilweise oder gar nicht angekommen sein) und werden NIE
        automatisch wiederholt."""
        rows = self.db.q("SELECT id FROM jobs WHERE state='running'")
        for r in rows:
            self._finish(r["id"], JobState.unknown, FailureKind.unknown.value,
                         error="Server wurde waehrend der Uebertragung beendet; Ausgang unklar")
        return len(rows)

    def claim_next(self, transport_name: str) -> str | None:
        now = self.clock()
        with self._claim_lock:
            if self.db.one("SELECT 1 AS x FROM jobs WHERE state='running' AND transport=?", (transport_name,)):
                return None                          # eine Leitung = ein Auftrag
            rows = self.db.q(
                "SELECT id, spec, profile, attempt FROM jobs WHERE state='queued' AND transport=? "
                "AND COALESCE(next_try, send_at, 0)<=? ORDER BY priority DESC, created ASC",
                (transport_name, now))
            for r in rows:
                spec = JobSpec.model_validate_json(r["spec"])
                tz = self.profile(r["profile"]).timezone if self._profile_exists(r["profile"]) \
                    else self.settings.timezone
                if not in_window(spec.schedule.window, now, tz):
                    continue
                cur = self.db.x("UPDATE jobs SET state='running', attempt=attempt+1, phase=?, updated=?, "
                                "next_try=NULL WHERE id=? AND state='queued'",
                                (Phase.waiting_line.value, now, r["id"]))
                if cur.rowcount:
                    return r["id"]
            return None

    def _profile_exists(self, name: str) -> bool:
        return name == "default" or self.db.kv_get(f"profile:{name}") is not None

    def execute(self, job_id: str) -> Job:
        """Fuehrt einen von claim_next() gesperrten Auftrag aus (im Worker-Thread)."""
        row = self.db.one("SELECT * FROM jobs WHERE id=?", (job_id,))
        spec = JobSpec.model_validate_json(row["spec"])
        prof = self.profile(spec.profile)
        transport = self.transports[row["transport"]]
        numbers = [spec.to, *spec.alt_numbers]
        attempt = row["attempt"]
        target = numbers[(attempt - 1) % len(numbers)]
        from_number = spec.from_number or prof.number
        resolution = spec.resolution or prof.resolution
        pdf = (self.root / "jobs" / job_id / "prepared.pdf").read_bytes()
        cancel = self._cancel.setdefault(job_id, threading.Event())

        def on_phase(phase: str, detail: dict[str, Any] | None = None) -> None:
            self._set(job_id, phase=str(phase))
            self.emit(job_id, "job.phase", {"phase": str(phase), **(detail or {})})
            self._notify(job_id, "progress", {"phase": str(phase), "detail": detail or {}})

        self.emit(job_id, "job.started", {"attempt": attempt, "to": target, "transport": transport.name})
        self._notify(job_id, "started")
        try:
            res = transport.send(pdf, target, from_number, resolution=resolution,
                                 on_phase=on_phase, cancel=cancel)
        except TransportUnavailable as e:
            self._handle_unavailable(job_id, row, str(e))
        except TransportCancelled:
            self._finish(job_id, JobState.cancelled, None, error="abgebrochen")
        except TransportRejected as e:
            self._finish(job_id, JobState.failed, FailureKind.rejected.value, error=str(e)[:500])
        except Exception as e:  # noqa: BLE001
            log.exception("Auftrag %s", job_id)
            self._finish(job_id, JobState.failed, FailureKind.unknown.value,
                         error=f"{type(e).__name__}: {e}"[:500])
        else:
            self._handle_result(job_id, row, spec, prof, pdf, res, target)
        finally:
            self._cancel.pop(job_id, None)
        return self._job(job_id)

    def _finish(self, job_id: str, state: JobState, kind: str | None, error: str | None = None,
                result: dict[str, Any] | None = None) -> None:
        self._set(job_id, state=state.value, phase=Phase.finished.value, failure_kind=kind, error=error,
                  result=json.dumps(result) if result is not None else None)
        self.emit(job_id, "job.finished", {"state": state.value, "failure_kind": kind, "error": error})
        self._notify(job_id, state.value)

    def _handle_unavailable(self, job_id: str, row: dict[str, Any], msg: str) -> None:
        prev = json.loads(row["result"]) if row["result"] else {}
        since = prev.get("unavailable_since") or self.clock()
        unavail = row["unavail"] + 1
        if self.clock() - since > self.settings.unavailable_giveup_s:
            self._finish(job_id, JobState.failed, FailureKind.not_connected.value,
                         error=f"Transport laenger als {self.settings.unavailable_giveup_s} s nicht verfuegbar: {msg}"[:500])
            return
        nxt = self.clock() + _backoff(unavail)
        # Es wurde nicht gewaehlt: der Versuch zaehlt nicht.
        self._set(job_id, state=JobState.queued.value, phase=None, attempt=row["attempt"] - 1,
                  unavail=unavail, next_try=nxt, error=msg[:500],
                  result=json.dumps({"unavailable_since": since}))
        self.emit(job_id, "job.delayed", {"reason": msg[:300], "next_try": nxt})
        self._notify(job_id, "delayed", {"reason": msg[:300], "next_try": nxt})

    def _handle_result(self, job_id: str, row: dict[str, Any], spec: JobSpec, prof: Profile,
                       pdf: bytes, res: SendResult, target: str) -> None:
        info = json.loads((self.root / "jobs" / job_id / "info.json").read_text())
        rep = dict(res.report)
        rep["cover"] = info.get("cover_added", False)
        sha = hashlib.sha256(pdf).hexdigest()
        result = {"ok": res.ok, "target": target, "attempt": row["attempt"], "duration_s": res.duration_s,
                  "pages": res.pages, "wire_bytes": res.wire_bytes, "reason_code": res.reason_code,
                  "reason_text": res.reason_text, "sha256_sent": sha}
        d = self.root / "jobs" / job_id
        if res.ok:
            if spec.report != "off":
                try:
                    if spec.report == "first-page":
                        (d / "archive.pdf").write_bytes(reportlib.with_report(rep, pdf, prof.timezone))
                    else:
                        (d / "report.pdf").write_bytes(reportlib.render(rep, pdf, prof.timezone))
                except Exception:  # noqa: BLE001 -- Bericht ist Beleg, aber kein Grund, ein gesendetes Fax als Fehler zu melden
                    log.exception("Sendebericht fuer %s", job_id)
                    result["report_error"] = True
            self._finish(job_id, JobState.ok, None, result=result)
            return
        # Fehlschlag: Bericht trotzdem ablegen (Teilfax-Nachweis)
        try:
            (d / "report.pdf").write_bytes(reportlib.render(rep, pdf, prof.timezone))
        except Exception:  # noqa: BLE001
            log.exception("Fehlerbericht fuer %s", job_id)
        kind = res.kind or FailureKind.unknown.value
        attempts_done = row["attempt"]
        can_retry = attempts_done <= spec.retry.max and FailureKind(kind) in spec.retry.on
        if can_retry:
            nxt = self.clock() + spec.retry.interval_s
            na = self.db.one("SELECT not_after FROM jobs WHERE id=?", (job_id,))["not_after"]
            if na is None or nxt <= na:
                self._set(job_id, state=JobState.queued.value, phase=None, next_try=nxt, failure_kind=kind,
                          error=res.reason_text[:500], result=json.dumps(result))
                self.emit(job_id, "job.retry", {"attempt": attempts_done, "next_try": nxt, "kind": kind,
                                                "reason": res.reason_text})
                self._notify(job_id, "retry", {"next_try": nxt, "kind": kind})
                return
        state = JobState.unknown if (kind == FailureKind.unknown.value and res.reason_code is None) \
            else JobState.failed
        self._finish(job_id, state, kind, error=res.reason_text[:500], result=result)

    # -- Linien / Diagnose ---------------------------------------------------------------

    def lines(self) -> list[dict[str, Any]]:
        out = []
        for name, t in self.transports.items():
            st = t.status()
            running = self.db.one("SELECT id FROM jobs WHERE state='running' AND transport=?", (name,))
            queued = self.db.one("SELECT COUNT(*) AS n FROM jobs WHERE state='queued' AND transport=?", (name,))
            out.append({"name": name, "type": t.type, "state": st.get("state"), "detail": st.get("detail"),
                        "running_job": running["id"] if running else None, "queued": queued["n"],
                        "supports_abort": t.supports_abort,
                        "default": name == self.settings.default_transport})
        return out

    # -- Empfang ---------------------------------------------------------------------------

    def register_inbox(self, name: str, inbox: Any) -> None:
        self.inboxes[name] = inbox

    def inbox_status(self) -> list[dict[str, Any]]:
        return [i.status() for i in self.inboxes.values()]

    def add_received(self, pdf: bytes, from_number: str | None = None, source: str = "api",
                     meta: dict[str, Any] | None = None, ts: float | None = None,
                     dedupe_key: str | None = None) -> ReceivedFax:
        """Empfangenes Fax ablegen. Dublettenerkennung: mit ``dedupe_key`` (Adapter: Quelle +
        Dateiname + Inhalt) sonst nach Inhalt. Zwei inhaltsgleiche Faxe mit verschiedenem
        Schluessel bleiben getrennte Eintraege."""
        try:
            pages = convert.pdf_pages(pdf)
        except Exception as e:  # noqa: BLE001
            raise Invalid(f"kein lesbares PDF: {e}") from e
        sha = hashlib.sha256(pdf).hexdigest()
        if dedupe_key:
            dup = self.db.one("SELECT id FROM received WHERE dedupe_key=?", (dedupe_key,))
        else:
            dup = self.db.one("SELECT id FROM received WHERE sha256=? AND dedupe_key IS NULL", (sha,))
        if dup:
            return self.get_received(dup["id"])
        rid = uuid.uuid4().hex[:12]
        path = self.root / "received" / f"{rid}.pdf"
        path.write_bytes(pdf)
        ts = ts or self.clock()
        self.db.x("INSERT INTO received(id,ts,from_number,pages,path,sha256,source,meta,dedupe_key) "
                  "VALUES(?,?,?,?,?,?,?,?,?)",
                  (rid, ts, from_number, pages, str(path), sha, source, json.dumps(meta or {}), dedupe_key))
        self.emit(None, "fax.received", {"id": rid, "from": from_number, "pages": pages})
        return self.get_received(rid)

    def _rx(self, r: dict[str, Any]) -> ReceivedFax:
        return ReceivedFax(id=r["id"], ts=r["ts"], from_number=r["from_number"], pages=r["pages"],
                           source=r["source"], sha256=r["sha256"], ack=bool(r["ack"]),
                           meta=json.loads(r["meta"]))

    def get_received(self, rid: str) -> ReceivedFax:
        r = self.db.one("SELECT * FROM received WHERE id=?", (rid,))
        if not r:
            raise NotFound(f"Empfangenes Fax {rid!r} unbekannt")
        return self._rx(r)

    def list_received(self, ack: bool | None = None, since: float | None = None,
                      limit: int = 50) -> list[ReceivedFax]:
        sql, p = "SELECT * FROM received WHERE 1=1", []
        if ack is not None:
            sql, p = sql + " AND ack=?", p + [int(ack)]
        if since is not None:
            sql, p = sql + " AND ts>=?", p + [since]
        return [self._rx(r) for r in self.db.q(sql + " ORDER BY ts DESC LIMIT ?", p + [limit])]

    def received_file(self, rid: str) -> Path:
        r = self.db.one("SELECT path FROM received WHERE id=?", (rid,))
        if not r:
            raise NotFound(f"Empfangenes Fax {rid!r} unbekannt")
        return Path(r["path"])

    def ack_received(self, rid: str, ack: bool = True) -> ReceivedFax:
        self.get_received(rid)
        self.db.x("UPDATE received SET ack=? WHERE id=?", (int(ack), rid))
        return self.get_received(rid)
