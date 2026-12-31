"""Пересдачи СибГУТИ из общей Google-таблицы.

Источник — таблица, которую ведёт вуз:
https://docs.google.com/spreadsheets/d/<DOC>/htmlview
Читаем её CSV-экспортом (`gviz/tq?tqx=out:csv&gid=…`): htmlview отдаёт страницу, где таблица рисуется
скриптом, и разбирать там нечего.

В таблице несколько листов: «пересдача зимней сессии 2025/2026», «пересдача летней сессии 2025/2026»…
Раньше читался только лист по умолчанию — старый, весенний, без дат, — а действующие листы терялись
(13.10.2026). Теперь листы ищутся в htmlview сами: появится лист следующей сессии — подхватится без правок.

Формат столбцов у листов разный, поэтому колонки определяются по заголовкам:
  старый:  Дисциплина | Группы (и фамилия преподавателя) | Дата, время | Аудитория | Кафедра | Семестр
  новый:   Дисциплина | Группы | Контроль | Преподаватель | Дата | Время | Ауд./ссылка | Доп. информация | Кафедра | Семестр
Группы в ячейке — через запятую и переносы, иногда без дефиса («ИС342»), иногда диапазоном
(«ИП-011 -- ИП-017»). Строка заголовка в части листов склеена с первой записью («Контроль Зачет»).
В названиях дисциплин встречаются пометки «!» и «!!» — они убираются.

27.10.2026: у каждой записи — сессия из названия листа («Летняя сессия 2025/2026»): в мобильном браузере таблицы
виден только первый лист, и студенты не находили летние пересдачи. Новые клиенты просят и недавно прошедшие
(`history`, 21 день, с пометкой past) — пересдача не исчезает молча на следующий день. На отдельную пересдачу можно
подписаться (retake_reminders.py): бот напомнит накануне вечером и за пару часов.
"""
from __future__ import annotations

import argparse
import asyncio
import csv
import fcntl
import hashlib
from html import unescape
import io
import json
import logging
import os
import re
import time
from datetime import date, datetime, timedelta, timezone
from pathlib import Path
from tempfile import NamedTemporaryFile
from typing import Any, Optional

import httpx

log = logging.getLogger("native-api.retakes")

DOC_ID = os.environ.get("RETAKES_DOC_ID", "1-v5h1R4fB8Bu3rhF6TYeA9fws3zLNOOczmazntiaGdM")
BASE = f"https://docs.google.com/spreadsheets/d/{DOC_ID}"
URL = f"{BASE}/gviz/tq?tqx=out:csv"
SHEETS_URL = f"{BASE}/htmlview"
_TTL = 1800.0
_SNAPSHOT = Path(os.environ.get("RETAKES_SNAPSHOT_PATH", Path(os.environ.get("DB_PATH") or
                                                            "/opt/timora/data/native.sqlite3").with_name("retakes_snapshot.json")))
_CACHE: dict[str, Any] = {"rows": [], "expires": 0.0, "sheets": []}
_LOAD_LOCK = asyncio.Lock()
HISTORY_DAYS = 21
_NSK = timezone(timedelta(hours=7))

# «ИП-011», «ИС342»: дефис необязателен; номер — 3–4 цифры (курс, поток, номер).
_GROUP_RE = re.compile(r"([А-ЯЁA-Z]{1,4})\s*[-–—]?\s*(\d{3,4})(?!\d)", re.UNICODE)
# «ИП-011 -- ИП-017» — диапазон групп одной специальности.
_RANGE_RE = re.compile(
    r"([А-ЯЁA-Z]{1,4})\s*[-–—]?\s*(\d{3,4})\s*[-–—]{2,}\s*([А-ЯЁA-Z]{1,4})\s*[-–—]?\s*(\d{3,4})",
    re.UNICODE,
)
_DATE_RE = re.compile(r"(\d{1,2})\s*[./]\s*(\d{1,2})\s*[./]\s*(\d{4}|\d{2})(?!\d)")
_ISO_DATE_RE = re.compile(r"(?<!\d)\d{4}-\d{2}-\d{2}(?!\d)")
_TIME_RE = re.compile(r"(?<!\d)(\d{1,2})\s*[.:]\s*(\d{2})(?!\d)")
_FOR_RE = re.compile(r"(.+?)\s+для\s+((?:[А-ЯЁA-Z]{1,4}\s*[-–—]?\s*\d{3,4}[,\s]*)+)", re.UNICODE)

