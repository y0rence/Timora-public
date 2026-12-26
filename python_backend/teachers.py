"""Преподаватели в учёте посещаемости: проверка через ЭИОС и приглашение старостой.

Правила (как решено с владельцем):
  • Преподавателем считается тот, кто вошёл в ЭИОС почтой @sibsutis.ru и чьё ФИО есть в открытом
    списке сотрудников сайта. Почту на сайте для проверки не используем: она там закрыта большинством
    профилей. Вход в ЭИОС с этой почтой и паролем доказывает, что аккаунт её владельца.
  • Староста группы добавляет преподавателя в предмет: ФИО из списка сотрудников и почта @sibsutis.ru.
    Если ФИО в списке нет — преподавателя не добавляем.
  • Приглашение доходит, когда преподаватель войдёт в ЭИОС. Принял — получает доступ ТОЛЬКО к этому
    предмету этой группы: редактирование и экспорт, как у старосты в своём предмете.
  • Красная галочка появляется сразу после проверки входом в ЭИОС.
"""
from __future__ import annotations

import re
import sqlite3
import time
from typing import Any, Awaitable, Callable, Optional

import sqlite_db

DIRECTORY_URL = "https://sibsutis.ru/students/info/studpoisk/preppoisk/?current_view=table&SHOWALL_1=1"
DOMAIN = "@sibsutis.ru"
INSTITUTION = "sibsutis"
DIRECTORY_TTL = 24 * 3600
_STATE: dict[str, Any] = {"db_path": "", "directory": None, "directory_at": 0.0}
_NAME = re.compile(r"itemprop=['\"]fio['\"][^>]*>([^<]+)<")


class TeacherError(ValueError):
    pass


def _readonly(default):
    """Чтение не должно ронять экран, если база недоступна: показываем пустое состояние."""
    def wrap(func):
        def inner(*args, **kwargs):
            try:
                return func(*args, **kwargs)
            except sqlite3.Error:
                return default
        inner.__name__ = func.__name__
        return inner
    return wrap


def configure(db_path: str) -> None:
    _STATE["db_path"] = db_path or ""
    connection = _connection()
    if not connection:
        return
    try:
        connection.executescript(
            "CREATE TABLE IF NOT EXISTS teacher_verified(user_id TEXT PRIMARY KEY, email TEXT NOT NULL, "
            "fio TEXT NOT NULL, verified_at REAL NOT NULL);"
            "CREATE TABLE IF NOT EXISTS teacher_invites(id INTEGER PRIMARY KEY AUTOINCREMENT, "
            "institution TEXT NOT NULL, study_group TEXT NOT NULL, discipline TEXT NOT NULL, fio TEXT NOT NULL, "
            "email TEXT NOT NULL, invited_by TEXT NOT NULL, status TEXT NOT NULL DEFAULT 'pending', "
            "teacher_user_id TEXT NOT NULL DEFAULT '', created_at REAL NOT NULL, decided_at REAL NOT NULL DEFAULT 0);"
            "CREATE TABLE IF NOT EXISTS teacher_access(user_id TEXT NOT NULL, institution TEXT NOT NULL, "
            "study_group TEXT NOT NULL, discipline TEXT NOT NULL, granted_by TEXT NOT NULL, granted_at REAL NOT NULL, "
            "PRIMARY KEY(user_id, institution, study_group, discipline));")
        connection.commit()
    finally:
        connection.close()


def _connection() -> Optional[sqlite3.Connection]:
    path = _STATE.get("db_path") or ""
    return sqlite_db.connect(path, timeout=10) if path else None


def _norm(name: str) -> str:
    return re.sub(r"\s+", " ", (name or "").replace("ё", "е").replace("Ё", "Е")).strip().lower()


def same_person(account_name: str, claimed: str) -> bool:
    """Названное ФИО — то же имя, что записано у аккаунта ЭИОС (порядок слов не важен)."""
    claimed_words = sorted(_norm(claimed).split())
    return bool(claimed_words) and sorted(_norm(account_name).split()) == claimed_words


def normalize_email(email: str) -> str:
    value = (email or "").strip().lower()
    if not re.fullmatch(r"[a-z0-9._+-]+" + re.escape(DOMAIN), value):
        raise TeacherError("Нужна почта в домене @sibsutis.ru — по ней преподаватель входит в ЭИОС.")
    return value


