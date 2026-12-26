"""
Пары, которые добавил староста (13.10.2026).

Расписание вуза меняется, а сайт обновляется позже: староста добавляет пару сам — время, аудитория,
название, преподаватель — и выбирает, как часто она бывает: один раз, каждую неделю или раз в две недели.
Такая пара появляется в расписании всей группы во всех приложениях (приложение, мини-апп, боты, виджеты),
подписанная «добавил староста». Убрать её (или только один день) может староста или заместитель группы.

Как это встроено в расписание:
  * пары хранятся правилами (первая дата + повтор + «до»), а не копиями на каждый день — правка одна на все дни;
  * расписание вуза остаётся как есть: добавленная пара накладывается сверху при выдаче (overlay), в кэш вуза не пишется;
  * когда вуз сам внесёт такую пару (то же название и то же время), добавленная скрывается — дубля не будет;
  * видно всем, кто смотрит расписание группы, правит только подтверждённый староста/заместитель этой группы
    (проверка — в mini_app); имени автора в расписании нет, только роль.

Повторяющаяся пара без даты «до» идёт, пока староста её не уберёт (по сути «всегда»); для порядка правило
не длиннее MAX_SPAN_DAYS (5 лет) от первой даты. Работает в любом вузе: староста вне СибГУТИ подтверждается
администратором (roles.apply), права проверяет mini_app.
"""

from __future__ import annotations

import json
import logging
import re
import sqlite3
import time
from datetime import date, timedelta
from typing import Any, Iterable, Optional
from uuid import NAMESPACE_URL, uuid5

import schedule_normalize
import sqlite_db

log = logging.getLogger("native-api.group-lessons")

REPEATS = ("once", "weekly", "biweekly")
ROLES = ("starosta", "deputy")
MAX_SPAN_DAYS = 5 * 366          # правило с повтором без «до» — «всегда», но не дольше пяти лет
MAX_BACK_DAYS = 14               # первую дату можно поставить чуть в прошлое (пару, что уже была на этой неделе)
MAX_AHEAD_DAYS = 400
MAX_PER_GROUP = 80
MAX_NAME = 120
MAX_TEXT = 40
MAX_TEACHER = 120
MAX_SKIPS = 120
MAX_DURATION = 8 * 60            # пара не длиннее 8 часов
KEEP_AFTER_END = 30              # правило, которое кончилось больше месяца назад, чистится само
TIME = re.compile(r"^([01]\d|2[0-3]):([0-5]\d)$")
CONTROL = re.compile(r"[\x00-\x1f\x7f\u200b-\u200f\u2028-\u202f]")

_STATE: dict[str, Any] = {"db_path": ""}
# Какие группы вообще имеют добавленные пары: на каждый запрос расписания любого вуза в базу не ходим.
_KNOWN: dict[str, Any] = {"at": 0.0, "keys": frozenset()}
KNOWN_TTL = 30.0


class LessonError(Exception):
    """Ошибка, которую можно показать человеку как есть."""


def configure(db_path: str) -> None:
    _STATE["db_path"] = db_path or ""
    forget_known()
    connection = _connection()
    if not connection:
        return
    try:
        connection.executescript(
            """
            CREATE TABLE IF NOT EXISTS group_lessons(
                id INTEGER PRIMARY KEY AUTOINCREMENT,
                institution TEXT NOT NULL, study_group TEXT NOT NULL,
                action TEXT NOT NULL DEFAULT 'add',
                name TEXT NOT NULL, lesson_type TEXT NOT NULL DEFAULT '',
                teacher TEXT NOT NULL DEFAULT '', room TEXT NOT NULL DEFAULT '',
                start TEXT NOT NULL, end TEXT NOT NULL,
                repeat TEXT NOT NULL DEFAULT 'once', first_day TEXT NOT NULL, until TEXT NOT NULL DEFAULT '',
                skips TEXT NOT NULL DEFAULT '[]',
                author_id TEXT NOT NULL DEFAULT '', author_role TEXT NOT NULL DEFAULT 'starosta',
                created_at REAL NOT NULL, updated_at REAL NOT NULL);
            CREATE INDEX IF NOT EXISTS idx_group_lessons_group ON group_lessons(institution, study_group);
            """
        )
        connection.commit()
    finally:
        connection.close()


