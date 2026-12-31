"""
Журнал посещаемости группы — кабинет старосты (этап 2, пока только СибГУТИ).

Из чего состоит:
- список группы: староста загружает его из Google Таблицы, файла (.xlsx, .xls, .csv) или
  вставляет текстом; у каждого студента может быть подгруппа;
- предметы берутся из расписания группы на семестр: предмет × тип занятия × подгруппа
  (у пары по подгруппам — отдельный журнал на каждую подгруппу);
- журнал предмета: строки — студенты (своей подгруппы), столбцы — прошедшие пары;
- отметка хранится как «был / не был / уважительная причина», а вид таблицы («+ / −»,
  «н», «✓») — только способ показа: его можно менять, не теряя отметок;
- каждая правка записывается (кто, когда, было → стало) на случай споров;
- студенты отмечаются сами (этап 3): кнопкой «Отметиться» или кодом, который староста
  показывает в аудитории (4 цифры, меняются каждые 30 секунд). Отметка открыта от 10 минут
  до начала пары до 20 минут после; способ выбирает староста — для группы и для предмета;
- отметка по геолокации (этап 4): студент должен быть рядом с корпусом, где идёт пара
  (корпус — из номера аудитории «(К.5)»). Хранится только расстояние до корпуса и точность
  GPS, сами координаты не сохраняются;
- этап 5: староста может сам отметить на карте до трёх мест для всех пар группы — тогда
  отмечаются рядом с ними, а не у корпусов из справочника.

Совпадение строки списка и студента Timora — по ФИО (без учёта регистра и «ё»).
"""

from __future__ import annotations

import csv
from collections import Counter
from zoneinfo import ZoneInfo
import hashlib
import hmac
import io
import logging
import math
import secrets
import re
import sqlite3
import time
from datetime import date, datetime, timedelta
from typing import Any, Iterable, Optional
import field_crypto
import sqlite_db

log = logging.getLogger("native-api.attendance")

STATUSES = ("present", "absent", "excused")
FILE_PREFIX = "/api/mini/att/file/"      # выгрузки Excel по одноразовой ссылке
SCHEMES = {
    "plus_minus": {"present": "+", "absent": "−", "excused": "у", "title": "+ был, − не был"},
    "n": {"present": "", "absent": "н", "excused": "у", "title": "«н» у отсутствующих"},
    "check": {"present": "✓", "absent": "", "excused": "у", "title": "✓ у присутствующих"},
}
DEFAULT_SCHEME = "plus_minus"
MODES = {"tap": "Просто отметиться", "code": "Код в аудитории", "geo": "По геолокации",
         "geo_code": "Геолокация и код", "starosta": "Отмечает только староста"}
DEFAULT_MODE = "tap"
GEO_MODES = ("geo", "geo_code")
CODE_MODES = ("code", "geo_code")
SOURCES = {"tap": "self", "code": "code", "geo": "geo", "geo_code": "geo_code"}
RADII = (50, 75, 100)                    # радиус отметки по геолокации, метров
DEFAULT_RADIUS = 75
GPS_ALLOWANCE = 25                       # сколько погрешности GPS прощаем (не больше)
MAX_ACCURACY = 150                       # точность хуже — отметку не принимаем
# Корпуса СибГУТИ. Точки подобраны по контурам зданий из OpenStreetMap: любая стена корпуса не дальше
# 65 м от ближайшей точки, а общежитие на Б. Богаткова, 63 — не ближе 108 м (с радиусом 75 м и
# допуском 25 м из общежития не отметиться). Корпуса 1–3 — комплекс на Кирова, 86, №4 — Нижегородская, 23.
CAMPUS = {
    "kirova": {"title": "корпусов на Кирова, 86", "corpora": ("1", "2", "3", "4"),
               "points": ((55.013648, 82.948885), (55.013423, 82.950531), (55.012795, 82.949590),
                          (55.014097, 82.949590), (55.013064, 82.948102), (55.012840, 82.949825),
                          (55.012648, 82.948709))},
    "k5": {"title": "корпуса №5 (Б. Богаткова, 51)", "corpora": ("5",),
           "points": ((55.017038, 82.949903), (55.017254, 82.949276), (55.016679, 82.950718))},
}
CORPUS = re.compile(r"\bк\.?\s*(\d)\b", re.IGNORECASE)
# Свои точки старосты (этап 5): до трёх мест на карте для всех пар группы — например, корпус,
# где у группы почти все пары, и соседнее здание. Точки дальше 30 км от вуза — явная ошибка.
MAX_POINTS = 3
CAMPUS_CENTER = (55.0136, 82.9495)
MAX_POINT_KM = 30
OPEN_BEFORE = timedelta(minutes=10)      # отметка открывается за 10 минут до начала пары…
CLOSE_AFTER = timedelta(minutes=20)      # …и закрывается через 20 минут после начала
CODE_PERIOD = 30                         # код в аудитории меняется каждые 30 секунд
MAX_CODE_TRIES = 5
MAX_STUDENTS = 80
MAX_FILE_BYTES = 2 * 1024 * 1024
# XLSX — это ZIP: 26 КБ сжатого XML распаковываются в 25 МБ (Kimi TQA-003). Список группы — это сотни строк,
# поэтому распакованный объём и число частей книги ограничены до того, как файл попадёт в openpyxl.
MAX_XLSX_UNPACKED = 8 * 1024 * 1024
MAX_XLSX_PARTS = 300
# Сессия и зачёты — не занятия: в журнал посещаемости не попадают.
EXCLUDED_TYPES = ("экзамен", "консультац", "зачет", "зачёт", "курсов")
NAME_WORD = re.compile(r"^[A-Za-zА-Яа-яЁё]+(?:[-'][A-Za-zА-Яа-яЁё]+)*$")
# Заголовок столбца с ФИО — целиком, чтобы «Студентов Иван» не приняли за заголовок.
HEADER_NAME = re.compile(r"^(№\s*)?(ф\.?\s*и\.?\s*о\.?|фио)(\s+\w+)?$|^(студент\w*|обучающ\w*)$"
                         r"|^фамилия,?\s*имя(,?\s*отчество)?$")
# Строки-подписи, которые похожи на ФИО по форме, но ФИО не являются.
NOT_NAMES = {"список", "группа", "группы", "итого", "всего", "фио", "подгруппа", "курс", "дата", "таблица",
             "посещаемость", "институт", "факультет", "лист"}
GOOGLE_SHEET = re.compile(r"^https?://docs\.google\.com/spreadsheets/d/([A-Za-z0-9_-]{20,})")

_STATE: dict[str, Any] = {"db_path": ""}


class AttendanceError(ValueError):
    """Понятная старосте причина, почему действие не выполнено."""


