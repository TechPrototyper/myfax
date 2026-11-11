"""Mock-Transport: simuliert Phasen und Ergebnisse -- fuer Tests, Demos und
Client-Entwicklung (Lampen/Wartezustaende ohne echte Box).

Optionen (``options`` in der Transportkonfiguration):
  outcomes: Liste von 'ok' | 'busy' | 'no_answer' | 'abort' | 'unavailable' | 'reject';
            je Versuch das naechste Element (danach wieder 'ok').
  step_delay_s: Dauer je Phase (Standard 0.05).
"""
from __future__ import annotations

import threading
import time
from typing import Any

from ..core.models import FailureKind, Phase
from ..render.convert import pdf_pages
from .base import (PhaseCallback, Prepared, SendResult, Transport, TransportCancelled,
                   TransportRejected, TransportUnavailable)


class MockTransport(Transport):
    type = "mock"
    supports_abort = True

    def __init__(self, name: str = "mock", outcomes: list[str] | None = None, step_delay_s: float = 0.05):
        self.name = name
        self.outcomes = list(outcomes or [])
        self.step = step_delay_s
        self.calls: list[dict[str, Any]] = []
        self._busy = False

    def prepare(self, pdf: bytes, resolution: str) -> Prepared:
        return Prepared(pages=pdf_pages(pdf), wire_bytes=len(pdf))

    def status(self) -> dict[str, Any]:
        return {"state": "busy" if self._busy else "idle", "detail": {"mock": True}}

    def describe(self) -> str:
        return "Mock-Transport (Simulation)"

    def _sleep(self, cancel: threading.Event) -> None:
        end = time.time() + self.step
        while time.time() < end:
            if cancel.is_set():
                raise TransportCancelled()
            time.sleep(min(0.01, self.step))

    def send(self, pdf: bytes, to: str, from_number: str, *, resolution: str,
             on_phase: PhaseCallback, cancel: threading.Event) -> SendResult:
        outcome = self.outcomes.pop(0) if self.outcomes else "ok"
        self.calls.append({"to": to, "from": from_number, "resolution": resolution, "outcome": outcome})
        pages = pdf_pages(pdf)
        started = time.time()
        history: list[dict[str, Any]] = []

        def ph(phase: str, text: str, progress: int = 0) -> None:
            history.append({"t": round(time.time() - started, 2), "status_text": text, "progress": progress})
            on_phase(phase, {"status_text": text, "progress": progress})

        self._busy = True
        try:
            ph(Phase.waiting_line, "warte auf Leitung")
            self._sleep(cancel)
            if outcome == "unavailable":
                raise TransportUnavailable("Mock: Leitung nicht erreichbar")
            if outcome == "reject":
                raise TransportRejected("Mock: Auftrag abgelehnt")
            ph(Phase.connecting, "waehle")
            self._sleep(cancel)
            if outcome in ("busy", "no_answer"):
                code = 0x3491 if outcome == "busy" else 0x3492
                text = "Besetzt" if outcome == "busy" else "Keine Antwort"
                return self._result(False, FailureKind.not_connected, code, text, pages, to, from_number,
                                    started, history, len(pdf), resolution)
            ph(Phase.negotiating, "Abstimmung")
            self._sleep(cancel)
            if outcome == "abort":
                ph(Phase.transmitting, "uebertrage", 40)
                return self._result(False, FailureKind.after_connect, 0x3301,
                                    "Protokollfehler Schicht 1", pages, to, from_number,
                                    started, history, len(pdf), resolution)
            for pct in (25, 50, 75, 100):
                ph(Phase.transmitting, "uebertrage", pct)
                self._sleep(cancel)
            return self._result(True, None, None, "OK", pages, to, from_number, started, history,
                                len(pdf), resolution)
        finally:
            self._busy = False

    def _result(self, ok, kind, code, text, pages, to, frm, started, history, nbytes, resolution) -> SendResult:
        ended = time.time()
        return SendResult(
            ok=ok, kind=kind.value if kind else None, reason_code=code, reason_text=text,
            pages=pages, wire_bytes=nbytes, duration_s=round(ended - started, 2),
            report={"target": to, "sender": frm, "pages": pages, "started": started, "ended": ended,
                    "duration_s": round(ended - started, 2), "ok": ok, "reason_code": code,
                    "reason_text": text, "history": history, "sff_bytes": nbytes,
                    "transport": self.describe(), "resolution": resolution})
