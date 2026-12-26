"""
Роли и подтверждение студентов — основа посещаемости (пока только СибГУТИ).

Кто есть кто:
- не подтверждён — всё как раньше, отмечаться нельзя;
- студент (синяя галочка) — ФИО и группу подтвердил староста группы (или администратор);
- староста (жёлтая галочка) — назначает только администратор (/starosta), после разговора
  в поддержке; в группе один староста, у него до двух заместителей (этап 2).

Почему не «галочка сразу после ввода ФИО»: тогда любой впишет ФИО одногруппника и будет
отмечаться за него. Галочка должна значить, что человека кто-то проверил.

Данные — только то, что нужно журналу: ФИО, вуз, группа. Включение посещаемости требует
согласия на их обработку; удаление аккаунта (users.forget) стирает и эти записи.
"""

from __future__ import annotations

import logging
import re
import sqlite3
import time
from contextvars import ContextVar
from typing import Any, Optional
import field_crypto
import sqlite_db

log = logging.getLogger("native-api.roles")

INSTITUTION = "sibsutis"           # посещаемость пока только для СибГУТИ
ROLES = ("student", "starosta", "deputy")
LEADERS = ("starosta", "deputy")   # кто подтверждает студентов своей группы
FIRST_NUMBER = 1001                # короткие ID в профиле: 1001, 1002, …
NAME_PART = re.compile(r"^[A-Za-zА-Яа-яЁё]+(?:[ '\-][A-Za-zА-Яа-яЁё]+)*$")

_STATE: dict[str, Any] = {"db_path": ""}


class RoleError(ValueError):
    """Понятная человеку причина, почему действие не выполнено."""


class StarostaConflict(RoleError):
    """В группе уже есть староста — замена только с явным подтверждением."""

    def __init__(self, existing: dict[str, Any]):
        super().__init__(f"В группе {existing['group']} уже есть староста: {existing['fullName']} (ID {existing['number']}).")
        self.existing = existing


def configure(db_path: str) -> None:
    _STATE["db_path"] = db_path or ""
    connection = _connection()
    if not connection:
        return
    try:
        connection.execute(
            """
            CREATE TABLE IF NOT EXISTS student_roles(
                user_id      TEXT PRIMARY KEY,
                institution  TEXT NOT NULL DEFAULT 'sibsutis',
                study_group  TEXT NOT NULL DEFAULT '',
                last_name    TEXT NOT NULL DEFAULT '',
                first_name   TEXT NOT NULL DEFAULT '',
                middle_name  TEXT NOT NULL DEFAULT '',
                role         TEXT NOT NULL DEFAULT 'student',
                verified     INTEGER NOT NULL DEFAULT 0,
                request      TEXT NOT NULL DEFAULT '',
                method       TEXT NOT NULL DEFAULT '',
                decided_by   TEXT NOT NULL DEFAULT '',
                decided_at   REAL,
                note         TEXT NOT NULL DEFAULT '',
                enabled      INTEGER NOT NULL DEFAULT 0,
                consent_at   REAL,
                blocked      INTEGER NOT NULL DEFAULT 0,
                created_at   REAL,
                updated_at   REAL
            )
            """
        )
        connection.execute("CREATE INDEX IF NOT EXISTS idx_student_roles_group ON student_roles(institution, study_group)")
        connection.execute("CREATE TABLE IF NOT EXISTS user_numbers(user_id TEXT PRIMARY KEY, no INTEGER UNIQUE NOT NULL)")
        connection.execute(
            "CREATE TABLE IF NOT EXISTS role_events(id INTEGER PRIMARY KEY AUTOINCREMENT, at REAL NOT NULL, "
            "user_id TEXT NOT NULL, actor TEXT NOT NULL, action TEXT NOT NULL, note TEXT NOT NULL DEFAULT '')"
        )
        # Код группы: староста делится им в чате, одногруппник вводит — и подтверждён сразу.
        connection.execute(
            "CREATE TABLE IF NOT EXISTS group_invites(institution TEXT NOT NULL, study_group TEXT NOT NULL, "
            "code TEXT NOT NULL UNIQUE, created_by TEXT NOT NULL DEFAULT '', created_at REAL NOT NULL, "
            "PRIMARY KEY(institution, study_group))"
        )
        connection.commit()
    finally:
        connection.close()


def configured() -> bool:
    """Настроена ли база (configure): без неё модуль ничего не знает о членах групп."""
    return bool(_STATE.get("db_path"))


def _connection() -> Optional[sqlite3.Connection]:
    path = _STATE.get("db_path") or ""
    if not path:
        return None
    try:
        connection = sqlite_db.connect(path, timeout=10)
        return connection
    except Exception as error:  # pragma: no cover - защита от битой БД
        log.warning("roles: db unavailable: %r", error)
        return None


def _require() -> sqlite3.Connection:
    connection = _connection()
    if not connection:
        raise RoleError("База недоступна, попробуйте позже.")
    return connection


# ── Короткие ID ─────────────────────────────────────────────────────────────