def configure(db_path: str) -> None:
    _STATE["db_path"] = db_path or ""
    connection = _connection()
    if not connection:
        return
    try:
        connection.executescript(
            """
            CREATE TABLE IF NOT EXISTS att_groups(
                institution TEXT NOT NULL, study_group TEXT NOT NULL,
                scheme TEXT NOT NULL DEFAULT 'plus_minus', updated_at REAL,
                PRIMARY KEY(institution, study_group));
            CREATE TABLE IF NOT EXISTS att_students(
                id INTEGER PRIMARY KEY AUTOINCREMENT,
                institution TEXT NOT NULL, study_group TEXT NOT NULL,
                full_name TEXT NOT NULL, norm_name TEXT NOT NULL,
                subgroup TEXT NOT NULL DEFAULT '', user_id TEXT,
                position INTEGER NOT NULL DEFAULT 0, active INTEGER NOT NULL DEFAULT 1,
                created_at REAL, updated_at REAL);
            CREATE INDEX IF NOT EXISTS idx_att_students_group ON att_students(institution, study_group, active);
            CREATE TABLE IF NOT EXISTS att_subjects(
                id INTEGER PRIMARY KEY AUTOINCREMENT,
                institution TEXT NOT NULL, study_group TEXT NOT NULL,
                discipline TEXT NOT NULL, lesson_type TEXT NOT NULL DEFAULT '', subgroup TEXT NOT NULL DEFAULT '',
                tracked INTEGER NOT NULL DEFAULT 1, created_at REAL,
                UNIQUE(institution, study_group, discipline, lesson_type, subgroup));
            CREATE TABLE IF NOT EXISTS att_marks(
                subject_id INTEGER NOT NULL, day TEXT NOT NULL, start TEXT NOT NULL, student_id INTEGER NOT NULL,
                status TEXT NOT NULL, source TEXT NOT NULL DEFAULT 'starosta', by_user TEXT NOT NULL DEFAULT '',
                at REAL NOT NULL, PRIMARY KEY(subject_id, day, start, student_id));
            CREATE TABLE IF NOT EXISTS att_mark_log(
                id INTEGER PRIMARY KEY AUTOINCREMENT, subject_id INTEGER NOT NULL, day TEXT NOT NULL,
                start TEXT NOT NULL, student_id INTEGER NOT NULL, old TEXT NOT NULL DEFAULT '',
                new TEXT NOT NULL DEFAULT '', by_user TEXT NOT NULL DEFAULT '', at REAL NOT NULL);
            """
        )
        # Этап 3: способ отметки (группа и предмет) и секрет кода в аудитории.
        for table, column, ddl in (("att_groups", "mode", "TEXT NOT NULL DEFAULT 'tap'"),
                                   ("att_groups", "code_secret", "TEXT NOT NULL DEFAULT ''"),
                                   ("att_subjects", "mode", "TEXT NOT NULL DEFAULT ''"),
                                   # Этап 4: радиус геолокации и что показал GPS при отметке.
                                   ("att_groups", "radius", f"INTEGER NOT NULL DEFAULT {DEFAULT_RADIUS}"),
                                   ("att_marks", "distance", "INTEGER"),
                                   ("att_marks", "accuracy", "INTEGER"),
                                   # Этап 5: до трёх своих точек отметки, JSON [{lat, lon, title}].
                                   ("att_groups", "geo_points", "TEXT NOT NULL DEFAULT ''")):
            if column not in {row[1] for row in connection.execute(f"PRAGMA table_info({table})")}:
                connection.execute(f"ALTER TABLE {table} ADD COLUMN {column} {ddl}")
        connection.commit()
    finally:
        connection.close()


def _connection() -> Optional[sqlite3.Connection]:
    path = _STATE.get("db_path") or ""
    if not path:
        return None
    try:
        connection = sqlite_db.connect(path, timeout=10)
        return connection
    except Exception as error:  # pragma: no cover - защита от битой БД
        log.warning("attendance: db unavailable: %r", error)
        return None


def _require() -> sqlite3.Connection:
    connection = _connection()
    if not connection:
        raise AttendanceError("База недоступна, попробуйте позже.")
    return connection


# ── ФИО и подгруппы ─────────────────────────────────────────────────────────

def norm_name(text: str) -> str:
    """Ключ сравнения ФИО: регистр, «ё», лишние пробелы и знаки не важны."""
    cleaned = re.sub(r"[^a-zа-я\- ]+", " ", str(text or "").lower().replace("ё", "е"))
    return re.sub(r"\s+", " ", cleaned).strip()


def pretty_name(text: str) -> Optional[str]:
    """«иВАНОВ  иван иванович» → «Иванов Иван Иванович»; не ФИО — None."""
    words = re.sub(r"\s+", " ", str(text or "")).strip().split(" ")
    if not 2 <= len(words) <= 4 or not all(NAME_WORD.match(word) for word in words):
        return None
    if any(word.lower().replace("ё", "е") in NOT_NAMES for word in words):
        return None
    return " ".join("-".join(part[:1].upper() + part[1:].lower() for part in word.split("-")) for word in words)


_ROMAN = {"i": "1", "ii": "2", "iii": "3", "iv": "4"}


def norm_subgroup(value: Any) -> str:
    """«1», «1 подгр.», «II», «Подгруппа 2» → «Подгруппа N» (как в расписании вуза)."""
    text = str(value or "").strip().lower()
    if not text:
        return ""
    digits = re.search(r"\d+", text)
    number = digits.group() if digits else _ROMAN.get(re.sub(r"[^ivx]", "", text), "")
    return f"Подгруппа {int(number)}" if number and 0 < int(number) < 10 else ""


# ── Разбор списка группы ────────────────────────────────────────────────────

def _cell(value: Any) -> str:
    if value is None:
        return ""
    if isinstance(value, float) and value.is_integer():
        value = int(value)
    return re.sub(r"\s+", " ", str(value)).strip()


def parse_rows(rows: Iterable[Iterable[Any]]) -> dict[str, Any]:
    """Строки таблицы → [{fullName, subgroup}].

    Ищем заголовок («ФИО», «Фамилия», «Имя», «Отчество», «Подгруппа»). Без заголовка берём
    в каждой строке первую ячейку, похожую на ФИО, а подгруппу — только правее неё: слева
    обычно стоит порядковый номер, и его нельзя принять за подгруппу.
    """
    table = [[_cell(value) for value in row] for row in rows]
    table = [row for row in table if any(row)]
    header_at, columns = None, {}
    for index, row in enumerate(table[:10]):
        found = {}
        for column, value in enumerate(row):
            low = value.lower()
            if HEADER_NAME.match(low) and "name" not in found:
                found["name"] = column
            elif low.startswith("фамил"):
                found["last"] = column
            elif low.startswith("имя"):
                found["first"] = column
            elif low.startswith("отчеств"):
                found["middle"] = column
            elif "подгр" in low:
                found["subgroup"] = column
        if "name" in found or "last" in found:
            header_at, columns = index, found
            break

    people: list[dict[str, str]] = []
    skipped: list[str] = []
    seen: set[str] = set()
    body = table[header_at + 1:] if header_at is not None else table
    for row in body:
        get = lambda key: row[columns[key]] if key in columns and columns[key] < len(row) else ""  # noqa: E731
        name_column = -1
        if "name" in columns:
            raw, name_column = get("name"), columns["name"]
        elif "last" in columns:
            raw, name_column = " ".join(filter(None, (get("last"), get("first"), get("middle")))), columns["last"]
        else:
            raw = ""
            for column, value in enumerate(row):
                if pretty_name(value):
                    raw, name_column = value, column
                    break
        name = pretty_name(raw)
        if not name:
            if any(row):
                skipped.append(" · ".join(value for value in row if value)[:80])
            continue
        key = norm_name(name)
        if key in seen:
            continue
        seen.add(key)
        if "subgroup" in columns:
            subgroup = norm_subgroup(get("subgroup"))
        else:
            subgroup = next((norm_subgroup(value) for value in row[name_column + 1:]
                             if re.fullmatch(r"\d|подгр\w*\.?\s*\d|\d\s*подгр\w*\.?|i{1,3}|iv", value.lower())), "")
        people.append({"fullName": name, "subgroup": subgroup})
    if len(people) > MAX_STUDENTS:
        raise AttendanceError(f"В списке больше {MAX_STUDENTS} человек — похоже, это не одна группа.")
    counts: dict[str, int] = {}
    for person in people:
        counts[person["subgroup"] or "без подгруппы"] = counts.get(person["subgroup"] or "без подгруппы", 0) + 1
    return {"rows": people, "skipped": skipped[:20], "subgroups": counts}


