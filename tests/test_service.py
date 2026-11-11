from __future__ import annotations

import io
import json
import threading
import time
from http.server import BaseHTTPRequestHandler, HTTPServer

import pytest
from pypdf import PdfReader

from myfax.core import hooks
from myfax.core.models import DryRun, FailureKind, Job, JobState, NotifySpec, Profile
from myfax.core.service import Conflict, Invalid, NotFound
from myfax.render import convert

from .conftest import pdf_pages_n, pdf_text, run_one, spec

FILES = [("brief.pdf", pdf_text("Inhalt des Schreibens"))]


def _submit(svc, **kw):
    files = kw.pop("files", FILES)
    j = svc.submit(spec(**kw), files)
    assert isinstance(j, Job)
    return j


def test_happy_path_with_cover_and_report(make_service):
    svc, mock = make_service()
    j = _submit(svc, title="Testbetreff", cover={"mode": "auto", "ref": "Az. 11 E 1/26"})
    assert j.state == JobState.queued and j.pages == 2            # Deckblatt + 1 Seite
    done = run_one(svc)
    assert done.state == JobState.ok and done.attempt == 1
    assert done.result["sha256_sent"] and done.result["target"] == "040987654"
    assert mock.calls[0]["from"] == "0401234567"
    archive = svc.job_file(j.id, "archive")
    pages = PdfReader(str(archive)).pages
    assert len(pages) == 3                                          # Bericht + Deckblatt + Seite
    assert "SENDEBERICHT" in pages[0].extract_text()
    kinds = [e.kind for e in svc.events(job_id=j.id)]
    assert kinds[0] == "job.submitted" and kinds[-1] == "job.finished"
    phases = [e.data["phase"] for e in svc.events(job_id=j.id) if e.kind == "job.phase"]
    assert phases[:3] == ["waiting_line", "connecting", "negotiating"] and phases[-1] == "transmitting"


def test_cover_modes(make_service):
    svc, _ = make_service()
    assert _submit(svc, cover={"mode": "off"}).pages == 1
    assert _submit(svc, cover={"mode": "force"}).pages == 2
    # Deckblatt schon vorhanden: auto erzeugt kein zweites
    from myfax.render import cover as cv
    own = cv.render(cv.Cover(sender=["A"], recipient=["B"], fax_to="1", fax_from="2"))
    body = convert.merge([own, pdf_text("Inhalt")])
    assert _submit(svc, files=[("x.pdf", body)], cover={"mode": "auto"}).pages == 2
    assert _submit(svc, files=[("x.pdf", body)], cover={"mode": "force"}).pages == 3


def test_requires_content_and_sender(make_service):
    svc, _ = make_service()
    with pytest.raises(Invalid, match="Inhalt"):
        svc.submit(spec(), [])
    svc.set_profile(Profile(name="leer"))
    with pytest.raises(Invalid, match="Absendernummer"):
        svc.submit(spec(profile="leer"), FILES)
    with pytest.raises(NotFound):
        svc.submit(spec(profile="gibtsnicht"), FILES)
    with pytest.raises(Invalid, match="nicht konfiguriert"):
        svc.submit(spec(transport="nope"), FILES)
    with pytest.raises(Invalid):
        svc.submit(spec(schedule={"window": "kaputt"}), FILES)
    with pytest.raises(Invalid, match="not_after"):
        svc.submit(spec(schedule={"send_at": "2099-01-01T10:00", "not_after": "2098-01-01T10:00"}), FILES)


def test_text_only_job(make_service):
    svc, _ = make_service()
    j = svc.submit(spec(text="Nur Text „geht“ auch"), [])
    assert j.pages == 2 and run_one(svc).state == JobState.ok


def test_idempotency_key(make_service):
    svc, _ = make_service()
    a = _submit(svc, idempotency_key="k1")
    b = _submit(svc, idempotency_key="k1")
    assert a.id == b.id and len(svc.list_jobs()) == 1


def test_dry_run_creates_nothing(make_service):
    svc, mock = make_service()
    r = svc.submit(spec(dry_run=True, cover={"mode": "force"}), FILES)
    assert isinstance(r, DryRun) and r.pages == 2 and r.cover_added
    assert svc.list_jobs() == [] and mock.calls == []
    big = svc.submit(spec(dry_run=True), [("g.pdf", pdf_pages_n(9))])
    assert any("Seiten" in w for w in big.warnings)


def test_hold_release_cancel(make_service):
    svc, _ = make_service()
    j = _submit(svc, hold=True)
    assert j.state == JobState.held and svc.claim_next("mock") is None
    assert svc.release(j.id).state == JobState.queued
    assert svc.hold(j.id).state == JobState.held
    assert svc.cancel(j.id).state == JobState.cancelled
    with pytest.raises(Conflict):
        svc.cancel(j.id)
    with pytest.raises(Conflict):
        svc.release(j.id)


