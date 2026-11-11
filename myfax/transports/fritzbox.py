"""FRITZ!Box-Transport: Fax ueber die Weboberflaeche der Box (inoffizielle Schnittstelle).

Die Box nimmt ein SFF-Dokument (Structured Fax File) per POST /cgi-bin/firmwarecfg
entgegen und meldet den Fortschritt unter /fon_devices/fax_send.lua als JSON.
AVM dokumentiert das nicht; ein FRITZ!OS-Update kann es brechen.

Schritte: login (PBKDF2-SHA256 zweistufig, sonst MD5) -> PDF zu SFF (G3 1D / MH)
-> Upload -> Status pollen, bis die Box wieder in Ruhe ist.

HERKUNFT: Portierung des in dmsLogics/cayadown betriebenen Moduls (Stand main
aecc570). Das Upload-Protokoll entspricht dem von IPPFritzFax (thilo-hub);
dessen Lizenz ist fuer eine kommerzielle Nutzung noch zu pruefen (siehe NOTICE.md).

UNVERIFIZIERT: Die Abbildung der Box-Statuscodes auf Phasen (_phase_for) ist
aus den Beobachtungen abgeleitet (status 1 = Ruhe, >1 = aktiv, progress > 0 =
Uebertragung). ``resolution='standard'`` (98 dpi vertikal) ist noch nicht gegen
eine echte Box getestet.
"""
from __future__ import annotations

import base64
import hashlib
import io
import json
import logging
import re
import struct
import threading
import time
from typing import Any

import requests

from ..core.models import FailureKind, Phase
from .base import (PhaseCallback, Prepared, SendResult, Transport, TransportCancelled,
                   TransportRejected, TransportUnavailable)

log = logging.getLogger("myfax.fritzbox")

G3_WIDTH = 1728
DPI_X = 203
DPI_Y = {"fine": 196, "standard": 98}
THRESHOLD = 160
HISTORY_MAX = 600

# CAPI-Trennungsgruende (Info-Werte 0x33xx: B3-Protokoll/T.30; 0x34xx: Netz)
CAPI_REASONS = {
    0x3301: "Protokollfehler Schicht 1", 0x3302: "Protokollfehler Schicht 2", 0x3303: "Protokollfehler Schicht 3",
    0x3305: "Verbindung von der Gegenstelle beendet", 0x3311: "Gegenstelle ist kein Fax G3",
    0x3312: "Trainingsfehler", 0x3313: "Gegenstelle unterstuetzt Uebertragungsmodus nicht",
    0x3314: "Abbruch durch Gegenstelle", 0x3315: "Prozedurfehler der Gegenstelle",
    0x3316: "Lokaler Sendedaten-Unterlauf", 0x3317: "Lokaler Empfangsdaten-Ueberlauf",
    0x3318: "Lokaler Abbruch", 0x3319: "Unzulaessige Kodierung der empfangenen Daten",
    0x3481: "Nummer nicht vergeben", 0x3490: "Normale Beendigung", 0x3491: "Besetzt",
    0x3492: "Keine Antwort", 0x3493: "Keine Antwort (Rufzeit abgelaufen)", 0x3495: "Anruf abgewiesen",
    0x349F: "Normal, nicht spezifiziert", 0x34A2: "Kein Kanal verfuegbar",
}
# Gruende, bei denen sicher nie eine Verbindung bestand
NOT_CONNECTED_REASONS = {0x3481, 0x3491, 0x3492, 0x3493, 0x3495, 0x34A2}


class FritzFaxError(RuntimeError):
    pass


def reason_text(code: int | None) -> str:
    if not code:
        return "OK"
    return f"0x{code:04X}: {CAPI_REASONS.get(code, 'unbekannter CAPI-Grund')}"


def classify(code: int | None) -> str | None:
    """CAPI-Grund -> FailureKind-Wert (None = Erfolg)."""
    if not code:
        return None
    if code in NOT_CONNECTED_REASONS:
        return FailureKind.not_connected.value
    if 0x3300 <= code <= 0x33FF:
        return FailureKind.after_connect.value
    return FailureKind.unknown.value


# -- SFF ----------------------------------------------------------------------------