def parse_text(text: str) -> dict[str, Any]:
    """Вставленный список: по человеку в строке; подгруппа — через табуляцию, «;» или в конце строки."""
    rows = []
    for line in str(text or "").splitlines():
        line = line.strip()
        if not line:
            continue
        parts = [part.strip() for part in re.split(r"\t|;", line)]
        if len(parts) == 1:
            match = re.match(r"^(.*?)[\s,]+(\d)$", line)      # «Иванов Иван 1»
            parts = [match.group(1), match.group(2)] if match else [re.sub(r"^\d+[.)]\s*", "", line)]
        rows.append([re.sub(r"^\d+[.)]\s*", "", parts[0])] + parts[1:])
    return parse_rows(rows)


def parse_file(name: str, data: bytes) -> dict[str, Any]:
    if not data:
        raise AttendanceError("Файл пустой.")
    if len(data) > MAX_FILE_BYTES:
        raise AttendanceError("Файл больше 2 МБ — для списка группы это слишком много.")
    lower = (name or "").lower()
    try:
        if lower.endswith(".xlsx") or data[:2] == b"PK":
            import openpyxl

            _check_xlsx_size(data)
            book = openpyxl.load_workbook(io.BytesIO(data), read_only=True, data_only=True)
            try:
                sheet = book.worksheets[0]
                return parse_rows(sheet.iter_rows(values_only=True, max_row=300))
            finally:
                book.close()
        if lower.endswith(".xls"):
            import xlrd

            sheet = xlrd.open_workbook(file_contents=data).sheet_by_index(0)
            return parse_rows(sheet.row_values(index) for index in range(min(sheet.nrows, 300)))
    except AttendanceError:
        raise
    except Exception as error:
        log.info("attendance: file not parsed: %r", error)
        raise AttendanceError("Не получилось прочитать файл. Сохраните его как .xlsx или .csv.")
    return parse_csv(data)


def _check_xlsx_size(data: bytes) -> None:
    """Размер книги после распаковки — по оглавлению ZIP, без распаковки."""
    import zipfile

    try:
        with zipfile.ZipFile(io.BytesIO(data)) as archive:
            parts = archive.infolist()
    except zipfile.BadZipFile:
        return                                       # не ZIP — openpyxl сам скажет, что файл не читается
    if len(parts) > MAX_XLSX_PARTS or sum(part.file_size for part in parts) > MAX_XLSX_UNPACKED:
        raise AttendanceError("Файл слишком большой после распаковки — для списка группы так не бывает. "
                              "Оставьте в книге только лист со списком или сохраните его как .csv.")


def parse_csv(data: bytes) -> dict[str, Any]:
    for encoding in ("utf-8-sig", "cp1251"):
        try:
            text = data.decode(encoding)
            break
        except UnicodeDecodeError:
            continue
    else:
        raise AttendanceError("Не получилось прочитать файл: неизвестная кодировка.")
    try:
        dialect = csv.Sniffer().sniff(text[:2000], delimiters=",;\t")
    except csv.Error:
        dialect = csv.excel
    return parse_rows(csv.reader(io.StringIO(text), dialect))


def google_csv_url(link: str) -> str:
    """Ссылка на Google Таблицу → адрес выгрузки CSV нужного листа.

    Качаем только docs.google.com и собираем адрес сами: произвольные ссылки сервер не открывает.
    """
    text = (link or "").strip()
    match = GOOGLE_SHEET.match(text)
    if not match:
        raise AttendanceError("Нужна ссылка вида https://docs.google.com/spreadsheets/d/…")
    gid = re.search(r"[#&?]gid=(\d+)", text)
    return (f"https://docs.google.com/spreadsheets/d/{match.group(1)}/export?format=csv"
            + (f"&gid={gid.group(1)}" if gid else ""))


# ── Список группы ───────────────────────────────────────────────────────────

def _student(row: sqlite3.Row) -> dict[str, Any]:
    return {"id": row["id"], "fullName": row["full_name"], "subgroup": row["subgroup"], "userId": row["user_id"]}


def roster(group: str, institution: str = "sibsutis") -> list[dict[str, Any]]:
    connection = _require()
    try:
        rows = connection.execute(
            "SELECT * FROM att_students WHERE institution=? AND study_group=? AND active=1",
            (institution, group)).fetchall()
        # ФИО зашифрованы — порядок считаем после расшифровки.
        rows.sort(key=lambda row: (row["position"], field_crypto.normalize(row["full_name"])))
        return [_student(row) for row in rows]
    finally:
        connection.close()


def save_roster(group: str, people: list[dict[str, Any]], institution: str = "sibsutis") -> dict[str, int]:
    """Новый список: те же люди сохраняют строки (и отметки), пропавшие скрываются, не удаляются."""
    clean: list[tuple[str, str]] = []
    seen = set()
    for person in people:
        name = pretty_name(person.get("fullName", ""))
        if not name or norm_name(name) in seen:
            continue
        seen.add(norm_name(name))
        clean.append((name, norm_subgroup(person.get("subgroup", ""))))
    if not clean:
        raise AttendanceError("В списке нет ни одного ФИО.")
    if len(clean) > MAX_STUDENTS:
        raise AttendanceError(f"В списке больше {MAX_STUDENTS} человек.")
    connection = _require()
    counts = {"added": 0, "updated": 0, "removed": 0, "total": len(clean)}
    try:
        connection.execute("BEGIN IMMEDIATE")
        existing = {row["norm_name"]: row for row in connection.execute(
            "SELECT * FROM att_students WHERE institution=? AND study_group=?", (institution, group))}
        now = time.time()
        for position, (name, subgroup) in enumerate(clean):
            row = existing.pop(norm_name(name), None)
            if row:
                connection.execute("UPDATE att_students SET full_name=?, subgroup=?, position=?, active=1, updated_at=? "
                                   "WHERE id=?", (field_crypto.seal(name), subgroup, position, now, row["id"]))
                counts["updated"] += 1
            else:
                connection.execute(
                    "INSERT INTO att_students(institution, study_group, full_name, norm_name, subgroup, position, "
                    "created_at, updated_at) VALUES(?,?,?,?,?,?,?,?)",
                    (institution, group, field_crypto.seal(name), field_crypto.seal(norm_name(name)), subgroup,
                     position, now, now))
                counts["added"] += 1
        for row in existing.values():
            if row["active"]:
                connection.execute("UPDATE att_students SET active=0, updated_at=? WHERE id=?", (now, row["id"]))
                counts["removed"] += 1
        connection.commit()
    finally:
        connection.close()
    return counts


def update_student(group: str, student_id: int, subgroup: Optional[str] = None, remove: bool = False,
                   institution: str = "sibsutis") -> None:
    connection = _require()
    try:
        row = connection.execute("SELECT id FROM att_students WHERE id=? AND institution=? AND study_group=? AND active=1",
                                 (student_id, institution, group)).fetchone()
        if not row:
            raise AttendanceError("Такого студента в списке группы нет.")
        if remove:
            connection.execute("UPDATE att_students SET active=0, updated_at=? WHERE id=?", (time.time(), student_id))
        elif subgroup is not None:
            connection.execute("UPDATE att_students SET subgroup=?, updated_at=? WHERE id=?",
                               (norm_subgroup(subgroup), time.time(), student_id))
        connection.commit()
    finally:
        connection.close()


def _short_name(full: str) -> str:
    return " ".join(full.split()[:2])


def _unique_names(rows, key):
    result = {}
    for row in rows:
        name = key(row)
        result[name] = None if name in result else row
    return result


