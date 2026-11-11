"""Serverkonfiguration: YAML-Datei + Umgebungsvariablen (Umgebung gewinnt).

Secrets (Token, Box-Kennwort) gehoeren in die Umgebung oder in Dateien, die
mit ``file:/pfad`` referenziert werden -- nie in Logs oder in die API.
"""
from __future__ import annotations

import os
from pathlib import Path
from typing import Any, Literal

import yaml
from pydantic import BaseModel, Field


class TransportCfg(BaseModel):
    name: str
    type: Literal["fritzbox", "mock"] = "fritzbox"
    host: str = ""
    user: str = ""
    password: str = ""
    options: dict[str, Any] = {}


class ReceiveCfg(BaseModel):
    name: str = "fritz-inbox"
    type: Literal["fritz_smb"] = "fritz_smb"
    transport: str | None = None      # erbt host/user/password von diesem Transport
    host: str = ""
    share: str = ""                   # Freigabe = Name der Box
    user: str = ""
    password: str = ""
    folder: str = "FRITZ/faxbox"
    interval_s: int = 60
    stable_cycles: int = 2
    write_grace_s: int = 45
    delete_source: bool = False       # Standard: Faxe bleiben auf der Box liegen
    sent_prefix: str = "Send_"
    sent_copies: Literal["ignore", "archive"] = "ignore"
    alert_after_s: int = 3600
    timezone: str | None = None


class HooksCfg(BaseModel):
    allow_cmd: bool = False          # Kommando-Hooks fuehren Programme auf dem Server aus: Standard aus
    allow_url: bool = True
    timeout_s: int = 15


class Settings(BaseModel):
    data_dir: Path = Path("./data")
    host: str = "127.0.0.1"
    port: int = 8765
    token: str | None = None
    timezone: str = "Europe/Berlin"
    transports: list[TransportCfg] = []
    default_transport: str | None = None
    hooks: HooksCfg = HooksCfg()
    receive: list[ReceiveCfg] = []
    max_upload_mb: int = 50
    warn_pages: int = 8
    warn_bytes: int = 150_000
    unavailable_giveup_s: int = 3600
    insecure_no_auth: bool = False
    profiles: list[dict[str, Any]] = Field(default_factory=list)  # Startwerte fuer Stammdaten


def _secret(v: str) -> str:
    """``file:/pfad`` liest das Secret aus einer Datei (Docker/Kubernetes-Secrets)."""
    if v.startswith("file:"):
        return Path(v[5:]).read_text().strip()
    return v


def load_settings(path: str | os.PathLike | None = None) -> Settings:
    path = path or os.environ.get("MYFAX_CONFIG")
    raw: dict[str, Any] = {}
    if path and Path(path).exists():
        raw = yaml.safe_load(Path(path).read_text()) or {}
    env = os.environ
    if env.get("MYFAX_DATA"):
        raw["data_dir"] = env["MYFAX_DATA"]
    if env.get("MYFAX_HOST"):
        raw["host"] = env["MYFAX_HOST"]
    if env.get("MYFAX_PORT"):
        raw["port"] = int(env["MYFAX_PORT"])
    if env.get("MYFAX_TOKEN"):
        raw["token"] = env["MYFAX_TOKEN"]
    if env.get("MYFAX_INSECURE_NO_AUTH") == "1":
        raw["insecure_no_auth"] = True
    s = Settings(**raw)
    if s.token:
        s.token = _secret(s.token)
    # Kurzform: genau eine FRITZ!Box ueber Umgebungsvariablen
    if not s.transports and env.get("FRITZ_HOST"):
        s.transports = [TransportCfg(
            name="fritzbox", type="fritzbox", host=env["FRITZ_HOST"],
            user=env.get("FRITZ_USER", ""), password=_secret(env.get("FRITZ_PASSWORD", "")))]
    for t in s.transports:
        t.password = _secret(t.password)
    for r in s.receive:
        r.password = _secret(r.password)
    if not s.default_transport and s.transports:
        s.default_transport = s.transports[0].name
    return s
