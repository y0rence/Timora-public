"""НГМУ: расписание осеннего семестра из снимка, собранного по расшифровкам PDF (21.10.2026).

Вуз публикует расписание сканами таблиц (dl.ngmu.ru), страница расписания и личный кабинет закрыты от программ —
обходить это мы не стали. Каждый курс расшифрован вручную (manual_transcriptions/ngmu_*.csv), снимок собирает
tools/ngmu/ngmu_build.py, сюда приходит готовый файл: пары каждой группы на каждую дату семестра.

Подключены очные недельные расписания: лечебное дело 1–4 курс, педиатрия 1–3, медико-профилактическое дело 1–3,
стоматология 1–3, стоматология профилактическая 1–2, фармация 1–5 и СПО 1–2, клиническая психология 1–5,
сестринское дело 1–2. Группа — «<специальность>-<курс><номер>»: ЛД-201, ПД-115, КП-101 (у клинической психологии
подгруппы «1а», «1б» — в поле subgroup пары). Старшие курсы с календарём циклов — следующим шагом.
"""
from __future__ import annotations

import asyncio
import json
import os
import re
from datetime import date, timedelta
from typing import Any

from provider_support import ProviderUnavailable, identified_lessons

DATA_PATH = os.environ.get("NGMU_DATA", "/opt/timora/data/ngmu_semester.json")
# Пары считаются из локального снимка — сервер может отдавать сразу много дней (/api/schedule/range).
SNAPSHOT = True
_LOOKALIKE = str.maketrans("ABCEHKMOPTXYaceopxy", "АВСЕНКМОРТХУасеорху")
_STATE: dict[str, Any] = {"mtime": None, "data": None, "keys": {}}
_LOCK = asyncio.Lock()
CLINICAL_LOCATION_NOTE = "Место уточните у старосты своей группы."
_CLINICAL_SUBJECTS = {
    "пвб": "пвб", "пропедевтика внутренних болезней": "пвб",
    "ох": "ох", "общая хирургия": "ох",
    "практика": "практика", "производственная практика": "практика",
}


def _clinical_subject(name: str) -> str:
    return _CLINICAL_SUBJECTS.get(name.split(" (", 1)[0].strip().casefold(), "")


def _clinical_practical(lesson: dict[str, Any]) -> str:
    if str(lesson.get("type") or "").casefold().startswith("практи"):
        return _clinical_subject(str(lesson.get("name") or ""))
    return ""


def merge_clinical_locations(base: list[dict[str, Any]], additions: list[dict[str, Any]]) -> tuple[list[dict[str, Any]], list[dict[str, Any]]]:
    """Адрес из записи старосты дополняет совпавшее занятие своей группы."""
    used = set()
    result = []
    for official in base:
        subject = _clinical_practical(official)
        matching = [i for i, item in enumerate(additions)
                    if subject and item.get("room") and item.get("start") == official.get("start")
                    and _clinical_subject(item["name"]) == subject]
        if matching:
            used.update(matching)
            if not official.get("room") and not official.get("subgroups") and official.get("status") != "canceled":
                original = official.get("note")
                note = "Место указал староста группы."
                if original and original != CLINICAL_LOCATION_NOTE:
                    note = f"{original} · {note}"
                official = {**official, "room": additions[matching[-1]]["room"], "note": note}
        result.append(official)
    return result, [item for i, item in enumerate(additions) if i not in used]


def _key(name: str) -> str:
    """«лд 205», «ЛД205», «LD-205» с латинскими буквами-двойниками → «ЛД205»."""
    return re.sub(r"[\s\-_.]+", "", (name or "").translate(_LOOKALIKE)).upper()


def _read(path: str) -> dict[str, Any]:
    with open(path, encoding="utf-8") as fh:
        return json.load(fh)


async def _snapshot() -> dict[str, Any]:
    """Снимок перечитывается только при смене файла — обновление не требует перезапуска."""
    try:
        mtime = os.stat(DATA_PATH).st_mtime
    except OSError:
        if _STATE["data"] is not None:
            return _STATE["data"]
        raise ProviderUnavailable("Расписание НГМУ ещё загружается. Попробуйте позже.") from None
    if _STATE["mtime"] == mtime and _STATE["data"] is not None:
        return _STATE["data"]
    async with _LOCK:
        if _STATE["mtime"] != mtime or _STATE["data"] is None:
            try:
                data = await asyncio.to_thread(_read, DATA_PATH)
                if not isinstance(data, dict) or not data.get("groups") or not data.get("days"):
                    raise ValueError("пустой снимок")
            except (OSError, ValueError):
                if _STATE["data"] is not None:
                    return _STATE["data"]
                raise ProviderUnavailable("Расписание НГМУ ещё загружается. Попробуйте позже.",
                                          source_down=True) from None
            keys = {_key(name): name for name in data.get("groups", {})}
            published = [day for days in data["days"].values() for day in days]
            coverage = (min(published), max(published)) if published else None
            _STATE.update(mtime=mtime, data=data, keys=keys, coverage=coverage)
    return _STATE["data"]


def _resolve(group: str) -> str | None:
    name = (group or "").strip()
    data = _STATE["data"] or {}
    if name in data.get("groups", {}):
        return name
    return _STATE["keys"].get(_key(name))


async def groups() -> list[str]:
    return list((await _snapshot()).get("groups", {}))


async def group_details() -> list[dict[str, Any]]:
    """Группы с подписью: факультет, курс и специальность."""
    data = await _snapshot()
    return [
        {"id": name, "name": name, "institute": meta.get("institute", ""),
         "course": meta.get("course"), "speciality": meta.get("speciality", "")}
        for name, meta in data.get("groups", {}).items()
    ]


def _lessons(data: dict[str, Any], name: str | None, date_iso: str) -> list[dict[str, Any]]:
    if not name:
        return []
    table = data.get("lessons", [])
    refs = data.get("days", {}).get(name, {}).get(date_iso, [])
    items = [table[ref] for ref in refs if isinstance(ref, int) and 0 <= ref < len(table)]
    lessons = identified_lessons("ngmu", name, date_iso, [
        {"start": item.get("start", ""), "end": item.get("end", ""), "name": item.get("name", ""),
         "type": item.get("type", ""), "teachers": list(item.get("teachers") or []), "room": item.get("room", ""),
         **({"subgroup": item["subgroup"]} if item.get("subgroup") else {})}
        for item in items
    ])
    for lesson, item in zip(lessons, items):
        if item.get("groups"):
            lesson["groups"] = list(item["groups"])
        if not lesson["room"] and _clinical_practical(lesson):
            lesson["note"] = CLINICAL_LOCATION_NOTE
    return lessons


async def lessons(group: str, date_iso: str) -> list[dict[str, Any]]:
    return (await range_lessons(group, date_iso, date_iso))[date_iso]


async def range_lessons(group: str, start_iso: str, end_iso: str) -> dict[str, list[dict[str, Any]]]:
    data = await _snapshot()
    name = _resolve(group)
    if name is None:
        raise ProviderUnavailable("Такой группы нет в расписании НГМУ. Выберите группу из списка.")
    coverage = _STATE.get("coverage")
    if not coverage or min(end_iso, coverage[1]) < max(start_iso, coverage[0]):
        raise ProviderUnavailable("НГМУ пока не опубликовал расписание на выбранные даты.")
    start, end = date.fromisoformat(max(start_iso, coverage[0])), date.fromisoformat(min(end_iso, coverage[1]))
    days = ((start + timedelta(days=offset)).isoformat() for offset in range((end - start).days + 1))
    return {day: _lessons(data, name, day) for day in days}