def link_users(group: str, members: list[dict[str, Any]], institution: str = "sibsutis") -> dict[str, int]:
    """Подтверждённые студенты Timora ↔ строки списка по ФИО.

    Сначала полное совпадение; если в одном из списков нет отчества — по фамилии и имени,
    но только когда такое сочетание единственное с обеих сторон.
    Возвращает {userId: studentId}.
    """
    connection = _require()
    links: dict[str, int] = {}
    try:
        rows = connection.execute("SELECT * FROM att_students WHERE institution=? AND study_group=? AND active=1",
                                  (institution, group)).fetchall()
        names = {m["userId"]: norm_name(m["fullName"]) for m in members}
        full_count = Counter(names.values())
        short_count = Counter(_short_name(name) for name in names.values())
        by_full = _unique_names(rows, lambda row: row["norm_name"])
        by_short = _unique_names(rows, lambda row: _short_name(row["norm_name"]))
        for user_id, full in names.items():
            if not full or full_count[full] != 1:
                continue
            row = by_full.get(full)
            short = _short_name(full)
            if row is None and short_count[short] == 1:
                candidate = by_short.get(short)
                if candidate is not None and short in (full, candidate["norm_name"]):
                    row = candidate
            if row is not None:
                links[user_id] = row["id"]
        # Устаревшая привязка не должна открывать журнал при появлении тёзки.
        stale = [(r["id"], r["user_id"]) for r in rows if r["user_id"] and links.get(r["user_id"]) != r["id"]]
        if stale:
            connection.executemany("UPDATE att_students SET user_id=NULL WHERE id=? AND user_id=?", stale)
        for user_id, student_id in links.items():
            connection.execute("UPDATE att_students SET user_id=NULL WHERE user_id=? AND id<>?", (user_id, student_id))
            connection.execute("UPDATE att_students SET user_id=? WHERE id=?", (user_id, student_id))
        connection.commit()
        return links
    finally:
        connection.close()


def in_roster(group: str, full_name: str, institution: str = "sibsutis",
              people: Optional[list[dict[str, Any]]] = None) -> bool:
    """Есть ли ФИО в списке группы. people — уже загруженный список (для проверки многих заявок)."""
    key = norm_name(full_name)
    if not key:
        return False
    short = _short_name(key)
    students = roster(group, institution) if people is None else people
    matches = [norm_name(person["fullName"]) for person in students]
    if key in matches:
        return matches.count(key) == 1
    possible = [other for other in matches if _short_name(other) == short]
    return len(possible) == 1 and short in (key, possible[0])



# ── Вид таблицы и предметы ──────────────────────────────────────────────────

def scheme(group: str, institution: str = "sibsutis") -> str:
    connection = _require()
    try:
        row = connection.execute("SELECT scheme FROM att_groups WHERE institution=? AND study_group=?",
                                 (institution, group)).fetchone()
        return row["scheme"] if row and row["scheme"] in SCHEMES else DEFAULT_SCHEME
    finally:
        connection.close()


def set_scheme(group: str, value: str, institution: str = "sibsutis") -> str:
    if value not in SCHEMES:
        raise AttendanceError("Неизвестный вид таблицы.")
    connection = _require()
    try:
        connection.execute("INSERT INTO att_groups(institution, study_group, scheme, updated_at) VALUES(?,?,?,?) "
                           "ON CONFLICT(institution, study_group) DO UPDATE SET scheme=excluded.scheme, "
                           "updated_at=excluded.updated_at", (institution, group, value, time.time()))
        connection.commit()
    finally:
        connection.close()
    return value


def _field(item: Any, name: str) -> Any:
    return item.get(name) if isinstance(item, dict) else getattr(item, name, None)


def occurrences(days: dict[str, list[Any]]) -> dict[tuple[str, str, str], list[dict[str, str]]]:
    """Расписание семестра → {(предмет, тип, подгруппа): [занятия по датам]}.

    У пары по подгруппам — отдельный предмет на каждую подгруппу: у них свои журналы.
    """
    found: dict[tuple[str, str, str], list[dict[str, str]]] = {}
    for label, lessons in days.items():
        try:
            day = datetime.strptime(label, "%d.%m.%Y").date().isoformat()
        except ValueError:
            continue
        for lesson in lessons or []:
            if _field(lesson, "status") == "canceled":
                continue
            name = re.sub(r"\s+", " ", str(_field(lesson, "name") or "")).strip()
            kind = re.sub(r"\s+", " ", str(_field(lesson, "type") or "")).strip()
            if not name or any(word in kind.lower() for word in EXCLUDED_TYPES):
                continue
            parts = _field(lesson, "subgroups") or []
            room = str(_field(lesson, "room") or "")
            labels = [(str(_field(part, "subgroup") or ""), str(_field(part, "room") or room)) for part in parts] or [("", room)]
            for subgroup, where in labels:
                entry = {"date": day, "start": str(_field(lesson, "start") or ""), "end": str(_field(lesson, "end") or ""),
                         "room": where}
                bucket = found.setdefault((name, kind, subgroup), [])
                if not any(e["date"] == day and e["start"] == entry["start"] for e in bucket):
                    bucket.append(entry)
    # Предмет шёл всей группой, а потом разделился на подгруппы (так бывает в начале семестра):
    # общие пары входят в журнал каждой подгруппы, отдельного журнала «вся группа» не нужно.
    for (name, kind, subgroup) in [key for key in found if key[2] == ""]:
        split = [key for key in found if key[:2] == (name, kind) and key[2]]
        if not split:
            continue
        common = found.pop((name, kind, ""))
        for key in split:
            taken = {(entry["date"], entry["start"]) for entry in found[key]}
            found[key].extend(entry for entry in common if (entry["date"], entry["start"]) not in taken)
    for bucket in found.values():
        bucket.sort(key=lambda entry: (entry["date"], entry["start"]))
    return found


def sync_subjects(group: str, found: dict[tuple[str, str, str], list[dict[str, str]]],
                  institution: str = "sibsutis") -> list[dict[str, Any]]:
    """Предметы из расписания ↔ строки базы (id нужен отметкам). Новые — отслеживаются сразу."""
    connection = _require()
    try:
        now = time.time()
        for discipline, kind, subgroup in found:
            connection.execute("INSERT OR IGNORE INTO att_subjects(institution, study_group, discipline, lesson_type, "
                               "subgroup, created_at) VALUES(?,?,?,?,?,?)",
                               (institution, group, discipline, kind, subgroup, now))
        connection.commit()
        rows = connection.execute("SELECT * FROM att_subjects WHERE institution=? AND study_group=?",
                                  (institution, group)).fetchall()
    finally:
        connection.close()
    subjects = []
    for row in rows:
        key = (row["discipline"], row["lesson_type"], row["subgroup"])
        if key not in found:
            continue          # предмет пропал из расписания — журнал не показываем, отметки остаются в базе
        subjects.append({"id": row["id"], "discipline": row["discipline"], "type": row["lesson_type"],
                         "subgroup": row["subgroup"], "tracked": bool(row["tracked"]),
                         "mode": row["mode"] if row["mode"] in MODES else "", "occurrences": found[key]})
    subjects.sort(key=lambda s: (s["discipline"].lower(), s["type"], s["subgroup"]))
    return subjects


def set_tracked(group: str, subject_id: int, tracked: bool, institution: str = "sibsutis") -> None:
    connection = _require()
    try:
        cursor = connection.execute("UPDATE att_subjects SET tracked=? WHERE id=? AND institution=? AND study_group=?",
                                    (1 if tracked else 0, subject_id, institution, group))
        if not cursor.rowcount:
            raise AttendanceError("Такого предмета у группы нет.")
        connection.commit()
    finally:
        connection.close()


# ── Отметки ─────────────────────────────────────────────────────────────────

