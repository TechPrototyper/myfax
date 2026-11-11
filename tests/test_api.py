from __future__ import annotations

import json
import time

import pytest
from fastapi.testclient import TestClient

from myfax.core.worker import Worker
from myfax.server.app import create_app

from .conftest import pdf_text

AUTH = {"Authorization": "Bearer geheim"}


@pytest.fixture
def api(make_service, settings):
    svc, mock = make_service()
    app = create_app(svc, settings.model_copy(update={"token": "geheim"}))
    worker = Worker(svc, poll_s=0.01)
    worker.start()
    client = TestClient(app, headers=AUTH)
    yield client, svc, mock
    worker.stop()


def _post(client, spec, files=None):
    if files is None:
        files = [("files", ("brief.pdf", pdf_text("Hallo"), "application/pdf"))]
    return client.post("/v1/jobs", data={"spec": json.dumps(spec)}, files=files)


def _wait_state(client, jid, states, timeout=5.0):
    end = time.time() + timeout
    while time.time() < end:
        j = client.get(f"/v1/jobs/{jid}").json()
        if j["state"] in states:
            return j
        time.sleep(0.02)
    raise AssertionError(f"Zustand {states} nicht erreicht: {j['state']}")


def test_auth_required(api):
    client, *_ = api
    anon = TestClient(client.app)                                            # ohne Standard-Header
    assert anon.get("/v1/health").status_code == 200                         # ohne Token erlaubt
    assert anon.get("/v1/jobs").status_code == 401
    wrong = TestClient(client.app, headers={"Authorization": "Bearer falsch"})
    assert wrong.get("/v1/jobs").status_code == 401
    assert anon.post("/v1/jobs", data={"spec": "{}"}).status_code == 401
    assert anon.get("/v1/events/stream").status_code == 401
    assert client.get("/v1/jobs").status_code == 200


def test_no_token_configured_blocks(make_service, settings):
    svc, _ = make_service()
    app = create_app(svc, settings.model_copy(update={"token": None}))
    assert TestClient(app).get("/v1/jobs").status_code == 503


def test_submit_and_complete(api):
    client, svc, mock = api
    r = _post(client, {"to": "040 111222", "title": "Demo"})
    assert r.status_code == 200, r.text
    jid = r.json()["id"]
    j = _wait_state(client, jid, {"ok"})
    assert j["result"]["ok"] and j["to"] == "040111222"
    pdf = client.get(f"/v1/jobs/{jid}/files/archive")
    assert pdf.status_code == 200 and pdf.content[:5] == b"%PDF-"
    assert client.get(f"/v1/jobs/{jid}/files/gibtsnicht").status_code == 422
    listed = client.get("/v1/jobs", params={"state": "ok"}).json()
    assert [x["id"] for x in listed] == [jid]


def test_validation_errors(api):
    client, *_ = api
    assert _post(client, {"to": "x"}).status_code == 422                     # Nummer ungueltig
    assert _post(client, {"to": "040111"}, files=[]).status_code == 422      # kein Inhalt
    r = _post(client, {"to": "040111"}, files=[("files", ("a.xyz", b"?", "x/y"))])
    assert r.status_code == 422 and "nicht unterstuetzt" in r.json()["error"]
    assert client.get("/v1/jobs/nope").status_code == 404
    assert client.post("/v1/jobs", data={"spec": "{kaputt"}, files=[]).status_code == 422


def test_dry_run_over_api(api):
    client, *_ = api
    r = _post(client, {"to": "040111", "dry_run": True})
    assert r.status_code == 200 and r.json()["state"] == "dry_run" and r.json()["pages"] == 2
    assert client.get("/v1/jobs").json() == []


def test_hold_release_cancel_api(api):
    client, *_ = api
    jid = _post(client, {"to": "040111", "hold": True}).json()["id"]
    assert client.get(f"/v1/jobs/{jid}").json()["state"] == "held"
    assert client.post(f"/v1/jobs/{jid}/release").json()["state"] in ("queued", "running", "ok")
    _wait_state(client, jid, {"ok"})
    assert client.post(f"/v1/jobs/{jid}/cancel").status_code == 409


def test_event_stream_replay(api):
    client, svc, _ = api
    jid = _post(client, {"to": "040111"}).json()["id"]
    _wait_state(client, jid, {"ok"})
    with client.stream("GET", "/v1/events/stream", params={"since": 0, "max_events": 3}) as r:
        assert r.headers["content-type"].startswith("text/event-stream")
        body = "".join(r.iter_text())
    assert body.count("event: ") == 3 and "job.submitted" in body
    evs = client.get("/v1/events", params={"job_id": jid}).json()
    assert evs[0]["kind"] == "job.submitted" and evs[-1]["kind"] == "job.finished"


def test_profiles_and_lines(api):
    client, *_ = api
    r = client.put("/v1/profiles/privat", json={"name": "x", "number": "+49 40 555555", "display_name": "Privat"})
    assert r.status_code == 200 and r.json()["name"] == "privat" and r.json()["number"] == "0049" + "40555555"
    assert {p["name"] for p in client.get("/v1/profiles").json()} >= {"default", "privat"}
    assert client.get("/v1/profiles/nope").status_code == 404
    lines = client.get("/v1/lines").json()
    assert lines[0]["name"] == "mock" and lines[0]["state"] in ("idle", "busy")
    d = client.get("/v1/doctor").json()
    assert d["ok"] and any(c["name"] == "standardprofil_hat_absendernummer" and c["ok"] for c in d["checks"])


def test_received_api(api):
    client, *_ = api
    r = client.post("/v1/received", files={"file": ("e.pdf", pdf_text("Eingang"), "application/pdf")},
                    data={"from_number": "040777"})
    assert r.status_code == 200
    rid = r.json()["id"]
    assert client.get(f"/v1/received/{rid}/file").content[:5] == b"%PDF-"
    assert client.post(f"/v1/received/{rid}/ack").json()["ack"] is True
    assert client.get("/v1/received", params={"ack": False}).json() == []


def test_openapi_is_the_contract(api):
    client, *_ = api
    spec = client.get("/openapi.json").json()
    for p in ("/v1/jobs", "/v1/jobs/{job_id}", "/v1/events/stream", "/v1/lines", "/v1/profiles/{name}",
              "/v1/received", "/v1/doctor"):
        assert p in spec["paths"], p
    assert spec["info"]["title"] == "MyFax"
