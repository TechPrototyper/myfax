from __future__ import annotations

import json
import socket
import threading
import time

import pytest
import uvicorn
from click.testing import CliRunner

from myfax.cli.main import cli, parse_duration
from myfax.core.worker import Worker
from myfax.server.app import create_app

from .conftest import pdf_text


@pytest.fixture
def server(make_service, settings, tmp_path, monkeypatch):
    def start(outcomes=None):
        svc, mock = make_service(outcomes=outcomes)
        s = settings.model_copy(update={"token": "geheim"})
        app = create_app(svc, s)
        with socket.socket() as sock:
            sock.bind(("127.0.0.1", 0))
            port = sock.getsockname()[1]
        srv = uvicorn.Server(uvicorn.Config(app, host="127.0.0.1", port=port, log_level="error"))
        threading.Thread(target=srv.run, daemon=True).start()
        for _ in range(200):
            if srv.started:
                break
            time.sleep(0.02)
        worker = Worker(svc, poll_s=0.01)
        worker.start()
        monkeypatch.setenv("MYFAX_SERVER", f"http://127.0.0.1:{port}")
        monkeypatch.setenv("MYFAX_TOKEN", "geheim")
        monkeypatch.setenv("MYFAX_CLIENT_CONFIG", str(tmp_path / "client.yaml"))
        cleanup.append((srv, worker))
        return svc, mock

    cleanup = []
    yield start
    for srv, worker in cleanup:
        worker.stop()
        srv.should_exit = True


@pytest.fixture
def pdf_file(tmp_path):
    p = tmp_path / "Schreiben.pdf"
    p.write_bytes(pdf_text("Inhalt"))
    return str(p)


def run(*args, **kw):
    return CliRunner().invoke(cli, list(args), catch_exceptions=False, **kw)


def test_parse_duration():
    assert parse_duration("90") == 90 and parse_duration("20m") == 1200 and parse_duration("2h") == 7200
    import click
    with pytest.raises(click.BadParameter):
        parse_duration("zwanzig")


def test_send_wait_ok(server, pdf_file):
    server()
    r = run("-o", "json", "send", pdf_file, "--to", "040111222", "--wait", "--title", "Demo")
    assert r.exit_code == 0, r.output
    j = json.loads(r.stdout)
    assert j["state"] == "ok" and j["title"] == "Demo"
    out = run("list")
    assert out.exit_code == 0 and j["id"] in out.output
    st = run("status", j["id"])
    assert "ok" in st.output and "Versuch 1" in st.output


def test_exit_codes_reflect_failure_kind(server, pdf_file):
    server(outcomes=["busy", "abort", "reject"])
    assert run("send", pdf_file, "--to", "040111", "--wait").exit_code == 12      # nie verbunden
    assert run("send", pdf_file, "--to", "040111", "--wait").exit_code == 13      # Abbruch nach Verbindung
    assert run("send", pdf_file, "--to", "040111", "--wait").exit_code == 10      # abgelehnt


def test_get_files_and_dry_run(server, pdf_file, tmp_path):
    server()
    d = run("send", pdf_file, "--to", "040111", "--dry-run")
    assert d.exit_code == 0 and "Probelauf" in d.output and run("list").output.strip() == "(keine Auftraege)"
    j = json.loads(run("-o", "json", "send", pdf_file, "--to", "040111", "--wait").stdout)
    out = tmp_path / "beleg.pdf"
    r = run("get", j["id"], "-O", str(out))
    assert r.exit_code == 0 and out.read_bytes()[:5] == b"%PDF-"


def test_hold_release_via_cli(server, pdf_file):
    server()
    j = json.loads(run("-o", "json", "send", pdf_file, "--to", "040111", "--hold").stdout)
    assert j["state"] == "held"
    rel = run("release", j["id"])
    assert rel.exit_code == 0 and j["id"] in rel.output
    assert run("release", j["id"]).exit_code == 20            # nicht mehr zurueckgehalten (409 -> Eingabefehler)
    assert run("cancel", "nonexistent").exit_code == 20


def test_multi_recipient_creates_one_job_each(server, pdf_file):
    server()
    r = run("-o", "json", "send", pdf_file, "--to", "040111", "--to", "040222", "--idempotency-key", "x")
    jobs = json.loads(r.stdout)
    assert [j["to"] for j in jobs] == ["040111", "040222"]


def test_text_and_stdin(server):
    server()
    r = run("-o", "json", "send", "-", "--to", "040111", "--wait", input="Nur ein kurzer Text")
    assert r.exit_code == 0 and json.loads(r.stdout)["state"] == "ok"
    r = run("-o", "json", "send", "--text", "Direkt", "--to", "040111", "--wait")
    assert r.exit_code == 0


def test_errors_unreachable_and_auth(server, pdf_file, monkeypatch):
    server()
    monkeypatch.setenv("MYFAX_TOKEN", "falsch")
    assert run("list").exit_code == 21
    monkeypatch.setenv("MYFAX_SERVER", "http://127.0.0.1:1")
    assert run("list").exit_code == 11
    assert run("send", "/nicht/da.pdf", "--to", "040111").exit_code == 20


def test_profile_and_lines(server):
    server()
    r = run("profile", "set", "kanzlei", "--number", "040 5555", "--display-name", "Kanzlei", "--address-line", "A", "--address-line", "B")
    assert r.exit_code == 0, r.output
    show = json.loads(run("-o", "json", "profile", "show", "kanzlei").stdout)
    assert show["number"] == "0405555" and show["address_lines"] == ["A", "B"]
    run("profile", "set", "kanzlei", "--phone", "123")                         # einzelnes Feld, Rest bleibt
    again = json.loads(run("-o", "json", "profile", "show", "kanzlei").stdout)
    assert again["phone"] == "123" and again["number"] == "0405555"
    assert "mock" in run("lines").output
    assert run("doctor").exit_code == 0


def test_contexts_like_kubectl(tmp_path, monkeypatch):
    monkeypatch.setenv("MYFAX_CLIENT_CONFIG", str(tmp_path / "c.yaml"))
    for k in ("MYFAX_SERVER", "MYFAX_TOKEN", "MYFAX_CONTEXT"):
        monkeypatch.delenv(k, raising=False)
    assert run("config", "set-context", "buero", "--server", "http://fax.example:8765", "--token", "t1").exit_code == 0
    run("config", "set-context", "zuhause", "--server", "http://127.0.0.1:8765")
    out = run("config", "get-contexts").output
    assert "* buero" in out and "zuhause" in out                              # erster Kontext wird aktuell
    assert run("config", "use-context", "zuhause").exit_code == 0
    assert "zuhause" in run("config", "current-context").output
    assert run("config", "use-context", "gibtsnicht").exit_code == 20
    assert (tmp_path / "c.yaml").stat().st_mode & 0o777 == 0o600              # Tokens: nur Besitzer


def test_event_log_follow_replay(server, pdf_file):
    server()
    j = json.loads(run("-o", "json", "send", pdf_file, "--to", "040111", "--wait").stdout)
    out = run("log", "--job", j["id"]).output
    assert "job.submitted" in out and "job.finished" in out