def _page_g3_lines(img) -> list[bytes]:
    """1-Bit-Seite (Breite G3_WIDTH) -> MH-kodierte Zeilen, LSB-first, ohne EOL."""
    from PIL import Image, ImageChops
    if img.mode != "1":
        img = img.convert("1", dither=Image.Dither.NONE)
    # libtiff kodiert 0-Bits als Weiss; Pillow legt Weiss als 1 ab -> invertieren,
    # sonst ginge die Seite schwarz mit weisser Schrift raus.
    img = ImageChops.invert(img.convert("L")).convert("1", dither=Image.Dither.NONE)
    buf = io.BytesIO()
    img.save(buf, format="TIFF", compression="group3")
    raw = buf.getvalue()
    tif = Image.open(io.BytesIO(raw))
    offsets = tif.tag_v2[273]
    counts = tif.tag_v2[279]
    if isinstance(offsets, int):
        offsets, counts = (offsets,), (counts,)
    fill_order = tif.tag_v2.get(266, 1)
    bits = []
    for off, cnt in zip(offsets, counts):
        chunk = raw[off:off + cnt]
        if fill_order == 2:
            chunk = bytes(int(f"{b:08b}"[::-1], 2) for b in chunk)
        bits.append("".join(f"{b:08b}" for b in chunk))
    stream = "".join(bits)
    # EOL = genau elf Nullen + 1. NICHT gierig suchen: Codewoerter wie Weiss-11
    # enden mit bis zu drei Nullen, die ein gieriges Muster in die EOL zoege.
    parts = [p for p in re.split(r"0{11}1", stream) if p]
    lines = []
    for p in parts:
        if len(p) % 8:
            p += "0" * (8 - len(p) % 8)
        out = bytearray()
        for i in range(0, len(p), 8):
            byte = 0
            for k, ch in enumerate(p[i:i + 8]):
                if ch == "1":
                    byte |= 1 << k
            out.append(byte)
        lines.append(bytes(out))
    return lines


