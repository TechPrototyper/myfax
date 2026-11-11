"""Worker: pro Transport (= physische Leitung) ein Thread, der Auftraege nacheinander sendet."""
from __future__ import annotations

import logging
import threading

from .service import FaxService

log = logging.getLogger("myfax.worker")


class Worker:
    def __init__(self, service: FaxService, poll_s: float = 0.5):
        self.service = service
        self.poll_s = poll_s
        self._stop = threading.Event()
        self._threads: list[threading.Thread] = []

    def start(self) -> None:
        n = self.service.recover()
        if n:
            log.warning("%d Auftrag/Auftraege nach Neustart als 'unknown' markiert", n)
        names = list(self.service.transports)
        for i, name in enumerate(names):
            t = threading.Thread(target=self._loop, args=(name, i == 0), name=f"line-{name}", daemon=True)
            t.start()
            self._threads.append(t)

    def _loop(self, name: str, sweeper: bool) -> None:
        while not self._stop.is_set():
            try:
                if sweeper:
                    self.service.sweep_expired()
                jid = self.service.claim_next(name)
                if jid:
                    self.service.execute(jid)
                    continue
            except Exception:  # noqa: BLE001
                log.exception("Worker %s", name)
            self._stop.wait(self.poll_s)

    def stop(self, timeout: float = 5.0) -> None:
        self._stop.set()
        for t in self._threads:
            t.join(timeout)
