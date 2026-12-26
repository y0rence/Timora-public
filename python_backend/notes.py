"""
Личные заметки к парам (мини-апп: Профиль → Настройки → «Заметки к парам»)
и заметки старосты для всей группы («Заметки старосты»).

Заметка привязана к одному занятию группы: дата, время начала, предмет и тип занятия.
Видит её только владелец — API отдаёт заметки только по подписанному initData самого
пользователя, других способов их прочитать нет. Текст хранится зашифрованным (AES-GCM,
отдельный ключ, выведенный из USER_DATA_KEY), заметки переезжают при объединении аккаунтов
Telegram и ВК и удаляются вместе с аккаунтом. Без ключа шифрования заметки не сохраняются.
"""

from __future__ import annotations

import base64
import logging
import os
import re
import sqlite3
import time
from datetime import date, timedelta
from typing import Any, Optional

import users
import field_crypto
import sqlite_db

log = logging.getLogger("native-api.notes")

MAX_TEXT = 500
MAX_PER_LESSON = 5
MAX_NOTES = 1000
KEEP_DAYS = 365                          # заметки старше года удаляются сами
KEY_LABEL = b"timora:lesson-notes:v1"
TIME = re.compile(r"^\d{2}:\d{2}$")

_STATE: dict[str, Any] = {"db_path": ""}


class NoteError(Exception):
    """Ошибка, которую можно показать пользователю как есть."""


def configure(db_path: str) -> None:
    _STATE["db_path"] = db_path or ""
    connection = _connection()
    if not connection:
        return
    try:
        connection.executescript(
            """
            CREATE TABLE IF NOT EXISTS lesson_notes(
                id INTEGER PRIMARY KEY AUTOINCREMENT, user_id TEXT NOT NULL,
                institution TEXT NOT NULL, study_group TEXT NOT NULL,
                day TEXT NOT NULL, start TEXT NOT NULL, discipline TEXT NOT NULL,
                lesson_type TEXT NOT NULL DEFAULT '', body TEXT NOT NULL,
                created_at REAL NOT NULL, updated_at REAL NOT NULL);
            CREATE INDEX IF NOT EXISTS idx_lesson_notes_user ON lesson_notes(user_id, institution, study_group, day);
            CREATE TABLE IF NOT EXISTS group_notes(
                id INTEGER PRIMARY KEY AUTOINCREMENT, institution TEXT NOT NULL, study_group TEXT NOT NULL,
                author_id TEXT NOT NULL, author_name TEXT NOT NULL DEFAULT '',
                day TEXT NOT NULL, start TEXT NOT NULL, discipline TEXT NOT NULL,
                lesson_type TEXT NOT NULL DEFAULT '', body TEXT NOT NULL,
                created_at REAL NOT NULL, updated_at REAL NOT NULL);
            CREATE INDEX IF NOT EXISTS idx_group_notes_group ON group_notes(institution, study_group, day);
            """
        )
        connection.commit()
    finally:
        connection.close()


def _connection() -> Optional[sqlite3.Connection]:
    path = _STATE.get("db_path")
    if not path:
        return None
    connection = sqlite_db.connect(path, timeout=10)
    return connection


def _require() -> sqlite3.Connection:
    connection = _connection()
    if not connection:
        raise NoteError("Заметки временно недоступны.")
    return connection


# ── Шифрование ──────────────────────────────────────────────────────────────

def _key() -> bytes:
    key = users.derived_key(KEY_LABEL)
    if not key:
        raise NoteError("Заметки временно недоступны.")
    return key


def _seal(text: str) -> str:
    from cryptography.hazmat.primitives.ciphers.aead import AESGCM

    nonce = os.urandom(12)
    return base64.b64encode(nonce + AESGCM(_key()).encrypt(nonce, text.encode(), None)).decode()


def _open(blob: str) -> str:
    from cryptography.hazmat.primitives.ciphers.aead import AESGCM

    try:
        raw = base64.b64decode(blob)
        return AESGCM(_key()).decrypt(raw[:12], raw[12:], None).decode()
    except NoteError:
        raise
    except Exception:
        return ""                        # ключ сменили — заметку уже не прочитать


# ── Проверки ────────────────────────────────────────────────────────────────

def clean_text(text: str) -> str:
    text = re.sub(r"\r\n?", "\n", str(text or ""))
    text = re.sub(r"[ \t]+\n", "\n", text)
    text = re.sub(r"\n{3,}", "\n\n", text).strip()
    if not text:
        raise NoteError("Заметка пустая — напишите хотя бы пару слов.")
    if len(text) > MAX_TEXT:
        raise NoteError(f"Заметка длиннее {MAX_TEXT} знаков — сократите её.")
    return text