def number_for(user_id: str, connection: Optional[sqlite3.Connection] = None) -> int:
    """Короткий номер пользователя для профиля и команд администратора (выдаётся один раз).

    Номер выдаётся атомарно: приложение при старте шлёт несколько запросов одновременно, и два
    запроса к новому аккаунту соперничали за один номер (UNIQUE constraint failed → 500).
    `INSERT OR IGNORE` + перечитывание делает гонку безвредной: номер достаётся один и тот же.
    """
    owned = connection is None
    connection = connection or _require()
    try:
        row = connection.execute("SELECT no FROM user_numbers WHERE user_id=?", (user_id,)).fetchone()
        if row:
            return int(row["no"])
        connection.execute(
            "INSERT OR IGNORE INTO user_numbers(user_id, no) "
            "VALUES(?, (SELECT COALESCE(MAX(no), ?) + 1 FROM user_numbers))",
            (user_id, FIRST_NUMBER - 1))
        if owned:
            connection.commit()
        row = connection.execute("SELECT no FROM user_numbers WHERE user_id=?", (user_id,)).fetchone()
        return int(row["no"]) if row else 0
    finally:
        if owned:
            connection.close()


# ── Чтение ──────────────────────────────────────────────────────────────────

def _row(connection: sqlite3.Connection, user_id: str) -> Optional[sqlite3.Row]:
    return connection.execute("SELECT * FROM student_roles WHERE user_id=?", (user_id,)).fetchone()


def full_name(row: Any) -> str:
    return " ".join(part for part in (row["last_name"], row["first_name"], row["middle_name"]) if part)


def badge(row: Any) -> str:
    """none — не подтверждён, blue — студент, gold — староста или заместитель."""
    if not row or not row["verified"]:
        return "none"
    return "gold" if row["role"] in LEADERS else "blue"


def _card(connection: sqlite3.Connection, row: sqlite3.Row) -> dict[str, Any]:
    user = connection.execute("SELECT tg_user_id, tg_username, vk_user_id, device_id, first_name, last_name "
                              "FROM users WHERE id=?", (row["user_id"],)).fetchone()
    return {
        "userId": row["user_id"],
        "number": number_for(row["user_id"], connection),
        "fullName": full_name(row),
        "lastName": row["last_name"], "firstName": row["first_name"], "middleName": row["middle_name"],
        "group": row["study_group"],
        "institution": row["institution"],
        "role": row["role"],
        "verified": bool(row["verified"]),
        "badge": badge(row),
        "request": row["request"],
        "method": row["method"],
        "decidedBy": row["decided_by"],
        "decidedAt": row["decided_at"],
        "note": row["note"],
        "enabled": bool(row["enabled"]),
        "blocked": bool(row["blocked"]),
        "telegramId": user["tg_user_id"] if user else None,
        "telegramUsername": (user["tg_username"] if user else "") or "",
        "vkId": user["vk_user_id"] if user else None,
        "hasApp": bool(user and user["device_id"]),
    }


def card(user_id: str) -> Optional[dict[str, Any]]:
    connection = _require()
    try:
        row = _row(connection, user_id)
        result = _card(connection, row) if row else None
        connection.commit()             # номер мог быть выдан только что
        return result
    finally:
        connection.close()


def state(user_id: str, institution: str = INSTITUTION) -> dict[str, Any]:
    """Что видит сам студент: переключатель, номер, галочка, заявка.

    Номер выдаётся в отдельном соединении: запись не держит транзакцию открытой, пока читается
    остальное состояние, и неудачная выдача (база занята в этот момент) не ломает экран профиля.
    """
    number = number_for(user_id)
    connection = _require()
    try:
        row = _row(connection, user_id)
        leaders = 0
        if row and row["study_group"]:
            leaders = connection.execute(
                "SELECT COUNT(*) FROM student_roles WHERE institution=? AND study_group=? AND verified=1 "
                "AND role IN ('starosta','deputy') AND user_id<>?",
                (row["institution"], row["study_group"], user_id)).fetchone()[0]
        return {
            "available": institution == INSTITUTION,
            # Вуз, к которому относится заявка и роль: старосты других вузов добавляют пары в расписание (group_lessons.py).
            "institution": row["institution"] if row else "",
            "number": number,
            "enabled": bool(row and row["enabled"]),
            "consent": bool(row and row["consent_at"]),
            "badge": badge(row),
            "verified": bool(row and row["verified"]),
            "role": row["role"] if row else "student",
            "request": row["request"] if row else "",
            "note": row["note"] if row else "",
            "lastName": row["last_name"] if row else "",
            "firstName": row["first_name"] if row else "",
            "middleName": row["middle_name"] if row else "",
            "group": row["study_group"] if row else "",
            "blocked": bool(row and row["blocked"]),
            # Есть ли в группе кому подтвердить заявку — чтобы честно сказать, сколько ждать.
            "approvers": int(leaders),
        }
    finally:
        connection.close()


def leaders_of(group: str, institution: str = INSTITUTION) -> list[dict[str, Any]]:
    connection = _require()
    try:
        rows = connection.execute(
            "SELECT * FROM student_roles WHERE institution=? AND study_group=? AND verified=1 "
            "AND role IN ('starosta','deputy') AND blocked=0 ORDER BY role='deputy', decided_at",
            (institution, norm_group(group))).fetchall()
        result = [_card(connection, row) for row in rows]
        connection.commit()
        return result
    finally:
        connection.close()


