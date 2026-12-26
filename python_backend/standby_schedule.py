"""Public timetable replicated to Novosibirsk. No account data or writable API."""
from __future__ import annotations

import argparse
import json
import os
import sqlite3
from contextlib import closing
from functools import lru_cache
from pathlib import Path
from tempfile import NamedTemporaryFile
from zipfile import ZIP_DEFLATED, ZipFile


def export(database: Path, data: Path, destination: Path) -> None:
    with closing(sqlite3.connect(database.resolve().as_uri() + "?mode=ro", uri=True)) as db:
        official = dict(db.execute("SELECT key, value FROM settings WHERE key IN (?, ?)",
                                   ("sibsutis_plan_schedule", "sibsutis_exam_schedule")))
    with NamedTemporaryFile(dir=destination.parent, prefix=".schedule-", delete=False) as tmp:
        path = Path(tmp.name)
    try:
        with ZipFile(path, "w", ZIP_DEFLATED) as archive:
            archive.writestr("sibsutis.json", json.dumps(official, ensure_ascii=False).encode())
            for snapshot in sorted(data.glob("*_snapshot.json")):
                archive.write(snapshot, snapshot.name)
        os.chmod(path, 0o644)
        os.replace(path, destination)
    finally:
        path.unlink(missing_ok=True)


@lru_cache(maxsize=6)
def _load(path: Path, version: int, name: str) -> dict:
    with ZipFile(path) as archive:
        try:
            return json.loads(archive.read(name))
        except KeyError:
            return {}


def read(path: Path, name: str) -> dict:
    return _load(path, path.stat().st_mtime_ns, name)


if __name__ == "__main__":
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument("database", type=Path)
    parser.add_argument("data", type=Path)
    parser.add_argument("destination", type=Path)
    args = parser.parse_args()
    export(args.database, args.data, args.destination)
