from __future__ import annotations

import pytest

from myfax.core.config import Settings, TransportCfg
from myfax.core.db import Database
from myfax.core.models import JobSpec, Profile
from myfax.core.service import FaxService
from myfax.render import convert
from myfax.transports.mock import MockTransport


class Clock:
    def __init__(self, now: float = 1_800_000_000.0):
        self.now = now

    def __call__(self) -> float:
        return self.now

    def advance(self, s: float) -> None:
        self.now += s


def pdf_text(text: str = "Testseite") -> bytes:
    return convert.text_to_pdf(text)


def pdf_pages_n(n: int) -> bytes:
    return convert.text_to_pdf("\n".join(f"Zeile {i}" for i in range(n * 60)))


@pytest.fixture
def clock():
    return Clock()


@pytest.fixture
def settings(tmp_path):
    return Settings(data_dir=tmp_path / "data", token="geheim",
                    transports=[TransportCfg(name="mock", type="mock")], default_transport="mock",
                    unavailable_giveup_s=300)


@pytest.fixture
def make_service(settings, clock):
    made = []

    def _make(outcomes=None, **over):
        s = settings.model_copy(update=over)
        db = Database(s.data_dir.parent / f"t{len(made)}.db")
        mock = MockTransport("mock", outcomes=outcomes, step_delay_s=0.0)
        svc = FaxService(s, db, {"mock": mock}, clock=clock)
        svc.set_profile(Profile(name="default", number="0401234567", display_name="Muster GmbH",
                                address_lines=["Muster GmbH", "Musterweg 1", "20095 Hamburg"],
                                timezone="Europe/Berlin"))
        made.append(svc)
        return svc, mock

    return _make


def spec(**kw) -> JobSpec:
    kw.setdefault("to", "040 987654")
    return JobSpec(**kw)


def run_one(svc, tname="mock"):
    """Einen faelligen Auftrag claimen und ausfuehren (deterministisch, ohne Thread)."""
    jid = svc.claim_next(tname)
    return svc.execute(jid) if jid else None
