"""Общий слой нормализации расписания для всех вузов.

Каждый парсер сначала приводит свой источник к внутренней записи пары (словарь), а
отсюда пары выходят в едином виде для API, мини-аппа, сайта и ботов.

Внутренняя запись — всё необязательно, кроме start/name:

    {"start": "08:30", "end": "10:05", "name": "Математика",
     "type": "Лекция",                 # как написал вуз («Практическое занятие», «лаб.»)
     "kind": "lecture",                # смысл типа; если нет — выводится из type
     "teachers": ["Иванов И. И."]      # или "teacher": "Иванов И. И., Петров П. П."
     "room": "гк 416/1",               # несколько аудиторий — через запятую
     "building": "Главный корпус",
     "groups": ["514-2", "534-1"],     # другие группы на этой паре (лекция потока)
     "subgroup": "Подгруппа 1",        # подгруппа или группа, к которой относится строка
     "status": "",                     # canceled / replaced / moved — если вуз это пишет
     "note": "с 14.09"}                # пояснение вуза

Чего вуз не даёт, остаётся пустым — ничего не выдумываем.

Слияние одной пары (одно время, одно название, один тип):
  * строки с подгруппами — одна пара со списком подгрупп, у каждой свой преподаватель
    и кабинет (как у СибГУТИ: «Подгруппа 1 — а.422», «Подгруппа 2 — а.419»);
  * подгруппы в одной аудитории — одна пара, преподаватели через запятую, кабинет один раз
    (просьба владельца 29.09: без строк «Подгруппа N · ауд.» у каждого преподавателя);
  * без подгрупп, разные аудитории — одна пара, аудитории через запятую (как у НГУАДИ);
  * без подгрупп, разные и преподаватели, и аудитории — одна пара, внутри строки
    «аудитория — преподаватель», чтобы было видно, кто где.
"""
from __future__ import annotations

from datetime import date

import json
import re
from collections import OrderedDict
from typing import Any, Iterable, Optional
from uuid import NAMESPACE_URL, uuid5

# Смысловые категории пары. Цвет в интерфейсе выбирается по ним, а не по цвету на сайте
# вуза: у разных вузов одинаковые цвета значат разное, а смысл переносится один в один.
KINDS = {
    "lecture": "Лекция",
    "practice": "Практика",
    "seminar": "Семинар",
    "lab": "Лабораторная работа",
    "exam": "Экзамен",
    "credit": "Зачёт",
    "consultation": "Консультация",
    "coursework": "Курсовая работа",
    "selfstudy": "Самостоятельная работа",
    "internship": "Практика (учебная/производственная)",
    "event": "Мероприятие",
    "other": "Занятие",
}
STATUSES = {"canceled": "Отменена", "replaced": "Замена", "moved": "Перенесена"}

# Порядок важен: «Учебная практика» — не практическое занятие, «Зачёт с оценкой» — зачёт,
# «Лабораторная» раньше «лекции» (у «лаб» и «лек» общая первая буква в сокращениях).
_KIND_RULES: list[tuple[str, re.Pattern]] = [
    ("exam", re.compile(r"экзам|^экз\b|^э$")),
    ("consultation", re.compile(r"консул|^конс\b")),
    ("credit", re.compile(r"зач[её]т|^зач\b|^з/о$|^зо$|дифф?\.?\s*зач")),
    ("coursework", re.compile(r"курсов|^кп$|^кр$|^к\.?п\.?$|^к\.?р\.?$")),
    ("internship", re.compile(r"(учебн|производств|преддиплом|педагогическ|ознакомит)\w*\.?\s*(/\s*\w+\.?\s*)?практ|"
                              r"^уч\.?\s*пр|^пп$|^уп$|практика\s*\((уч|произв)")),
    ("selfstudy", re.compile(r"самост|^срс$|^с/р$")),
    ("lab", re.compile(r"лаб")),
    ("seminar", re.compile(r"семин|^сем\b")),
    ("lecture", re.compile(r"лекц|^лек\b|^л$|^лк$")),
    ("practice", re.compile(r"практ|^пр\b|^пз$|^п/з$")),
    ("event", re.compile(r"мероприят|собрани|олимпиад|конференц")),
]
_STATUS_RULES = [
    ("canceled", re.compile(r"\bотмен")),
    ("replaced", re.compile(r"\bзамен")),
    ("moved", re.compile(r"\bперенес|\bперенос")),
]
# «Практика · 1 подгруппа», «лаб. (2 п/г)», «Подгруппа 1», «1 п/гр», «подгр. 2»
_SUBGROUP_IN_TYPE = re.compile(
    r"\s*[·,;(]?\s*(?:(\d{1,2})\s*(?:-?я\s*)?(?:подгр\w*|п/гр?\.?|пг\.?)|(?:подгр\w*\.?|п/гр?\.?)\s*(\d{1,2}))\s*\)?\s*",
    re.I)
