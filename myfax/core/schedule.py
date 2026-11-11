"""Zeitangaben: ISO-Parsing mit Profil-Zeitzone und Sendefenster."""
from __future__ import annotations

import datetime
import re
from zoneinfo import ZoneInfo

_WINDOW = re.compile(r"^\s*(\d{1,2}):(\d{2})\s*-\s*(\d{1,2}):(\d{2})\s*$")


def parse_when(value: str, tz: str) -> float:
    """ISO 8601 -> Unix-Zeit. Ohne Offset gilt die Zeitzone ``tz``."""
    try:
        dt = datetime.datetime.fromisoformat(value.strip())
    except ValueError as e:
        raise ValueError(f"ungueltige Zeitangabe {value!r} (erwartet ISO 8601)") from e
    if dt.tzinfo is None:
        dt = dt.replace(tzinfo=ZoneInfo(tz))
    return dt.timestamp()


def parse_window(spec: str) -> tuple[int, int]:
    """'06:00-22:00' -> (Minuten ab Mitternacht Start, Ende)."""
    m = _WINDOW.match(spec or "")
    if not m:
        raise ValueError(f"ungueltiges Sendefenster {spec!r} (erwartet HH:MM-HH:MM)")
    h1, m1, h2, m2 = (int(x) for x in m.groups())
    if not (0 <= h1 < 24 and 0 <= h2 < 24 and m1 < 60 and m2 < 60):
        raise ValueError(f"ungueltiges Sendefenster {spec!r}")
    a, b = h1 * 60 + m1, h2 * 60 + m2
    if a == b:
        raise ValueError(f"Sendefenster {spec!r} hat Laenge 0")
    return a, b


def in_window(spec: str | None, ts: float, tz: str) -> bool:
    if not spec:
        return True
    a, b = parse_window(spec)
    now = datetime.datetime.fromtimestamp(ts, tz=ZoneInfo(tz))
    t = now.hour * 60 + now.minute
    return (a <= t < b) if a < b else (t >= a or t < b)