def students_for(subject: dict[str, Any], people: list[dict[str, Any]]) -> list[dict[str, Any]]:
    """Журнал подгруппы: её студенты и те, кому подгруппа ещё не назначена."""
    if not subject["subgroup"]:
        return people
    return [p for p in people if p["subgroup"] in ("", subject["subgroup"])]


def _start_time(entry):
    value = str(entry.get("start") or "").strip()
    if not re.fullmatch(r"(?:[01]?\d|2[0-3]):[0-5]\d", value):
        return None
    try:
        return datetime.fromisoformat(f"{entry['date']}T{value.zfill(5)}")
    except (KeyError, ValueError):
        return None


def _now_nsk():
    return datetime.now(ZoneInfo("Asia/Novosibirsk")).replace(tzinfo=None)


def held(subject: dict[str, Any], today: date) -> list[dict[str, str]]:
    # Для прошедших дат журнал целиком, для текущей — до начала соответствующей пары.
    cutoff = min(_now_nsk(), datetime.combine(today, datetime.max.time()))
    return [entry for entry in subject["occurrences"]
            if (start := _start_time(entry)) is not None and start <= cutoff]


def _marks(connection: sqlite3.Connection, subject_id: int) -> dict[tuple[str, str, int], str]:
    rows = connection.execute("SELECT day, start, student_id, status FROM att_marks WHERE subject_id=?", (subject_id,))
    return {(row["day"], row["start"], row["student_id"]): row["status"] for row in rows}


def _via(connection: sqlite3.Connection, subject_id: int) -> dict[tuple[str, str, int], str]:
    """Как студент отметился сам: «self», «code», «geo:42» (метров до корпуса). Отметки старосты не попадают."""
    rows = connection.execute("SELECT day, start, student_id, source, distance FROM att_marks WHERE subject_id=? "
                              "AND source IN ('self','code','geo','geo_code')", (subject_id,))
    return {(row["day"], row["start"], row["student_id"]):
            f"{row['source']}:{row['distance']}" if row["distance"] is not None else row["source"] for row in rows}


def percent(statuses: list[str], held_count: int, scheme_name: str) -> Optional[int]:
    """Процент посещения. «Уважительная» не считается. При виде «н» пустая клетка — «был»."""
    present = statuses.count("present")
    absent = statuses.count("absent")
    if scheme_name == "n":
        present = held_count - absent - statuses.count("excused")
    total = present + absent
    return round(present * 100 / total) if total > 0 else None


def journal(group: str, subject: dict[str, Any], people: list[dict[str, Any]], today: date,
            institution: str = "sibsutis") -> dict[str, Any]:
    columns = held(subject, today)
    students = students_for(subject, people)
    kind = scheme(group, institution)
    connection = _require()
    try:
        marks = _marks(connection, subject["id"])
        via = _via(connection, subject["id"])
    finally:
        connection.close()
    rows = []
    for person in students:
        statuses = [marks.get((c["date"], c["start"], person["id"]), "") for c in columns]
        rows.append({**person, "marks": statuses, "percent": percent(statuses, len(columns), kind),
                     "via": [via.get((c["date"], c["start"], person["id"]), "") for c in columns]})
    return {"subject": {key: subject.get(key, "") for key in ("id", "discipline", "type", "subgroup", "tracked", "mode")},
            "scheme": kind, "columns": columns, "students": rows,
            "upcoming": len(subject["occurrences"]) - len(columns)}


def _valid_occurrence(subject: dict[str, Any], day: str, start: str, today: date, *, checkin=False) -> None:
    # Самостоятельная отметка разрешена за 10 минут до пары, окно проверено в check_in.
    entries = subject["occurrences"] if checkin else held(subject, today)
    if day > today.isoformat() or not any(c.get("date") == day and c.get("start") == start
                                         and _start_time(c) is not None for c in entries):
        raise AttendanceError("Такой пары в расписании нет или она ещё не прошла.")


def set_mark(group: str, subject: dict[str, Any], day: str, start: str, student_id: int, status: str,
             actor: str, people: list[dict[str, Any]], today: date, source: str = "starosta",
             geo: Optional[dict[str, Any]] = None) -> str:
    """Одна клетка журнала. status «» — очистить."""
    if status not in STATUSES + ("",):
        raise AttendanceError("Неизвестная отметка.")
    _valid_occurrence(subject, day, start, today, checkin=source != "starosta")
    if student_id not in {p["id"] for p in students_for(subject, people)}:
        raise AttendanceError("Этого студента нет в журнале предмета.")
    connection = _require()
    try:
        connection.execute("BEGIN IMMEDIATE")
        row = connection.execute("SELECT status FROM att_marks WHERE subject_id=? AND day=? AND start=? AND student_id=?",
                                 (subject["id"], day, start, student_id)).fetchone()
        old = row["status"] if row else ""
        if old != status:
            if status:
                connection.execute(
                    "INSERT INTO att_marks(subject_id, day, start, student_id, status, source, by_user, at, distance, accuracy) "
                    "VALUES(?,?,?,?,?,?,?,?,?,?) ON CONFLICT(subject_id, day, start, student_id) DO UPDATE SET "
                    "status=excluded.status, source=excluded.source, by_user=excluded.by_user, at=excluded.at, "
                    "distance=excluded.distance, accuracy=excluded.accuracy",
                    (subject["id"], day, start, student_id, status, source, actor, time.time(),
                     (geo or {}).get("distance"), (geo or {}).get("accuracy")))
            else:
                connection.execute("DELETE FROM att_marks WHERE subject_id=? AND day=? AND start=? AND student_id=?",
                                   (subject["id"], day, start, student_id))
            connection.execute("INSERT INTO att_mark_log(subject_id, day, start, student_id, old, new, by_user, at) "
                               "VALUES(?,?,?,?,?,?,?,?)", (subject["id"], day, start, student_id, old, status, actor, time.time()))
        connection.commit()
    finally:
        connection.close()
    return status


def set_column(group: str, subject: dict[str, Any], day: str, start: str, status: str, actor: str,
               people: list[dict[str, Any]], today: date) -> int:
    """«Все были» на одну пару: заполняет только пустые клетки — чужие отметки не трогаем."""
    if status not in STATUSES:
        raise AttendanceError("Неизвестная отметка.")
    _valid_occurrence(subject, day, start, today)
    connection = _require()
    changed = 0
    try:
        connection.execute("BEGIN IMMEDIATE")
        marked = {row["student_id"] for row in connection.execute(
            "SELECT student_id FROM att_marks WHERE subject_id=? AND day=? AND start=?", (subject["id"], day, start))}
        now = time.time()
        for person in students_for(subject, people):
            if person["id"] in marked:
                continue
            connection.execute("INSERT INTO att_marks(subject_id, day, start, student_id, status, source, by_user, at) "
                               "VALUES(?,?,?,?,?,?,?,?)", (subject["id"], day, start, person["id"], status, "starosta", actor, now))
            connection.execute("INSERT INTO att_mark_log(subject_id, day, start, student_id, old, new, by_user, at) "
                               "VALUES(?,?,?,?,?,?,?,?)", (subject["id"], day, start, person["id"], "", status, actor, now))
            changed += 1
        connection.commit()
    finally:
        connection.close()
    return changed


# ── Отметка студентом: способ, окно, код в аудитории ────────────────────────

def _group_row(connection: sqlite3.Connection, group: str, institution: str) -> sqlite3.Row:
    connection.execute("INSERT OR IGNORE INTO att_groups(institution, study_group, updated_at) VALUES(?,?,?)",
                       (institution, group, time.time()))
    return connection.execute("SELECT * FROM att_groups WHERE institution=? AND study_group=?",
                              (institution, group)).fetchone()


