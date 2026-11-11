"""Dünner HTTP-Client fuer die MyFax-API und Kontextverwaltung (wie kubectl)."""
from __future__ import annotations

import os
from pathlib import Path
from typing import Any

import httpx
import yaml

DEFAULT_SERVER = "http://127.0.0.1:8765"


class ApiError(Exception):
    def __init__(self, status: int, message: str):
        super().__init__(message)
        self.status = status


class Unreachable(Exception):
    pass


def config_path() -> Path:
    return Path(os.environ.get("MYFAX_CLIENT_CONFIG") or Path.home() / ".config" / "myfax" / "config.yaml")


def load_config() -> dict[str, Any]:
    p = config_path()
    if p.exists():
        return yaml.safe_load(p.read_text()) or {}
    return {}


def save_config(cfg: dict[str, Any]) -> None:
    p = config_path()
    p.parent.mkdir(parents=True, exist_ok=True)
    p.write_text(yaml.safe_dump(cfg, sort_keys=False))
    p.chmod(0o600)                     # enthaelt Tokens


def resolve_context(name: str | None = None) -> tuple[str, str | None, str]:
    """(server, token, kontextname). Umgebung (MYFAX_SERVER/MYFAX_TOKEN) gewinnt."""
    cfg = load_config()
    ctx_name = name or os.environ.get("MYFAX_CONTEXT") or cfg.get("current-context") or "local"
    ctx = (cfg.get("contexts") or {}).get(ctx_name, {})
    server = os.environ.get("MYFAX_SERVER") or ctx.get("server") or DEFAULT_SERVER
    token = os.environ.get("MYFAX_TOKEN") or ctx.get("token")
    return server.rstrip("/"), token, ctx_name


class Client:
    def __init__(self, server: str, token: str | None, timeout: float = 30.0):
        self.server = server
        headers = {"Authorization": f"Bearer {token}"} if token else {}
        self.http = httpx.Client(base_url=server, headers=headers, timeout=timeout)

    def _req(self, method: str, path: str, **kw: Any) -> httpx.Response:
        try:
            r = self.http.request(method, path, **kw)
        except httpx.RequestError as e:
            raise Unreachable(f"Server {self.server} nicht erreichbar: {e}") from e
        if r.status_code >= 400:
            try:
                body = r.json()
                msg = body.get("error") or body.get("detail") or r.text
            except ValueError:
                msg = r.text
            if isinstance(msg, (list, dict)):
                import json
                msg = json.dumps(msg, ensure_ascii=False)
            raise ApiError(r.status_code, str(msg))
        return r

    def json(self, method: str, path: str, **kw: Any) -> Any:
        return self._req(method, path, **kw).json()

    def download(self, path: str) -> bytes:
        return self._req("GET", path).content

    def submit(self, spec: dict[str, Any], files: list[tuple[str, bytes]]) -> Any:
        import json
        multipart = [("files", (n, d, "application/octet-stream")) for n, d in files]
        return self.json("POST", "/v1/jobs", data={"spec": json.dumps(spec)}, files=multipart or None)

    def stream_events(self, since: int | None = None):
        params = {"since": since} if since is not None else {}
        with self.http.stream("GET", "/v1/events/stream", params=params, timeout=None) as r:
            if r.status_code >= 400:
                raise ApiError(r.status_code, r.read().decode()[:300])
            data = None
            for line in r.iter_lines():
                if line.startswith("data: "):
                    data = line[6:]
                elif line == "" and data:
                    yield data
                    data = None
