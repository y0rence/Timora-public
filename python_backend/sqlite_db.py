"""
Единая точка подключения к SQLite.

Каждое соединение:
  • расшифровывает ПДн при чтении (field_crypto.row_factory / tuple_factory);
  • включает secure_delete — удалённые и перезаписанные значения затираются нулями,
    а не остаются в свободных страницах файла базы;
  • выключает trusted_schema — SQL-функции из схемы базы не исполняются с правами приложения;
  • ограничивает размер WAL после checkpoint, чтобы старые страницы не копились в -wal файле.

Все запросы — только с параметрами (?, :name). Имена таблиц и столбцов в f-строках допустимы
лишь из констант кода — см. ident().
"""

from __future__ import annotations

import re
import sqlite3
from typing import Iterable

import field_crypto

_IDENT = re.compile(r"^[A-Za-z_][A-Za-z0-9_]{0,63}$")


def connect(path: str, timeout: float = 10, row: bool = True) -> sqlite3.Connection:
    connection = sqlite3.connect(path, timeout=timeout)
    try:
        connection.execute("PRAGMA secure_delete=ON")
        connection.execute("PRAGMA trusted_schema=OFF")
        connection.execute("PRAGMA journal_size_limit=4194304")
        connection.row_factory = field_crypto.row_factory if row else field_crypto.tuple_factory
    except BaseException:
        connection.close()
        raise
    return connection


def ident(name: str, allowed: Iterable[str]) -> str:
    """Имя столбца/таблицы для f-строки SQL: только из белого списка и только [A-Za-z0-9_]."""
    if name not in set(allowed) or not _IDENT.match(name):
        raise ValueError(f"недопустимое имя в SQL: {name!r}")
    return name


def encrypt_existing(path: str) -> dict:
    """Шифрует оставшиеся открытыми ПДн и вычищает их следы из файла базы.

    Идемпотентно: второй запуск ничего не меняет. После изменений — VACUUM (свободные страницы
    со старыми значениями уходят из файла) и checkpoint(TRUNCATE) — WAL обнуляется.
    Возвращает только счётчики по столбцам — без значений.
    """
    import logging

    log = logging.getLogger("native-api.crypto")
    report: dict = {"encrypted": {}, "left": {}, "vacuum": False}
    if not path or not field_crypto.enabled():
        return report
    connection = connect(path, timeout=30, row=False)
    try:
        connection.execute("BEGIN IMMEDIATE")
        report["encrypted"] = field_crypto.migrate(connection)
        connection.commit()
        pending = connection.execute(
            "SELECT value FROM settings WHERE key='pii_vacuum_pending'").fetchone() if _has_table(connection, "settings") else None
        if report["encrypted"] or pending:
            _flag(connection, "1")
            try:
                connection.execute("VACUUM")
                connection.execute("PRAGMA wal_checkpoint(TRUNCATE)")
                _flag(connection, None)
                report["vacuum"] = True
            except sqlite3.Error as error:       # база занята — повторим при следующем запуске
                log.warning("crypto: VACUUM отложен: %r", error)
        report["left"] = field_crypto.plaintext_left(connection)
    finally:
        connection.close()
    if report["encrypted"]:
        log.info("crypto: зашифровано значений: %s", report["encrypted"])
    if report["left"]:
        log.error("crypto: остались открытыми: %s", report["left"])
    return report


def _has_table(connection: sqlite3.Connection, name: str) -> bool:
    return bool(connection.execute("SELECT 1 FROM sqlite_master WHERE type='table' AND name=?", (name,)).fetchone())


def _flag(connection: sqlite3.Connection, value) -> None:
    if not _has_table(connection, "settings"):
        return
    if value is None:
        connection.execute("DELETE FROM settings WHERE key='pii_vacuum_pending'")
    else:
        connection.execute("INSERT INTO settings(key, value) VALUES('pii_vacuum_pending', ?) "
                           "ON CONFLICT(key) DO UPDATE SET value=excluded.value", (value,))
    connection.commit()
