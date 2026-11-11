from __future__ import annotations

from ..core.config import Settings
from .base import Transport
from .fritzbox import FritzTransport
from .mock import MockTransport


def build_transports(settings: Settings) -> dict[str, Transport]:
    out: dict[str, Transport] = {}
    for c in settings.transports:
        if c.type == "fritzbox":
            out[c.name] = FritzTransport(c.name, c.host, c.user, c.password, **c.options)
        elif c.type == "mock":
            out[c.name] = MockTransport(c.name, **c.options)
        else:  # pragma: no cover - durch Literal im Schema abgesichert
            raise ValueError(f"unbekannter Transporttyp {c.type!r}")
    return out