_SPACES = re.compile(r"\s+")
_ROOM_SPLIT = re.compile(r"\s*,\s*")
MAX_TEACHERS_IN_LINE = 3      # больше — это поток по подгруппам, список ничего не говорит
MAX_UNLABELLED_PARTS = 4      # строк «аудитория — преподаватель» без подгрупп; больше — это поток
MAX_ROOMS_IN_LINE = 4         # столько аудиторий ещё читается через запятую


def clean(value: Any) -> str:
    return _SPACES.sub(" ", str(value or "").replace("\xa0", " ")).strip()


def _key_text(value: str) -> str:
    return clean(value).lower().replace("ё", "е")


def kind_of(type_text: str, name: str = "") -> str:
    """Смысл типа пары по тексту вуза; «other», если тип не распознан."""
    text = _key_text(type_text)
    for kind, pattern in _KIND_RULES:
        if text and pattern.search(text):
            return kind
    # Тип не указан, но он бывает в названии: «Экзамен по …», «Консультация».
    title = _key_text(name)
    for kind in ("exam", "consultation", "credit"):
        if dict(_KIND_RULES)[kind].search(title):
            return kind
    return "other"


def assessments(institution: str, group: str, days: dict[str, list[dict]], today: date) -> list[dict]:
    result = []
    seen = set()
    for iso, lessons in sorted(days.items()):
        day = date.fromisoformat(iso)
        for lesson in lessons:
            kind = lesson.get("kind") or kind_of(lesson.get("type", ""), lesson.get("name", ""))
            if kind not in ("exam", "consultation", "credit"):
                continue
            identity = lesson.get("id") or lesson_id(institution, group, iso, lesson)
            if (iso, identity) in seen:
                continue
            seen.add((iso, identity))
            result.append({
                "id": identity, "discipline": lesson["name"], "date": day.strftime("%d.%m.%Y"),
                "time": lesson.get("start", ""), "end": lesson.get("end", ""),
                "teacher": ", ".join(lesson.get("teachers", [])), "room": lesson.get("room", ""),
                "status": "past" if day < today else "upcoming", "type": lesson.get("type", ""),
                "kind": "preexam" if kind == "consultation" else "exam", "changeStatus": lesson.get("status", ""),
            })
    return result


def status_of(*texts: str) -> str:
    joined = " ".join(_key_text(text) for text in texts if text)
    for status, pattern in _STATUS_RULES:
        if pattern.search(joined):
            return status
    return ""


def subgroup_label(raw: Any) -> str:
    """«1», «1 п/г», «подгруппа 1» → «Подгруппа 1»; группу («514-2») оставляем как есть."""
    text = clean(raw)
    if not text:
        return ""
    if text.isdigit():
        return f"Подгруппа {int(text)}"
    match = _SUBGROUP_IN_TYPE.fullmatch(text)
    if match:
        return f"Подгруппа {int(match.group(1) or match.group(2))}"
    return text


def split_subgroup(type_text: str) -> tuple[str, str]:
    """«Практика · 1 подгруппа» → («Практика», «Подгруппа 1»). Старые парсеры прятали подгруппу в тип."""
    text = clean(type_text)
    match = _SUBGROUP_IN_TYPE.search(text)
    if not match:
        return text, ""
    rest = clean((text[:match.start()] + " " + text[match.end():]).strip(" ·,;()"))
    return rest, f"Подгруппа {int(match.group(1) or match.group(2))}"


def subgroup_order(name: str) -> tuple[int, str]:
    number = re.search(r"\d+", name or "")
    return (int(number.group()) if number else 999, name or "")


def _teachers(item: dict[str, Any]) -> list[str]:
    raw = item.get("teachers")
    if raw is None:
        raw = item.get("teacher") or ""
    if isinstance(raw, str):
        raw = [part for part in re.split(r"\s*[,;]\s*(?=[А-ЯЁA-Z])", raw)]
    return list(OrderedDict.fromkeys(clean(t) for t in raw if clean(t)))


def _rooms(value: Any) -> list[str]:
    if isinstance(value, (list, tuple)):
        parts = [clean(v) for v in value]
    else:
        parts = _ROOM_SPLIT.split(clean(value)) if clean(value) else []
    return list(OrderedDict.fromkeys(p for p in parts if p))