# Подписи столбцов (по началу заголовка) → поле строки.
_HEADERS = (
    ("discipline", ("дисциплин",)),
    ("groups", ("групп",)),
    ("control", ("контрол",)),
    ("teacher", ("преподават",)),
    ("date", ("дата",)),
    ("time", ("время",)),
    ("room", ("ауд",)),
    ("note", ("доп",)),
    ("department", ("кафедр",)),
    ("semester", ("семестр",)),
)
# Ярлык в склеенной строке-заголовке: «Контроль Зачет» → «Зачет». Для даты/времени/аудитории/«Доп.» значения нет.
_LABELS = {
    "groups": re.compile(r"^групп[аы]?\s*", re.I),
    "control": re.compile(r"^контроль\s*", re.I),
    "teacher": re.compile(r"^преподаватель\s*", re.I),
    "department": re.compile(r"^кафедра\s*", re.I),
    "semester": re.compile(r"^семестр\s*", re.I),
}


def _clean(text: str) -> str:
    return re.sub(r"\s+", " ", (text or "")).replace("\xa0", " ").strip()


def canon(name: str) -> str:
    """«ип-011», «ИП 011», «ИП-011» → «ИП011». Нужен для сравнения без дефисов."""
    return re.sub(r"[\s\-–—_]+", "", (name or "")).upper()


def expand_groups(cell: str) -> list[str]:
    """Ячейку «Группы» превращаем в список групп, разворачивая диапазоны."""
    out: list[str] = []
    text = (cell or "").replace("\n", " ")

    for prefix, start, prefix2, end in _RANGE_RE.findall(text):
        if prefix.upper() != prefix2.upper():
            continue                      # разные специальности — не диапазон
        try:
            first, last = int(start), int(end)
        except ValueError:
            continue
        if not 0 <= last - first <= 40:    # защита от опечатки вроде «ИП-011 -- ИП-999»
            continue
        width = len(start)
        for number in range(first, last + 1):
            out.append(f"{prefix.upper()}-{str(number).zfill(width)}")

    # Одиночные группы: берём всё, что осталось за пределами диапазонов.
    for prefix, number in _GROUP_RE.findall(text):
        out.append(f"{prefix.upper()}-{number}")

    seen: set[str] = set()
    unique = []
    for name in out:
        key = canon(name)
        if key not in seen:
            seen.add(key)
            unique.append(name)
    return unique


def teacher_from(cell: str) -> str:
    """Фамилия преподавателя из той же ячейки — старый формат: она идёт строкой без номера группы."""
    for line in (cell or "").splitlines():
        value = _clean(line)
        if not value or _GROUP_RE.search(value):
            continue
        if re.match(r"^[А-ЯЁ][а-яё]+(\s+[А-ЯЁ]\.\s*[А-ЯЁ]?\.?)?$", value):
            return value
    return ""


def parse_day(text: str) -> Optional[date]:
    """«28.09.2026», «24/09/26», «29.9.2026» → дата; не дата — None."""
    iso = _ISO_DATE_RE.search(text or "")
    if iso:
        try:
            return date.fromisoformat(iso.group())
        except ValueError:
            return None
    found = _DATE_RE.search(text or "")
    if not found:
        return None
    day, month, year = int(found.group(1)), int(found.group(2)), int(found.group(3))
    if year < 100:
        year += 2000
    try:
        return date(year, month, day)
    except ValueError:
        return None


