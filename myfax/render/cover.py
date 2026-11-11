"""Faxdeckblatt: Erkennung und Erzeugung.

Gegenueber der Vorgaengerloesung:
  * Datum/Uhrzeit immer mit expliziter Zeitzone (der Container laeuft in UTC).
  * Typografische Zeichen im Betreff brechen die Erzeugung nicht mehr ab.
  * Erkennung wertet nur den Text der ERSTEN Seite aus.
Das Aktenzeichen wird nie geraten: fehlt es, bleibt das Feld weg.
"""
from __future__ import annotations

import datetime
import re
from dataclasses import dataclass, field
from zoneinfo import ZoneInfo

from fpdf import FPDF

from .text import latin1

DEFAULT_NOTICE = ("Dieses Telefax enthält vertrauliche Informationen und ist nur für den "
                  "genannten Empfänger bestimmt. Sollten Sie nicht der Empfänger sein, "
                  "informieren Sie bitte den Absender und vernichten Sie das Dokument.")


@dataclass
class Cover:
    sender: list[str]
    recipient: list[str]
    fax_to: str = ""
    fax_from: str = ""
    reference: str = ""
    attn: str = ""
    subject: str = ""
    pages_total: int | None = None
    when: datetime.datetime | None = None
    timezone: str = "Europe/Berlin"
    notice: str = DEFAULT_NOTICE
    phone: str = ""
    email: str = ""
    extra: list[str] = field(default_factory=list)


_RE_FAX = re.compile(r"\b(tele)?fax\b", re.IGNORECASE)
_RE_FIELDS = re.compile(
    r"^[ \t]*(fax[ -]?(an|von|nr\.?|to|from)|an|von|to|from|seiten|pages|datum|date|"
    r"empf[äa]nger|absender|z\.? ?hd\.?|attn)\b[ \t]*[:：]?",
    re.IGNORECASE | re.MULTILINE)


def looks_like_cover(first_page_text: str) -> bool:
    """Konservativ: Nennung von (Tele)Fax im Kopf, mindestens drei beschriftete
    Felder und wenig Fliesstext. Im Zweifel wird ein Deckblatt ERZEUGT nur im
    Modus 'force'; im Modus 'auto' gilt 'sieht aus wie Deckblatt' als vorhanden."""
    t = (first_page_text or "").strip()
    if not t:
        return False
    return (bool(_RE_FAX.search(t[:600])) and len(_RE_FIELDS.findall(t)) >= 3
            and len(t.split()) <= 220)


def render(c: Cover) -> bytes:
    pdf = FPDF(orientation="P", unit="mm", format="A4")
    pdf.set_auto_page_break(auto=False)
    pdf.set_margins(22, 18, 22)
    pdf.set_title("Telefax")
    pdf.add_page()
    w = pdf.w - pdf.l_margin - pdf.r_margin
    when = c.when or datetime.datetime.now(ZoneInfo(c.timezone))
    if when.tzinfo is None:
        when = when.replace(tzinfo=ZoneInfo(c.timezone))
    when = when.astimezone(ZoneInfo(c.timezone))

    pdf.set_font("Helvetica", "B", 26)
    pdf.cell(w, 14, "TELEFAX", new_x="LMARGIN", new_y="NEXT")
    pdf.set_line_width(0.6)
    y = pdf.get_y() + 1
    pdf.line(pdf.l_margin, y, pdf.l_margin + w, y)
    pdf.ln(6)

    col = w / 2
    top = pdf.get_y()
    pdf.set_font("Helvetica", "B", 9)
    pdf.cell(col, 5, "VON", new_x="LMARGIN", new_y="NEXT")
    pdf.set_font("Helvetica", "", 11)
    for line in c.sender:
        pdf.cell(col, 5.5, latin1(line), new_x="LMARGIN", new_y="NEXT")
    left_end = pdf.get_y()
    pdf.set_xy(pdf.l_margin + col, top)
    pdf.set_font("Helvetica", "B", 9)
    pdf.cell(col, 5, "AN", new_x="LEFT", new_y="NEXT")
    pdf.set_font("Helvetica", "", 11)
    for line in c.recipient:
        pdf.set_x(pdf.l_margin + col)
        pdf.cell(col, 5.5, latin1(line), new_x="LEFT", new_y="NEXT")
    if c.attn:
        pdf.set_x(pdf.l_margin + col)
        pdf.set_font("Helvetica", "B", 11)
        pdf.cell(col, 5.5, latin1(f"z. Hd. {c.attn}"), new_x="LEFT", new_y="NEXT")
    pdf.set_y(max(left_end, pdf.get_y()) + 6)

    pages = f"{c.pages_total} (inkl. Deckblatt)" if c.pages_total else "siehe Kopfzeile"
    rows = [("Fax an:", c.fax_to or "noch offen"), ("Fax von:", c.fax_from or "noch offen"),
            ("Datum:", when.strftime("%d.%m.%Y, %H:%M Uhr")), ("Seiten:", pages)]
    if c.phone:
        rows.insert(2, ("Telefon:", c.phone))
    if c.email:
        rows.insert(3 if c.phone else 2, ("E-Mail:", c.email))
    pdf.set_fill_color(240)
    for k, v in rows:
        pdf.set_font("Helvetica", "B", 10.5)
        pdf.cell(32, 7, k, border="B", fill=True)
        pdf.set_font("Helvetica", "", 10.5)
        pdf.cell(w - 32, 7, latin1(v), border="B", new_x="LMARGIN", new_y="NEXT")
    pdf.ln(9)

    if c.reference:
        pdf.set_font("Helvetica", "B", 15)
        pdf.set_line_width(0.8)
        pdf.multi_cell(w, 9, latin1(c.reference), border=1, align="C",
                       new_x="LMARGIN", new_y="NEXT", padding=3)
        pdf.ln(7)
    if c.subject:
        pdf.set_font("Helvetica", "B", 11)
        pdf.cell(w, 6, "Betreff", new_x="LMARGIN", new_y="NEXT")
        pdf.set_font("Helvetica", "", 11)
        pdf.multi_cell(w, 6, latin1(c.subject), new_x="LMARGIN", new_y="NEXT")
        pdf.ln(4)
    for z in c.extra:
        pdf.set_font("Helvetica", "", 11)
        pdf.multi_cell(w, 6, latin1(z), new_x="LMARGIN", new_y="NEXT")

    if c.notice:
        pdf.set_y(pdf.h - 36)
        pdf.set_line_width(0.3)
        pdf.line(pdf.l_margin, pdf.get_y(), pdf.l_margin + w, pdf.get_y())
        pdf.ln(2)
        pdf.set_font("Helvetica", "I", 8.5)
        pdf.set_text_color(70)
        pdf.multi_cell(w, 4.2, latin1(c.notice), new_x="LMARGIN", new_y="NEXT")
        pdf.set_text_color(0)
    return bytes(pdf.output())