def _capital(text: str) -> str:
    return text[:1].upper() + text[1:] if text else text


def prepare(item: dict[str, Any]) -> Optional[dict[str, Any]]:
    """Одна запись парсера → внутренний вид. None — запись без времени или названия."""
    # Хвосты разделителей от вырезанных ссылок («Физика · ,» у НГТУ) — не часть названия.
    name = re.sub(r"^[\s·,;:]+|[\s·,;:–-]+$", "", clean(item.get("name")))
    start = clean(item.get("start"))
    if not name or not re.fullmatch(r"\d{1,2}:\d{2}", start):
        return None
    if len(start) == 4:
        start = "0" + start
    end = clean(item.get("end"))
    if end and len(end) == 4:
        end = "0" + end
    if end and not re.fullmatch(r"\d{2}:\d{2}", end) or (end and end <= start):
        end = ""      # конец раньше начала («13:50–13:40» на сайте УрГЭУ) — ошибка вуза: показываем только начало
    type_text, hidden = split_subgroup(clean(item.get("type")))
    label = subgroup_label(item.get("subgroup")) or hidden
    parts = item.get("subgroups")
    kind = clean(item.get("kind"))
    if kind not in KINDS:
        kind = kind_of(type_text, name)
    status = clean(item.get("status"))
    if status not in STATUSES:
        status = status_of(type_text, item.get("note", ""))
    return {
        "id": clean(item.get("id")),
        "start": start, "end": end, "name": name,
        "type": _capital(type_text), "kind": kind, "status": status,
        "teachers": _teachers(item), "rooms": _rooms(item.get("room")),
        "building": clean(item.get("building")),
        "groups": [clean(g) for g in item.get("groups") or [] if clean(g)],
        "subgroup": label,
        "parts": [p for p in parts if isinstance(p, dict)] if isinstance(parts, list) else [],
        "note": clean(item.get("note")),
    }


def _unique(values: Iterable[str]) -> list[str]:
    return list(OrderedDict.fromkeys(v for v in values if v))


def _unique_rooms(values: Iterable[str]) -> list[str]:
    """Как _unique, но «д-418» и «Д-418» — одна аудитория: остаётся написание с заглавной буквой (НГАУ даёт оба)."""
    seen: "OrderedDict[str, str]" = OrderedDict()
    for value in values:
        if not value:
            continue
        key = "".join(value.casefold().split())
        if key not in seen or (seen[key] == seen[key].lower() and value != value.lower()):
            seen[key] = value
    return list(seen.values())


def merge(items: Iterable[dict[str, Any]]) -> list[dict[str, Any]]:
    """Схлопывает одну и ту же пару (время + название + тип) в одну запись. Вход — prepare()."""
    slots: "OrderedDict[tuple, list[dict[str, Any]]]" = OrderedDict()
    for item in items:
        if item is None:
            continue
        # Конец пары в ключ не входит: источник отдаёт одну пару и строкой с концом, и строкой
        # без него (iCal ТУСУРа без DTEND рядом с полным событием, таблица дат НГПУ) — это одна
        # пара, а не две; при слиянии ниже берём непустой конец.
        key = (item["start"], _key_text(item["name"]), _key_text(item["type"]), item["status"])
        slots.setdefault(key, []).append(item)
    result = []
    for rows in slots.values():
        result.append(_merge_slot(rows))
    result.sort(key=lambda lesson: (lesson["start"] or "99:99", lesson["end"] or "99:99"))
    return result


def _expand(row: dict[str, Any]) -> list[tuple[str, list[str], list[str]]]:
    """Строка → [(подгруппа, преподаватели, аудитории)]; у строки СибГУТИ подгруппы уже внутри."""
    if row["parts"]:
        return [(subgroup_label(p.get("subgroup")), _teachers(p), _rooms(p.get("room"))) for p in row["parts"]]
    return [(row["subgroup"], row["teachers"], row["rooms"])]