def clean_title(text: str) -> str:
    """«!! Математика» → «Математика»: восклицательные знаки — пометки составителей."""
    return _clean(re.sub(r"^[\s!]+", "", text or ""))


def pick_for_group(text: str, group: str) -> str:
    """«13.45 для ИБ-561, остальным 15.20» / «A для ИС-541, B для ИС-542» → значение для этой группы."""
    if not text or " для " not in text or not group:
        return text
    wanted = canon(group)
    matches = list(_FOR_RE.finditer(text))
    for match in matches:
        names = {canon(name) for name in expand_groups(match.group(2))}
        if wanted in names:
            return _clean(match.group(1).strip(" ,;"))
    rest = text[matches[-1].end():] if matches else ""
    rest = _clean(re.sub(r"^[\s,;]*остальным\s*", "", rest, flags=re.I))
    return rest if matches else text


def _columns(header: list[str]) -> dict[str, int]:
    found: dict[str, int] = {}
    for index, cell in enumerate(header):
        title = _clean(cell).lower()
        for field, starts in _HEADERS:
            if field not in found and title.startswith(starts):
                found[field] = index
                break
    return found


def _strip_label(field: str, value: str) -> str:
    label = _LABELS.get(field)
    return _clean(label.sub("", value, count=1)) if label else _clean(value)


def _row(raw: list[str], columns: dict[str, int], glued: bool = False) -> Optional[dict[str, Any]]:
    def cell(field: str) -> str:
        index = columns.get(field)
        value = raw[index] if index is not None and index < len(raw) else ""
        if glued:       # в склеенной шапке настоящие значения только у названия и у полей с ярлыком
            return _strip_label(field, value) if field in _LABELS else (value if field == "discipline" else "")
        return value or ""

    discipline = clean_title(cell("discipline"))
    if not discipline:
        return None
    groups_cell = cell("groups")
    teacher_cell = cell("teacher")
    when = cell("date")
    row_time = cell("time")
    semester = _clean(cell("semester"))
    if semester.isdigit():
        semester += " семестр"
    return {
        "discipline": discipline,
        "groups": expand_groups(groups_cell),
        "teacher": ", ".join(_clean(part) for part in re.split(r"[\n|]+", teacher_cell) if _clean(part))
                   or teacher_from(groups_cell),
        "control": _clean(cell("control")),
        "when": _clean(when),
        "time": _clean(row_time),
        "room": _clean(cell("room")),
        "note": _clean(cell("note")),
        "department": _clean(cell("department")),
        "semester": semester,
    }


def parse(text: str) -> list[dict[str, Any]]:
    reader = list(csv.reader(io.StringIO(text)))
    if not reader:
        return []
    columns = _columns(reader[0])
    columns.setdefault("discipline", 0)      # в заголовке-«записи» и в пустой первой ячейке названия столбца нет
    if "groups" not in columns:
        columns = {"discipline": 0, "groups": 1, "date": 2, "room": 3, "department": 4, "semester": 5}
    rows: list[dict[str, Any]] = []
    # Заголовок, склеенный с первой записью: в «Группы» не ярлык, а ярлык и сами группы.
    header_cell = reader[0][columns["groups"]] if columns["groups"] < len(reader[0]) else ""
    glued = bool(_GROUP_RE.search(header_cell)) and bool(clean_title(reader[0][columns.get("discipline", 0)]))
    for index, raw in enumerate(reader):
        if len(raw) < 2:
            continue
        if index == 0 and not glued:
            continue                       # шапка
        row = _row(raw, columns, glued=(index == 0 and glued))
        if row:
            rows.append(row)
    return rows


