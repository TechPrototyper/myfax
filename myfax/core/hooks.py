"""Fertigmeldungen (Hooks): Webhook (HMAC-signiert), Datei, Kommando.

Sicherheit:
  * ``cmd`` fuehrt ein Programm auf dem SERVER aus und ist standardmaessig aus
    (``hooks.allow_cmd``); wer die API erreicht, koennte sonst Programme starten.
  * ``file`` schreibt nur unterhalb von ``<data_dir>/hooks_out``.
  * Fehler eines Hooks stoppen nie den Auftrag; sie werden als Ereignis
    ``hook.result`` protokolliert.
"""
from __future__ import annotations

import hashlib
import hmac
import json
import logging
import shlex
import subprocess
import time
from concurrent.futures import ThreadPoolExecutor
from pathlib import Path
from typing import Any, Callable

import requests

from .config import HooksCfg
from .models import NotifySpec

log = logging.getLogger("myfax.hooks")
ResultCb = Callable[[NotifySpec, str, bool, str], None]


def sign(secret: str, body: bytes) -> str:
    return "sha256=" + hmac.new(secret.encode(), body, hashlib.sha256).hexdigest()


class HookRunner:
    def __init__(self, cfg: HooksCfg, data_dir: Path, on_result: ResultCb | None = None, workers: int = 4):
        self.cfg = cfg
        self.out_dir = Path(data_dir) / "hooks_out"
        self.on_result = on_result
        self.pool = ThreadPoolExecutor(max_workers=workers, thread_name_prefix="hooks")

    def dispatch(self, notify: list[NotifySpec], event: str, payload: dict[str, Any]) -> None:
        for n in notify:
            if event in n.on:
                self.pool.submit(self._run, n, event, payload)

    def run_sync(self, n: NotifySpec, event: str, payload: dict[str, Any]) -> tuple[bool, str]:
        return self._execute(n, event, payload)

    def _run(self, n: NotifySpec, event: str, payload: dict[str, Any]) -> None:
        ok, msg = self._execute(n, event, payload)
        if not ok:
            log.warning("Hook %s:%s fuer %s fehlgeschlagen: %s", n.type, n.target, event, msg)
        if self.on_result:
            try:
                self.on_result(n, event, ok, msg)
            except Exception:  # noqa: BLE001
                log.exception("on_result")

    def _execute(self, n: NotifySpec, event: str, payload: dict[str, Any]) -> tuple[bool, str]:
        body = json.dumps({"event": event, **payload}, ensure_ascii=False, default=str).encode()
        try:
            if n.type == "url":
                if not self.cfg.allow_url:
                    return False, "url-Hooks sind deaktiviert"
                headers = {"Content-Type": "application/json", "X-MyFax-Event": event}
                if n.secret:
                    headers["X-MyFax-Signature"] = sign(n.secret, body)
                r = requests.post(n.target, data=body, headers=headers, timeout=self.cfg.timeout_s)
                return (r.status_code < 300), f"HTTP {r.status_code}"
            if n.type == "file":
                self.out_dir.mkdir(parents=True, exist_ok=True)
                dest = (self.out_dir / n.target).resolve()
                if self.out_dir.resolve() not in dest.parents and dest != self.out_dir.resolve():
                    return False, "Pfad ausserhalb von hooks_out"
                dest.parent.mkdir(parents=True, exist_ok=True)
                with dest.open("ab") as f:
                    f.write(body + b"\n")
                return True, str(dest)
            if n.type == "cmd":
                if not self.cfg.allow_cmd:
                    return False, "cmd-Hooks sind deaktiviert (hooks.allow_cmd)"
                t0 = time.time()
                p = subprocess.run(shlex.split(n.target), input=body, capture_output=True,
                                   timeout=self.cfg.timeout_s)
                return p.returncode == 0, f"exit {p.returncode} in {time.time() - t0:.1f}s"
        except Exception as e:  # noqa: BLE001
            return False, f"{type(e).__name__}: {e}"[:300]
        return False, "unbekannter Hook-Typ"

    def shutdown(self) -> None:
        self.pool.shutdown(wait=False, cancel_futures=False)