def _connection() -> Optional[sqlite3.Connection]:
    path = _STATE.get("db_path")
    return sqlite_db.connect(path, timeout=10) if path else None


def _require() -> sqlite3.Connection:
    connection = _connection()
    if connection is None:
        raise LessonError("Пары старосты сейчас недоступны.")
    return connection


# ── Проверка того, что прислал клиент ───────────────────────────────────────

def clean_line(value: Any, limit: int, field: str, required: bool = False) -> str:
    text = " ".join(CONTROL.sub(" ", str(value or "")).split())
    if required and not text:
        raise LessonError("Укажите название пары.")
    if len(text) > limit:
        raise LessonError(f"Слишком длинный текст в поле «{field}» — не больше {limit} знаков.")
    return text


def _day(value: Any, until: bool = False) -> date:
    try:
        return date.fromisoformat(str(value or "").strip())
    except ValueError:
        raise LessonError("Не понял дату в поле «Повторять до»." if until else "Не понял дату первой пары.") from None


def minutes(value: str) -> int:
    hours, mins = value.split(":")
    return int(hours) * 60 + int(mins)


def clean_entry(data: dict[str, Any], today: Optional[date] = None, keep_first: str = "") -> dict[str, Any]:
    """Поля новой или изменённой пары в том виде, как они лягут в базу. keep_first — прежняя первая дата: её не трогаем,
    даже если она давно в прошлом (правят аудиторию у пары, что идёт с сентября)."""
    today = today or date.today()
    name = clean_line(data.get("name"), MAX_NAME, "Название", required=True)
    if len(name) < 2:
        raise LessonError("Название пары слишком короткое.")
    start, end = str(data.get("start") or "").strip(), str(data.get("end") or "").strip()
    if not TIME.match(start) or not TIME.match(end):
        raise LessonError("Укажите время начала и конца, например 09:50 и 11:25.")
    if minutes(end) <= minutes(start):
        raise LessonError("Пара должна заканчиваться позже, чем начинается.")
    if minutes(end) - minutes(start) > MAX_DURATION:
        raise LessonError("Пара не может идти дольше 8 часов.")
    repeat = str(data.get("repeat") or "once")
    if repeat not in REPEATS:
        raise LessonError("Выберите, как часто бывает пара.")
    first = _day(data.get("date"))
    if first < today - timedelta(days=MAX_BACK_DAYS) and first.isoformat() != keep_first:
        raise LessonError("Эта дата уже слишком давно прошла.")
    if first > today + timedelta(days=MAX_AHEAD_DAYS):
        raise LessonError("Дата слишком далеко: можно добавить пару не дальше чем на год вперёд.")
    until = ""
    if repeat != "once" and str(data.get("until") or "").strip():
        last = _day(data.get("until"), until=True)
        if last < first:
            raise LessonError("«Повторять до» не может быть раньше первой пары.")
        until = min(last, first + timedelta(days=MAX_SPAN_DAYS)).isoformat()
    return {
        "name": name, "type": clean_line(data.get("type"), MAX_TEXT, "Тип"),
        "teacher": clean_line(data.get("teacher"), MAX_TEACHER, "Преподаватель"),
        "room": clean_line(data.get("room"), MAX_TEXT, "Аудитория"),
        "start": start, "end": end, "repeat": repeat, "first_day": first.isoformat(), "until": until,
    }


# ── Правило повтора ─────────────────────────────────────────────────────────

def last_day(row: Any) -> date:
    """Последний день, когда пара ещё может быть: «до», иначе первая дата + MAX_SPAN_DAYS (у разовой — она сама)."""
    first = date.fromisoformat(row["first_day"])
    if row["repeat"] == "once":
        return first
    cap = first + timedelta(days=MAX_SPAN_DAYS)
    return min(date.fromisoformat(row["until"]), cap) if row["until"] else cap