def _lesson(day: str, start: str, name: str, kind: str, institution: str, group: str) -> tuple[str, ...]:
    try:
        day = date.fromisoformat(str(day)).isoformat()
    except ValueError:
        raise NoteError("Не получилось понять дату пары.")
    start, name, kind = str(start or "").strip(), re.sub(r"\s+", " ", str(name or "")).strip(), str(kind or "").strip()
    institution, group = str(institution or "").strip(), str(group or "").strip()
    if not TIME.match(start) or not name or len(name) > 200 or len(kind) > 100:
        raise NoteError("Не получилось понять, к какой паре заметка.")
    if not institution or not group or len(institution) > 40 or len(group) > 60:
        raise NoteError("Сначала выберите группу.")
    return day, start, name, kind, institution, group


def _public(row: sqlite3.Row) -> dict[str, Any]:
    return {"id": row["id"], "date": row["day"], "start": row["start"], "name": row["discipline"],
            "type": row["lesson_type"], "text": _open(row["body"]), "updatedAt": row["updated_at"]}


# ── Чтение и запись ─────────────────────────────────────────────────────────

def list_notes(user_id: str, institution: str, group: str, since: Optional[date] = None) -> list[dict[str, Any]]:
    """Заметки пользователя для его группы — с даты since (по умолчанию за последние 60 дней и дальше)."""
    since = since or date.today() - timedelta(days=60)
    connection = _require()
    try:
        rows = connection.execute(
            "SELECT * FROM lesson_notes WHERE user_id=? AND institution=? AND study_group=? AND day>=? "
            "ORDER BY day, start, id LIMIT ?", (user_id, institution, group, since.isoformat(), MAX_NOTES)).fetchall()
    finally:
        connection.close()
    return [note for note in map(_public, rows) if note["text"]]


def count(user_id: str) -> int:
    """Сколько заметок у пользователя. Едет в сессии мини-аппа, поэтому сбой базы — просто 0."""
    if not user_id:
        return 0
    try:
        connection = _connection()
        if not connection:
            return 0
        try:
            return connection.execute("SELECT COUNT(*) FROM lesson_notes WHERE user_id=?", (user_id,)).fetchone()[0]
        finally:
            connection.close()
    except sqlite3.Error:
        return 0


def save(user_id: str, institution: str, group: str, day: str, start: str, name: str, kind: str, text: str,
         note_id: int = 0) -> dict[str, Any]:
    """Новая заметка или правка своей (правкой её можно и перенести на другую пару)."""
    day, start, name, kind, institution, group = _lesson(day, start, name, kind, institution, group)
    body = _seal(clean_text(text))
    now = time.time()
    connection = _require()
    try:
        connection.execute("BEGIN IMMEDIATE")
        connection.execute("DELETE FROM lesson_notes WHERE user_id=? AND day<?",
                           (user_id, (date.today() - timedelta(days=KEEP_DAYS)).isoformat()))
        same_lesson = connection.execute(
            "SELECT COUNT(*) FROM lesson_notes WHERE user_id=? AND institution=? AND study_group=? AND day=? "
            "AND start=? AND discipline=? AND id!=?", (user_id, institution, group, day, start, name, note_id or 0)).fetchone()[0]
        if same_lesson >= MAX_PER_LESSON:
            raise NoteError(f"К одной паре — не больше {MAX_PER_LESSON} заметок. Допишите в существующую.")
        if note_id:
            cursor = connection.execute(
                "UPDATE lesson_notes SET institution=?, study_group=?, day=?, start=?, discipline=?, lesson_type=?, "
                "body=?, updated_at=? WHERE id=? AND user_id=?",
                (institution, group, day, start, name, kind, body, now, note_id, user_id))
            if not cursor.rowcount:
                raise NoteError("Заметка не найдена — возможно, её уже удалили.")
        else:
            total = connection.execute("SELECT COUNT(*) FROM lesson_notes WHERE user_id=?", (user_id,)).fetchone()[0]
            if total >= MAX_NOTES:
                raise NoteError("Заметок слишком много — удалите старые.")
            note_id = connection.execute(
                "INSERT INTO lesson_notes(user_id, institution, study_group, day, start, discipline, lesson_type, body, "
                "created_at, updated_at) VALUES(?,?,?,?,?,?,?,?,?,?)",
                (user_id, institution, group, day, start, name, kind, body, now, now)).lastrowid
        connection.commit()
        row = connection.execute("SELECT * FROM lesson_notes WHERE id=?", (note_id,)).fetchone()
    finally:
        connection.close()
    return _public(row)


