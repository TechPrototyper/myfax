from __future__ import annotations

import struct

from myfax.core.models import FailureKind
from myfax.transports import fritzbox as fb

from .conftest import pdf_pages_n, pdf_text


def test_sff_structure_two_pages():
    sff = fb.pdf_to_sff(pdf_pages_n(2), "fine")
    assert sff[:4] == b"Sfff"
    n = fb.sff_pages(sff)
    assert n >= 2
    ends = fb.sff_page_ends(sff)
    assert len(ends) == n and ends == sorted(ends)
    assert ends[-1] == len(sff) - 2                 # danach nur noch der Dokument-Abschluss FE 00
    assert sff[-2:] == bytes([0xFE, 0x00])


def test_sff_resolution_flag_and_size():
    pdf = pdf_text("Aufloesung")
    fine, std = fb.pdf_to_sff(pdf, "fine"), fb.pdf_to_sff(pdf, "standard")
    assert fine[20 + 2] == 1 and std[20 + 2] == 0     # vertikale Aufloesung im ersten Seitenkopf
    assert len(std) < len(fine)
    assert struct.unpack("<H", std[20 + 6:20 + 8])[0] == fb.G3_WIDTH


def test_unknown_resolution_rejected():
    import pytest
    with pytest.raises(fb.FritzFaxError):
        fb.pdf_to_sff(pdf_text(), "ultra")


def test_classification():
    assert fb.classify(0) is None and fb.classify(None) is None
    assert fb.classify(0x3491) == FailureKind.not_connected          # besetzt
    assert fb.classify(0x3492) == FailureKind.not_connected          # keine Antwort
    assert fb.classify(13057) == FailureKind.after_connect          # 0x3301 Protokollfehler
    assert fb.classify(13077) == FailureKind.after_connect          # 0x3315
    assert fb.classify(0x9999) == FailureKind.unknown
    assert "Besetzt" in fb.reason_text(0x3491)


def test_phase_mapping():
    assert fb._phase_for({"status": 2, "progress": 0}) == "connecting"
    assert fb._phase_for({"status": 3, "progress": 0}) == "negotiating"
    assert fb._phase_for({"status": 3, "progress": 12}) == "transmitting"