def session_title(sheet: str, *, legacy: bool = False) -> str:
    """«пересдача летней сессии 2025/2026» → «Летняя сессия 2025/2026»; непонятное название — как есть."""
    text = _clean(sheet).replace("\\/", "/")
    if not legacy:
        text = re.sub(r"(?<!\d)(20\d{2})\s*[-–—]\s*(20\d{2})(?!\d)", r"\1/\2", text)
    found = re.search(r"(зимн|летн|осенн|весенн)\w*\s+сесси\w*\s*(\d{4}\s*/\s*\d{4})?", text, re.I)
    if not found:
        return text[:1].upper() + text[1:] if text else ""
    names = {"зимн": "Зимняя", "летн": "Летняя", "осенн": "Осенняя", "весенн": "Весенняя"}
    title = f"{names[found.group(1).lower()]} сессия"
    return f"{title} {re.sub(r'\s+', '', found.group(2))}" if found.group(2) else title


def session_kind(title: str) -> str:
    lowered = title.lower()
    return "summer" if lowered.startswith("летн") else "winter" if lowered.startswith("зимн") else "other"


def retake_key(row: dict[str, Any], group: str = "") -> str:
    """Постоянный ключ пересдачи группы — для подписки на напоминание (дата может смениться, ключ — нет)."""
    raw = "|".join([canon(group), row.get("key_session", row.get("session", "")), row["discipline"].lower(), row.get("control", "").lower(),
                    row.get("teacher", "").lower(), row.get("department", "").lower(), row.get("semester", "")])
    return hashlib.sha256(raw.encode("utf-8")).hexdigest()[:16]


_SHORT_DATE = re.compile(r"^\s*(\d{1,2})[./](\d{1,2})(?=$|[\s,;])")


def _day_from_session(text: str, session: str) -> tuple[Optional[date], str]:
    years = re.search(r"\b(20\d{2})/(20\d{2})\b", session)
    match = _SHORT_DATE.match(text)
    if not years or not match or int(years[2]) != int(years[1]) + 1:
        return None, text
    day, month = map(int, match.groups())
    kind = session_kind(session)
    if kind == "winter" and month in (11, 12, 1, 2, 3):
        year = int(years[1] if month >= 11 else years[2])
    elif kind == "summer" and 5 <= month <= 10:
        year = int(years[2])
    else:
        return None, text
    try:
        return date(year, month, day), text[:match.start()] + " " + text[match.end():]
    except ValueError:
        return None, text


def _finish(row: dict[str, Any], group: str = "") -> dict[str, Any]:
    """Готовая запись для приложений: дата и время показываются одной строкой, ISO-день — для сортировки."""
    when, row_time, room = row["when"], row["time"], row["room"]
    if group:
        when, row_time, room = (pick_for_group(value, group) for value in (when, row_time, room))
    day = parse_day(when)
    date_tail = _ISO_DATE_RE.sub(" ", _DATE_RE.sub(" ", when)) if day else ""
    if not day:
        day, date_tail = _day_from_session(when, row.get("session", ""))
    shown_time = ""
    source = row_time or ""
    if not source and when:                       # старый формат: «Дата, время» одной ячейкой
        source = date_tail if day else ""
    times = _TIME_RE.findall(source)
    if len(times) == 1 and int(times[0][0]) < 24 and int(times[0][1]) < 60:
        shown_time = f"{int(times[0][0]):02d}:{times[0][1]}"
        rest = _clean(_TIME_RE.sub(" ", source, count=1)).strip(" ,;-")
        if rest and not room and row_time:        # «17:25 корп. 5 ауд.320» — остаток это аудитория
            room = rest
    elif len(times) > 1 and all(int(hour) < 24 and int(minute) < 60 for hour, minute in times):
        shown_time = _clean(source)               # «с 8.00 до 17.00»
    shown_date = day.strftime("%d.%m.%Y") if day else _clean(when)
    return {
        "discipline": row["discipline"], "groups": row["groups"], "teacher": row["teacher"],
        "date": ", ".join(part for part in (shown_date, shown_time) if part), "day": day.isoformat() if day else "",
        "time": shown_time, "room": room, "department": row["department"], "semester": row["semester"],
        "control": row["control"], "note": row["note"],
        "session": row.get("session", ""), "sessionKind": session_kind(row.get("session", "")),
        "key": retake_key(row, group),
    }