def group_mode(group: str, institution: str = "sibsutis") -> str:
    connection = _require()
    try:
        row = connection.execute("SELECT mode FROM att_groups WHERE institution=? AND study_group=?",
                                 (institution, group)).fetchone()
        return row["mode"] if row and row["mode"] in MODES else DEFAULT_MODE
    finally:
        connection.close()


def set_group_mode(group: str, mode: str, institution: str = "sibsutis") -> str:
    if mode not in MODES:
        raise AttendanceError("Неизвестный способ отметки.")
    connection = _require()
    try:
        _group_row(connection, group, institution)
        connection.execute("UPDATE att_groups SET mode=?, updated_at=? WHERE institution=? AND study_group=?",
                           (mode, time.time(), institution, group))
        connection.commit()
    finally:
        connection.close()
    return mode


def group_radius(group: str, institution: str = "sibsutis") -> int:
    connection = _require()
    try:
        row = connection.execute("SELECT radius FROM att_groups WHERE institution=? AND study_group=?",
                                 (institution, group)).fetchone()
        return row["radius"] if row and row["radius"] in RADII else DEFAULT_RADIUS
    finally:
        connection.close()


def set_group_radius(group: str, radius: int, institution: str = "sibsutis") -> int:
    if radius not in RADII:
        raise AttendanceError("Радиус может быть 50, 75 или 100 метров.")
    connection = _require()
    try:
        _group_row(connection, group, institution)
        connection.execute("UPDATE att_groups SET radius=?, updated_at=? WHERE institution=? AND study_group=?",
                           (radius, time.time(), institution, group))
        connection.commit()
    finally:
        connection.close()
    return radius


def group_points(group: str, institution: str = "sibsutis") -> list[dict[str, Any]]:
    """Точки отметки, выбранные старостой. Пусто — отмечаемся у корпусов вуза, как раньше."""
    import json

    connection = _require()
    try:
        row = connection.execute("SELECT geo_points FROM att_groups WHERE institution=? AND study_group=?",
                                 (institution, group)).fetchone()
    finally:
        connection.close()
    try:
        points = json.loads(row["geo_points"]) if row and row["geo_points"] else []
    except ValueError:
        return []
    return [p for p in points if isinstance(p, dict) and "lat" in p and "lon" in p][:MAX_POINTS]


def set_group_points(group: str, points: list[dict[str, Any]], institution: str = "sibsutis") -> list[dict[str, Any]]:
    """Сохраняет до трёх точек. Пустой список возвращает отметку у корпусов вуза."""
    import json

    if len(points) > MAX_POINTS:
        raise AttendanceError(f"Можно выбрать не больше {MAX_POINTS} точек.")
    clean = []
    for number, point in enumerate(points, 1):
        try:
            lat, lon = float(point.get("lat")), float(point.get("lon"))
        except (TypeError, ValueError, AttributeError):
            raise AttendanceError("Не получилось прочитать точку на карте — поставьте её ещё раз.")
        if not (math.isfinite(lat) and math.isfinite(lon) and -90 <= lat <= 90 and -180 <= lon <= 180):
            raise AttendanceError("Не получилось прочитать точку на карте — поставьте её ещё раз.")
        if distance_m(lat, lon, *CAMPUS_CENTER) > MAX_POINT_KM * 1000:
            raise AttendanceError(f"Точка {number} дальше {MAX_POINT_KM} км от вуза — проверьте, туда ли вы нажали.")
        title = re.sub(r"\s+", " ", str(point.get("title") or "")).strip()[:40] or f"Точка {number}"
        clean.append({"lat": round(lat, 6), "lon": round(lon, 6), "title": title})
    connection = _require()
    try:
        _group_row(connection, group, institution)
        connection.execute("UPDATE att_groups SET geo_points=?, updated_at=? WHERE institution=? AND study_group=?",
                           (json.dumps(clean, ensure_ascii=False) if clean else "", time.time(), institution, group))
        connection.commit()
    finally:
        connection.close()
    return clean


def set_subject_mode(group: str, subject_id: int, mode: str, institution: str = "sibsutis") -> None:
    """Свой способ отметки у предмета; «» — как у группы."""
    if mode and mode not in MODES:
        raise AttendanceError("Неизвестный способ отметки.")
    connection = _require()
    try:
        cursor = connection.execute("UPDATE att_subjects SET mode=? WHERE id=? AND institution=? AND study_group=?",
                                    (mode, subject_id, institution, group))
        if not cursor.rowcount:
            raise AttendanceError("Такого предмета у группы нет.")
        connection.commit()
    finally:
        connection.close()


def effective_mode(subject: dict[str, Any], default: str) -> str:
    return subject.get("mode") or default


def window(occurrence: dict[str, str]) -> tuple[datetime, datetime]:
    """Когда можно отметиться на пару (время Новосибирска, без часового пояса)."""
    start = _start_time(occurrence)
    if start is None:
        raise AttendanceError("В расписании не указано точное время начала пары.")
    return start - OPEN_BEFORE, start + CLOSE_AFTER


def sites_for(room: str) -> list[str]:
    """Корпуса, у которых можно отметиться на пару. Аудитория без корпуса — у любого корпуса СибГУТИ."""
    corpora = CORPUS.findall(room or "")
    return [key for key, site in CAMPUS.items() if set(corpora) & set(site["corpora"])] or list(CAMPUS)


def place_title(room: str, points: Optional[list[dict[str, Any]]] = None) -> str:
    if points:
        return f"«{points[0]['title']}»" if len(points) == 1 else "мест, которые выбрал староста"
    keys = sites_for(room)
    return CAMPUS[keys[0]]["title"] if len(keys) == 1 else "корпусов СибГУТИ"


def distance_m(lat1: float, lon1: float, lat2: float, lon2: float) -> float:
    """Расстояние по прямой (формула гаверсинусов), метры."""
    phi1, phi2 = math.radians(lat1), math.radians(lat2)
    a = (math.sin((phi2 - phi1) / 2) ** 2
         + math.cos(phi1) * math.cos(phi2) * math.sin(math.radians(lon2 - lon1) / 2) ** 2)
    return 2 * 6_371_000 * math.asin(math.sqrt(a))


def geo_check(room: str, location: Optional[dict[str, Any]], radius: int = DEFAULT_RADIUS,
              points: Optional[list[dict[str, Any]]] = None) -> dict[str, Any]:
    """Рядом ли студент с корпусом пары. Возвращает то, что сохраним: расстояние и точность, без координат.

    Координаты сообщает сам телефон студента, и сервер проверить их не может — это предел любой отметки по
    геолокации. Поэтому здесь проверяется всё, что проверить можно (точность, пределы, нулевые координаты
    заглушки), а надёжный способ для строгих групп — «Геолокация и код»: код знает только староста.
    """
    if not location:
        raise AttendanceError("Нужна геолокация: разрешите Timora доступ к местоположению и попробуйте ещё раз.")
    try:
        lat, lon = float(location.get("lat")), float(location.get("lon"))
        accuracy = location.get("accuracy")
        accuracy = float(accuracy) if accuracy not in (None, "") else None
    except (TypeError, ValueError):
        raise AttendanceError("Не получилось прочитать геолокацию — попробуйте ещё раз.")
    if not (math.isfinite(lat) and math.isfinite(lon) and -90 <= lat <= 90 and -180 <= lon <= 180) \
            or (lat == 0 and lon == 0):        # (0, 0) — координаты заглушки, а не точка на карте
        raise AttendanceError("Не получилось прочитать геолокацию — попробуйте ещё раз.")
    if accuracy is not None and (not math.isfinite(accuracy) or accuracy < 0):
        accuracy = None
    if accuracy is not None and accuracy > MAX_ACCURACY:
        raise AttendanceError(f"Геолокация слишком неточная (±{round(accuracy)} м). Включите точное местоположение "
                              "и попробуйте ещё раз, лучше у окна.")
    if points:
        distance = min(distance_m(lat, lon, p["lat"], p["lon"]) for p in points)
    else:
        distance = min(distance_m(lat, lon, *point) for key in sites_for(room) for point in CAMPUS[key]["points"])
    if distance - min(accuracy or 0, GPS_ALLOWANCE) > radius:
        raise AttendanceError(f"Вы примерно в {round(distance)} м от {place_title(room, points)}, а отметиться можно в радиусе "
                              f"{radius} м. Если вы на паре — попробуйте ещё раз у окна или скажите старосте.")
    return {"distance": round(distance), "accuracy": round(accuracy) if accuracy is not None else None}