def is_leader_tg(tg_user_id: int) -> bool:
    """Староста или заместитель по id в Telegram — для кнопки «Кабинет старосты» в меню бота."""
    connection = _connection()
    if not connection:
        return False
    try:
        row = connection.execute(
            "SELECT 1 FROM student_roles r JOIN users u ON u.id=r.user_id WHERE u.tg_user_id=? "
            "AND r.verified=1 AND r.role IN ('starosta','deputy') AND r.blocked=0 AND r.institution=? LIMIT 1",
            (int(tg_user_id), INSTITUTION)).fetchone()
        return row is not None
    except sqlite3.Error:
        return False
    finally:
        connection.close()


def is_leader_vk(vk_user_id: int) -> bool:
    connection = _connection()
    if not connection:
        return False
    try:
        row = connection.execute(
            "SELECT 1 FROM student_roles r JOIN users u ON u.id=r.user_id WHERE u.vk_user_id=? "
            "AND r.verified=1 AND r.role IN ('starosta','deputy') AND r.blocked=0 AND r.institution=? LIMIT 1",
            (int(vk_user_id), INSTITUTION)).fetchone()
        return row is not None
    except sqlite3.Error:
        return False
    finally:
        connection.close()


def _is_editor(column: str, messenger_id: int) -> bool:
    connection = _connection()
    if not connection:
        return False
    try:
        row = connection.execute(
            f"SELECT 1 FROM student_roles r JOIN users u ON u.id=r.user_id WHERE u.{column}=? "
            "AND r.verified=1 AND r.role IN ('starosta','deputy') AND r.blocked=0 LIMIT 1", (int(messenger_id),)).fetchone()
        return row is not None
    except sqlite3.Error:
        return False
    finally:
        connection.close()


def is_editor_tg(tg_user_id: int) -> bool:
    """Староста любого вуза — для кнопки «✏️ Изменить расписание» в боте (кабинет посещаемости — только СибГУТИ)."""
    return _is_editor("tg_user_id", tg_user_id)


def is_editor_vk(vk_user_id: int) -> bool:
    return _is_editor("vk_user_id", vk_user_id)


# ── Нормализация ввода ──────────────────────────────────────────────────────

def norm_group(value: str) -> str:
    """«ип 514», «ИП514» → «ИП-514» (как в расписании вуза)."""
    text = re.sub(r"\s+", "", str(value or "")).upper()
    match = re.match(r"^([А-ЯЁA-Z]+)-?(\d+[А-ЯЁA-Z]?)$", text)
    return f"{match.group(1)}-{match.group(2)}" if match else text


def _name_part(value: str, title: str, required: bool = True) -> str:
    text = re.sub(r"\s+", " ", str(value or "")).strip()
    if not text:
        if required:
            raise RoleError(f"Укажите {title}.")
        return ""
    if len(text) > 40 or not NAME_PART.match(text):
        raise RoleError(f"{title.capitalize()} — только буквы, пробел, дефис или апостроф.")
    # «иВАНОВ-петров» → «Иванов-Петров»: так ФИО совпадёт со списком группы у старосты.
    return re.sub(r"[A-Za-zА-Яа-яЁё]+", lambda m: m.group(0)[:1].upper() + m.group(0)[1:].lower(), text)


# ── Изменения ───────────────────────────────────────────────────────────────

def _event(connection: sqlite3.Connection, user_id: str, actor: str, action: str, note: str = "") -> None:
    # В пометках бывает ФИО («apply: ИП-514 · Иванов Иван») — шифруем как и сами ФИО.
    connection.execute("INSERT INTO role_events(at, user_id, actor, action, note) VALUES(?,?,?,?,?)",
                       (time.time(), user_id, actor, action, field_crypto.seal(note[:300])))


def _ensure_row(connection: sqlite3.Connection, user_id: str) -> sqlite3.Row:
    now = time.time()
    connection.execute("INSERT OR IGNORE INTO student_roles(user_id, created_at, updated_at) VALUES(?,?,?)",
                       (user_id, now, now))
    return _row(connection, user_id)


def set_enabled(user_id: str, enabled: bool, consent: bool = False) -> dict[str, Any]:
    """Переключатель «Посещаемость». Первое включение — только с согласием на обработку ФИО."""
    connection = _require()
    try:
        connection.execute("BEGIN IMMEDIATE")
        row = _ensure_row(connection, user_id)
        if enabled and not row["consent_at"] and not consent:
            raise RoleError("Чтобы включить посещаемость, нужно согласие на обработку ФИО и группы.")
        connection.execute(
            "UPDATE student_roles SET enabled=?, consent_at=COALESCE(consent_at, ?), updated_at=? WHERE user_id=?",
            (1 if enabled else 0, time.time() if consent else None, time.time(), user_id))
        _event(connection, user_id, "self", "enable" if enabled else "disable")
        connection.commit()
    finally:
        connection.close()
    return state(user_id)