def _today() -> date:
    return datetime.now(_NSK).date()


def _active(item: dict[str, Any], today: date) -> bool:
    """Прошедшие даты доступны в истории, старые записи без даты не считаются предстоящими."""
    if item["day"]:
        return item["day"] >= today.isoformat()
    years = re.findall(r"\b20\d{2}\b", item.get("session", ""))
    return not years or int(years[-1]) >= today.year


def _sheets_from(html: str) -> list[tuple[str, str]]:
    """Листы таблицы из htmlview: (gid, название)."""
    found = re.findall(r'items\.push\(\{\s*name:\s*"((?:\\.|[^"\\])*)",.*?\bgid:\s*"?(\d+)"?',
                       html or "", re.S)
    seen: dict[str, str] = {}
    for name, gid in found:
        try:
            title = json.loads(f'"{name}"')          # строка из скрипта: «\/», «\u0442»
        except ValueError:
            title = name.replace("\\/", "/")
        seen.setdefault(gid, unescape(title))
    return [(gid, name) for gid, name in seen.items()]


def _gids_from(html: str) -> list[str]:
    return [gid for gid, _ in _sheets_from(html)]


async def _sheets(client: httpx.AsyncClient) -> list[tuple[str, str]]:
    response = await client.get(SHEETS_URL)
    response.raise_for_status()
    sheets = _sheets_from(response.text)
    if not sheets:
        raise ValueError("Таблица не вернула список листов пересдач")
    return sheets


def _read_snapshot(path: Path) -> dict[str, Any] | None:
    try:
        data = json.loads(path.read_text(encoding="utf-8"))
        if isinstance(data.get("rows"), list) and data["rows"] and isinstance(data.get("saved_at"), (int, float)):
            return data
    except (OSError, AttributeError, ValueError):
        pass
    return None


async def _fetch(previous: dict[str, Any] | None = None) -> dict[str, Any]:
    previous = previous or {}
    previous_titles = dict(previous.get("sheets", []))
    previous_keys = previous.get("key_sessions", {})
    async with httpx.AsyncClient(timeout=25, follow_redirects=True) as client:
        sheets = await _sheets(client)
        rows: list[dict[str, Any]] = []
        recognized = []
        key_sessions = {}
        for gid, name in sheets:
            response = await client.get(URL, params={"tqx": "out:csv", "gid": gid})
            response.raise_for_status()
            if response.text.lstrip().startswith("<"):
                raise ValueError(f"Лист {gid} не вернул CSV")
            if not response.text.strip(' \t\r\n,"') and gid not in previous_titles:
                continue
            parsed = parse(response.text)
            header = next(csv.reader(io.StringIO(response.text)), [])
            if not parsed and "groups" not in _columns(header):
                raise ValueError(f"Лист {gid} вернул неизвестную структуру")
            title = session_title(name)
            previous_name = previous_titles.get(gid, "")
            key_session = title
            if previous_name and session_title(previous_name) == title:
                key_session = previous_keys.get(gid, session_title(previous_name, legacy=True))
            key_sessions[gid] = key_session
            for row in parsed:
                if row["groups"]:
                    row["session"] = title
                    if key_session != title:
                        row["key_session"] = key_session
                    rows.append(row)
            recognized.append((gid, name))
        if not rows:
            raise ValueError("В таблице не распознана ни одна пересдача")
        return {"rows": rows, "saved_at": time.time(), "sheets": recognized, "key_sessions": key_sessions}


class RetakesUnavailable(Exception):
    """Нет ни ответа вуза, ни предыдущего снимка."""


def _cached_rows():
    if not _CACHE["rows"]:
        raise RetakesUnavailable("Не удалось загрузить график пересдач СибГУТИ. Попробуйте позже.")
    return _CACHE["rows"]