def test_send_at_and_not_after(make_service, clock):
    svc, _ = make_service()
    # Sendezeit 1 h in der Zukunft (UTC-Offset explizit)
    import datetime
    now = datetime.datetime.fromtimestamp(clock.now, datetime.UTC)
    later = (now + datetime.timedelta(hours=1)).isoformat()
    expire = (now + datetime.timedelta(hours=2)).isoformat()
    j = _submit(svc, schedule={"send_at": later, "not_after": expire})
    assert svc.claim_next("mock") is None
    clock.advance(3601)
    assert svc.claim_next("mock") == j.id
    svc.execute(j.id)
    assert svc.get(j.id).state == JobState.ok
    # verfallen: nie gesendet
    k = _submit(svc, schedule={"send_at": (now + datetime.timedelta(hours=3)).isoformat(),
                               "not_after": (now + datetime.timedelta(hours=4)).isoformat()})
    clock.advance(6 * 3600)
    assert svc.sweep_expired() == 1 and svc.get(k.id).state == JobState.expired


def test_sending_window(make_service, clock):
    svc, _ = make_service()
    import datetime
    from zoneinfo import ZoneInfo
    local = datetime.datetime.fromtimestamp(clock.now, ZoneInfo("Europe/Berlin"))
    h = local.hour
    outside = f"{(h + 2) % 24:02d}:00-{(h + 3) % 24:02d}:00"
    inside = f"{h:02d}:00-{(h + 1) % 24:02d}:00" if h < 23 else "23:00-23:59"
    j = _submit(svc, schedule={"window": outside})
    assert svc.claim_next("mock") is None
    k = _submit(svc, schedule={"window": inside if h < 23 else "22:00-23:59"})
    assert svc.claim_next("mock") == k.id
    assert svc.get(j.id).state == JobState.queued


def test_retry_only_when_never_connected(make_service, clock):
    svc, mock = make_service(outcomes=["busy", "ok"])
    j = _submit(svc, retry={"max": 2, "interval_s": 60})
    r = run_one(svc)
    assert r.state == JobState.queued and r.attempt == 1 and r.failure_kind == "not_connected"
    assert run_one(svc) is None                         # noch nicht faellig
    clock.advance(61)
    r = run_one(svc)
    assert r.state == JobState.ok and r.attempt == 2 and len(mock.calls) == 2
    assert any(e.kind == "job.retry" for e in svc.events(job_id=j.id))


def test_no_auto_retry_after_connect_by_default(make_service, clock):
    """Abbruch nach Verbindungsaufbau hinterlaesst ein Teilfax beim Empfaenger: kein Auto-Retry."""
    svc, mock = make_service(outcomes=["abort", "ok"])
    _submit(svc, retry={"max": 3, "interval_s": 60})
    r = run_one(svc)
    assert r.state == JobState.failed and r.failure_kind == FailureKind.after_connect
    clock.advance(1000)
    assert run_one(svc) is None and len(mock.calls) == 1
    # ausdrueckliches Opt-in
    svc2, mock2 = make_service(outcomes=["abort", "ok"])
    _submit(svc2, retry={"max": 1, "interval_s": 60, "on": ["after_connect"]})
    assert run_one(svc2).state == JobState.queued
    clock.advance(61)
    assert run_one(svc2).state == JobState.ok


def test_retry_exhausted(make_service, clock):
    svc, _ = make_service(outcomes=["busy", "busy", "busy"])
    _submit(svc, retry={"max": 1, "interval_s": 60})
    assert run_one(svc).state == JobState.queued
    clock.advance(61)
    r = run_one(svc)
    assert r.state == JobState.failed and r.attempt == 2


def test_alt_number_rotation(make_service, clock):
    svc, mock = make_service(outcomes=["busy", "ok"])
    _submit(svc, to="040111111", alt_numbers=["040222222"], retry={"max": 1, "interval_s": 60})
    run_one(svc)
    clock.advance(61)
    run_one(svc)
    assert [c["to"] for c in mock.calls] == ["040111111", "040222222"]


def test_transport_unavailable_does_not_count_and_gives_up(make_service, clock):
    svc, mock = make_service(outcomes=["unavailable", "unavailable", "ok"])
    j = _submit(svc)
    r = run_one(svc)
    assert r.state == JobState.queued and r.attempt == 0 and r.next_try > clock.now
    assert any(e.kind == "job.delayed" for e in svc.events(job_id=j.id))
    clock.advance(61)
    assert run_one(svc).state == JobState.queued
    clock.advance(130)
    assert run_one(svc).state == JobState.ok
    # dauerhaft weg -> nach unavailable_giveup_s (300 im Test) endgueltig fehlgeschlagen
    svc2, _ = make_service(outcomes=["unavailable"] * 20)
    j2 = _submit(svc2)
    for _ in range(12):
        clock.advance(200)
        run_one(svc2)
    assert svc2.get(j2.id).state == JobState.failed