def skips_of(row: Any) -> set[str]:
    try:
        return {str(item) for item in json.loads(row["skips"] or "[]")}
    except (ValueError, TypeError):
        return set()


def occurs(row: Any, day: date) -> bool:
    first = date.fromisoformat(row["first_day"])
    if day < first or day > last_day(row) or day.isoformat() in skips_of(row):
        return False
    offset = (day - first).days
    if row["repeat"] == "once":
        return offset == 0
    return offset % (7 if row["repeat"] == "weekly" else 14) == 0


def next_day(row: Any, today: Optional[date] = None) -> str:
    """Ближайшая дата пары начиная с сегодня — чтобы староста видел в списке, когда она в следующий раз."""
    today = today or date.today()
    first = date.fromisoformat(row["first_day"])
    step = {"once": 0, "weekly": 7, "biweekly": 14}[row["repeat"]]
    day = max(first, today)
    if step and day > first:
        day = first + timedelta(days=-(-(day - first).days // step) * step)
    for _ in range(MAX_SPAN_DAYS // 7 + 2):
        if day > last_day(row):
            return ""
        if occurs(row, day):
            return day.isoformat()
        if not step:
            return ""
        day += timedelta(days=step)
    return ""


# ── Что отдаём наружу ───────────────────────────────────────────────────────

def _public(row: Any, today: Optional[date] = None) -> dict[str, Any]:
    return {
        "id": row["id"], "name": row["name"], "type": row["lesson_type"], "teacher": row["teacher"], "room": row["room"],
        "start": row["start"], "end": row["end"], "repeat": row["repeat"], "date": row["first_day"],
        "until": row["until"], "skips": sorted(skips_of(row)), "by": row["author_role"],
        "next": next_day(row, today), "updatedAt": row["updated_at"],
    }


def _group_rows(connection: sqlite3.Connection, institution: str, group: str) -> list[Any]:
    return connection.execute("SELECT * FROM group_lessons WHERE institution=? AND study_group=? ORDER BY start, id",
                              (institution, group)).fetchall()


def list_entries(institution: str, group: str, today: Optional[date] = None) -> list[dict[str, Any]]:
    """Все действующие пары группы — для кабинета старосты (кончившиеся давно не показываем)."""
    today = today or date.today()
    connection = _require()
    try:
        rows = _group_rows(connection, institution, group)
    finally:
        connection.close()
    fresh = [row for row in rows if last_day(row) >= today - timedelta(days=KEEP_AFTER_END)]
    items = [_public(row, today) for row in fresh]
    items.sort(key=lambda item: (item["next"] == "", item["next"], item["start"]))
    return items


def save(author_id: str, author_role: str, institution: str, group: str, data: dict[str, Any], entry_id: int = 0,
         today: Optional[date] = None) -> dict[str, Any]:
    if author_role not in ROLES:
        raise LessonError("Добавлять пары могут староста и заместитель.")
    now = time.time()
    connection = _require()
    try:
        connection.execute("BEGIN IMMEDIATE")
        previous = connection.execute("SELECT first_day FROM group_lessons WHERE id=? AND institution=? AND study_group=?",
                                      (entry_id, institution, group)).fetchone() if entry_id else None
        fields = clean_entry(data, today, previous["first_day"] if previous else "")
        cutoff = ((today or date.today()) - timedelta(days=KEEP_AFTER_END)).isoformat()
        # Чистка: давно кончившиеся правила (разовые — по дате, повторяющиеся — по «до»/пределу) удаляются сами.
        for row in _group_rows(connection, institution, group):
            if last_day(row).isoformat() < cutoff:
                connection.execute("DELETE FROM group_lessons WHERE id=?", (row["id"],))
        values = (fields["name"], fields["type"], fields["teacher"], fields["room"], fields["start"], fields["end"],
                  fields["repeat"], fields["first_day"], fields["until"])
        if entry_id:
            # Правка меняет правило целиком; пропущенные дни относились к старому — начинаем с чистого листа.
            cursor = connection.execute(
                "UPDATE group_lessons SET name=?, lesson_type=?, teacher=?, room=?, start=?, end=?, repeat=?, "
                "first_day=?, until=?, skips='[]', author_id=?, author_role=?, updated_at=? "
                "WHERE id=? AND institution=? AND study_group=?",
                (*values, author_id, author_role, now, entry_id, institution, group))
            if not cursor.rowcount:
                raise LessonError("Пара не найдена — возможно, её уже убрали.")
        else:
            total = connection.execute("SELECT COUNT(*) FROM group_lessons WHERE institution=? AND study_group=?",
                                       (institution, group)).fetchone()[0]
            if total >= MAX_PER_GROUP:
                raise LessonError("Добавленных пар слишком много — уберите ненужные.")
            entry_id = connection.execute(
                "INSERT INTO group_lessons(institution, study_group, name, lesson_type, teacher, room, start, end, "
                "repeat, first_day, until, author_id, author_role, created_at, updated_at) "
                "VALUES(?,?,?,?,?,?,?,?,?,?,?,?,?,?,?)",
                (institution, group, *values, author_id, author_role, now, now)).lastrowid
        connection.commit()
        row = connection.execute("SELECT * FROM group_lessons WHERE id=?", (entry_id,)).fetchone()
    finally:
        connection.close()
    forget_known()
    log.info("group lesson %s saved for %s/%s by %s", entry_id, institution, group, author_role)
    return _public(row, today)


def delete(institution: str, group: str, entry_id: int, only_day: str = "") -> bool:
    """Убрать пару совсем или (для повторяющейся) только один день — остальные дни остаются."""
    connection = _require()
    try:
        row = connection.execute("SELECT * FROM group_lessons WHERE id=? AND institution=? AND study_group=?",
                                 (entry_id, institution, group)).fetchone()
        if not row:
            return False
        if only_day and row["repeat"] != "once":
            day = _day(only_day)
            if not occurs(row, day):
                raise LessonError("В этот день такой пары нет.")
            skips = sorted(skips_of(row) | {day.isoformat()})
            if len(skips) > MAX_SKIPS:
                raise LessonError("Слишком много убранных дней — уберите пару совсем и добавьте заново.")
            connection.execute("UPDATE group_lessons SET skips=?, updated_at=? WHERE id=?",
                               (json.dumps(skips), time.time(), entry_id))
        else:
            connection.execute("DELETE FROM group_lessons WHERE id=?", (entry_id,))
        connection.commit()
        forget_known()
        return True
    finally:
        connection.close()


# ── Наложение на расписание вуза ────────────────────────────────────────────

def _norm(text: str) -> str:
    return re.sub(r"[^\wа-я]+", " ", str(text or "").lower().replace("ё", "е")).strip()


def _overlaps(first: dict[str, Any], second: dict[str, Any]) -> bool:
    try:
        a1, a2, b1, b2 = (minutes(first["start"]), minutes(first.get("end") or first["start"]),
                          minutes(second["start"]), minutes(second.get("end") or second["start"]))
    except (ValueError, KeyError, AttributeError):
        return first.get("start") == second.get("start")
    return a1 < b2 and b1 < a2 or a1 == b1


def official_has(base: Iterable[dict[str, Any]], lesson: dict[str, Any]) -> bool:
    """Вуз уже внёс эту пару (то же название в то же время) — добавленная старостой больше не нужна."""
    wanted = _norm(lesson["name"])
    return any(not item.get("custom") and _norm(item.get("name")) == wanted and _overlaps(item, lesson) for item in base)


def lesson_id(entry_id: int, day: date) -> str:
    """Id пары на день. Клиенты (iOS) читают id как UUID, поэтому — UUID, стабильный для правила и даты."""
    return str(uuid5(NAMESPACE_URL, f"timora:group-lesson:{entry_id}:{day.isoformat()}"))


def _record(row: Any, day: date) -> dict[str, Any]:
    kind = schedule_normalize.kind_of(row["lesson_type"], row["name"])
    lesson_type = row["lesson_type"] or (schedule_normalize.KINDS[kind] if kind != "other" else "")
    record = {
        "id": lesson_id(row["id"], day), "start": row["start"], "end": row["end"], "name": row["name"],
        "type": lesson_type, "teachers": [row["teacher"]] if row["teacher"] else [], "room": row["room"], "kind": kind,
        "custom": {"id": row["id"], "by": row["author_role"], "repeat": row["repeat"]},
    }
    return record


def _sorted(lessons: list[dict[str, Any]]) -> list[dict[str, Any]]:
    def key(item: dict[str, Any]) -> int:
        try:
            return minutes(item["start"])
        except (ValueError, KeyError, AttributeError):
            return 24 * 60
    return sorted(lessons, key=key)           # sorted стабилен: вузовские пары в своём порядке


def _known(connection: sqlite3.Connection) -> frozenset:
    now = time.time()
    if now - _KNOWN["at"] > KNOWN_TTL:
        _KNOWN["keys"] = frozenset((row[0], row[1]) for row in connection.execute(
            "SELECT DISTINCT institution, study_group FROM group_lessons"))
        _KNOWN["at"] = now
    return _KNOWN["keys"]


def forget_known() -> None:
    _KNOWN["at"] = 0.0


def rows_for(institution: str, group: str) -> list[Any]:
    if not _STATE.get("db_path") or not group:
        return []
    connection = _connection()
    if connection is None:
        return []
    try:
        if (institution, group) not in _known(connection):
            return []
        return _group_rows(connection, institution, group)
    except sqlite3.Error as error:
        log.warning("group lessons unavailable: %r", error)       # расписание вуза важнее: без пар старосты оно остаётся
        return []
    finally:
        connection.close()


def _as_dict(item: Any) -> dict[str, Any]:
    if isinstance(item, dict):
        return item
    for name in ("model_dump", "dict"):
        dump = getattr(item, name, None)
        if callable(dump):
            return dump()
    return dict(item)


def apply_rows(rows: list[Any], day: date, lessons: list[dict[str, Any]], *, institution: str = "") -> list[dict[str, Any]]:
    """Пары дня: расписание вуза + добавленные старостой (если вуз их ещё не внёс). Исходный список не меняется."""
    applicable = [row for row in rows if occurs(row, day)]
    if institution == "ngmu":
        applicable.sort(key=lambda row: (row["updated_at"], row["id"]))
    extra = [_record(row, day) for row in applicable]
    # Расписание вуза приходит то словарями, то моделями (native_api.Lesson): сверять и складывать будем словари.
    base = [item for item in (_as_dict(item) for item in (lessons or [])) if not item.get("custom")]
    changed_location = False
    if institution == "ngmu" and extra:
        from providers_ngmu import merge_clinical_locations

        before = base
        base, extra = merge_clinical_locations(base, extra)
        changed_location = base != before
    extra = [item for item in extra if not official_has(base, item)]
    if not extra:
        return base if changed_location or len(base) != len(lessons or []) else lessons
    return _sorted([*base, *extra])


def overlay(institution: str, group: str, day: date, lessons: list[dict[str, Any]]) -> list[dict[str, Any]]:
    rows = rows_for(institution, group)
    return apply_rows(rows, day, lessons, institution=institution) if rows else lessons


def overlay_days(institution: str, group: str, days: dict[str, Any]) -> dict[str, Any]:
    """days — {«дд.мм.гггг»: [пары]}: один запрос в базу на весь диапазон."""
    rows = rows_for(institution, group)
    if not rows:
        return days
    out: dict[str, Any] = {}
    for key, lessons in days.items():
        try:
            day = date(*(int(part) for part in reversed(key.split("."))))
        except (ValueError, TypeError):
            out[key] = lessons
            continue
        out[key] = apply_rows(rows, day, lessons if isinstance(lessons, list) else [], institution=institution)
    return out


# ── Аккаунты ────────────────────────────────────────────────────────────────

def anonymize_author(connection: sqlite3.Connection, user_ids: Iterable[str]) -> None:
    """Аккаунт удалён: пары остаются у группы, но без связи с человеком."""
    ids = [(user_id,) for user_id in user_ids]
    if ids:
        connection.executemany("UPDATE group_lessons SET author_id='' WHERE author_id=?", ids)