async def _load(force: bool = False) -> list[dict[str, Any]]:
    now = time.time()
    if not force and _CACHE["expires"] > now:
        return _cached_rows()
    async with _LOAD_LOCK:
        if not force and _CACHE["expires"] > time.time():
            return _cached_rows()
        stored = await asyncio.to_thread(_read_snapshot, _SNAPSHOT)
        if not force and stored is not None:
            _CACHE.update(stored, expires=time.time() + 60)
        else:
            try:
                data = await _fetch(stored or _CACHE)
            except (httpx.HTTPError, ValueError) as error:
                log.warning("retakes: не удалось обновить таблицу (%s)", type(error).__name__)
                if stored is not None:
                    _CACHE.update(stored)
                _CACHE["expires"] = time.time() + 300
            else:
                _CACHE.update(data, expires=time.time() + _TTL)
        return _cached_rows()


def refresh_snapshot(path: Path) -> dict[str, Any]:
    """Снимок заменяется только после чтения всех листов."""
    with path.with_suffix(".lock").open("a") as lock:
        fcntl.flock(lock, fcntl.LOCK_EX)
        data = asyncio.run(_fetch(_read_snapshot(path)))
        name = None
        try:
            with NamedTemporaryFile(mode="w", encoding="utf-8", dir=path.parent, delete=False) as tmp:
                name = Path(tmp.name)
                json.dump(data, tmp, ensure_ascii=False)
            os.replace(name, path)
        finally:
            if name is not None:
                name.unlink(missing_ok=True)
        return data


async def for_group(group: str, history: bool = False) -> list[dict[str, Any]]:
    """Действующие пересдачи группы: по возрастанию даты, без даты — в конце. Пустая группа — вся таблица.

    history — ещё и прошедшие за HISTORY_DAYS дней (past: true), в конце списка, свежие первыми. Старые клиенты
    его не передают и видят список, как раньше.
    """
    rows = await _load()
    wanted = canon(group)
    today = _today()
    selected = [row for row in rows if not wanted or any(canon(name) == wanted for name in row["groups"])]
    items = [_finish(row, group if wanted else "") for row in selected]
    active = [item for item in items if _active(item, today)]
    active.sort(key=lambda item: (not item["day"], item["day"], item["time"], item["discipline"]))
    if not history:
        return active
    since = (today - timedelta(days=HISTORY_DAYS)).isoformat()
    past = [{**item, "past": True} for item in items if not _active(item, today) and item["day"] >= since]
    past.sort(key=lambda item: (item["day"], item["time"]), reverse=True)
    return active + past


def sessions_of(items: list[dict[str, Any]]) -> list[dict[str, Any]]:
    """Сессии в ответе (для переключателя «Летняя / Зимняя»): свежая — первой."""
    order = {"summer": 0, "winter": 1, "other": 2}
    titles: dict[str, dict[str, Any]] = {}
    for item in items:
        title = item.get("session") or ""
        entry = titles.setdefault(title, {"title": title or "Пересдачи", "kind": item.get("sessionKind", "other"),
                                          "count": 0})
        entry["count"] += 1
    years = lambda title: re.findall(r"\d{4}", title)
    return sorted(titles.values(), key=lambda entry: ([-int(y) for y in years(entry["title"])][-1:] or [0],
                                                     order.get(entry["kind"], 3)))


async def all_rows() -> list[dict[str, Any]]:
    return await _load()


if __name__ == "__main__":
    parser = argparse.ArgumentParser(description="Обновить снимок расписания пересдач")
    parser.add_argument("--snapshot", type=Path, default=_SNAPSHOT)
    data = refresh_snapshot(parser.parse_args().snapshot)
    print(json.dumps({"rows": len(data["rows"]), "sheets": len(data["sheets"]),
                      "sessions": sorted({row["session"] for row in data["rows"]})}, ensure_ascii=False))
