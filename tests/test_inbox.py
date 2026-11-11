from __future__ import annotations

import datetime

import pytest

from myfax.receive.fritz_smb import FritzInbox, is_session_error
from myfax.receive.names import parse_fax_name

from .conftest import pdf_text

NAME = "11.11.26_14.32_Telefax.040123456.pdf"


class FakeBox:
    def __init__(self, clock):
        self.files: dict[str, tuple[bytes, float]] = {}
        self.removed: list[str] = []
        self.down = False
        self.clock = clock

    def put(self, name, data, age=0.0):
        self.files[name] = (data, self.clock.now - age)

    def list(self, path, exts):
        if self.down:
            raise ConnectionError("Box nicht erreichbar")
        return [{"name": n, "size": len(d), "mtime": m} for n, (d, m) in self.files.items()
                if n.lower().endswith(exts)]

    def read(self, path):
        return self.files[path.split("\\")[-1]][0]

    def remove(self, path):
        n = path.split("\\")[-1]
        self.removed.append(n)
        del self.files[n]


@pytest.fixture
def env(make_service, clock):
    svc, _ = make_service()
    box = FakeBox(clock)

    def make(**kw):
        return FritzInbox(svc, box, now=clock, **kw)
    return svc, box, make, clock


def settle(inbox, clock, cycles=3):
    for _ in range(cycles):
        inbox.run_cycle()
        clock.advance(60)


def test_import_waits_for_stable_file(env):
    svc, box, make, clock = env
    inbox = make()
    box.put(NAME, pdf_text("Eingehendes Fax"))
    inbox.run_cycle()                                   # 1. Zyklus: noch nicht stabil
    assert svc.list_received() == []
    clock.advance(60)
    inbox.run_cycle()                                   # 2. Zyklus: stabil, aelter als 45 s
    r = svc.list_received()
    assert len(r) == 1 and r[0].from_number == "040123456" and r[0].pages == 1
    assert r[0].source == "fritz-inbox" and r[0].meta["original_name"] == NAME
    got = datetime.datetime.fromtimestamp(r[0].ts, datetime.UTC)
    assert got == datetime.datetime(2026, 11, 11, 13, 32, tzinfo=datetime.UTC)     # 14:32 Berlin


def test_growing_file_is_not_imported(env):
    svc, box, make, clock = env
    inbox = make()
    box.put(NAME, pdf_text("a"), age=100)
    inbox.run_cycle()
    box.put(NAME, pdf_text("a" * 500), age=100)         # Groesse aendert sich: Zaehler beginnt neu
    inbox.run_cycle()
    assert svc.list_received() == []
    inbox.run_cycle()
    assert len(svc.list_received()) == 1


def test_default_keeps_file_on_box_and_imports_once(env):
    svc, box, make, clock = env
    inbox = make()
    box.put(NAME, pdf_text("x"), age=100)
    settle(inbox, clock, 6)
    assert box.removed == [] and len(svc.list_received()) == 1 and inbox.stats["imported"] == 1
    # neuer Adapter (Neustart): gleicher Dateiname + Inhalt -> keine Dublette
    inbox2 = make()
    settle(inbox2, clock, 4)
    assert len(svc.list_received()) == 1


def test_delete_source_only_after_verified_copy(env):
    svc, box, make, clock = env
    inbox = make(delete_source=True)
    box.put(NAME, pdf_text("x"), age=100)
    settle(inbox, clock)
    assert box.removed == [NAME] and len(svc.list_received()) == 1 and inbox.stats["deleted"] == 1


def test_no_delete_when_stored_copy_differs(env, monkeypatch):
    svc, box, make, clock = env
    inbox = make(delete_source=True)
    box.put(NAME, pdf_text("x"), age=100)
    bad = svc.root / "bad.pdf"
    bad.write_bytes(pdf_text("ganz anderer Inhalt"))
    monkeypatch.setattr(svc, "received_file", lambda _rid: bad)
    settle(inbox, clock)
    assert box.removed == [] and inbox.stats["errors"] >= 1
    assert any(e.kind == "inbox.error" and "weicht ab" in e.data["message"] for e in svc.events())


def test_non_pdf_stays_on_box_and_reports_once(env):
    svc, box, make, clock = env
    inbox = make(delete_source=True)
    box.put("11.11.26_14.40_Telefax.unbekannt.pdf", b"das ist keine pdf", age=100)
    settle(inbox, clock, 5)
    assert box.removed == [] and svc.list_received() == []
    errs = [e for e in svc.events() if e.kind == "inbox.error"]
    assert len(errs) == 1                                # nicht bei jedem Zyklus erneut melden