def delete(user_id: str, note_id: int) -> bool:
    connection = _require()
    try:
        deleted = connection.execute("DELETE FROM lesson_notes WHERE id=? AND user_id=?", (note_id, user_id)).rowcount
        connection.commit()
        return bool(deleted)
    finally:
        connection.close()


# ── Заметки старосты для группы ─────────────────────────────────────────────
#
# Пишут староста и заместители, видят подтверждённые студенты этой группы (проверка
# прав — в mini_app). Текст так же зашифрован. Любой староста группы может поправить
# или удалить заметку группы — например, после смены старосты.

MAX_GROUP_NOTES = 500


def _public_group(row: sqlite3.Row) -> dict[str, Any]:
    return {"id": row["id"], "date": row["day"], "start": row["start"], "name": row["discipline"],
            "type": row["lesson_type"], "text": _open(row["body"]), "updatedAt": row["updated_at"],
            "shared": True, "author": row["author_name"]}


def list_group_notes(institution: str, group: str, since: Optional[date] = None) -> list[dict[str, Any]]:
    since = since or date.today() - timedelta(days=60)
    connection = _require()
    try:
        rows = connection.execute(
            "SELECT * FROM group_notes WHERE institution=? AND study_group=? AND day>=? ORDER BY day, start, id LIMIT ?",
            (institution, group, since.isoformat(), MAX_GROUP_NOTES)).fetchall()
    finally:
        connection.close()
    return [note for note in map(_public_group, rows) if note["text"]]


def save_group_note(author_id: str, author_name: str, institution: str, group: str, day: str, start: str,
                    name: str, kind: str, text: str, note_id: int = 0) -> dict[str, Any]:
    day, start, name, kind, institution, group = _lesson(day, start, name, kind, institution, group)
    body = _seal(clean_text(text))
    now = time.time()
    connection = _require()
    try:
        connection.execute("BEGIN IMMEDIATE")
        connection.execute("DELETE FROM group_notes WHERE institution=? AND study_group=? AND day<?",
                           (institution, group, (date.today() - timedelta(days=KEEP_DAYS)).isoformat()))
        same_lesson = connection.execute(
            "SELECT COUNT(*) FROM group_notes WHERE institution=? AND study_group=? AND day=? AND start=? "
            "AND discipline=? AND id!=?", (institution, group, day, start, name, note_id or 0)).fetchone()[0]
        if same_lesson >= MAX_PER_LESSON:
            raise NoteError(f"К одной паре — не больше {MAX_PER_LESSON} заметок. Допишите в существующую.")
        if note_id:
            cursor = connection.execute(
                "UPDATE group_notes SET day=?, start=?, discipline=?, lesson_type=?, body=?, author_id=?, "
                "author_name=?, updated_at=? WHERE id=? AND institution=? AND study_group=?",
                (day, start, name, kind, body, author_id, field_crypto.seal(author_name[:80]), now, note_id,
                 institution, group))
            if not cursor.rowcount:
                raise NoteError("Заметка не найдена — возможно, её уже удалили.")
        else:
            total = connection.execute("SELECT COUNT(*) FROM group_notes WHERE institution=? AND study_group=?",
                                       (institution, group)).fetchone()[0]
            if total >= MAX_GROUP_NOTES:
                raise NoteError("Заметок группы слишком много — удалите старые.")
            note_id = connection.execute(
                "INSERT INTO group_notes(institution, study_group, author_id, author_name, day, start, discipline, "
                "lesson_type, body, created_at, updated_at) VALUES(?,?,?,?,?,?,?,?,?,?,?)",
                (institution, group, author_id, field_crypto.seal(author_name[:80]), day, start, name, kind, body,
                 now, now)).lastrowid
        connection.commit()
        row = connection.execute("SELECT * FROM group_notes WHERE id=?", (note_id,)).fetchone()
    finally:
        connection.close()
    return _public_group(row)


def delete_group_note(institution: str, group: str, note_id: int) -> bool:
    connection = _require()
    try:
        deleted = connection.execute("DELETE FROM group_notes WHERE id=? AND institution=? AND study_group=?",
                                     (note_id, institution, group)).rowcount
        connection.commit()
        return bool(deleted)
    finally:
        connection.close()
