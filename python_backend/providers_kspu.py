"""КГПУ им. В. П. Астафьева (Красноярск): расписание с https://tt.kspu.ru/ — открытое JSON вуза.

Страница расписания — приложение вуза; оно берёт данные с https://dek2026.kspu.ru/tablejson:

    /departments                       институты (11): id, name, short_name
    /departments/<id>                  группы института: id, name, form, level, spec
    /group/<id>/date/<Y-M-D>           пары группы на один день (пустой список — дня без пар)

Пара:

    {"lesson_number_show_string": "2 лента (10.20 - 11.50)", "lesson_type": "Лекция",
     "many_subject": [{"id": 70964, "name": "Математический анализ"}],
     "many_teacher": [{"id": 834, "short_name": "Журавлева Н.А.", "name": "…"}],
     "many_cabinet": [{"id": 290, "name": "4-1-10"}],
     "subgroup_string": "Полная" | "подгруппа A", "note": false}

Расписания на период нет — каждый день отдельным запросом. Поэтому обход берёт окно вокруг сегодня
(назад BACK_DAYS, вперёд AHEAD_DAYS) по каждой группе: четырнадцать запросов на группу.
Сайт банит адрес за частые запросы подряд, поэтому обход в два потока с паузой.
Две дисциплины в одной паре (поток) — названия через « / », преподаватели — все.
"""
from __future__ import annotations

import asyncio
import json
import re
from datetime import date, datetime, timedelta
from typing import Any
from zoneinfo import ZoneInfo

from provider_support import CrawlClient, ProviderUnavailable, SnapshotProvider, tolerant
import source_formats

BASE = "https://dek2026.kspu.ru/tablejson"
TITLE = "КГПУ"
NSK = ZoneInfo("Asia/Krasnoyarsk")
BACK_DAYS = 3          # пара дней назад — чтобы было видно, что было
AHEAD_DAYS = 10        # полторы недели вперёд; дальше вуз обычно ещё не опубликовал
BATCH = 20             # групп в пачке обхода: после каждой пачки — строка прогресса в журнале
_SLOT = re.compile(r"\((\d{1,2})[.:](\d{2})\s*[-–]\s*(\d{1,2})[.:](\d{2})\)")
_SPACE = re.compile(r"\s+")


def _text(value: Any) -> str:
    return _SPACE.sub(" ", str(value or "")).replace("\xa0", " ").strip()


def _json(text: str) -> Any:
    try:
        return json.loads(text)
    except ValueError:
        raise ProviderUnavailable("КГПУ вернул не расписание (сайт поменял формат?)")


def parse_day(payload: Any) -> list[dict[str, Any]]:
    """Ответ на один день → пары во внутреннем виде. Пара без времени или предмета — пропускаем."""
    result = []
    for lesson in (payload.get("lessons") or []) if isinstance(payload, dict) else []:
        if not isinstance(lesson, dict):
            continue
        slot = _SLOT.search(_text(lesson.get("lesson_number_show_string")))
        names = [_text(s.get("name")) for s in lesson.get("many_subject") or [] if isinstance(s, dict)]
        names = [name for name in names if name]
        if not slot or not names:
            continue
        teachers = [_text(t.get("short_name") or t.get("name")) for t in lesson.get("many_teacher") or []
                    if isinstance(t, dict)]
        rooms = [_text(c.get("name")) for c in lesson.get("many_cabinet") or [] if isinstance(c, dict)]
        item: dict[str, Any] = {
            "start": f"{slot.group(1).zfill(2)}:{slot.group(2)}",
            "end": f"{slot.group(3).zfill(2)}:{slot.group(4)}",
            "name": " / ".join(names),
            "type": _text(lesson.get("lesson_type")),
            "teachers": [t for t in teachers if t],
            "room": ", ".join(r for r in rooms if r),
        }
        subgroup = _text(lesson.get("subgroup_string"))
        if subgroup and subgroup != "Полная":
            item["subgroup"] = subgroup[:1].upper() + subgroup[1:]
        note = lesson.get("note")
        if isinstance(note, str) and note.strip():
            item["note"] = _text(note)
        result.append(item)
    result.sort(key=lambda item: (item["start"], item["name"]))
    return result