def apply(user_id: str, role: str, last_name: str, first_name: str, middle_name: str, group: str,
          institution: str = INSTITUTION) -> dict[str, Any]:
    """Заявка «я студент группы …» или «я староста группы …».

    Новые ФИО или группа снимают прежнее подтверждение: староста подтверждал другие данные.
    """
    institution = (institution or "").strip().lower()
    if role not in ("student", "starosta"):
        raise RoleError("Выберите роль: студент или староста.")
    if institution != INSTITUTION:
        import institutions

        if not institution or not institutions.is_supported(institution):
            raise RoleError("Вуз не найден. Выберите вуз в профиле.")
    last = _name_part(last_name, "фамилию")
    first = _name_part(first_name, "имя")
    middle = _name_part(middle_name, "отчество", required=False)
    group = norm_group(group)
    if not group:
        raise RoleError("Выберите группу.")
    connection = _require()
    try:
        connection.execute("BEGIN IMMEDIATE")
        row = _ensure_row(connection, user_id)
        if not row["consent_at"]:
            raise RoleError("Сначала включите посещаемость в настройках и дайте согласие.")
        if row["blocked"]:
            raise RoleError("Посещаемость для вас отключена администратором. Напишите в поддержку.")
        if institution != INSTITUTION and role == "student" and not connection.execute(
            "SELECT 1 FROM student_roles WHERE institution=? AND study_group=? "
            "AND role='starosta' AND verified=1 AND blocked=0", (institution, group)
        ).fetchone():
            raise RoleError("У группы ещё нет подтверждённого старосты. Отправьте заявку старосты или обратитесь в поддержку.")
        same = (row["last_name"], row["first_name"], row["middle_name"], row["study_group"], row["institution"]) == (
            last, first, middle, group, institution)
        keep_verified = bool(row["verified"]) and same
        # Подтверждённый студент с теми же данными просит роль старосты — синяя галочка остаётся.
        request = "" if keep_verified and role == "student" else role
        new_role = row["role"] if keep_verified else "student"
        connection.execute(
            "UPDATE student_roles SET institution=?, study_group=?, last_name=?, first_name=?, middle_name=?, "
            "role=?, verified=?, request=?, method=?, note='', updated_at=? WHERE user_id=?",
            (institution, group, field_crypto.seal(last), field_crypto.seal(first), field_crypto.seal(middle),
             new_role, 1 if keep_verified else 0, request,
             row["method"] if keep_verified else "", time.time(), user_id))
        _event(connection, user_id, "self", f"apply:{role}", f"{group} · {last} {first} {middle}".strip())
        connection.commit()
    finally:
        connection.close()
    return state(user_id)


_DECIDE_COLUMNS = ("role", "verified", "request", "method", "note", "blocked", "decided_by", "decided_at", "updated_at")


def _decide(connection: sqlite3.Connection, user_id: str, actor: str, **fields: Any) -> None:
    fields.update(decided_by=actor, decided_at=time.time(), updated_at=time.time())
    assignments = ", ".join(f"{sqlite_db.ident(name, _DECIDE_COLUMNS)}=?" for name in fields)
    connection.execute(f"UPDATE student_roles SET {assignments} WHERE user_id=?", (*fields.values(), user_id))


def can_decide(actor_id: str, target_id: str) -> bool:
    """Подтверждать студента может староста или заместитель той же группы (не сам себя)."""
    if actor_id == target_id:
        return False
    connection = _require()
    try:
        actor = _row(connection, actor_id)
        target = _row(connection, target_id)
        return bool(actor and target and actor["verified"] and not actor["blocked"] and actor["role"] in LEADERS
                    and (actor["institution"], actor["study_group"]) == (target["institution"], target["study_group"]))
    finally:
        connection.close()


def decide_student(target_id: str, approve: bool, actor: str, actor_id: str = "", note: str = "") -> dict[str, Any]:
    """Решение по заявке студента: староста своей группы (actor_id) или администратор (actor='admin:…')."""
    if actor_id and not can_decide(actor_id, target_id):
        raise RoleError("Подтверждать может только староста или заместитель этой группы.")
    connection = _require()
    try:
        connection.execute("BEGIN IMMEDIATE")
        row = _row(connection, target_id)
        if not row or row["request"] != "student":
            raise RoleError("Заявки уже нет — её рассмотрели или отозвали.")
        if approve:
            # Двое с одинаковым ФИО не должны оказаться подтверждёнными оба: строку списка тогда занимает
            # первый, а второй навсегда теряет отметки. Проверка в той же транзакции, как в verify_by_code.
            key = full_name(row).lower().replace("ё", "е")
            others = connection.execute("SELECT * FROM student_roles WHERE institution=? AND study_group=? "
                                        "AND verified=1 AND user_id<>?",
                                        (row["institution"], row["study_group"], target_id)).fetchall()
            if any(full_name(other).lower().replace("ё", "е") == key for other in others):
                raise NameTaken("Такое ФИО в группе уже подтверждено у другого аккаунта — уточните ФИО или отклоните заявку.")
            _decide(connection, target_id, actor, verified=1, request="", note="",
                    method="admin" if actor.startswith("admin:") else "starosta")
        else:
            _decide(connection, target_id, actor, request="", note=note or "Староста не подтвердил заявку.")
        _event(connection, target_id, actor, "student:ok" if approve else "student:no", note)
        result = _card(connection, _row(connection, target_id))
        connection.commit()
        return result
    finally:
        connection.close()


