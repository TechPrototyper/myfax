"""Startet die konfigurierten Eingangs-Adapter als Hintergrund-Threads."""
from __future__ import annotations

import logging
import threading

from ..core.config import ReceiveCfg, Settings
from ..core.service import FaxService
from .fritz_smb import FritzInbox, SmbFolder

log = logging.getLogger("myfax.inbox")


def build_inbox(service: FaxService, cfg: ReceiveCfg, settings: Settings) -> FritzInbox:
    host, user, password = cfg.host, cfg.user, cfg.password
    if cfg.transport:
        t = next((x for x in settings.transports if x.name == cfg.transport), None)
        if t is None:
            raise ValueError(f"receive[{cfg.name}]: Transport {cfg.transport!r} unbekannt")
        host, user, password = host or t.host, user or t.user, password or t.password
    box = SmbFolder(host, cfg.share, user, password)
    return FritzInbox(service, box, name=cfg.name, folder=cfg.folder, tz=cfg.timezone or settings.timezone,
                      stable_cycles=cfg.stable_cycles, write_grace_s=cfg.write_grace_s,
                      delete_source=cfg.delete_source, sent_prefix=cfg.sent_prefix,
                      sent_copies=cfg.sent_copies, alert_after_s=cfg.alert_after_s)


class InboxManager:
    def __init__(self) -> None:
        self._stop = threading.Event()
        self._threads: list[threading.Thread] = []

    def start(self, service: FaxService, settings: Settings) -> None:
        for cfg in settings.receive:
            inbox = build_inbox(service, cfg, settings)
            service.register_inbox(cfg.name, inbox)
            t = threading.Thread(target=self._loop, args=(inbox, cfg.interval_s), name=f"inbox-{cfg.name}",
                                 daemon=True)
            t.start()
            self._threads.append(t)

    def _loop(self, inbox: FritzInbox, interval: int) -> None:
        failures = 0
        while not self._stop.is_set():
            try:
                r = inbox.run_cycle()
                if r.get("imported") or r.get("errors"):
                    log.info("%s: %s", inbox.name, r)
                failures = 0
            except Exception as e:  # noqa: BLE001
                failures += 1
                (log.error if failures < 5 else log.critical)("%s: Zyklus fehlgeschlagen (%d in Folge): %s",
                                                              inbox.name, failures, e)
            self._stop.wait(interval)

    def stop(self) -> None:
        self._stop.set()
        for t in self._threads:
            t.join(2.0)