def _merge_slot(rows: list[dict[str, Any]]) -> dict[str, Any]:
    base = rows[0]
    entries = [entry for row in rows for entry in _expand(row)]
    teachers = _unique(t for _, names, _ in entries for t in names)
    rooms = _unique_rooms(r for _, _, places in entries for r in places)
    # Одна и та же пара приходила и с концом, и без: настоящий конец — непустой.
    end = next((row["end"] for row in rows if row["end"]), "")
    lesson = {
        "id": base["id"], "start": base["start"], "end": end, "name": base["name"],
        "type": base["type"], "kind": base["kind"], "status": base["status"],
        "teachers": teachers, "room": ", ".join(rooms), "subgroups": None,
        "groups": _unique(g for row in rows for g in row["groups"]),
        "building": _unique(row["building"] for row in rows)[0] if any(row["building"] for row in rows) else "",
        "note": "; ".join(_unique(row["note"] for row in rows)),
    }
    # Метка есть хотя бы у одной строки слота («Подгруппа 1 — а.422» рядом с «а.419» без метки):
    # раньше требовали метки у всех, и она выбрасывалась у всей пары — студент не видел,
    # какая подгруппа в каком кабинете и у кого.
    labelled = any(label for label, _, _ in entries)
    if labelled:
        parts: "OrderedDict[str, dict[str, list[str]]]" = OrderedDict()
        for label, names, places in entries:
            part = parts.setdefault(label, {"teachers": [], "rooms": []})
            part["teachers"] = _unique(part["teachers"] + names)
            part["rooms"] = _unique_rooms(part["rooms"] + places)
        split = [{"subgroup": label, "teachers": p["teachers"], "room": ", ".join(p["rooms"])}
                 for label, p in sorted(parts.items(), key=lambda kv: subgroup_order(kv[0]))]
        same_everything = len({(tuple(p["teachers"]), p["room"]) for p in split}) == 1
        same_room = len({_key_text(p["room"]) for p in split}) == 1
        if len(split) > 1 and (same_everything or same_room):
            # Все подгруппы в одной аудитории: одна пара, преподаватели через запятую, кабинет один раз.
            lesson["room"] = split[0]["room"]
        else:
            lesson["subgroups"] = split
            # Клиенты, не знающие про подгруппы, показывают кабинеты одной строкой — в порядке подгрупп.
            lesson["room"] = " / ".join(_unique_rooms(p["room"] for p in split))
            lesson["teachers"] = _unique(t for p in split for t in p["teachers"])
    else:
        combos = _unique(json.dumps([names, places], ensure_ascii=False) for _, names, places in entries
                         if names or places)
        teacher_sets = {tuple(names) for _, names, _ in entries if names}
        if len(rooms) > 1 and len(teacher_sets) > 1 and 1 < len(combos) <= MAX_UNLABELLED_PARTS:
            # Разные преподаватели в разных аудиториях: строка «ауд. — преподаватель» на каждого.
            lesson["subgroups"] = sorted(({"subgroup": "", "teachers": names, "room": ", ".join(places)}
                                          for names, places in (json.loads(c) for c in combos)),
                                         key=lambda part: (part["room"], part["teachers"]))
        elif len(rooms) > MAX_ROOMS_IN_LINE:
            # Поток по подгруппам без подписей (СибГУТИ: десятки строк «Иностранный язык»):
            # длинный список кабинетов ничего не говорит, одну аудиторию не выдумываем.
            lesson["room"] = ""
    if len(lesson["teachers"]) > MAX_TEACHERS_IN_LINE:
        lesson["teachers"] = []
    return lesson


def lesson_id(institution: str, group: str, day: str, lesson: dict[str, Any]) -> str:
    """Устойчивый id пары: одна и та же пара в один день получает тот же id при каждом обновлении."""
    payload = {k: lesson.get(k) for k in ("start", "end", "name", "type", "teachers", "room")}
    return str(uuid5(NAMESPACE_URL, json.dumps(["timora", institution, group, day, payload],
                                               ensure_ascii=False, sort_keys=True)))


def api_lessons(institution: str, group: str, day: str, items: Iterable[dict[str, Any]]) -> list[dict[str, Any]]:
    """Пары дня в формате API: нормализованы, слиты, с id, kind/status/note и подгруппами."""
    merged = merge(prepare(item) for item in items if isinstance(item, dict))
    out = []
    for lesson in merged:
        type_text = lesson["type"]
        if not type_text and lesson["kind"] != "other":
            type_text = KINDS[lesson["kind"]]         # тип не подписан, но понятен из названия
        record = {
            "id": lesson["id"] or lesson_id(institution, group, day, lesson),
            "start": lesson["start"], "end": lesson["end"], "name": lesson["name"],
            "type": type_text, "teachers": lesson["teachers"], "room": lesson["room"],
            "kind": lesson["kind"],
        }
        if lesson["subgroups"]:
            record["subgroups"] = lesson["subgroups"]
        if lesson["groups"]:
            record["groups"] = lesson["groups"]
        for field in ("status", "note", "building"):
            if lesson[field]:
                record[field] = lesson[field]
        out.append(record)
    return out
