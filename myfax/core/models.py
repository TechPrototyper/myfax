"""Datenmodelle (Pydantic) -- gemeinsame Sprache von Server, API, CLI und Clients.

Die Namen und Felder hier sind der Vertrag der OpenAPI-Spezifikation
(``/openapi.json``). Aenderungen am Vertrag gehen immer von hier aus.
"""
from __future__ import annotations

import re
from enum import StrEnum
from typing import Any, Literal

from pydantic import BaseModel, Field, field_validator


class JobState(StrEnum):
    queued = "queued"        # wartet auf Sendezeit/Leitung
    held = "held"            # angelegt, aber zurueckgehalten (--hold)
    running = "running"      # wird gerade uebertragen (siehe ``phase``)
    ok = "ok"                # erfolgreich uebertragen
    failed = "failed"        # endgueltig fehlgeschlagen
    cancelled = "cancelled"  # vom Benutzer abgebrochen
    expired = "expired"      # ``not_after`` ueberschritten, nie gesendet
    unknown = "unknown"      # Ausgang unklar (nicht automatisch wiederholen)


TERMINAL_STATES = {JobState.ok, JobState.failed, JobState.cancelled,
                   JobState.expired, JobState.unknown}


class Phase(StrEnum):
    """Live-Phase eines laufenden Auftrags (fuer Lampen und Wartezustaende)."""
    waiting_line = "waiting_line"    # Warte auf freie Leitung/Verbindung zur Box
    connecting = "connecting"        # Verbindungsaufbau (Waehlen)
    negotiating = "negotiating"      # Abstimmung mit der Gegenstelle (T.30)
    transmitting = "transmitting"    # Seiten werden uebertragen
    finished = "finished"            # fertig (Ergebnis siehe state)


class FailureKind(StrEnum):
    not_connected = "not_connected"    # nie verbunden (besetzt/keine Antwort/Box weg): gefahrlos wiederholbar
    after_connect = "after_connect"    # Abbruch nach Verbindungsaufbau: Empfaenger kann ein Teilfax haben
    rejected = "rejected"              # vom Transport abgelehnt (Eingabe/Konfiguration)
    unknown = "unknown"


def normalize_number(raw: str) -> str:
    """Faxnummer auf Ziffern reduzieren; ``+49...`` wird zu ``0049...``."""
    s = (raw or "").strip()
    plus = s.startswith("+")
    digits = re.sub(r"\D", "", s)
    if plus:
        digits = "00" + digits
    if not 3 <= len(digits) <= 22:
        raise ValueError(f"ungueltige Faxnummer: {raw!r}")
    return digits


# -- Auftragsspezifikation ------------------------------------------------------

class CoverSpec(BaseModel):
    mode: Literal["auto", "force", "off"] = "auto"
    subject: str = ""
    attn: str = ""            # z. Hd.
    ref: str = ""             # Aktenzeichen; wird nie geraten
    note: str = ""
    to_name: str = ""         # Empfaengerzeilen, getrennt durch \n
    confidential: bool = True


class ScheduleSpec(BaseModel):
    send_at: str | None = None      # ISO 8601; ohne Offset = Zeitzone des Profils
    not_after: str | None = None    # danach verfaellt der Auftrag ungesendet
    window: str | None = None       # "06:00-22:00" (Profil-Zeitzone), Nacht-Fenster moeglich


class RetrySpec(BaseModel):
    max: int = Field(default=0, ge=0, le=100)          # zusaetzliche Versuche
    interval_s: int = Field(default=1200, ge=10)
    on: list[FailureKind] = [FailureKind.not_connected]


class NotifySpec(BaseModel):
    type: Literal["url", "file", "cmd"]
    target: str
    secret: str | None = None       # nur url: HMAC-SHA256-Signatur
    on: list[str] = ["ok", "failed", "expired", "unknown"]
    # moegliche Ereignisse: queued, started, progress, retry, ok, failed, expired, unknown, cancelled


class JobSpec(BaseModel):
    to: str
    alt_numbers: list[str] = []
    profile: str = "default"
    from_number: str | None = None
    from_name: str | None = None
    transport: str | None = None
    title: str = ""
    text: str | None = None
    resolution: Literal["fine", "standard"] | None = None
    cover: CoverSpec = CoverSpec()
    schedule: ScheduleSpec = ScheduleSpec()
    retry: RetrySpec = RetrySpec()
    notify: list[NotifySpec] = []
    tags: dict[str, str] = {}
    meta: dict[str, Any] = {}
    report: Literal["first-page", "separate", "off"] = "first-page"
    priority: int = 0
    hold: bool = False
    dry_run: bool = False
    idempotency_key: str | None = None

    @field_validator("to")
    @classmethod
    def _norm_to(cls, v: str) -> str:
        return normalize_number(v)

    @field_validator("alt_numbers")
    @classmethod
    def _norm_alt(cls, v: list[str]) -> list[str]:
        return [normalize_number(x) for x in v]


# -- Stammdaten -------------------------------------------------------------------

class Profile(BaseModel):
    name: str = "default"
    number: str = ""                # eigene Faxnummer
    display_name: str = ""
    address_lines: list[str] = []   # Absenderzeilen fuer das Deckblatt
    phone: str = ""
    email: str = ""
    timezone: str = "Europe/Berlin"
    resolution: Literal["fine", "standard"] = "fine"
    cover_notice: str | None = None  # Hinweistext unten; None = Standardtext, "" = keiner
    transport: str | None = None


# -- Ausgaben ---------------------------------------------------------------------

class Job(BaseModel):
    id: str
    created: float
    updated: float
    state: JobState
    phase: str | None = None
    to: str
    title: str = ""
    profile: str
    transport: str | None = None
    attempt: int = 0
    pages: int | None = None
    priority: int = 0
    send_at: float | None = None
    not_after: float | None = None
    next_try: float | None = None
    failure_kind: str | None = None
    error: str | None = None
    result: dict[str, Any] | None = None
    spec: JobSpec


class DryRun(BaseModel):
    state: Literal["dry_run"] = "dry_run"
    to: str
    from_number: str
    transport: str
    pages: int
    cover_added: bool
    pdf_bytes: int
    fax_bytes_estimate: int | None = None
    would_send_at: float | None = None
    warnings: list[str] = []


class Event(BaseModel):
    id: int
    ts: float
    job_id: str | None = None
    kind: str
    data: dict[str, Any] = {}


class ReceivedFax(BaseModel):
    id: str
    ts: float
    from_number: str | None = None
    pages: int | None = None
    source: str | None = None
    sha256: str | None = None
    ack: bool = False
    meta: dict[str, Any] = {}