def _secret(group: str, institution: str) -> bytes:
    connection = _require()
    try:
        row = _group_row(connection, group, institution)
        secret = row["code_secret"]
        if not secret:
            secret = secrets.token_hex(16)
            connection.execute("UPDATE att_groups SET code_secret=? WHERE institution=? AND study_group=? AND code_secret=''",
                               (secret, institution, group))
            secret = connection.execute("SELECT code_secret FROM att_groups WHERE institution=? AND study_group=?",
                                        (institution, group)).fetchone()["code_secret"]
        connection.commit()
        return secret.encode()
    finally:
        connection.close()


def _code(secret: bytes, subject_id: int, day: str, start: str, counter: int) -> str:
    digest = hmac.new(secret, f"{subject_id}|{day}|{start}|{counter}".encode(), hashlib.sha256).hexdigest()
    return f"{int(digest[:8], 16) % 10000:04d}"


def code_at(group: str, subject_id: int, day: str, start: str, moment: float,
            institution: str = "sibsutis") -> tuple[str, int]:
    """Код для экрана старосты и сколько секунд он ещё действует."""
    counter = int(moment // CODE_PERIOD)
    left = CODE_PERIOD - int(moment % CODE_PERIOD)
    return _code(_secret(group, institution), subject_id, day, start, counter), left


def code_ok(group: str, subject_id: int, day: str, start: str, code: str, moment: float,
            institution: str = "sibsutis") -> bool:
    """Подходит текущий код и предыдущий: студент мог начать вводить, пока код сменился."""
    code = re.sub(r"\D", "", str(code or ""))
    if len(code) != 4:
        return False
    secret, counter = _secret(group, institution), int(moment // CODE_PERIOD)
    return any(hmac.compare_digest(code, _code(secret, subject_id, day, start, c)) for c in (counter, counter - 1))


def student_of(group: str, user_id: str, institution: str = "sibsutis") -> Optional[dict[str, Any]]:
    """Строка списка группы, привязанная к студенту Timora."""
    connection = _require()
    try:
        row = connection.execute("SELECT * FROM att_students WHERE institution=? AND study_group=? AND active=1 "
                                 "AND user_id=?", (institution, group, user_id)).fetchone()
        return _student(row) if row else None
    finally:
        connection.close()


def _student_marks(subject_ids: list[int], student_id: int) -> dict[tuple[int, str, str], sqlite3.Row]:
    if not subject_ids:
        return {}
    connection = _require()
    try:
        rows = connection.execute(
            f"SELECT subject_id, day, start, status, source, at FROM att_marks WHERE student_id=? "
            f"AND subject_id IN ({','.join('?' * len(subject_ids))})", (student_id, *subject_ids)).fetchall()
        return {(row["subject_id"], row["day"], row["start"]): row for row in rows}
    finally:
        connection.close()


def my_classes(subjects: list[dict[str, Any]], student: dict[str, Any], now: datetime,
               default_mode: str, radius: int = DEFAULT_RADIUS,
               points: Optional[list[dict[str, Any]]] = None) -> list[dict[str, Any]]:
    """Сегодняшние пары студента, которые ведёт староста: способ, окно отметки и уже поставленная отметка."""
    today = now.date().isoformat()
    mine = [s for s in subjects if s["tracked"] and students_for(s, [student])]
    marks = _student_marks([s["id"] for s in mine], student["id"])
    classes = []
    for subject in mine:
        for entry in subject["occurrences"]:
            if entry.get("date") != today or _start_time(entry) is None:
                continue
            opens, closes = window(entry)
            mark = marks.get((subject["id"], entry["date"], entry["start"]))
            mode = effective_mode(subject, default_mode)
            classes.append({
                "subjectId": subject["id"], "name": subject["discipline"], "type": subject["type"],
                "subgroup": subject["subgroup"], "date": entry["date"], "start": entry["start"], "end": entry["end"],
                "mode": mode, "room": entry.get("room", ""),
                "place": place_title(entry.get("room", ""), points) if mode in GEO_MODES else "",
                "radius": radius if mode in GEO_MODES else None,
                "opens": opens.isoformat(timespec="minutes"), "closes": closes.isoformat(timespec="minutes"),
                "open": opens <= now <= closes,
                "status": mark["status"] if mark else "",
                "markedBy": mark["source"] if mark else "",
                "markedAt": mark["at"] if mark else None,
            })
    classes.sort(key=lambda item: item["opens"])
    return classes


_CODE_TRIES: dict[tuple, list[float]] = {}
# Потолок словаря неверных кодов (Kimi TQA-007): записи старше часа уже ничего не ограничивают и вычищаются,
# когда словарь разрастается. Ключ — студент + пара, так что вытеснить свою же запись подбором не выйдет.
CODE_TRIES_LIMIT = 10_000


def _remember_tries(key: tuple, tries: list[float], now: float) -> None:
    _CODE_TRIES.pop(key, None)
    _CODE_TRIES[key] = tries
    if len(_CODE_TRIES) <= CODE_TRIES_LIMIT:
        return
    for old in [k for k, stamps in _CODE_TRIES.items() if not stamps or now - stamps[-1] >= 3600]:
        _CODE_TRIES.pop(old, None)
    while len(_CODE_TRIES) > CODE_TRIES_LIMIT:
        _CODE_TRIES.pop(next(iter(_CODE_TRIES)))


def checkin(group: str, subject: dict[str, Any], day: str, start: str, student: dict[str, Any], code: str,
            now: datetime, default_mode: str, actor: str, institution: str = "sibsutis",
            location: Optional[dict[str, Any]] = None, radius: int = DEFAULT_RADIUS,
            points: Optional[list[dict[str, Any]]] = None) -> str:
    """Студент отмечается сам. Отметку старосты («не был», «уважительная») не перебивает.

    Сначала проверяем геолокацию (если нужна), потом код: неудачная геолокация не тратит попытки кода.
    """
    mode = effective_mode(subject, default_mode)
    if mode == "starosta":
        raise AttendanceError("На этом предмете отмечает староста.")
    occurrence = next((e for e in subject["occurrences"] if e["date"] == day and e["start"] == start), None)
    if not occurrence or day != now.date().isoformat():
        raise AttendanceError("Отметиться можно только на сегодняшней паре.")
    if not students_for(subject, [student]):
        raise AttendanceError("Эта пара у другой подгруппы.")
    opens, closes = window(occurrence)
    if now < opens:
        raise AttendanceError(f"Отметка откроется в {opens:%H:%M}.")
    if now > closes:
        raise AttendanceError(f"Отметка закрылась в {closes:%H:%M}. Если вы на паре — скажите старосте.")
    current = _student_marks([subject["id"]], student["id"]).get((subject["id"], day, start))
    if current and current["status"] == "present":
        return "present"
    if current:
        raise AttendanceError("Староста уже поставил отметку за эту пару — если она неверна, скажите ему.")
    geo = geo_check(occurrence.get("room", ""), location, radius, points) if mode in GEO_MODES else None
    if mode in CODE_MODES:
        key = (subject["id"], day, start, student["id"])
        tries = [t for t in _CODE_TRIES.get(key, []) if time.time() - t < 3600]
        if len(tries) >= MAX_CODE_TRIES:
            raise AttendanceError("Слишком много неверных кодов. Попросите старосту отметить вас.")
        if not code_ok(group, subject["id"], day, start, code, time.time(), institution):
            tries.append(time.time())
            _remember_tries(key, tries, time.time())
            left = MAX_CODE_TRIES - len(tries)
            raise AttendanceError(f"Код не подошёл. Осталось попыток: {left}." if left else
                                  "Код не подошёл. Попыток больше нет — попросите старосту отметить вас.")
        _CODE_TRIES.pop(key, None)
    set_mark(group, subject, day, start, student["id"], "present", actor, [student], now.date(),
             source=SOURCES.get(mode, "self"), geo=geo)
    return "present"


def my_stats(subjects: list[dict[str, Any]], student: dict[str, Any], today: date, scheme_name: str) -> list[dict[str, Any]]:
    """«Моя посещаемость»: по каждому предмету студента — прошедшие пары и его отметки."""
    mine = [s for s in subjects if s["tracked"] and students_for(s, [student])]
    marks = _student_marks([s["id"] for s in mine], student["id"])
    result = []
    for subject in mine:
        columns = held(subject, today)
        statuses = [marks[(subject["id"], c["date"], c["start"])]["status"]
                    if (subject["id"], c["date"], c["start"]) in marks else "" for c in columns]
        result.append({
            "subjectId": subject["id"], "discipline": subject["discipline"], "type": subject["type"],
            "subgroup": subject["subgroup"], "held": len(columns), "total": len(subject["occurrences"]),
            "present": statuses.count("present"), "absent": statuses.count("absent"),
            "excused": statuses.count("excused"), "percent": percent(statuses, len(columns), scheme_name),
            "classes": [{"date": c["date"], "start": c["start"], "status": status} for c, status in zip(columns, statuses)],
        })
    return result


def today_summary(subjects: list[dict[str, Any]], people: list[dict[str, Any]], now: datetime,
                  default_mode: str) -> list[dict[str, Any]]:
    """Для старосты: сегодняшние пары — способ отметки, окно и сколько уже отметилось."""
    today = now.date().isoformat()
    result = []
    connection = _require()
    try:
        for subject in subjects:
            if not subject["tracked"]:
                continue
            listed = {p["id"] for p in students_for(subject, people)}
            for entry in subject["occurrences"]:
                if entry.get("date") != today or _start_time(entry) is None:
                    continue
                opens, closes = window(entry)
                present = {row["student_id"] for row in connection.execute(
                    "SELECT student_id FROM att_marks WHERE subject_id=? AND day=? AND start=? AND status='present'",
                    (subject["id"], entry["date"], entry["start"]))}
                result.append({"subjectId": subject["id"], "discipline": subject["discipline"], "type": subject["type"],
                               "subgroup": subject["subgroup"], "date": entry["date"], "start": entry["start"],
                               "end": entry["end"], "mode": effective_mode(subject, default_mode),
                               "open": opens <= now <= closes, "opens": opens.isoformat(timespec="minutes"),
                               "closes": closes.isoformat(timespec="minutes"),
                               "present": len(present & listed), "total": len(listed)})
    finally:
        connection.close()
    result.sort(key=lambda item: item["opens"])
    return result


# ── Выгрузка ────────────────────────────────────────────────────────────────

def _sheet_title(subject: dict[str, Any], used: set[str]) -> str:
    kind = subject["type"].lower()
    # «Занятия по ин.язу» и «…по физической культуре» — единственный тип у предмета, в названии не нужен.
    short_type = {"лекционные занятия": "лек", "практические занятия": "пр", "лабораторные работы": "лаб"}.get(
        kind, "" if kind.startswith("занятия по") else subject["type"][:6])
    sub = f" п{subject['subgroup'].split()[-1]}" if subject["subgroup"] else ""
    base = re.sub(r"[\[\]:*?/\\]", " ", f"{subject['discipline'][:20]} {short_type}{sub}").strip()[:31]
    title, counter = base, 2
    while title.lower() in used:
        title = f"{base[:28]} {counter}"
        counter += 1
    used.add(title.lower())
    return title


def export_xlsx(group: str, journals: list[dict[str, Any]]) -> bytes:
    """Книга Excel: лист на предмет, в клетках — отметки в выбранном виде, справа — процент."""
    import openpyxl
    from openpyxl.styles import Alignment, Font, PatternFill
    from openpyxl.utils import get_column_letter

    book = openpyxl.Workbook()
    book.remove(book.active)
    used: set[str] = set()
    bold = Font(bold=True)
    center = Alignment(horizontal="center", vertical="center")
    fills = {"present": PatternFill("solid", fgColor="E7F4EC"), "absent": PatternFill("solid", fgColor="FBE9E7"),
             "excused": PatternFill("solid", fgColor="FFF6DD")}
    if not journals:
        sheet = book.create_sheet("Посещаемость")
        sheet["A1"] = f"Группа {group}: журналов пока нет"
    for data in journals:
        subject, symbols = data["subject"], SCHEMES[data["scheme"]]
        sheet = book.create_sheet(_sheet_title(subject, used))
        title = f"{subject['discipline']} · {subject['type']}" + (f" · {subject['subgroup']}" if subject["subgroup"] else "")
        sheet["A1"] = f"Группа {group}"
        sheet["A1"].font = bold
        sheet["A2"] = title
        header = ["№", "ФИО"] + [f"{datetime.fromisoformat(c['date']):%d.%m}\n{c['start']}" for c in data["columns"]] + ["%"]
        sheet.append([])
        sheet.append(header)
        for column in range(1, len(header) + 1):
            cell = sheet.cell(row=4, column=column)
            cell.font = bold
            cell.alignment = Alignment(horizontal="center", vertical="center", wrap_text=True)
        for number, student in enumerate(data["students"], start=1):
            values = [number, student["fullName"]] + [symbols.get(mark, "") if mark else "" for mark in student["marks"]]
            values.append(student["percent"] if student["percent"] is not None else "")
            sheet.append(values)
            row = sheet.max_row
            for offset, mark in enumerate(student["marks"]):
                cell = sheet.cell(row=row, column=3 + offset)
                cell.alignment = center
                if mark in fills:
                    cell.fill = fills[mark]
        sheet.column_dimensions["A"].width = 4
        sheet.column_dimensions["B"].width = 34
        for column in range(3, len(header) + 1):
            sheet.column_dimensions[get_column_letter(column)].width = 7
        sheet.row_dimensions[4].height = 30
        sheet.freeze_panes = "C5"
        legend = ", ".join(f"{symbol or 'пусто'} — {word}" for word, symbol in
                           (("был", symbols["present"]), ("не был", symbols["absent"]), ("уважительная", symbols["excused"])))
        sheet.cell(row=sheet.max_row + 2, column=2, value=f"Обозначения: {legend}")
    # Формул в выгрузке нет и быть не может. Текст из базы (предмет, ФИО), который начинается с «=», openpyxl
    # записал бы формулой, и Excel выполнил бы её при открытии (Kimi TQA-002) — такие клетки остаются текстом.
    for sheet in book.worksheets:
        for cells in sheet.iter_rows():
            for cell in cells:
                if cell.data_type == "f":
                    cell.data_type = "s"
    out = io.BytesIO()
    book.save(out)
    return out.getvalue()
