"""Друзья (27.10.2026): видеть, какая пара сейчас у друга, и открыть его расписание.

Добавить друга можно по его ID Timora (короткий номер из профиля). Уходит запрос — и только когда друг его примет,
обоим видны имя, фото, вуз и группа друг друга. Без согласия нельзя: ID идут подряд (1001, 1002…), и по ним можно
было бы перебрать имена и группы всех студентов. Кто прислал запрос, получатель видит сразу (отправитель сам
решил представиться); получателя до ответа отправитель знает только по номеру.

Друзей, добавленных вручную (имя + вуз + группа), сервер не знает — они хранятся в приложении.

Таблица friend_links(requester, target, status, created_at, updated_at): pending — запрос requester → target,
accepted — дружба, видна обоим. Удаляется вместе с аккаунтом и переезжает при слиянии записей (users.py).
"""
from __future__ import annotations

import logging
import sqlite3
import time
from typing import Any, Optional

import profile_sync
import roles
import users

log = logging.getLogger("timora.friends")

DB_PATH = ""
MAX_FRIENDS = 200
MAX_PENDING = 30


class FriendError(Exception):
    """Понятная человеку причина отказа."""


def configure(db_path: str) -> None:
    global DB_PATH
    DB_PATH = db_path
    _ensure_schema()


def _connection() -> Optional[sqlite3.Connection]:
    if not DB_PATH:
        return None
    connection = sqlite3.connect(DB_PATH, timeout=10)
    connection.row_factory = sqlite3.Row
    return connection


def _require() -> sqlite3.Connection:
    connection = _connection()
    if not connection:
        raise FriendError("База недоступна, попробуйте позже.")
    return connection


def _ensure_schema() -> None:
    connection = _connection()
    if not connection:
        return
    try:
        connection.execute("""
            CREATE TABLE IF NOT EXISTS friend_links (
                requester  TEXT NOT NULL,
                target     TEXT NOT NULL,
                status     TEXT NOT NULL DEFAULT 'pending',
                created_at REAL NOT NULL,
                updated_at REAL NOT NULL,
                PRIMARY KEY (requester, target)
            )""")
        connection.execute("CREATE INDEX IF NOT EXISTS friend_links_target ON friend_links(target)")
        connection.commit()
    finally:
        connection.close()


def _user_by_number(connection: sqlite3.Connection, number: int) -> Optional[str]:
    row = connection.execute("SELECT user_id FROM user_numbers WHERE no=?", (number,)).fetchone()
    return row["user_id"] if row else None


def _link(connection: sqlite3.Connection, a: str, b: str) -> Optional[sqlite3.Row]:
    """Связь в любую сторону."""
    return connection.execute(
        "SELECT * FROM friend_links WHERE (requester=? AND target=?) OR (requester=? AND target=?)",
        (a, b, b, a)).fetchone()


def _card(user_id: str, full: bool) -> dict[str, Any]:
    """Карточка человека: номер и имя; full — ещё вуз, группа и версия фото (только для друзей)."""
    profile = users.profile_by_id(user_id) or {}
    card: dict[str, Any] = {
        "number": roles.number_for(user_id),
        "firstName": profile.get("firstName") or "",
        "lastName": profile.get("lastName") or "",
    }
    if full:
        extras = profile_sync.public(user_id)
        card.update({
            "group": profile.get("group") or "",
            "institution": extras.get("institution") or "",
            "avatarVersion": int((extras.get("avatar") or {}).get("version") or 0),
        })
    return card