def window(today: date) -> list[str]:
    return [(today + timedelta(days=offset)).isoformat() for offset in range(-BACK_DAYS, AHEAD_DAYS + 1)]


def _today() -> date:
    return datetime.now(NSK).date()


async def _index(get) -> dict[str, dict[str, Any]]:
    """{название группы: {id, institute}} по всем институтам."""
    departments = _json(await get(f"{BASE}/departments"))
    found: dict[str, dict[str, Any]] = {}
    listed = [d for d in ((departments.get("departments") or []) if isinstance(departments, dict) else [])
              if isinstance(d, dict) and isinstance(d.get("id"), int)]

    async def department_page(index_):
        return _json(await get(f"{BASE}/departments/{listed[index_]['id']}"))

    for index_, data in await tolerant(range(len(listed)), department_page, what="институт"):
        department = listed[index_]
        short = _text(department.get("short_name") or department.get("name"))
        for group in (data.get("groups") or []) if isinstance(data, dict) else []:
            name = _text(group.get("name")) if isinstance(group, dict) else ""
            if name and isinstance(group.get("id"), int):
                found.setdefault(name, {"id": group["id"], "institute": short})
    return found


# Обход раз в сутки → снимок годен двое суток (запас на один неудачный обход).
# Живого запроса нет: группы, которых нет в снимке, сообщаются как «не найдена».
_PROVIDER = SnapshotProvider("kspu", TITLE, max_age=2 * 86400, live=None)
SNAPSHOT = True
groups = _PROVIDER.groups
group_details = _PROVIDER.group_details
lessons = _PROVIDER.lessons
range_lessons = _PROVIDER.range_lessons


async def crawl(log=print, only: list[str] | None = None) -> dict[str, Any]:
    """Полный обход для html_sync.py: список групп, затем окно дней на каждую группу."""
    async with CrawlClient(concurrency=2, pause=0.5, proxy_key="kspu", timeout=40) as client:
        index = await _index(lambda url: client.request("GET", url, headers={"Accept": "application/json"}))
        if not index:
            raise ProviderUnavailable("КГПУ не вернул список групп")
        names = sorted(index) if not only else [n for n in sorted(index) if n in set(only)]
        days_to_fetch = window(_today())
        log(f"КГПУ: групп на сайте {len(index)}, к обходу {len(names)}, дней в окне {len(days_to_fetch)}")
        result, ranges, failed = {}, {}, {}

        async def one(name: str):
            try:
                found = {}
                for iso in days_to_fetch:
                    items = parse_day(_json(await client.request(
                        "GET", f"{BASE}/group/{index[name]['id']}/date/{iso}", headers={"Accept": "application/json"})))
                    if items:
                        found[iso] = items
                result[name] = found
                if found:
                    ranges[name] = [days_to_fetch[0], days_to_fetch[-1]]   # весь опрошенный период опубликован
            except Exception as error:  # noqa: BLE001 — сбой одной группы не роняет обход
                failed[name] = str(getattr(error, "detail", error))[:120]

        # Пачками: все группы сразу идут по очереди и закончились бы вместе — прогресс был бы только в конце.
        for start in range(0, len(names), BATCH):
            await asyncio.gather(*(one(name) for name in names[start:start + BATCH]))
            log(f"  {min(start + BATCH, len(names))}/{len(names)} групп, запросов {client.pages}, сбоев {len(failed)}")
        details = [{"id": name, "name": name, "institute": index[name]["institute"], "course": None}
                   for name in sorted(index) if result.get(name)]     # только группы с парами: без них выбор пустой
        empty = [name for name, found in result.items() if not found]
        return {"groups": {n: d for n, d in result.items() if d}, "failed": failed, "pages": client.pages,
                "expected": len(names) - len(empty), "ranges": ranges, "details": details,
                "network": client.stats, "notes": {"groups_without_lessons": len(empty)}}
