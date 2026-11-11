from __future__ import annotations

import asyncio
import time
from pathlib import Path

import pytest

mcp_mod = pytest.importorskip("mcp.server.mcpserver")

from myfax.cli.client import Client, resolve_context  # noqa: E402
from myfax.mcp.server import build_server  # noqa: E402

from .conftest import pdf_text  # noqa: E402
from .test_cli import server  # noqa: E402,F401  (Fixture: lokaler Server)


def make(tmp_path: Path, **kw):
    s, t, _ = resolve_context()
    return build_server(Client(s, t), roots=kw.pop("roots", [tmp_path.resolve()]), **kw)


def call(srv, name, args=None):
    async def go():
        res = await srv.call_tool(name, args or {})
        return res
    return asyncio.run(go())


def payload(res):
    sc = getattr(res, "structured_content", None) or getattr(res, "structuredContent", None)
    return sc.get("result", sc) if isinstance(sc, dict) else sc


def tool_names(srv):
    return {t.name for t in asyncio.run(srv.list_tools())}


def test_release_tool_absent_by_default(server, tmp_path):
    server()
    assert "fax_release" not in tool_names(make(tmp_path))
    assert "fax_release" in tool_names(make(tmp_path, allow_release=True))


def test_prepare_holds_and_never_sends(server, tmp_path):
    svc, mock = server()
    f = tmp_path / "Brief.pdf"
    f.write_bytes(pdf_text("Inhalt"))
    out = payload(call(make(tmp_path), "fax_prepare", {"to": "040987654", "files": [str(f)], "title": "Brief"}))
    assert out["sent"] is False and out["state"] == "held" and out["pages"] >= 1
    time.sleep(0.4)
    assert svc.get(out["job_id"]).state == "held"
    assert mock.calls == []


def test_release_needs_matching_number(server, tmp_path):
    svc, _ = server()
    srv = make(tmp_path, allow_release=True)
    out = payload(call(srv, "fax_prepare", {"to": "040987654", "text": "Hallo"}))
    with pytest.raises(Exception, match="passt nicht"):
        call(srv, "fax_release", {"job_id": out["job_id"], "confirm_to": "040111111"})
    assert svc.get(out["job_id"]).state == "held"
    res = payload(call(srv, "fax_release", {"job_id": out["job_id"], "confirm_to": "040 987654"}))
    assert res["state"] in ("queued", "running", "ok")


def test_files_outside_roots_are_refused(server, tmp_path):
    server()
    other = tmp_path.parent / "fremd.pdf"
    other.write_bytes(pdf_text("x"))
    with pytest.raises(Exception, match="ausserhalb"):
        call(make(tmp_path), "fax_prepare", {"to": "040987654", "files": [str(other)]})
    with pytest.raises(Exception, match="nicht freigegeben"):
        call(make(tmp_path, roots=[]), "fax_prepare", {"to": "040987654", "files": [str(other)]})


def test_read_tools(server, tmp_path):
    server()
    srv = make(tmp_path)
    out = payload(call(srv, "fax_prepare", {"to": "040987654", "text": "Hallo"}))
    jobs = payload(call(srv, "fax_list_jobs", {}))
    assert any(j["id"] == out["job_id"] for j in jobs)
    detail = payload(call(srv, "fax_get_job", {"job_id": out["job_id"]}))
    assert detail["job"]["id"] == out["job_id"] and detail["events"]
    assert "checks" in payload(call(srv, "fax_status"))
    call(srv, "fax_cancel", {"job_id": out["job_id"]})