def test_rejected_is_final(make_service):
    svc, _ = make_service(outcomes=["reject"])
    j = _submit(svc, retry={"max": 5, "interval_s": 60, "on": ["rejected", "not_connected"]})
    r = run_one(svc)
    assert r.state == JobState.failed and r.failure_kind == "rejected" and r.id == j.id


def test_recover_marks_running_unknown(make_service):
    svc, _ = make_service()
    j = _submit(svc)
    assert svc.claim_next("mock") == j.id                  # wie vor einem Absturz: 'running'
    assert svc.recover() == 1
    g = svc.get(j.id)
    assert g.state == JobState.unknown and "unklar" in g.error
    with pytest.raises(Conflict, match="doppelt"):
        svc.resubmit(j.id)
    assert svc.resubmit(j.id, force=True).state == JobState.queued


def test_resubmit_failed(make_service):
    svc, _ = make_service(outcomes=["abort"])
    j = _submit(svc)
    run_one(svc)
    new = svc.resubmit(j.id)
    assert new.id != j.id and new.pages == j.pages and new.spec.meta["resubmitted_from"] == j.id
    with pytest.raises(Conflict):
        svc.resubmit(new.id)                                # noch nicht beendet


def test_one_job_per_line(make_service):
    svc, _ = make_service()
    a, b = _submit(svc), _submit(svc)
    assert svc.claim_next("mock") == a.id
    assert svc.claim_next("mock") is None                   # Leitung belegt
    svc.execute(a.id)
    assert svc.claim_next("mock") == b.id


def test_priority_order(make_service):
    svc, _ = make_service()
    low = _submit(svc)
    high = _submit(svc, priority=5)
    assert svc.claim_next("mock") == high.id
    svc.execute(high.id)
    assert svc.claim_next("mock") == low.id


def test_secret_masked_in_api_view(make_service):
    svc, _ = make_service()
    j = _submit(svc, notify=[{"type": "url", "target": "http://x.invalid/h", "secret": "streng"}])
    assert j.spec.notify[0].secret == "***"
    assert "streng" not in svc.get(j.id).model_dump_json()


def test_received_faxes(make_service):
    svc, _ = make_service()
    pdf = pdf_text("Eingang")
    r = svc.add_received(pdf, "040555", "test")
    assert r.pages == 1 and not r.ack
    assert svc.add_received(pdf, "040555").id == r.id        # gleicher Inhalt = Dublette
    assert svc.ack_received(r.id).ack
    assert len(svc.list_received(ack=False)) == 0 and len(svc.list_received(ack=True)) == 1
    with pytest.raises(Invalid):
        svc.add_received(b"kein pdf")


# -- Hooks ------------------------------------------------------------------------------

def _wait(pred, timeout=3.0):
    end = time.time() + timeout
    while time.time() < end:
        if pred():
            return True
        time.sleep(0.02)
    return False


def test_file_hook_and_events(make_service):
    svc, _ = make_service()
    j = _submit(svc, notify=[{"type": "file", "target": "done/log.jsonl", "on": ["ok"]}])
    run_one(svc)
    out = svc.root / "hooks_out" / "done" / "log.jsonl"
    assert _wait(out.exists)
    rec = json.loads(out.read_text().splitlines()[0])
    assert rec["event"] == "ok" and rec["job"]["id"] == j.id and rec["job"]["state"] == "ok"
    assert _wait(lambda: any(e.kind == "hook.result" and e.data["ok"] for e in svc.events()))


def test_file_hook_cannot_escape(make_service):
    svc, _ = make_service()
    ok, msg = svc.hooks.run_sync(NotifySpec(type="file", target="../../etc/evil"), "ok", {})
    assert not ok and "ausserhalb" in msg


def test_cmd_hook_disabled_by_default(make_service):
    svc, _ = make_service()
    ok, msg = svc.hooks.run_sync(NotifySpec(type="cmd", target="/bin/echo hi"), "ok", {})
    assert not ok and "deaktiviert" in msg


def test_webhook_is_signed():
    received = {}

    class H(BaseHTTPRequestHandler):
        def do_POST(self):
            body = self.rfile.read(int(self.headers["Content-Length"]))
            received.update(body=body, sig=self.headers.get("X-MyFax-Signature"), ev=self.headers.get("X-MyFax-Event"))
            self.send_response(204)
            self.end_headers()

        def log_message(self, *a):
            pass

    srv = HTTPServer(("127.0.0.1", 0), H)
    threading.Thread(target=srv.serve_forever, daemon=True).start()
    try:
        from myfax.core.config import HooksCfg
        runner = hooks.HookRunner(HooksCfg(), __import__("pathlib").Path("/tmp"))
        n = NotifySpec(type="url", target=f"http://127.0.0.1:{srv.server_port}/hook", secret="s3cret")
        ok, msg = runner.run_sync(n, "ok", {"job": {"id": "x"}})
        assert ok, msg
        assert received["ev"] == "ok"
        assert received["sig"] == hooks.sign("s3cret", received["body"])
    finally:
        srv.shutdown()
