"""СибАДИ (Омск): расписание с https://umu.sibadi.org/webapp/ — тот же движок, что у СибАДИ.

Приложение вуза открыто без входа и берёт JSON:

    api/raspGrouplist                 все группы: name, id, kurs, facul (217 групп)
    api/Rasp?idGroup=<id>             все занятия группы — одним ответом

Занятие — та же схема полей, что у СибАДИ. Вид занятия стоит первым словом названия: «лек», «пр», «лаб»,
«экз» (экзамен), «зач» (зачёт). Подгруппа — в конце названия: «…, п/г 2» → «Подгруппа 2».
Один запрос на группу, полный обход — раз в сутки.
"""
from __future__ import annotations

import asyncio
import json
import re
from typing import Any

from provider_support import CrawlClient, ProviderUnavailable, SnapshotProvider
import source_formats

BASE = "https://umu.sibadi.org/"
GROUPS = BASE + "api/raspGrouplist"
TITLE = "СибАДИ"
_TYPES = {"лек": "Лекционные занятия", "пр": "Практические занятия", "лаб": "Лабораторные работы",
          "экз": "Экзамен", "зач": "Зачёт"}
_PREFIX = re.compile(r"^(лек|пр|лаб|экз|зач)\.?\s+(.+)$", re.I)
_SUBGROUP = re.compile(r",?\s*п/г\s*(\d+)\s*$", re.I)
_TIME = re.compile(r"^\d{2}:\d{2}$")
_DATE = re.compile(r"^(\d{4}-\d{2}-\d{2})")


def _pad(clock: str) -> str:
    """«9:00» → «09:00»: сайт пишет часы без нуля, снимок ждёт с нулём."""
    hours, _, minutes = clock.partition(":")
    return f"{int(hours):02d}:{minutes}" if hours.isdigit() and minutes.isdigit() else clock


def _text(value: Any) -> str:
    return re.sub(r"\s+", " ", str(value or "")).replace("\xa0", " ").strip()


def _kind(discipline: str) -> tuple[str, str, str]:
    """«пр Производственный менеджмент, п/г 2» → («Практические занятия», «Производственный менеджмент», «2»)."""
    kind, name = "", discipline
    match = _PREFIX.match(discipline)
    if match:
        kind, name = _TYPES.get(match.group(1).lower(), ""), match.group(2).strip()
    sub = _SUBGROUP.search(name)
    if sub:
        name = name[:sub.start()].strip()
        return kind, name, sub.group(1)
    return kind, name, ""


def parse_groups(payload: Any) -> dict[str, dict[str, Any]]:
    """Ответ raspGrouplist → {название группы: {id, institute, course}}. Пустой список — не группы."""
    items = payload.get("data") if isinstance(payload, dict) else payload
    result: dict[str, dict[str, Any]] = {}
    for item in items if isinstance(items, list) else []:
        if not isinstance(item, dict) or not isinstance(item.get("id"), int):
            continue
        name = _text(item.get("name"))
        if name:
            result.setdefault(name, {"id": item["id"], "institute": _text(item.get("facul")),
                                     "course": item.get("kurs")})
    return result


def parse_schedule(payload: Any) -> dict[str, list[dict[str, Any]]]:
    """Ответ api/Rasp → {yyyy-mm-dd: [пары во внутреннем виде]}. Занятия без времени и названия пропускаем."""
    rasp = payload.get("data", {}).get("rasp") if isinstance(payload, dict) else None
    days: dict[str, list[dict[str, Any]]] = {}
    for record in rasp if isinstance(rasp, list) else []:
        if not isinstance(record, dict):
            continue
        day = _DATE.match(_text(record.get("дата")))
        start, end = _pad(_text(record.get("начало"))), _pad(_text(record.get("конец")))
        kind, name, name_subgroup = _kind(_text(record.get("дисциплина")))
        if not day or not _TIME.match(start) or not name:
            continue
        teacher = _text(record.get("фиоПреподавателя") or record.get("преподаватель"))
        number = record.get("номерПодгруппы")
        item = {"start": start, "end": end if _TIME.match(end) else "", "name": name, "type": kind,
                "teachers": [teacher] if teacher else [], "room": _text(record.get("аудитория"))}
        if isinstance(number, int) and number > 0:
            item["subgroup"] = f"Подгруппа {number}"
        elif name_subgroup:
            item["subgroup"] = f"Подгруппа {name_subgroup}"
        if record.get("замена"):
            item["status"] = "replaced"
        days.setdefault(day.group(1), []).append(item)
    for items in days.values():
        items.sort(key=lambda item: (item["start"], item["name"]))
    return days


