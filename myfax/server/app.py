"""REST-API (FastAPI). Die OpenAPI-Spezifikation unter /openapi.json ist der Vertrag
fuer alle Clients (CLI, Swift-Apps, MCP)."""
from __future__ import annotations

import hmac
import json
import queue
import time
from typing import Any

from fastapi import Depends, FastAPI, File, Form, Header, HTTPException, Query, Request, UploadFile
from fastapi.responses import FileResponse, JSONResponse, StreamingResponse
from pydantic import ValidationError

from .. import __version__
from ..core.config import Settings
from ..core.models import DryRun, Event, Job, JobSpec, Profile, ReceivedFax
from ..core.service import FaxService, ServiceError


def create_app(service: FaxService, settings: Settings) -> FastAPI:
    app = FastAPI(title="MyFax", version=__version__,
                  description="Faxserver mit Warteschlange, Transport-Treibern und Ereignisstrom.")

    def auth(authorization: str | None = Header(default=None)) -> None:
        if settings.insecure_no_auth:
            return
        if not settings.token:
            raise HTTPException(503, "Server hat kein Token konfiguriert (MYFAX_TOKEN)")
        sent = authorization[7:] if authorization and authorization.startswith("Bearer ") else ""
        if not hmac.compare_digest(sent, settings.token):
            raise HTTPException(401, "Token fehlt oder ist falsch", headers={"WWW-Authenticate": "Bearer"})

    @app.exception_handler(ServiceError)
    async def _svc_err(_: Request, exc: ServiceError):
        return JSONResponse({"error": str(exc)}, status_code=exc.status)

    protected = [Depends(auth)]

    @app.get("/v1/health", tags=["system"])
    def health() -> dict[str, Any]:
        return {"status": "ok", "version": __version__, "time": time.time()}

    @app.get("/v1/doctor", tags=["system"], dependencies=protected)
    def doctor() -> dict[str, Any]:
        prof = service.profile("default")
        checks = [
            {"name": "datenverzeichnis_schreibbar", "ok": _writable(service.root)},
            {"name": "token_gesetzt", "ok": bool(settings.token) or settings.insecure_no_auth},
            {"name": "transport_konfiguriert", "ok": bool(service.transports)},
            {"name": "standardprofil_hat_absendernummer", "ok": bool(prof.number)},
            {"name": "cmd_hooks", "ok": True, "detail": "aktiv" if settings.hooks.allow_cmd else "aus"},
        ]
        lines = service.lines()
        checks += [{"name": f"eingang_{i['name']}", "ok": i["state"] != "error", "detail": i["state"]}
                   for i in service.inbox_status()]
        checks += [{"name": f"leitung_{ln['name']}", "ok": ln["state"] != "unreachable",
                    "detail": ln["state"]} for ln in lines]
        return {"ok": all(c["ok"] for c in checks), "checks": checks, "lines": lines}

    # -- Auftraege --------------------------------------------------------------------

    @app.post("/v1/jobs", tags=["jobs"], dependencies=protected, response_model=Job | DryRun)
    async def submit(spec: str = Form(..., description="JobSpec als JSON"),
                     files: list[UploadFile] = File(default=[])) -> Job | DryRun:
        try:
            parsed = JobSpec.model_validate_json(spec)
        except ValidationError as e:
            raise HTTPException(422, json.loads(e.json())) from e
        blobs, total = [], 0
        for f in files:
            data = await f.read()
            total += len(data)
            if total > settings.max_upload_mb * 1024 * 1024:
                raise HTTPException(413, f"Upload groesser als {settings.max_upload_mb} MB")
            blobs.append((f.filename or "datei", data))
        return service.submit(parsed, blobs)

    @app.get("/v1/jobs", tags=["jobs"], dependencies=protected, response_model=list[Job])
    def list_jobs(state: str | None = None, since: float | None = None, to: str | None = None,
                  tag: str | None = None, limit: int = Query(50, le=500), offset: int = 0):
        return service.list_jobs(state, since, to, tag, limit, offset)

    @app.get("/v1/jobs/{job_id}", tags=["jobs"], dependencies=protected, response_model=Job)
    def get_job(job_id: str):
        return service.get(job_id)

    @app.post("/v1/jobs/{job_id}/hold", tags=["jobs"], dependencies=protected, response_model=Job)
    def hold(job_id: str):
        return service.hold(job_id)

    @app.post("/v1/jobs/{job_id}/release", tags=["jobs"], dependencies=protected, response_model=Job)
    def release(job_id: str):
        return service.release(job_id)

    @app.post("/v1/jobs/{job_id}/cancel", tags=["jobs"], dependencies=protected, response_model=Job)
    def cancel(job_id: str):
        return service.cancel(job_id)

    @app.post("/v1/jobs/{job_id}/resubmit", tags=["jobs"], dependencies=protected, response_model=Job)
    def resubmit(job_id: str, force: bool = False):
        return service.resubmit(job_id, force)

    @app.get("/v1/jobs/{job_id}/files/{kind}", tags=["jobs"], dependencies=protected)
    def job_file(job_id: str, kind: str):
        return FileResponse(service.job_file(job_id, kind), media_type="application/pdf",
                            filename=f"{job_id}-{kind}.pdf")

    # -- Ereignisse ---------------------------------------------------------------------

    @app.get("/v1/events", tags=["events"], dependencies=protected, response_model=list[Event])
    def events(since: int = 0, job_id: str | None = None, limit: int = Query(500, le=5000)):
        return service.events(since, job_id, limit)

    @app.get("/v1/events/stream", tags=["events"], dependencies=protected)
    def event_stream(since: int | None = None, max_events: int | None = Query(None, ge=1)):
        """Server-Sent Events. ``since``: zuerst ab dieser Ereignis-ID nachliefern.
        ``max_events`` beendet den Strom nach n Ereignissen (Tests, Skripte)."""
        q = service.bus.subscribe()

        def gen():
            sent, last = 0, since or 0
            try:
                if since is not None:
                    for ev in service.events(since, None, 5000):
                        last = ev.id
                        sent += 1
                        yield f"id: {ev.id}\nevent: {ev.kind}\ndata: {ev.model_dump_json()}\n\n"
                        if max_events and sent >= max_events:
                            return
                while True:
                    try:
                        ev = q.get(timeout=15)
                    except queue.Empty:
                        yield ": keepalive\n\n"
                        continue
                    if ev["id"] <= last:
                        continue
                    last = ev["id"]
                    sent += 1
                    yield f"id: {ev['id']}\nevent: {ev['kind']}\ndata: {json.dumps(ev, default=str)}\n\n"
                    if max_events and sent >= max_events:
                        return
            finally:
                service.bus.unsubscribe(q)

        return StreamingResponse(gen(), media_type="text/event-stream",
                                 headers={"Cache-Control": "no-cache", "X-Accel-Buffering": "no"})

    # -- Leitungen, Stammdaten --------------------------------------------------------------

    @app.get("/v1/lines", tags=["system"], dependencies=protected)
    def lines():
        return service.lines()

    @app.get("/v1/inboxes", tags=["received"], dependencies=protected)
    def inboxes():
        return service.inbox_status()

    @app.get("/v1/profiles", tags=["profiles"], dependencies=protected, response_model=list[Profile])
    def profiles():
        return service.list_profiles()

    @app.get("/v1/profiles/{name}", tags=["profiles"], dependencies=protected, response_model=Profile)
    def get_profile(name: str):
        return service.profile(name)

    @app.put("/v1/profiles/{name}", tags=["profiles"], dependencies=protected, response_model=Profile)
    def put_profile(name: str, profile: Profile):
        profile.name = name
        return service.set_profile(profile)

    # -- Empfang ----------------------------------------------------------------------------

    @app.get("/v1/received", tags=["received"], dependencies=protected, response_model=list[ReceivedFax])
    def list_received(ack: bool | None = None, since: float | None = None, limit: int = Query(50, le=500)):
        return service.list_received(ack, since, limit)

    @app.post("/v1/received", tags=["received"], dependencies=protected, response_model=ReceivedFax)
    async def add_received(file: UploadFile = File(...), from_number: str | None = Form(None),
                           source: str = Form("api")):
        return service.add_received(await file.read(), from_number, source)

    @app.get("/v1/received/{rid}", tags=["received"], dependencies=protected, response_model=ReceivedFax)
    def get_received(rid: str):
        return service.get_received(rid)

    @app.get("/v1/received/{rid}/file", tags=["received"], dependencies=protected)
    def received_file(rid: str):
        return FileResponse(service.received_file(rid), media_type="application/pdf", filename=f"{rid}.pdf")

    @app.post("/v1/received/{rid}/ack", tags=["received"], dependencies=protected, response_model=ReceivedFax)
    def ack_received(rid: str, ack: bool = True):
        return service.ack_received(rid, ack)

    return app


def _writable(path) -> bool:
    try:
        probe = path / ".probe"
        probe.write_text("x")
        probe.unlink()
        return True
    except OSError:
        return False
