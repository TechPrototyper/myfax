"""Gemeinsame Textbereinigung fuer die Core-Fonts (Latin-1) von fpdf2.

Typografische Zeichen (Anfuehrungszeichen, Gedankenstriche, ...) werden auf
Latin-1-taugliche Entsprechungen abgebildet; alles andere Unabbildbare wird
zu '?'. Hintergrund: ein typografisches Anfuehrungszeichen im Betreff hat in
der Vorgaengerloesung die Deckblatt-Erzeugung mit einem Helvetica-Fehler
abgebrochen.
"""
from __future__ import annotations

_MAP = {
    "“": '"', "”": '"', "„": '"', "‟": '"', "«": '"', "»": '"',
    "‘": "'", "’": "'", "‚": "'", "‛": "'",
    "–": "-", "—": "-", "−": "-", "‐": "-", "‑": "-",
    "…": "...", "€": "EUR", " ": " ", " ": " ", " ": " ",
    "•": "*", "→": "->", "←": "<-", "\t": "    ",
}


def latin1(s: str) -> str:
    out = []
    for ch in s or "":
        if ch in _MAP:
            out.append(_MAP[ch])
        elif ord(ch) < 256 and (ch == "\n" or ch >= " "):
            out.append(ch)
        elif ch == "\r":
            continue
        else:
            out.append("?")
    return "".join(out)