def _render_pages(pdf_bytes: bytes, resolution: str):
    import pypdfium2 as pdfium
    from PIL import Image
    dpi_y = DPI_Y[resolution]
    doc = pdfium.PdfDocument(pdf_bytes)
    pages = []
    try:
        for i in range(len(doc)):
            page = doc[i]
            _, h_pt = page.get_size()
            img = page.render(scale=DPI_X / 72.0, grayscale=True).to_pil().convert("L")
            img = img.resize((img.width, max(1, round(h_pt / 72.0 * dpi_y))), Image.Resampling.LANCZOS)
            if img.width > G3_WIDTH:
                img = img.resize((G3_WIDTH, round(img.height * G3_WIDTH / img.width)), Image.Resampling.LANCZOS)
            img = img.point(lambda v: 255 if v > THRESHOLD else 0, mode="L")   # Schwellwert statt Dithering
            canvas = Image.new("L", (G3_WIDTH, max(img.height, 1)), 255)
            canvas.paste(img, ((G3_WIDTH - img.width) // 2, 0))
            pages.append(canvas.convert("1", dither=Image.Dither.NONE))
            page.close()
    finally:
        doc.close()
    return pages


def pdf_to_sff(pdf_bytes: bytes, resolution: str = "fine") -> bytes:
    if resolution not in DPI_Y:
        raise FritzFaxError(f"unbekannte Aufloesung {resolution!r}")
    pages = _render_pages(pdf_bytes, resolution)
    if not pages:
        raise FritzFaxError("PDF hat keine Seiten")
    blobs = []
    for img in pages:
        lines = _page_g3_lines(img)
        body = bytearray()
        for ln in lines:
            if len(ln) <= 216:
                body.append(len(ln))
            else:
                body.append(0)
                body += struct.pack("<H", len(ln))
            body += ln
        blobs.append((len(lines), bytes(body)))
    HDR, PH = 20, 18
    offsets, pos = [], HDR
    for _, body in blobs:
        offsets.append(pos)
        pos += PH + len(body)
    vres = 1 if resolution == "fine" else 0          # vertikale Aufloesung im Seitenkopf
    out = bytearray(struct.pack("<4sBBHHHII", b"Sfff", 1, 0, 0, len(blobs), HDR, offsets[-1], pos))
    for i, (n_lines, body) in enumerate(blobs):
        prev = 1 if i == 0 else offsets[i - 1]
        nxt = 1 if i == len(blobs) - 1 else offsets[i + 1]
        out += struct.pack("<BBBBBBHHII", 0xFE, 0x10, vres, 0, 0, 0, G3_WIDTH, n_lines, prev, nxt)
        out += body
    out += bytes([0xFE, 0x00])
    return bytes(out)


def sff_pages(sff: bytes) -> int:
    return struct.unpack("<H", sff[8:10])[0]


def sff_page_ends(sff: bytes) -> list[int]:
    """Byte-Offset des Endes jeder Seite (kumulativ) -- ordnet einen Abbruch bei x %
    nachtraeglich einer Seite zu."""
    n = sff_pages(sff)
    pos = struct.unpack("<H", sff[10:12])[0]
    doc_end = struct.unpack("<I", sff[16:20])[0]
    ends: list[int] = []
    for _ in range(n):
        nxt = struct.unpack("<I", sff[pos + 14:pos + 18])[0]
        if nxt == 1:
            ends.append(doc_end)
            break
        ends.append(nxt)
        pos = nxt
    return ends


# -- Box-Schnittstelle --------------------------------------------------------------

class FritzFax:
    def __init__(self, host: str, user: str, password: str, scheme: str = "http", timeout: int = 30):
        self.base = f"{scheme}://{host}"
        self.user, self.password, self.timeout = user, password, timeout
        self.sid: str | None = None
        self.s = requests.Session()

    def login(self) -> str:
        r = self.s.get(f"{self.base}/login_sid.lua", params={"version": "2"}, timeout=self.timeout)
        r.raise_for_status()
        m = re.search(r"<Challenge>(.*?)</Challenge>", r.text)
        if not m:
            raise FritzFaxError("login_sid.lua: keine Challenge")
        challenge = m.group(1)
        if challenge.startswith("2$"):
            _, it1, salt1, it2, salt2 = challenge.split("$")
            h1 = hashlib.pbkdf2_hmac("sha256", self.password.encode(), bytes.fromhex(salt1), int(it1))
            h2 = hashlib.pbkdf2_hmac("sha256", h1, bytes.fromhex(salt2), int(it2))
            response = f"{salt2}${h2.hex()}"
        else:
            md5 = hashlib.md5(f"{challenge}-{self.password}".encode("utf-16-le")).hexdigest()
            response = f"{challenge}-{md5}"
        r = self.s.post(f"{self.base}/login_sid.lua",
                        data={"username": self.user, "response": response, "version": "2"},
                        timeout=self.timeout)
        r.raise_for_status()
        m = re.search(r"<SID>(.*?)</SID>", r.text)
        sid = m.group(1) if m else ""
        if not sid or set(sid) == {"0"}:
            block = re.search(r"<BlockTime>(\d+)</BlockTime>", r.text)
            raise FritzFaxError(f"Anmeldung als {self.user} abgelehnt"
                                + (f" (BlockTime {block.group(1)} s)" if block else ""))
        self.sid = sid
        return sid

    def logout(self) -> None:
        if self.sid:
            try:
                self.s.get(f"{self.base}/login_sid.lua", params={"logout": "1", "sid": self.sid}, timeout=10)
            except Exception:  # noqa: BLE001
                pass
            self.sid = None

    def status(self) -> dict:
        r = self.s.get(f"{self.base}/fon_devices/fax_send.lua",
                       params={"sid": self.sid, "no_sidrenew": "1", "myXhr": "1",
                               "query": "refresh", "useajax": "1"}, timeout=self.timeout)
        r.raise_for_status()
        try:
            return r.json()
        except json.JSONDecodeError:
            raise FritzFaxError(f"fax_send.lua lieferte kein JSON: {r.text[:200]!r}") from None

    def upload(self, sff: bytes, dest: str, src: str) -> str:
        files = {"sid": (None, self.sid), "NumDest": (None, dest), "NumSrc": (None, src),
                 "FaxUploadFile": (None, base64.b64encode(sff).decode("ascii"))}
        r = self.s.post(f"{self.base}/cgi-bin/firmwarecfg", files=files, timeout=max(self.timeout, 120))
        m = re.search(r'class="page_content">\s*<p>(.*?)</p>', r.text, re.S)
        msg = re.sub(r"<[^>]+>", "", m.group(1)).strip() if m else ""
        if r.status_code != 200 or not msg or "erfolgreich" not in msg.lower():
            raise FritzFaxError(f"firmwarecfg: HTTP {r.status_code}, Meldung: {msg or r.text[:300]!r}")
        return msg


def _phase_for(entry: dict) -> str:
    progress = entry.get("progress") or 0
    if progress > 0:
        return Phase.transmitting.value
    status = entry.get("status")
    if status == 2:
        return Phase.connecting.value
    return Phase.negotiating.value


class FritzTransport(Transport):
    type = "fritzbox"
    supports_abort = False        # Die Box bietet keinen Abbruch (sie legt nach ca. 12 min selbst auf).

    def __init__(self, name: str, host: str, user: str, password: str,
                 idle_max_s: int = 1500, poll_s: float = 2.0, max_s: int = 1800, scheme: str = "http"):
        self.name, self.host, self.user, self.password = name, host, user, password
        self.idle_max_s, self.poll_s, self.max_s, self.scheme = idle_max_s, poll_s, max_s, scheme

    def describe(self) -> str:
        return "FRITZ!Box, Faxfunktion (SFF-Upload)"

    def prepare(self, pdf: bytes, resolution: str) -> Prepared:
        sff = pdf_to_sff(pdf, resolution)
        return Prepared(pages=sff_pages(sff), wire_bytes=len(sff))

    def status(self) -> dict[str, Any]:
        fx = FritzFax(self.host, self.user, self.password, self.scheme, timeout=5)
        try:
            fx.login()
            st = fx.status()
            return {"state": "idle" if st.get("status") in (None, 1) else "busy",
                    "detail": {k: st.get(k) for k in ("status", "status_text", "progress", "reason")}}
        except Exception as e:  # noqa: BLE001
            return {"state": "unreachable", "detail": {"error": str(e)[:200]}}
        finally:
            fx.logout()

    def send(self, pdf: bytes, to: str, from_number: str, *, resolution: str,
             on_phase: PhaseCallback, cancel: threading.Event) -> SendResult:
        try:
            sff = pdf_to_sff(pdf, resolution)
        except FritzFaxError as e:
            raise TransportRejected(str(e)) from e
        pages = sff_pages(sff)
        fx = FritzFax(self.host, self.user, self.password, self.scheme)
        history: list[dict[str, Any]] = []
        try:
            on_phase(Phase.waiting_line, None)
            try:
                fx.login()
                self._wait_idle(fx, cancel)
            except FritzFaxError as e:
                if "abgelehnt" in str(e):
                    raise TransportRejected(str(e)) from e
                raise TransportUnavailable(str(e)) from e
            except requests.RequestException as e:
                raise TransportUnavailable(f"FRITZ!Box nicht erreichbar: {e}") from e
            if cancel.is_set():
                raise TransportCancelled()
            started = time.time()
            try:
                msg = fx.upload(sff, to, from_number)
            except FritzFaxError as e:
                raise TransportRejected(str(e)) from e
            except requests.RequestException as e:
                raise TransportUnavailable(f"FRITZ!Box nicht erreichbar: {e}") from e
            history.append({"t": 0.0, "message": msg})
            on_phase(Phase.connecting, {"message": msg})
            ok, code, completed = self._follow(fx, started, history, on_phase)
        finally:
            fx.logout()
        ended = time.time()
        kind = classify(code) if completed else FailureKind.unknown.value
        ok = ok and completed
        text = "OK" if ok else (reason_text(code) if completed else "Ausgang unklar (Zeitlimit)")
        report = {"target": to, "sender": from_number, "pages": pages, "started": started, "ended": ended,
                  "duration_s": round(ended - started, 1), "ok": ok, "reason_code": code,
                  "reason_text": text, "history": history[-HISTORY_MAX:], "sff_bytes": len(sff),
                  "sff_page_ends": sff_page_ends(sff), "transport": self.describe(),
                  "resolution": resolution}
        return SendResult(ok=ok, kind=None if ok else kind, reason_code=code, reason_text=text, pages=pages,
                          wire_bytes=len(sff), duration_s=round(ended - started, 1), report=report)

    def _wait_idle(self, fx: FritzFax, cancel: threading.Event) -> None:
        """Wartet, bis die Box nicht mehr faxt. Nichts wird gewaehlt, solange gewartet wird
        (zwei gleichzeitige Auftraege wurden frueher von der Box abgewiesen)."""
        t0 = time.time()
        while True:
            st = fx.status()
            if st.get("status") in (None, 1):
                return
            if cancel.is_set():
                raise TransportCancelled()
            if time.time() - t0 >= self.idle_max_s:
                raise TransportUnavailable(f"Box ist nicht in Ruhe: {st}")
            time.sleep(min(10.0, max(self.poll_s, 0.2)))

    def _follow(self, fx: FritzFax, started: float, history: list, on_phase: PhaseCallback):
        """Pollt bis zur Ruhe. Rueckgabe (ok, reason_code, abgeschlossen). Ein Ruhezustand
        direkt nach dem Start zaehlt erst nach 20 s oder nach beobachteter Aktivitaet."""
        t0 = time.time()
        seen_active = False
        last = None
        while time.time() - t0 < self.max_s:
            st = fx.status()
            entry = {"t": round(time.time() - started, 1),
                     **{k: st.get(k) for k in ("status", "status_text", "progress", "reason")}}
            plain = {k: v for k, v in entry.items() if k != "t"}
            if plain != last:
                history.append(entry)
                if st.get("status") not in (None, 1):
                    on_phase(_phase_for(entry), {k: v for k, v in plain.items() if v is not None})
                last = plain
            status = st.get("status")
            if status not in (None, 1):
                seen_active = True
            elif status == 1 and (seen_active or time.time() - t0 > 20):
                reason = st.get("reason")
                return (not reason), (int(reason) if reason else None), True
            time.sleep(self.poll_s)
        return False, None, False
