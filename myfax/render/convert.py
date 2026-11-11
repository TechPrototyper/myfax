"""Beliebige Eingaben -> PDF (A4). Zusammenfuehren, Seitenzahl, Textextraktion."""
from __future__ import annotations

import io
import os
import shutil
import subprocess
import tempfile
from pathlib import Path

from fpdf import FPDF
from PIL import Image, ImageOps
from pypdf import PdfReader, PdfWriter

from .text import latin1

A4_200DPI = (1654, 2339)
IMAGE_EXT = {".png", ".jpg", ".jpeg", ".gif", ".bmp", ".tif", ".tiff", ".webp"}
TEXT_EXT = {".txt", ".md", ".text", ".log", ".csv"}
OFFICE_EXT = {".doc", ".docx", ".odt", ".rtf", ".xls", ".xlsx", ".ods", ".ppt", ".pptx", ".odp", ".pages"}


class ConversionError(ValueError):
    """Die Eingabe kann nicht in ein faxbares PDF umgewandelt werden."""


def _is_pdf(data: bytes) -> bool:
    return data[:5] == b"%PDF-"


def pdf_pages(pdf: bytes) -> int:
    return len(PdfReader(io.BytesIO(pdf)).pages)


def first_page_text(pdf: bytes) -> str:
    """Text NUR der ersten Seite (die Vorgaengerloesung las zwei und hat so
    Deckblaetter nicht mehr erkannt)."""
    r = PdfReader(io.BytesIO(pdf))
    return (r.pages[0].extract_text() or "") if r.pages else ""


def merge(pdfs: list[bytes]) -> bytes:
    w = PdfWriter()
    for p in pdfs:
        for page in PdfReader(io.BytesIO(p)).pages:
            w.add_page(page)
    out = io.BytesIO()
    w.write(out)
    return out.getvalue()


def prepend(first: bytes, rest: bytes) -> bytes:
    return merge([first, rest])


def _text_to_pdf(text: str, mono: bool = True) -> bytes:
    pdf = FPDF(orientation="P", unit="mm", format="A4")
    pdf.set_margins(20, 18, 20)
    pdf.set_auto_page_break(auto=True, margin=18)
    pdf.add_page()
    pdf.set_font("Courier" if mono else "Helvetica", size=10)
    body = latin1(text)
    for line in body.split("\n"):
        pdf.multi_cell(0, 4.6, line if line else " ", new_x="LMARGIN", new_y="NEXT")
    return bytes(pdf.output())


def _image_to_pdf(data: bytes) -> bytes:
    try:
        im = Image.open(io.BytesIO(data))
    except Exception as e:  # noqa: BLE001
        raise ConversionError(f"Bild nicht lesbar: {e}") from e
    frames = []
    n = getattr(im, "n_frames", 1)
    for i in range(n):
        im.seek(i)
        f = ImageOps.exif_transpose(im.convert("RGB"))
        # hochkant/querformat nach Seitenverhaeltnis: Querformat dreht auf Hochformat
        if f.width > f.height:
            f = f.rotate(90, expand=True)
        f.thumbnail(A4_200DPI, Image.Resampling.LANCZOS)
        canvas = Image.new("RGB", A4_200DPI, "white")
        canvas.paste(f, ((A4_200DPI[0] - f.width) // 2, (A4_200DPI[1] - f.height) // 2))
        frames.append(canvas)
    if not frames:
        raise ConversionError("Bild ohne Seiten")
    buf = io.BytesIO()
    frames[0].save(buf, format="PDF", save_all=True, append_images=frames[1:], resolution=200)
    return buf.getvalue()


def _office_to_pdf(name: str, data: bytes) -> bytes:
    soffice = shutil.which("soffice") or shutil.which("libreoffice")
    if not soffice:
        raise ConversionError(
            f"{Path(name).suffix} kann hier nicht umgewandelt werden: LibreOffice ('soffice') fehlt "
            "im Server (Image-Variante 'full' verwenden oder vorher als PDF liefern)")
    with tempfile.TemporaryDirectory() as td:
        src = Path(td) / ("in" + Path(name).suffix.lower())
        src.write_bytes(data)
        env = {**os.environ, "HOME": td}
        try:
            subprocess.run([soffice, "--headless", "--convert-to", "pdf", "--outdir", td, str(src)],
                           check=True, capture_output=True, timeout=120, env=env)
        except subprocess.SubprocessError as e:
            raise ConversionError(f"LibreOffice-Umwandlung fehlgeschlagen: {e}") from e
        out = Path(td) / "in.pdf"
        if not out.exists():
            raise ConversionError("LibreOffice hat keine PDF erzeugt")
        return out.read_bytes()


def to_pdf(name: str, data: bytes) -> bytes:
    """Dateiinhalt -> PDF. Erkennung nach Inhalt (PDF-Magic), dann Endung."""
    ext = Path(name).suffix.lower()
    if _is_pdf(data):
        try:
            if pdf_pages(data) < 1:
                raise ConversionError(f"{name}: PDF ohne Seiten")
        except ConversionError:
            raise
        except Exception as e:  # noqa: BLE001
            raise ConversionError(f"{name}: PDF nicht lesbar: {e}") from e
        return data
    if ext in IMAGE_EXT or data[:4] in (b"\x89PNG", b"\xff\xd8\xff\xe0", b"\xff\xd8\xff\xe1") \
            or data[:4] in (b"II*\x00", b"MM\x00*"):
        return _image_to_pdf(data)
    if ext in TEXT_EXT:
        try:
            return _text_to_pdf(data.decode("utf-8"))
        except UnicodeDecodeError:
            return _text_to_pdf(data.decode("latin-1"))
    if ext in OFFICE_EXT:
        return _office_to_pdf(name, data)
    raise ConversionError(f"{name}: Dateityp nicht unterstuetzt")


def text_to_pdf(text: str) -> bytes:
    return _text_to_pdf(text)
