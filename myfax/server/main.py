"""faxd: Serverstart."""
from __future__ import annotations

import logging
import secrets
import sys
from pathlib import Path

import click
import uvicorn

from ..core.config import load_settings
from ..core.db import Database
from ..core.service import FaxService
from ..core.worker import Worker
from ..receive.runner import InboxManager
from ..transports import build_transports
from .app import create_app

CONFIG_TEMPLATE = """# MyFax-Server -- Konfiguration
data_dir: {data_dir}
host: 127.0.0.1          # im Container 0.0.0.0 (MYFAX_HOST)
port: 8765
token: "{token}"         # oder: "file:/run/secrets/myfax_token"
timezone: Europe/Berlin
transports:
  - name: fritzbox
    type: fritzbox
    host: 192.168.178.1      # Adresse der Box
    user: ""
    password: "file:/run/secrets/fritz_password"
default_transport: fritzbox
profiles:
  - name: default
    number: ""               # eigene Faxnummer (Pflicht fuer den Versand)
    display_name: ""
    address_lines: []
hooks:
  allow_cmd: false           # Kommando-Hooks fuehren Programme auf dem Server aus
# Faxeingang der Box per SMB (Box: Heimnetz > USB/Speicher > NAS-Funktion aktivieren; der Benutzer
# braucht NAS-Zugriff). Standard: Faxe bleiben auf der Box liegen (delete_source: false).
# receive:
#   - name: fritz-inbox
#     transport: fritzbox       # erbt host/user/password
#     share: "<Boxname>"        # Freigabe heisst wie die Box
#     folder: FRITZ/faxbox
#     delete_source: false
"""


@click.group()
def cli() -> None:
    """MyFax-Server."""


@cli.command()
@click.option("--config", "config", type=click.Path(), default=None, help="config.yaml (oder MYFAX_CONFIG)")
@click.option("--host", default=None)
@click.option("--port", type=int, default=None)
@click.option("--log-level", default="info")
def run(config: str | None, host: str | None, port: int | None, log_level: str) -> None:
    """Server starten."""
    logging.basicConfig(level=log_level.upper(), format="%(asctime)s %(levelname)s %(name)s: %(message)s")
    settings = load_settings(config)
    if not settings.token and not settings.insecure_no_auth:
        click.echo("Kein Token konfiguriert (MYFAX_TOKEN oder token: in der config.yaml). "
                   "Zum Ausprobieren ohne Anmeldung: MYFAX_INSECURE_NO_AUTH=1", err=True)
        sys.exit(2)
    settings.data_dir = Path(settings.data_dir)
    settings.data_dir.mkdir(parents=True, exist_ok=True)
    db = Database(settings.data_dir / "myfax.db")
    service = FaxService(settings, db, build_transports(settings))
    worker = Worker(service)
    worker.start()
    inboxes = InboxManager()
    inboxes.start(service, settings)
    app = create_app(service, settings)
    try:
        uvicorn.run(app, host=host or settings.host, port=port or settings.port, log_level=log_level)
    finally:
        inboxes.stop()
        worker.stop()


@cli.command()
@click.argument("directory", type=click.Path(), default="./myfax-data")
def init(directory: str) -> None:
    """Datenverzeichnis und eine config.yaml mit zufaelligem Token anlegen."""
    d = Path(directory)
    d.mkdir(parents=True, exist_ok=True)
    cfg = d / "config.yaml"
    if cfg.exists():
        click.echo(f"{cfg} existiert bereits -- nichts geaendert.", err=True)
        sys.exit(1)
    token = secrets.token_urlsafe(32)
    cfg.write_text(CONFIG_TEMPLATE.format(data_dir=d.resolve() / "data", token=token))
    cfg.chmod(0o600)
    click.echo(f"{cfg} angelegt (Rechte 600). Token fuer die Clients: {token}")


def main() -> None:
    cli()


if __name__ == "__main__":
    main()