def parse_directory(html_text: str) -> set[str]:
    """Страница сотрудников → множество нормализованных ФИО."""
    return {_norm(name) for name in _NAME.findall(html_text or "") if _norm(name)}


async def directory(fetch: Callable[[str], Awaitable[str]]) -> set[str]:
    """Список сотрудников, кешируется на сутки. Ошибка сайта — исключение, а не пустой список."""
    now = time.time()
    if _STATE["directory"] is not None and now - _STATE["directory_at"] < DIRECTORY_TTL:
        return _STATE["directory"]
    names = parse_directory(await fetch(DIRECTORY_URL))
    if len(names) < 50:
        raise TeacherError("Список сотрудников сейчас не загружается. Попробуйте позже.")
    _STATE["directory"], _STATE["directory_at"] = names, now
    return names


def _check_fio(fio: str, names: set[str]) -> None:
    if _norm(fio) not in names:
        raise TeacherError("Такого сотрудника нет в открытом списке СибГУТИ. Преподавателя не добавляем.")


async def verify_by_eios(user_id: str, email: str, fio: str, fetch: Callable[[str], Awaitable[str]]) -> bool:
    """Вошёл в ЭИОС почтой @sibsutis.ru, ФИО в списке сотрудников — отмечаем галочкой."""
    try:
        mail = normalize_email(email)
    except TeacherError:
        return False
    if not _norm(fio) or not await _in_directory(fetch, fio):
        return False
    connection = _connection()
    if not connection:
        return False
    try:
        connection.execute(
            "INSERT INTO teacher_verified(user_id, email, fio, verified_at) VALUES(?,?,?,?) "
            "ON CONFLICT(user_id) DO UPDATE SET email=excluded.email, fio=excluded.fio, verified_at=excluded.verified_at",
            (str(user_id), mail, fio.strip(), time.time()))
        connection.commit()
    finally:
        connection.close()
    return True


async def _in_directory(fetch: Callable[[str], Awaitable[str]], fio: str) -> bool:
    return _norm(fio) in await directory(fetch)


@_readonly(False)
def is_verified(user_id: str) -> bool:
    connection = _connection()
    if not connection:
        return False
    try:
        return connection.execute("SELECT 1 FROM teacher_verified WHERE user_id=?", (str(user_id),)).fetchone() is not None
    finally:
        connection.close()


async def invite(actor_id: str, institution: str, group: str, discipline: str, fio: str, email: str,
                 fetch: Callable[[str], Awaitable[str]], is_starosta: bool) -> dict[str, Any]:
    """Староста приглашает преподавателя в свой предмет. Приглашение ждёт входа преподавателя в ЭИОС."""
    if not is_starosta:
        raise TeacherError("Приглашать преподавателей может только староста группы.")
    if not discipline.strip():
        raise TeacherError("Выберите предмет.")
    mail = normalize_email(email)
    names = await directory(fetch)
    _check_fio(fio, names)
    connection = _connection()
    if not connection:
        raise TeacherError("База недоступна, попробуйте позже.")
    try:
        verified = connection.execute("SELECT user_id FROM teacher_verified WHERE email=?", (mail,)).fetchone()
        cursor = connection.execute(
            "INSERT INTO teacher_invites(institution, study_group, discipline, fio, email, invited_by, status, "
            "teacher_user_id, created_at) VALUES(?,?,?,?,?,?,?,?,?)",
            (institution, group, discipline.strip(), fio.strip(), mail, str(actor_id), "pending",
             verified["user_id"] if verified else "", time.time()))
        connection.commit()
        # teacherUserId — для уведомления в боте; наружу его не отдаём.
        return {"id": cursor.lastrowid, "status": "pending", "verified": bool(verified),
                "teacherUserId": verified["user_id"] if verified else ""}
    finally:
        connection.close()


@_readonly([])
def pending_for(user_id: str) -> list[dict[str, Any]]:
    """Приглашения, которые ждут ответа этого преподавателя (по его проверенной почте)."""
    connection = _connection()
    if not connection:
        return []
    try:
        mail = connection.execute("SELECT email FROM teacher_verified WHERE user_id=?", (str(user_id),)).fetchone()
        if not mail:
            return []
        rows = connection.execute(
            "SELECT id, institution, study_group, discipline, fio FROM teacher_invites WHERE email=? AND status='pending' "
            "ORDER BY id", (mail["email"],)).fetchall()
        return [dict(row) for row in rows]
    finally:
        connection.close()