def test_identical_content_different_names_stay_separate(env):
    """Zwei inhaltsgleiche Faxe (z. B. dieselbe Seite zweimal gesendet) duerfen nicht
    zu einem Eintrag verschmelzen -- sonst ginge eines verloren, wenn die Quelle geloescht wird."""
    svc, box, make, clock = env
    inbox = make(delete_source=True)
    data = pdf_text("Gleicher Inhalt")
    box.put("11.11.26_14.32_Telefax.040111111.pdf", data, age=100)
    box.put("11.11.26_15.10_Telefax.040111111.pdf", data, age=100)
    settle(inbox, clock)
    assert len(svc.list_received()) == 2 and len(box.removed) == 2


def test_sent_copies_ignored_by_default_even_with_delete(env):
    svc, box, make, clock = env
    inbox = make(delete_source=True)
    box.put("Send_11.11.26_14.32_Telefax.040123456.pdf", pdf_text("Kopie"), age=100)
    settle(inbox, clock, 4)
    assert svc.list_received() == [] and box.removed == [] and inbox.stats["skipped_sent"] >= 1


def test_sent_copies_archive_mode(env):
    svc, box, make, clock = env
    inbox = make(sent_copies="archive", delete_source=True)
    name = "Send_11.11.26_14.32_Telefax.040123456.pdf"
    box.put(name, pdf_text("Kopie"), age=100)
    settle(inbox, clock)
    assert (svc.root / "received_sent" / name).exists() and box.removed == [name]
    assert svc.list_received() == []                      # nie als Eingang


def test_unreachable_alert_once_then_recovered(env):
    svc, box, make, clock = env
    inbox = make(alert_after_s=300)
    box.down = True
    for _ in range(8):
        with pytest.raises(ConnectionError):
            inbox.run_cycle()
        clock.advance(100)
    kinds = [e.kind for e in svc.events()]
    assert kinds.count("inbox.unreachable") == 1
    assert inbox.status()["state"] == "error"
    box.down = False
    inbox.run_cycle()
    assert [e.kind for e in svc.events()].count("inbox.recovered") == 1
    assert inbox.status()["state"] == "ok"


def test_inbox_status_in_api_and_doctor(env, settings):
    from fastapi.testclient import TestClient

    from myfax.server.app import create_app
    svc, box, make, clock = env
    inbox = make()
    svc.register_inbox("fritz-inbox", inbox)
    inbox.run_cycle()
    c = TestClient(create_app(svc, settings), headers={"Authorization": "Bearer geheim"})
    st = c.get("/v1/inboxes").json()
    assert st[0]["name"] == "fritz-inbox" and st[0]["state"] == "ok" and st[0]["delete_source"] is False
    assert any(x["name"] == "eingang_fritz-inbox" and x["ok"] for x in c.get("/v1/doctor").json()["checks"])


# -- Dateinamen ---------------------------------------------------------------------------

def test_parse_real_box_format():
    m = parse_fax_name("20.10.26_17.05_Telefax.unbekannt.pdf")
    assert m["from_number"] is None and m["received_source"] == "filename"
    assert m["received_at"] == datetime.datetime(2026, 10, 20, 15, 5, tzinfo=datetime.UTC)   # Sommerzeit


def test_parse_variants():
    a = parse_fax_name("2026-11-11_14-32-05_Telefax_+4940123456.pdf")
    assert a["from_number"] == "+4940123456" and a["received_source"] == "filename"
    b = parse_fax_name("Telefax.040999888.pdf", mtime=1_700_000_000.0)
    assert b["received_source"] == "mtime" and b["from_number"] == "040999888"
    c = parse_fax_name("irgendwas.pdf")
    assert c["received_at"] is None and c["from_number"] is None
    # Datum wird nie als Nummer gelesen
    d = parse_fax_name("11.11.26_14.32_Telefax.unbekannt.pdf")
    assert d["from_number"] is None
    assert parse_fax_name("99.99.26_99.99_Telefax.pdf", mtime=5.0)["received_source"] == "mtime"


def test_session_error_detection():
    assert is_session_error(RuntimeError("STATUS_USER_SESSION_DELETED"))
    assert is_session_error(type("SpnegoError", (Exception,), {})("x"))
    assert not is_session_error(FileNotFoundError("weg"))
