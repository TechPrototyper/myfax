"""Sendebericht (Beleg) als PDF-Seite.

Eingabe ist das transportneutrale Berichts-Dict aus ``SendResult.report``:
  target, sender, pages, started, ended, duration_s, ok, reason_code,
  reason_text, history[{t, status_text, progress, reason | message}], sff_bytes,
  transport, resolution, cover (bool)
Das Dokument weist die SHA-256 der tatsaechlich uebertragenen Fassung aus
(ohne die Berichtsseite). Als Zugangsindiz taugt er, nicht als Zugangsbeweis.
"""
from __future__ import annotations

import datetime
import hashlib
import io
from zoneinfo import ZoneInfo

import pypdfium2 as pdfium
from fpdf import FPDF

from .convert import prepend
from .text import latin1


def _local(ts: float | None, tz: str) -> str:
    if not ts:
        return "-"
    return datetime.datetime.fromtimestamp(ts, tz=ZoneInfo(tz)).strftime("%d.%m.%Y, %H:%M:%S Uhr")


def first_page_png(pdf_bytes: bytes, width_px: int = 700) -> bytes:
    doc = pdfium.PdfDocument(pdf_bytes)
    try:
        page = doc[0]
        w_pt, _ = page.get_size()
        img = page.render(scale=width_px / w_pt, grayscale=True).to_pil().convert("L")
    finally:
        doc.close()
    out = io.BytesIO()
    img.save(out, format="PNG")
    return out.getvalue()


def render(report: dict, sent_pdf: bytes, timezone: str = "Europe/Berlin") -> bytes:
    sha = hashlib.sha256(sent_pdf).hexdigest()
    ok = bool(report.get("ok"))
    pdf = FPDF(orientation="P", unit="mm", format="A4")
    pdf.set_auto_page_break(auto=False)
    pdf.set_margins(20, 16, 20)
    pdf.add_page()
    w = pdf.w - 40

    pdf.set_font("Helvetica", "B", 20)
    pdf.cell(w, 11, "SENDEBERICHT TELEFAX", new_x="LMARGIN", new_y="NEXT")
    pdf.set_line_width(0.6)
    pdf.line(20, pdf.get_y() + 1, 20 + w, pdf.get_y() + 1)
    pdf.ln(5)

    pdf.set_font("Helvetica", "B", 13)
    pdf.set_fill_color(*((225, 245, 225) if ok else (250, 225, 225)))
    pdf.cell(w, 10, "ÜBERTRAGUNG ERFOLGREICH" if ok else "ÜBERTRAGUNG FEHLGESCHLAGEN",
             border=1, fill=True, align="C", new_x="LMARGIN", new_y="NEXT")
    pdf.ln(5)

    res = "OK" if ok else f"Fehler {report.get('reason_code')}: {report.get('reason_text', '')}"
    rows = [
        ("Empfänger (Fax)", report.get("target", "-")),
        ("Absender (Fax)", report.get("sender", "-")),
        ("Beginn", _local(report.get("started"), timezone)),
        ("Ende", _local(report.get("ended"), timezone)),
        ("Dauer", f"{report.get('duration_s', 0):.0f} Sekunden"),
        ("Seiten", f"{report.get('pages', '-')}" + (" (inkl. Deckblatt)" if report.get("cover") else "")),
        ("Ergebnis", res),
        ("Transport", report.get("transport", "-")),
        ("Faxdaten", f"{report.get('sff_bytes', 0)} Bytes, {report.get('resolution', '-')}"),
        ("SHA-256 gesendete Fassung", sha),
    ]
    pdf.set_fill_color(240, 240, 240)
    for k, v in rows:
        v = latin1(str(v))
        pdf.set_font("Helvetica", "B", 9.5)
        pdf.cell(48, 6.5, latin1(k), border="B", fill=True)
        pdf.set_font("Helvetica", "", 9.5 if len(v) < 60 else 7.5)
        pdf.cell(w - 48, 6.5, v, border="B", new_x="LMARGIN", new_y="NEXT")
    pdf.ln(5)

    try:
        png = first_page_png(sent_pdf)
        pdf.set_font("Helvetica", "B", 9)
        pdf.cell(w, 5, "Erste gesendete Seite (verkleinert)", new_x="LMARGIN", new_y="NEXT")
        h = 118
        pdf.image(io.BytesIO(png), x=20, y=pdf.get_y() + 1, h=h)
        pdf.rect(20, pdf.get_y() + 1, h * 210 / 297, h)
        x_hist, y_hist = 20 + h * 210 / 297 + 6, pdf.get_y() + 1
    except Exception as e:  # noqa: BLE001  -- Bild ist Beigabe, kein Pflichtteil
        pdf.set_font("Helvetica", "I", 8)
        pdf.cell(w, 5, latin1(f"(Seitenbild nicht verfügbar: {e})"), new_x="LMARGIN", new_y="NEXT")
        x_hist, y_hist = 20, pdf.get_y() + 2

    pdf.set_xy(x_hist, y_hist)
    pdf.set_font("Helvetica", "B", 9)
    pdf.cell(w - (x_hist - 20), 5, "Statusverlauf", new_x="LEFT", new_y="NEXT")
    pdf.set_font("Courier", "", 7)
    hist = report.get("history") or []
    compact, last = [], None
    for e in hist:
        key = (e.get("status_text"), e.get("progress"), e.get("reason"), e.get("message"))
        if key != last:
            compact.append(e)
            last = key
    maxz, head = 38, 8
    shown = compact if len(compact) <= maxz else compact[:head] + [None] + compact[-(maxz - head - 1):]
    for e in shown:
        pdf.set_x(x_hist)
        if e is None:
            pdf.cell(60, 3.6, "...", new_x="LEFT", new_y="NEXT")
            continue
        if e.get("message"):
            line = f"{e.get('t', 0):6.1f}s  {e['message']}"
        else:
            line = (f"{e.get('t', 0):6.1f}s  {e.get('status_text', '')} {int(e.get('progress') or 0):3d}%"
                    + (f"  reason {e['reason']}" if e.get("reason") else ""))
        pdf.cell(w - (x_hist - 20), 3.6, latin1(line)[:70], new_x="LEFT", new_y="NEXT")

    pdf.set_y(pdf.h - 22)
    pdf.set_line_width(0.3)
    pdf.line(20, pdf.get_y(), 20 + w, pdf.get_y())
    pdf.set_font("Helvetica", "I", 7.5)
    pdf.set_text_color(70)
    pdf.multi_cell(w, 3.8, latin1(
        "Dieser Sendebericht wurde aus dem Statusprotokoll des Faxtransports erzeugt. "
        "Die Prüfsumme bezeichnet die Fassung, die tatsächlich übertragen wurde (ohne diese Seite). "
        f"Erstellt am {_local(datetime.datetime.now().timestamp(), timezone)}."),
        new_x="LMARGIN", new_y="NEXT")
    pdf.set_text_color(0)
    return bytes(pdf.output())


def with_report(report: dict, sent_pdf: bytes, timezone: str = "Europe/Berlin") -> bytes:
    """Ablagefassung: Sendebericht als Seite 1, danach die gesendete Fassung."""
    return prepend(render(report, sent_pdf, timezone), sent_pdf)
