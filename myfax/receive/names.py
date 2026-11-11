"""Metadaten aus dem Dateinamen der FRITZ!Box fuer empfangene Faxe.

Gemessenes Format (6660, 20.10.2026): ``TT.MM.JJ_HH.MM_Telefax.<Absender|unbekannt>.pdf``.
Der Parser ist tolerant (deutsches Datum oder ISO, Datum auch hinter 'Telefax') und
faellt auf die Dateizeit zurueck. Zeitangaben im Namen sind Ortszeit der Box.
"""
from __future__ import annotations

import datetime
import os
import re
from zoneinfo import ZoneInfo

_RE_DMY = re.compile(r"(?<!\d)(\d{2})\.(\d{2})\.(\d{4}|\d{2})[ _\-T]+(\d{2})[:.]?(\d{2})(?:[:.]?(\d{2}))?(?!\d)")
_RE_ISO = re.compile(r"(?<!\d)(\d{4})-?(\d{2})-?(\d{2})[ _\-T]+(\d{2})[:.\-]?(\d{2})(?:[:.\-]?(\d{2}))?(?!\d)")
# Der Datumsblock wird vor der Nummernsuche aus dem Namen entfernt, sonst ginge er als Nummer durch.
_RE_NUMBER = re.compile(r"(?<!\d)(\+?\d{5,20})(?!\d)")
_UNKNOWN = ("unbekannt", "anonym", "unknown", "anonymous", "unterdrueckt", "unterdrückt")


def _to_utc(y: int, mo: int, d: int, h: int, mi: int, s: int, tz: str) -> datetime.datetime | None:
    if y < 100:
        y += 2000
    try:
        local = datetime.datetime(y, mo, d, h, mi, s, tzinfo=ZoneInfo(tz))
    except ValueError:
        return None
    return local.astimezone(datetime.timezone.utc)


def parse_fax_name(name: str, mtime: float | None = None, tz: str = "Europe/Berlin") -> dict:
    """-> {original_name, from_number, received_at (UTC, aware | None), received_source}"""
    stem = os.path.splitext(os.path.basename(name or ""))[0]
    received, source, rest = None, None, stem
    for rx in (_RE_ISO, _RE_DMY):
        m = rx.search(stem)
        if not m:
            continue
        g = [int(x) if x else 0 for x in m.groups()]
        d, mo, y, h, mi, s = g if rx is _RE_DMY else (g[2], g[1], g[0], g[3], g[4], g[5])
        dt = _to_utc(y, mo, d, h, mi, s, tz)
        if dt and dt <= datetime.datetime.now(datetime.timezone.utc) + datetime.timedelta(days=1):
            received, source = dt, "filename"
            rest = stem[:m.start()] + " " + stem[m.end():]
            break
    if received is None and mtime:
        received, source = datetime.datetime.fromtimestamp(mtime, tz=datetime.timezone.utc), "mtime"
    number = None
    if not any(u in rest.lower() for u in _UNKNOWN):
        m = _RE_NUMBER.search(rest)
        if m:
            number = m.group(1)
    return {"original_name": name, "from_number": number, "received_at": received, "received_source": source}
