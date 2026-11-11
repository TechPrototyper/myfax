"""Transportschnittstelle: wie ein Fax tatsaechlich auf die Leitung kommt.

Ein Transport sendet genau ein Fax zur Zeit (eine physische Leitung). Die
Queue des Servers serialisiert pro Transport. Das Ergebnis traegt die
Fehlerklasse, damit die Wiederholungsregeln des Auftrags greifen koennen:

  not_connected  nie verbunden (besetzt, keine Antwort, Box nicht erreichbar)
                 -> gefahrlos wiederholbar
  after_connect  Abbruch nach Verbindungsaufbau -> der Empfaenger kann ein
                 Teilfax haben; Wiederholung nur auf ausdrueckliche Anweisung
"""
from __future__ import annotations

import threading
from abc import ABC, abstractmethod
from dataclasses import dataclass, field
from typing import Any, Callable

PhaseCallback = Callable[[str, dict[str, Any] | None], None]


class TransportUnavailable(Exception):
    """Transport nicht erreichbar oder Leitung belegt -- es wurde NICHT gewaehlt.
    Der Auftrag bleibt in der Queue und wird spaeter erneut versucht."""


class TransportRejected(Exception):
    """Der Transport hat den Auftrag abgelehnt (Konfiguration, Eingabe). Nicht wiederholbar."""


class TransportCancelled(Exception):
    """Der Auftrag wurde vor dem Waehlen abgebrochen."""


@dataclass
class SendResult:
    ok: bool
    kind: str | None = None          # FailureKind-Wert, None bei Erfolg
    reason_code: int | None = None
    reason_text: str = ""
    pages: int = 0
    wire_bytes: int = 0
    duration_s: float = 0.0
    report: dict[str, Any] = field(default_factory=dict)   # siehe render/report.py


@dataclass
class Prepared:
    pages: int
    wire_bytes: int


class Transport(ABC):
    name: str
    type: str
    supports_abort: bool = False

    @abstractmethod
    def prepare(self, pdf: bytes, resolution: str) -> Prepared:
        """Seitenzahl und Datenmenge, wie sie auf der Leitung anfielen (fuer dry-run)."""

    @abstractmethod
    def send(self, pdf: bytes, to: str, from_number: str, *, resolution: str,
             on_phase: PhaseCallback, cancel: threading.Event) -> SendResult:
        """Sendet das PDF. Wirft TransportUnavailable/TransportRejected/TransportCancelled."""

    @abstractmethod
    def status(self) -> dict[str, Any]:
        """{'state': 'idle'|'busy'|'unreachable', 'detail': ...} -- schnell, mit kurzem Timeout."""

    def describe(self) -> str:
        return self.name