def _decide(invite_id: int, user_id: str, accept: bool) -> dict[str, Any]:
    connection = _connection()
    if not connection:
        raise TeacherError("База недоступна, попробуйте позже.")
    try:
        mail = connection.execute("SELECT email FROM teacher_verified WHERE user_id=?", (str(user_id),)).fetchone()
        row = connection.execute("SELECT * FROM teacher_invites WHERE id=?", (int(invite_id),)).fetchone()
        if not mail or not row or row["email"] != mail["email"] or row["status"] != "pending":
            raise TeacherError("Приглашение не найдено или уже обработано.")
        now = time.time()
        connection.execute("UPDATE teacher_invites SET status=?, teacher_user_id=?, decided_at=? WHERE id=?",
                           ("accepted" if accept else "declined", str(user_id), now, int(invite_id)))
        if accept:
            connection.execute(
                "INSERT OR IGNORE INTO teacher_access(user_id, institution, study_group, discipline, granted_by, granted_at) "
                "VALUES(?,?,?,?,?,?)",
                (str(user_id), row["institution"], row["study_group"], row["discipline"], row["invited_by"], now))
        connection.commit()
        return {"accepted": accept, "group": row["study_group"], "discipline": row["discipline"]}
    finally:
        connection.close()


def accept(invite_id: int, user_id: str) -> dict[str, Any]:
    return _decide(invite_id, user_id, True)


def decline(invite_id: int, user_id: str) -> dict[str, Any]:
    return _decide(invite_id, user_id, False)


@_readonly([])
def scope(user_id: str, institution: str, group: str) -> list[str]:
    """Предметы, которые преподавателю открыты в этой группе (только они, не вся группа)."""
    connection = _connection()
    if not connection:
        return []
    try:
        rows = connection.execute(
            "SELECT discipline FROM teacher_access WHERE user_id=? AND institution=? AND study_group=? ORDER BY discipline",
            (str(user_id), institution, group)).fetchall()
        return [row["discipline"] for row in rows]
    finally:
        connection.close()


def can_edit(user_id: str, institution: str, group: str, discipline: str) -> bool:
    return discipline in scope(user_id, institution, group)


def revoke(actor_is_starosta: bool, user_id: str, institution: str, group: str, discipline: str) -> int:
    if not actor_is_starosta:
        raise TeacherError("Убирать преподавателей может только староста группы.")
    connection = _connection()
    if not connection:
        raise TeacherError("База недоступна, попробуйте позже.")
    try:
        cursor = connection.execute(
            "DELETE FROM teacher_access WHERE user_id=? AND institution=? AND study_group=? AND discipline=?",
            (str(user_id), institution, group, discipline))
        connection.commit()
        return cursor.rowcount
    finally:
        connection.close()


@_readonly({"invites": [], "access": []})
def group_overview(institution: str, group: str) -> dict[str, list[dict[str, Any]]]:
    """Экран старосты: приглашения группы (с ответами) и преподаватели, у которых открыт журнал."""
    connection = _connection()
    if not connection:
        return {"invites": [], "access": []}
    try:
        invites = connection.execute(
            "SELECT id, discipline, fio, email, status, created_at FROM teacher_invites "
            "WHERE institution=? AND study_group=? ORDER BY id DESC LIMIT 100", (institution, group)).fetchall()
        access = connection.execute(
            "SELECT a.user_id, a.discipline, a.granted_at, COALESCE(v.fio, '') AS fio, COALESCE(v.email, '') AS email "
            "FROM teacher_access a LEFT JOIN teacher_verified v ON v.user_id=a.user_id "
            "WHERE a.institution=? AND a.study_group=? ORDER BY a.discipline, fio", (institution, group)).fetchall()
        return {"invites": [dict(row) for row in invites], "access": [dict(row) for row in access]}
    finally:
        connection.close()


@_readonly([])
def all_scopes(user_id: str) -> list[dict[str, str]]:
    """Все предметы, которые открыты преподавателю (по группам)."""
    connection = _connection()
    if not connection:
        return []
    try:
        rows = connection.execute(
            "SELECT institution, study_group, discipline FROM teacher_access WHERE user_id=? "
            "ORDER BY study_group, discipline", (str(user_id),)).fetchall()
        return [{"institution": r["institution"], "group": r["study_group"], "discipline": r["discipline"]}
                for r in rows]
    finally:
        connection.close()