def _json(text: str) -> Any:
    try:
        return json.loads(text)
    except ValueError:
        raise ProviderUnavailable("СибАДИ вернул не расписание (сайт поменял формат?)")


async def _index(fetch) -> dict[str, dict[str, Any]]:
    return parse_groups(_json(await fetch(GROUPS)))


async def _schedule(fetch, group_id: int) -> dict[str, list[dict[str, Any]]]:
    return parse_schedule(_json(await fetch(f"{BASE}api/Rasp?idGroup={group_id}")))


async def _live(group: str):
    """Одна группа без снимка: список групп, затем её расписание."""
    fetch = lambda url: _PROVIDER.source.fetch("GET", url)   # noqa: E731
    index = await _index(fetch)
    if group not in index:
        raise ProviderUnavailable("Группы нет в расписании СибАДИ. Выберите группу из списка.")
    days = await _schedule(fetch, index[group]["id"])
    if not days:
        raise ProviderUnavailable("На сайте СибАДИ пока нет расписания этой группы.")
    return days


# Обход раз в сутки → снимок годен двое суток (запас на один неудачный обход).
_PROVIDER = SnapshotProvider("sibadi", TITLE, max_age=2 * 86400, live=_live)
SNAPSHOT = True
groups = _PROVIDER.groups
group_details = _PROVIDER.group_details
lessons = _PROVIDER.lessons
range_lessons = _PROVIDER.range_lessons


async def crawl(log=print, only: list[str] | None = None) -> dict[str, Any]:
    """Полный обход для html_sync.py: список групп и одно расписание на группу (весь год)."""
    async with CrawlClient(concurrency=2, pause=0.3, proxy_key="sibadi", timeout=60) as client:
        fetch = lambda url: client.request("GET", url, headers={"Accept": "application/json"})   # noqa: E731
        index = await _index(fetch)
        if not index:
            raise ProviderUnavailable("СибАДИ не вернул список групп")
        names = sorted(index) if not only else [n for n in sorted(index) if n in set(only)]
        log(f"СибАДИ: групп на сайте {len(index)}, к обходу {len(names)}")
        result, ranges, failed, done = {}, {}, {}, 0

        async def one(name: str):
            nonlocal done
            try:
                days = await _schedule(fetch, index[name]["id"])
                result[name] = days
                span = source_formats.published_span(days)
                if span:
                    ranges[name] = span
            except Exception as error:  # noqa: BLE001 — сбой одной группы не роняет обход
                failed[name] = str(getattr(error, "detail", error))[:120]
            done += 1
            if done % 25 == 0 or done == len(names):
                log(f"  {done}/{len(names)} групп, запросов {client.pages}, сбоев {len(failed)}")

        await asyncio.gather(*(one(name) for name in names))
        details = [{"id": name, "name": name, "institute": index[name]["institute"], "course": index[name]["course"]}
                   for name in sorted(index) if result.get(name)]     # только группы с парами: без них выбор пустой
        empty = [name for name, days in result.items() if not days]
        return {"groups": {n: d for n, d in result.items() if d}, "failed": failed, "pages": client.pages,
                "expected": len(names) - len(empty), "ranges": ranges, "details": details,
                "network": client.stats, "notes": {"groups_without_lessons": len(empty)}}
