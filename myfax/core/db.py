"""SQLite-Persistenz (eine Datei im Datenverzeichnis, WAL)."""
from __future__ import annotations

import json
import sqlite3
import threading
from pathlib import Path
from typing import Any

SCHEMA = """
CREATE TABLE IF NOT EXISTS jobs(
  id TEXT PRIMARY KEY, created REAL NOT NULL, updated REAL NOT NULL,
  state TEXT NOT NULL, phase TEXT, to_number TEXT NOT NULL, profile TEXT NOT NULL,
  title TEXT NOT NULL DEFAULT '', transport TEXT, attempt INTEGER NOT NULL DEFAULT 0,
  unavail INTEGER NOT NULL DEFAULT 0, pages INTEGER, priority INTEGER NOT NULL DEFAULT 0,
  send_at REAL, not_after REAL, next_try REAL, failure_kind TEXT, error TEXT,
  spec TEXT NOT NULL, result TEXT, idem_key TEXT UNIQUE);
CREATE INDEX IF NOT EXISTS jobs_state ON jobs(state, send_at);
CREATE TABLE IF NOT EXISTS events(
  id INTEGER PRIMARY KEY AUTOINCREMENT, ts REAL NOT NULL, job_id TEXT,
  kind TEXT NOT NULL, data TEXT NOT NULL DEFAULT '{}');
CREATE INDEX IF NOT EXISTS events_job ON events(job_id);
CREATE TABLE IF NOT EXISTS received(
  id TEXT PRIMARY KEY, ts REAL NOT NULL, from_number TEXT, pages INTEGER,
  path TEXT NOT NULL, sha256 TEXT, source TEXT, meta TEXT NOT NULL DEFAULT '{}',
  ack INTEGER NOT NULL DEFAULT 0, dedupe_key TEXT);
CREATE TABLE IF NOT EXISTS kv(key TEXT PRIMARY KEY, value TEXT NOT NULL);
"""


class Database:
    def __init__(self, path: str | Path):
        self.path = str(path)
        self._lock = threading.RLock()
        self._con = sqlite3.connect(self.path, check_same_thread=False, isolation_level=None)
        self._con.row_factory = sqlite3.Row
        self._con.execute("PRAGMA journal_mode=WAL")
        self._con.execute("PRAGMA foreign_keys=ON")
        self._con.executescript(SCHEMA)
        cols = [r["name"] for r in self._con.execute("PRAGMA table_info(received)").fetchall()]
        if "dedupe_key" not in cols:                       # Dateien aus aelteren Staenden
            self._con.execute("ALTER TABLE received ADD COLUMN dedupe_key TEXT")
        self._con.execute("CREATE UNIQUE INDEX IF NOT EXISTS received_dedupe ON received(dedupe_key)")

    def q(self, sql: str, params: tuple | list = ()) -> list[dict[str, Any]]:
        with self._lock:
            return [dict(r) for r in self._con.execute(sql, params).fetchall()]

    def one(self, sql: str, params: tuple | list = ()) -> dict[str, Any] | None:
        rows = self.q(sql, params)
        return rows[0] if rows else None

    def x(self, sql: str, params: tuple | list = ()) -> sqlite3.Cursor:
        with self._lock:
            return self._con.execute(sql, params)

    # kleine Key-Value-Ablage (Stammdaten)
    def kv_get(self, key: str) -> Any | None:
        r = self.one("SELECT value FROM kv WHERE key=?", (key,))
        return json.loads(r["value"]) if r else None

    def kv_set(self, key: str, value: Any) -> None:
        self.x("INSERT INTO kv(key,value) VALUES(?,?) ON CONFLICT(key) DO UPDATE SET value=excluded.value",
               (key, json.dumps(value)))

    def kv_keys(self, prefix: str) -> list[str]:
        return [r["key"] for r in self.q("SELECT key FROM kv WHERE key LIKE ? ORDER BY key", (prefix + "%",))]

    def close(self) -> None:
        with self._lock:
            self._con.close()