def verify(target_id: str, actor: str) -> dict[str, Any]:
    """/verify — администратор подтверждает студента, даже без заявки старосте."""
    connection = _require()
    try:
        connection.execute("BEGIN IMMEDIATE")
        row = _row(connection, target_id)
        if not row or not row["last_name"]:
            raise RoleError("Пользователь ещё не заполнил ФИО и группу — подтверждать нечего.")
        _decide(connection, target_id, actor, verified=1, request="" if row["request"] == "student" else row["request"],
                note="", method="admin")
        _event(connection, target_id, actor, "verify")
        result = _card(connection, _row(connection, target_id))
        connection.commit()
        return result
    finally:
        connection.close()


def unverify(target_id: str, actor: str, note: str = "") -> dict[str, Any]:
    """Отзывает подтверждение (и роль старосты). Будущие отметки станут недоступны."""
    connection = _require()
    try:
        connection.execute("BEGIN IMMEDIATE")
        row = _row(connection, target_id)
        if not row or not row["verified"]:
            raise RoleError("Этот пользователь и так не подтверждён.")
        _decide(connection, target_id, actor, verified=0, role="student", request="", method="",
                note=note or "Подтверждение отозвано.")
        _event(connection, target_id, actor, "unverify", note)
        result = _card(connection, _row(connection, target_id))
        connection.commit()
        return result
    finally:
        connection.close()


def assign_starosta(target_id: str, actor: str, replace: bool = False) -> dict[str, Any]:
    """/starosta — жёлтая галочка. Прежний староста группы становится студентом (только с replace)."""
    connection = _require()
    try:
        connection.execute("BEGIN IMMEDIATE")
        row = _row(connection, target_id)
        if not row or not row["last_name"] or not row["study_group"]:
            raise RoleError("Пользователь ещё не заполнил ФИО и группу в Timora — назначать некого.")
        current = connection.execute(
            "SELECT * FROM student_roles WHERE institution=? AND study_group=? AND role='starosta' AND verified=1 "
            "AND user_id<>?", (row["institution"], row["study_group"], target_id)).fetchone()
        if current and not replace:
            raise StarostaConflict(_card(connection, current))
        if current:
            _decide(connection, current["user_id"], actor, role="student",
                    note=f"Старостой группы назначен другой человек.")
            _event(connection, current["user_id"], actor, "starosta:replaced")
        _decide(connection, target_id, actor, role="starosta", verified=1, request="", note="", method="admin")
        _event(connection, target_id, actor, "starosta:on")
        result = _card(connection, _row(connection, target_id))
        connection.commit()
        return result
    finally:
        connection.close()


def remove_starosta(target_id: str, actor: str) -> dict[str, Any]:
    """/nestarosta — роль снимается, синяя галочка студента остаётся."""
    connection = _require()
    try:
        connection.execute("BEGIN IMMEDIATE")
        row = _row(connection, target_id)
        if not row or row["role"] not in LEADERS:
            raise RoleError("Этот пользователь не староста и не заместитель.")
        _decide(connection, target_id, actor, role="student", note="Роль старосты снята.")
        _event(connection, target_id, actor, "starosta:off")
        result = _card(connection, _row(connection, target_id))
        connection.commit()
        return result
    finally:
        connection.close()


MAX_DEPUTIES = 2


def set_deputy(target_id: str, actor_id: str, on: bool) -> dict[str, Any]:
    """Староста назначает до двух заместителей из подтверждённых одногруппников (или снимает)."""
    connection = _require()
    try:
        connection.execute("BEGIN IMMEDIATE")
        actor = _row(connection, actor_id)
        target = _row(connection, target_id)
        if not actor or not actor["verified"] or actor["role"] != "starosta" or actor["blocked"]:
            raise RoleError("Заместителей назначает староста группы.")
        same_group = target and (target["institution"], target["study_group"]) == (actor["institution"], actor["study_group"])
        if target_id == actor_id or not same_group or not target["verified"]:
            raise RoleError("Заместителем может стать только подтверждённый студент вашей группы.")
        if on and target["role"] != "deputy":
            count = connection.execute(
                "SELECT COUNT(*) FROM student_roles WHERE institution=? AND study_group=? AND role='deputy' AND verified=1",
                (actor["institution"], actor["study_group"])).fetchone()[0]
            if count >= MAX_DEPUTIES:
                raise RoleError(f"У группы уже {MAX_DEPUTIES} заместителя — сначала снимите одного.")
            _decide(connection, target_id, f"user:{actor_id}", role="deputy", note="")
            _event(connection, target_id, f"user:{actor_id}", "deputy:on")
        elif not on and target["role"] == "deputy":
            _decide(connection, target_id, f"user:{actor_id}", role="student", note="Роль заместителя снята старостой.")
            _event(connection, target_id, f"user:{actor_id}", "deputy:off")
        result = _card(connection, _row(connection, target_id))
        connection.commit()
        return result
    finally:
        connection.close()


