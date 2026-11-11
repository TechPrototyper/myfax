from __future__ import annotations

import datetime
import io
from zoneinfo import ZoneInfo

import pytest
from PIL import Image
from pypdf import PdfReader

from myfax.core.models import JobSpec, normalize_number
from myfax.core.schedule import in_window, parse_when, parse_window
from myfax.render import convert, cover, report
from myfax.render.text import latin1

from .conftest import pdf_pages_n, pdf_text


def test_normalize_number():
    assert normalize_number("040 / 123-456-789") == "040123456789"
    assert normalize_number("+49 40 29852564") == "0049402985256" + "4"
    assert normalize_number(" (0531) 49059113 ") == "053149059113"
    for bad in ("", "12", "abc", "1" * 30):
        with pytest.raises(ValueError):
            normalize_number(bad)


def test_jobspec_normalizes_numbers():
    s = JobSpec(to="+49 40 123456", alt_numbers=["040-999"])
    assert s.to == "0049" + "40123456" and s.alt_numbers == ["040999"]
    with pytest.raises(ValueError):
        JobSpec(to="x")


def test_window_and_when():
    assert parse_window("06:00-22:00") == (360, 1320)
    with pytest.raises(ValueError):
        parse_window("6-22")
    with pytest.raises(ValueError):
        parse_window("10:00-10:00")
    tz = "Europe/Berlin"
    noon = parse_when("2026-11-11T12:00", tz)
    night = parse_when("2026-11-11T23:30", tz)
    assert in_window("06:00-22:00", noon, tz) and not in_window("06:00-22:00", night, tz)
    # Nachtfenster ueber Mitternacht
    assert in_window("22:00-06:00", night, tz) and not in_window("22:00-06:00", noon, tz)
    assert in_window(None, noon, tz)
    # naive Zeit gilt in der Profil-Zeitzone; mit Offset bleibt der Offset
    assert parse_when("2026-11-11T12:00", tz) == parse_when("2026-11-11T11:00+00:00", tz)


def test_latin1_replaces_typographic_chars():
    assert latin1("„Betreff“ – €5") == '"Betreff" - EUR5'
    assert latin1("Zeichen 中") == "Zeichen ?"
    assert latin1("Ünïcödé ß") == "Ünïcödé ß"


def test_text_and_image_to_pdf():
    p = convert.to_pdf("a.txt", "Hallo Welt\nZweite Zeile".encode())
    assert convert.pdf_pages(p) == 1
    assert convert.pdf_pages(pdf_pages_n(2)) >= 2
    img = Image.new("L", (800, 600), 128)
    buf = io.BytesIO()
    img.save(buf, "PNG")
    assert convert.pdf_pages(convert.to_pdf("b.png", buf.getvalue())) == 1
    # mehrseitiges TIFF -> mehrere Seiten
    tbuf = io.BytesIO()
    img.save(tbuf, "TIFF", save_all=True, append_images=[img, img])
    assert convert.pdf_pages(convert.to_pdf("c.tif", tbuf.getvalue())) == 3
    with pytest.raises(convert.ConversionError):
        convert.to_pdf("x.xyz", b"???")
    with pytest.raises(convert.ConversionError):
        convert.to_pdf("kaputt.pdf", b"%PDF-1.4 kaputt")


def test_office_needs_libreoffice(monkeypatch):
    monkeypatch.setattr("shutil.which", lambda _n: None)
    with pytest.raises(convert.ConversionError, match="LibreOffice"):
        convert.to_pdf("brief.docx", b"PK")


def test_first_page_text_reads_only_first_page():
    two = convert.merge([pdf_text("Seite eins"), pdf_text("GEHEIMWORT zweite Seite")])
    t = convert.first_page_text(two)
    assert "Seite eins" in t and "GEHEIMWORT" not in t


def test_cover_detection():
    c = cover.Cover(sender=["Absender GmbH"], recipient=["Empfaenger"], fax_to="040111", fax_from="040222",
                    subject="Test")
    pdf = cover.render(c)
    assert cover.looks_like_cover(convert.first_page_text(pdf))
    assert not cover.looks_like_cover(convert.first_page_text(pdf_text("Sehr geehrte Damen und Herren, " * 40)))
    assert not cover.looks_like_cover("")


def test_cover_uses_profile_timezone_not_utc():
    """Regression: der Container laeuft in UTC; das Deckblatt muss Ortszeit zeigen."""
    when = datetime.datetime(2026, 11, 11, 22, 43, tzinfo=ZoneInfo("UTC"))
    pdf = cover.render(cover.Cover(sender=["A"], recipient=["B"], when=when, timezone="Europe/Berlin"))
    assert "23:43 Uhr" in convert.first_page_text(pdf)


def test_cover_survives_typographic_quotes():
    """Regression: typografische Anfuehrungszeichen brachen die Erzeugung ab."""
    c = cover.Cover(sender=["A"], recipient=["B"], subject="Antrag „Besuch“ – Az. 1")
    assert convert.pdf_pages(cover.render(c)) == 1


def test_report_page_has_hash_and_result():
    body = pdf_text("Inhalt")
    rep = {"ok": True, "target": "040111", "sender": "040222", "pages": 1, "started": 1.0, "ended": 9.0,
           "duration_s": 8, "reason_text": "OK", "history": [{"t": 0.1, "status_text": "x", "progress": 5}],
           "sff_bytes": 100, "transport": "Test", "resolution": "fine"}
    combined = report.with_report(rep, body)
    r = PdfReader(io.BytesIO(combined))
    assert len(r.pages) == 2
    text = r.pages[0].extract_text()
    assert "SENDEBERICHT" in text and "ERFOLGREICH" in text
    import hashlib
    assert hashlib.sha256(body).hexdigest() in text.replace("\n", "")