def request(user_id: str, number: int) -> dict[str, Any]:
    """Запрос в друзья по ID. Встречный запрос уже есть — сразу дружба."""
    connection = _require()
    try:
        # Проверка и вставка — одна транзакция записи (как в email_bind): иначе два одновременных
        # запроса одной пары (двойное нажатие, два устройства, ретрай по таймауту) оба проходят
        # SELECT до коммита первого, и второй падает на UNIQUE-ограничении — маршрут отвечает 500.
        connection.execute("BEGIN IMMEDIATE")
        target = _user_by_number(connection, int(number))
        if not target:
            raise FriendError("Такого ID в Timora нет. Он есть в профиле друга, под именем.")
        if target == user_id:
            raise FriendError("Это ваш собственный ID.")
        existing = _link(connection, user_id, target)
        now = time.time()
        if existing and existing["status"] == "accepted":
            connection.rollback()
            return {"status": "already"}
        if existing and existing["requester"] == target:
            connection.execute("UPDATE friend_links SET status='accepted', updated_at=? WHERE requester=? AND target=?",
                               (now, target, user_id))
            connection.commit()
            return {"status": "accepted"}
        if existing:
            connection.rollback()
            return {"status": "sent"}
        friends = connection.execute(
            "SELECT COUNT(*) FROM friend_links WHERE status='accepted' AND (requester=? OR target=?)",
            (user_id, user_id)).fetchone()[0]
        if friends >= MAX_FRIENDS:
            raise FriendError(f"Друзей может быть не больше {MAX_FRIENDS}.")
        pending = connection.execute(
            "SELECT COUNT(*) FROM friend_links WHERE status='pending' AND requester=?", (user_id,)).fetchone()[0]
        if pending >= MAX_PENDING:
            raise FriendError("Слишком много неотвеченных запросов — дождитесь ответов.")
        try:
            connection.execute("INSERT INTO friend_links(requester, target, status, created_at, updated_at) "
                               "VALUES(?, ?, 'pending', ?, ?)", (user_id, target, now, now))
        except sqlite3.IntegrityError:
            # Запрос уже стоит — успел параллельный дубликат: это не ошибка, а честный ответ.
            connection.rollback()
            existing = _link(connection, user_id, target)
            if existing and existing["status"] == "accepted":
                return {"status": "already"}
            return {"status": "sent"}
        connection.commit()
        return {"status": "sent", "target": target}
    finally:
        connection.close()


def answer(user_id: str, number: int, accept: bool) -> dict[str, Any]:
    """Ответ на запрос: принять — дружба, отклонить — запрос исчезает (отправитель увидит только «ждёт»)."""
    connection = _require()
    try:
        requester = _user_by_number(connection, int(number))
        row = connection.execute("SELECT status FROM friend_links WHERE requester=? AND target=?",
                                 (requester or "", user_id)).fetchone()
        if not requester or not row or row["status"] != "pending":
            raise FriendError("Запрос не найден — возможно, его уже отменили.")
        if accept:
            connection.execute("UPDATE friend_links SET status='accepted', updated_at=? WHERE requester=? AND target=?",
                               (time.time(), requester, user_id))
        else:
            connection.execute("DELETE FROM friend_links WHERE requester=? AND target=?", (requester, user_id))
        connection.commit()
        return {"ok": True, "status": "accepted" if accept else "declined"}
    finally:
        connection.close()


def remove(user_id: str, number: int) -> dict[str, Any]:
    """Убрать из друзей или отменить свой запрос — связь исчезает у обоих."""
    connection = _require()
    try:
        other = _user_by_number(connection, int(number))
        if other:
            connection.execute("DELETE FROM friend_links WHERE (requester=? AND target=?) OR (requester=? AND target=?)",
                               (user_id, other, other, user_id))
            connection.commit()
        return {"ok": True}
    finally:
        connection.close()


def list_for(user_id: str) -> dict[str, Any]:
    """Друзья (с вузом, группой и фото), входящие запросы (кто зовёт) и свои неотвеченные (только номер)."""
    connection = _require()
    try:
        rows = connection.execute(
            "SELECT * FROM friend_links WHERE requester=? OR target=? ORDER BY updated_at DESC",
            (user_id, user_id)).fetchall()
    finally:
        connection.close()
    friends, incoming, outgoing = [], [], []
    for row in rows:
        other = row["target"] if row["requester"] == user_id else row["requester"]
        try:
            if row["status"] == "accepted":
                friends.append(_card(other, full=True))
            elif row["target"] == user_id:
                incoming.append(_card(other, full=False))
            else:
                outgoing.append({"number": roles.number_for(other)})
        except Exception as error:  # noqa: BLE001 — одна битая запись не должна прятать весь список
            log.warning("friends: card failed: %r", type(error).__name__)
    return {"friends": friends, "incoming": incoming, "outgoing": outgoing, "number": roles.number_for(user_id)}


def avatar(user_id: str, number: int) -> Optional[dict[str, Any]]:
    """Фото друга — только если дружба принята."""
    connection = _require()
    try:
        other = _user_by_number(connection, int(number))
        link = _link(connection, user_id, other) if other else None
    finally:
        connection.close()
    if not other or not link or link["status"] != "accepted":
        raise FriendError("Фото видно только друзьям.")
    return profile_sync.avatar_payload(other)