def reject_starosta(target_id: str, actor: str, note: str = "") -> dict[str, Any]:
    connection = _require()
    try:
        connection.execute("BEGIN IMMEDIATE")
        row = _row(connection, target_id)
        if not row or row["request"] != "starosta":
            raise RoleError("Заявки на старосту уже нет.")
        _decide(connection, target_id, actor, request="", note=note or "Заявка на роль старосты отклонена.")
        _event(connection, target_id, actor, "starosta:no", note)
        result = _card(connection, _row(connection, target_id))
        connection.commit()
        return result
    finally:
        connection.close()


def set_blocked(target_id: str, blocked: bool, actor: str) -> dict[str, Any]:
    connection = _require()
    try:
        connection.execute("BEGIN IMMEDIATE")
        _ensure_row(connection, target_id)
        _decide(connection, target_id, actor, blocked=1 if blocked else 0)
        _event(connection, target_id, actor, "block" if blocked else "unblock")
        result = _card(connection, _row(connection, target_id))
        connection.commit()
        return result
    finally:
        connection.close()


# ── Код группы: быстрое подтверждение без ожидания старосты ─────────────────
#
# Староста делится кодом (или ссылкой с ним) в чате группы. Код доказывает, что человек
# из этого чата, а не случайный: код видят только одногруппники. Чтобы по коду нельзя было
# вписать чужое ФИО, сверяемся со списком группы (если староста его загрузил) и не даём
# занять ФИО, уже подтверждённое у другого аккаунта, — такие заявки уходят старосте как обычно.

INVITE_DIGITS = 6
MAX_INVITE_TRIES = 5                     # неверных кодов на человека за час
# Неверных кодов за час с одной подсети (/24 для IPv4, /48 для IPv6). Счётчик на человеке обходится новыми
# аккаунтами (гость — новое устройство), с подсети — нет. За адресом общежития или кампуса сидят сотни
# студентов, но четверть сотни опечаток оттуда за час — это уже перебор.
MAX_INVITE_FAILS_SUBNET = 25
# Клапан на весь сервис — по темпу, а не по сумме за час. Прежний (300 за час и блокировка, пока окно
# не опустеет) любой выбивал десятком аккаунтов — и коды переставали приниматься у всех. Теперь стопорит
# только sustained темп: столько неверных кодов за окно — коды не принимаются, пока окно не опустеет.
# Волна опечаток (староста сменил код, а в чате остался прежний) закрывает клапан на минуты, не на час,
# а перебор с пулом адресов упирается в несколько сотен попыток в час на весь сервис.
INVITE_WINDOW = 300                      # секунд
MAX_INVITE_FAILS_WINDOW = 40
_INVITE_TRIES: dict[str, list[float]] = {}
_INVITE_SUBNET: dict[str, list[float]] = {}
_INVITE_FAILS: list[float] = []
# Подсеть клиента (её выставляет _guard в native_api по адресу запроса): пустая — в тестах и фоновых задачах.
CLIENT_SUBNET: ContextVar[str] = ContextVar("timora_client_subnet", default="")


def _new_code(connection: sqlite3.Connection) -> str:
    import secrets

    while True:
        code = f"{secrets.randbelow(10 ** INVITE_DIGITS):0{INVITE_DIGITS}d}"
        if not connection.execute("SELECT 1 FROM group_invites WHERE code=?", (code,)).fetchone():
            return code


def invite(group: str, actor_id: str = "", institution: str = INSTITUTION, reset: bool = False) -> dict[str, Any]:
    """Код группы для старосты: выдаётся один раз и живёт, пока его не сменят (reset)."""
    group = norm_group(group)
    connection = _require()
    try:
        # Кабинет открывают часто: если код уже есть, обходимся чтением без блокировки базы.
        row = connection.execute("SELECT * FROM group_invites WHERE institution=? AND study_group=?",
                                 (institution, group)).fetchone()
        if row and not reset:
            return {"code": row["code"], "group": group, "createdAt": row["created_at"]}
        connection.execute("BEGIN IMMEDIATE")
        row = connection.execute("SELECT * FROM group_invites WHERE institution=? AND study_group=?",
                                 (institution, group)).fetchone()
        if not row or reset:
            code = _new_code(connection)
            connection.execute(
                "INSERT INTO group_invites(institution, study_group, code, created_by, created_at) VALUES(?,?,?,?,?) "
                "ON CONFLICT(institution, study_group) DO UPDATE SET code=excluded.code, "
                "created_by=excluded.created_by, created_at=excluded.created_at",
                (institution, group, code, actor_id, time.time()))
            if reset:
                _event(connection, actor_id or "system", actor_id or "system", "invite:reset", group)
            row = connection.execute("SELECT * FROM group_invites WHERE institution=? AND study_group=?",
                                     (institution, group)).fetchone()
        connection.commit()
        return {"code": row["code"], "group": group, "createdAt": row["created_at"]}
    finally:
        connection.close()


def invite_group(code: str, institution: str = INSTITUTION) -> str:
    """Группа по коду — чтобы ссылка-приглашение сама подставила группу в заявку."""
    code = re.sub(r"\D", "", str(code or ""))
    if len(code) != INVITE_DIGITS:
        return ""
    connection = _connection()
    if not connection:
        return ""
    try:
        row = connection.execute("SELECT study_group FROM group_invites WHERE code=? AND institution=?",
                                 (code, institution)).fetchone()
        return row["study_group"] if row else ""
    except sqlite3.Error:
        return ""
    finally:
        connection.close()


def _fresh(stamps: list[float], now: float, seconds: float) -> list[float]:
    return [stamp for stamp in stamps if now - stamp < seconds]


def check_invite(user_id: str, group: str, code: str, institution: str = INSTITUTION) -> bool:
    """Подходит ли код к группе. Неверные попытки ограничены, чтобы код нельзя было подобрать."""
    now = time.time()
    tries = _fresh(_INVITE_TRIES.get(user_id, []), now, 3600)
    if len(tries) >= MAX_INVITE_TRIES:
        raise RoleError("Слишком много неверных кодов. Попробуйте через час или отправьте заявку старосте без кода.")
    _INVITE_FAILS[:] = _fresh(_INVITE_FAILS, now, INVITE_WINDOW)
    if len(_INVITE_FAILS) >= MAX_INVITE_FAILS_WINDOW:
        raise RoleError("Коды групп сейчас временно не принимаются — повторите через несколько минут "
                        "или отправьте заявку старосте без кода.")
    subnet = CLIENT_SUBNET.get()
    nearby = _fresh(_INVITE_SUBNET.get(subnet, []), now, 3600) if subnet else []
    if len(nearby) >= MAX_INVITE_FAILS_SUBNET:
        raise RoleError("С вашей сети слишком много неверных кодов. Повторите через час "
                        "или отправьте заявку старосте без кода.")
    code = re.sub(r"\D", "", str(code or ""))
    ok = bool(code) and bool(group) and invite_group(code, institution) == norm_group(group)
    if ok:
        _INVITE_TRIES.pop(user_id, None)
    else:
        tries.append(now)
        _INVITE_TRIES[user_id] = tries
        _INVITE_FAILS.append(now)
        if subnet:
            nearby.append(now)
            _INVITE_SUBNET[subnet] = nearby
        # Словари попыток не растут бесконечно: забываем тех, чьи попытки уже старее окна.
        if len(_INVITE_TRIES) + len(_INVITE_SUBNET) > 5000:
            for key in [k for k, v in _INVITE_TRIES.items() if now - v[-1] >= 3600]:
                _INVITE_TRIES.pop(key, None)
            for key in [k for k, v in _INVITE_SUBNET.items() if now - v[-1] >= 3600]:
                _INVITE_SUBNET.pop(key, None)
    return ok


class NameTaken(RoleError):
    """Такое ФИО в группе уже подтверждено у другого аккаунта."""


def verify_by_code(user_id: str) -> dict[str, Any]:
    """Подтверждение по коду группы: заявка студента закрывается без старосты.

    Занято ли ФИО, проверяем в той же транзакции: иначе двое с одинаковым ФИО, вступившие
    одновременно, прошли бы проверку оба.
    """
    connection = _require()
    try:
        connection.execute("BEGIN IMMEDIATE")
        row = _row(connection, user_id)
        if not row or row["request"] != "student":
            raise RoleError("Заявки уже нет — её рассмотрели или отозвали.")
        key = full_name(row).lower().replace("ё", "е")
        others = connection.execute("SELECT * FROM student_roles WHERE institution=? AND study_group=? AND verified=1 "
                                    "AND user_id<>?", (row["institution"], row["study_group"], user_id)).fetchall()
        if any(full_name(other).lower().replace("ё", "е") == key for other in others):
            raise NameTaken("Такое ФИО в группе уже подтверждено у другого аккаунта — заявка ушла старосте.")
        _decide(connection, user_id, f"code:{row['study_group']}", verified=1, request="", note="", method="code")
        _event(connection, user_id, f"code:{row['study_group']}", "student:code")
        result = _card(connection, _row(connection, user_id))
        connection.commit()
        return result
    finally:
        connection.close()


def revoke_by_leader(target_id: str, actor_id: str) -> dict[str, Any]:
    """Староста убирает из группы того, кто подтвердился по коду, но в группе не учится."""
    if not can_decide(actor_id, target_id):
        raise RoleError("Убрать из группы может только староста или заместитель этой группы.")
    connection = _require()
    try:
        target = _row(connection, target_id)
        if target and target["role"] in LEADERS:
            raise RoleError("Старосту и заместителей так убрать нельзя.")
    finally:
        connection.close()
    return unverify(target_id, f"user:{actor_id}", "Староста убрал вас из группы. Если это ошибка — напишите ему.")


# ── Списки для старосты и администратора ────────────────────────────────────

def group_members(group: str, institution: str = INSTITUTION) -> dict[str, list[dict[str, Any]]]:
    """Кабинет старосты: заявки и уже подтверждённые одногруппники."""
    connection = _require()
    try:
        rows = field_crypto.sorted_by(connection.execute(
            "SELECT * FROM student_roles WHERE institution=? AND study_group=? AND last_name<>''",
            (institution, norm_group(group))).fetchall(), "last_name", "first_name")
        cards = [_card(connection, row) for row in rows]
        connection.commit()
    finally:
        connection.close()
    # Такое же ФИО уже подтверждено у другого аккаунта — старосте стоит присмотреться.
    verified_names = {c["fullName"].lower().replace("ё", "е") for c in cards if c["verified"]}
    requests = []
    for c in cards:
        if c["request"] == "student":
            c["duplicate"] = c["fullName"].lower().replace("ё", "е") in verified_names
            requests.append(c)
    return {"requests": requests, "members": [c for c in cards if c["verified"]]}


def pending(kind: str = "") -> list[dict[str, Any]]:
    """Заявки: starosta — ждут администратора, student — ждут старосту группы."""
    connection = _require()
    try:
        query = "SELECT * FROM student_roles WHERE request<>''" + (" AND request=?" if kind else "")
        rows = connection.execute(query + " ORDER BY updated_at", (kind,) if kind else ()).fetchall()
        result = [_card(connection, row) for row in rows]
        connection.commit()
        return result
    finally:
        connection.close()


def search(query: str) -> list[dict[str, Any]]:
    """/users: группа («ИП-514»), «старосты», «заявки», «заблокированные» или часть ФИО."""
    text = (query or "").strip().lower()
    connection = _require()
    try:
        if text in ("старосты", "starosta", "starostas"):
            rows = connection.execute("SELECT * FROM student_roles WHERE verified=1 AND role IN ('starosta','deputy') "
                                      "ORDER BY study_group, role").fetchall()
        elif text in ("заявки", "requests"):
            rows = connection.execute("SELECT * FROM student_roles WHERE request<>'' ORDER BY updated_at").fetchall()
        elif text in ("заблокированные", "blocked"):
            rows = connection.execute("SELECT * FROM student_roles WHERE blocked=1").fetchall()
        elif re.match(r"^[а-яёa-z]+\s*-?\s*\d+[а-яёa-z]?$", text):
            rows = field_crypto.sorted_by(connection.execute(
                "SELECT * FROM student_roles WHERE study_group=?", (norm_group(text),)).fetchall(), "last_name")
        elif text:
            # ФИО в базе зашифрованы: SQL по ним не ищет — перебираем расшифрованные строки.
            needle = field_crypto.normalize(text)
            rows = [row for row in field_crypto.sorted_by(connection.execute(
                "SELECT * FROM student_roles WHERE last_name<>''").fetchall(), "last_name")
                if needle in field_crypto.normalize(full_name(row))][:50]
        else:
            rows = []
        result = [_card(connection, row) for row in rows]
        connection.commit()
        return result
    finally:
        connection.close()


def summary() -> dict[str, int]:
    connection = _require()
    try:
        one = lambda sql: int(connection.execute(sql).fetchone()[0])  # noqa: E731
        return {
            "enabled": one("SELECT COUNT(*) FROM student_roles WHERE enabled=1"),
            "students": one("SELECT COUNT(*) FROM student_roles WHERE verified=1 AND role='student'"),
            "leaders": one("SELECT COUNT(*) FROM student_roles WHERE verified=1 AND role IN ('starosta','deputy')"),
            "studentRequests": one("SELECT COUNT(*) FROM student_roles WHERE request='student'"),
            "starostaRequests": one("SELECT COUNT(*) FROM student_roles WHERE request='starosta'"),
            "blocked": one("SELECT COUNT(*) FROM student_roles WHERE blocked=1"),
        }
    finally:
        connection.close()


def resolve(ref: str) -> Optional[str]:
    """ID из команды администратора → id профиля.

    Понимает номер из профиля (1042), @username в Telegram, id в Telegram или ВКонтакте
    и «vk12345» для явного ВКонтакте.
    """
    text = (ref or "").strip().lstrip("#№").strip()
    if not text:
        return None
    connection = _require()
    try:
        row = None
        if text.startswith("@"):
            row = connection.execute("SELECT id FROM users WHERE tg_username_idx=? LIMIT 1",
                                     (field_crypto.blind(text[1:], "tg_username"),)).fetchone()
        elif text.lower().startswith(("vk", "id")) and text[2:].isdigit():
            row = connection.execute("SELECT id FROM users WHERE vk_user_id=? LIMIT 1", (int(text[2:]),)).fetchone()
        elif text.isdigit():
            number = int(text)
            if number < 10_000_000:
                found = connection.execute("SELECT user_id AS id FROM user_numbers WHERE no=?", (number,)).fetchone()
                if found:
                    return found["id"]
            row = connection.execute("SELECT id FROM users WHERE tg_user_id=? OR vk_user_id=? "
                                     "ORDER BY tg_user_id=? DESC LIMIT 1", (number, number, number)).fetchone()
        else:
            row = connection.execute("SELECT id FROM users WHERE id=?", (text,)).fetchone()
        return row["id"] if row else None
    finally:
        connection.close()


def history(user_id: str, limit: int = 10) -> list[dict[str, Any]]:
    connection = _require()
    try:
        rows = connection.execute("SELECT at, actor, action, note FROM role_events WHERE user_id=? "
                                  "ORDER BY id DESC LIMIT ?", (user_id, limit)).fetchall()
        return [dict(row) for row in rows]
    finally:
        connection.close()
