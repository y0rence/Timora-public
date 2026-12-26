"""УрФУ (Екатеринбург): расписание с https://urfu.ru/ru/students/study/schedule/ — открытый JSON вуза.

Страница расписания — приложение вуза, оно само берёт данные из /api/v2/schedule:

    /divisions                                  институты и их подразделения (дерево по parentId)
    /divisions/<id>/groups?course=<1..6>        группы подразделения на курсе
    /groups?search=<от 3 букв>                  поиск группы (по нему живой запрос находит id)
    /groups/<id>/schedule?date_gte=…&date_lte=…  пары группы за период, одним ответом

Пара:

    {"title": "Высшая математика", "loadType": "лекции", "date": "2026-10-05",
     "timeBegin": "08:30:00", "timeEnd": "10:00:00", "pairNumber": 1,
     "auditoryTitle": "Т1006", "auditoryLocation": "(гибридный формат) Мира, 19",
     "teacherName": "Вдовина О.И.", "comment": null, "teacherComment": null}

Аудитория онлайн-курса — ссылка («Exam1» → https://exam1.urfu.ru): её кладём в пояснение пары.
Онлайн-курсы без времени (00:00–00:00, «пара» 0) — не пары по звонку, в расписание не идут.

Кроме учебных групп в списке вуза есть сборные потоки выборных курсов («Модеус_КГ_2026 ИРИТ_1_2026»,
«МУП ИТС_ИРИТ-РТФ (РИМ-160901, …)_1_2026») — студент такую «группу» не ищет, в список их не берём.
"""
from __future__ import annotations

import asyncio
import json
import re
from datetime import date, timedelta
from typing import Any
from urllib.parse import quote

from provider_support import CrawlClient, ProviderUnavailable, SnapshotProvider, tolerant
import source_formats

BASE = "https://urfu.ru/api/v2/schedule"
TITLE = "УрФУ"
COURSES = range(1, 7)
DAYS_BACK = 14            # прошедшие недели в снимке — чтобы было видно, что было
DAYS_AHEAD = 150          # вперёд — до конца семестра; вуз публикует расписание постепенно
_TIME = re.compile(r"^(\d{2}):(\d{2})")
_URL = re.compile(r"^https?://\S+$", re.I)
_FORMAT = re.compile(r"^\(([^()]*формат[^()]*)\)\s*", re.I)


def is_study_group(title: str) -> bool:
    """Учебная группа («РИ-340910», «ФтМ-160104», «КПК-2026»), а не сборный поток выборных курсов."""
    text = source_formats.one_line(title)
    return bool(text) and len(text) <= 25 and "_" not in text and " " not in text


def _time(value: Any) -> str:
    match = _TIME.match(str(value or ""))
    return f"{match.group(1)}:{match.group(2)}" if match else ""


def _text(value: Any) -> str:
    return source_formats.one_line(str(value)) if value not in (None, "") else ""


def parse_events(events: list[dict[str, Any]]) -> dict[str, list[dict[str, Any]]]:
    """События группы → {yyyy-mm-dd: [пары во внутреннем виде schedule_normalize]}."""
    days: dict[str, list[dict[str, Any]]] = {}
    for event in events if isinstance(events, list) else []:
        if not isinstance(event, dict):
            continue
        name, day = _text(event.get("title")), _text(event.get("date"))
        start, end = _time(event.get("timeBegin")), _time(event.get("timeEnd"))
        if not name or not re.fullmatch(r"\d{4}-\d{2}-\d{2}", day):
            continue
        if not start or (start == "00:00" and end in ("", "00:00")):
            continue                     # онлайн-курс без времени — не пара по звонку
        room, place = _text(event.get("auditoryTitle")), _text(event.get("auditoryLocation"))
        notes = []
        building = ""
        if _URL.match(place):
            notes.append(place)           # онлайн: «Exam1» → ссылка на площадку
        elif place:
            # «(гибридный формат) Мира, 19» — адрес корпуса и пометка вуза о формате.
            mark = _FORMAT.match(place)
            if mark:
                notes.append(mark.group(1))
                place = place[mark.end():].strip()
            building = place
        for extra in (event.get("comment"), event.get("teacherComment")):
            text = _text(extra)
            if text and text not in notes:
                notes.append(text)
        teacher = _text(event.get("teacherName"))
        days.setdefault(day, []).append({
            "start": start, "end": end, "name": name, "type": _text(event.get("loadType")),
            "teachers": [teacher] if teacher else [], "room": room, "building": building,
            "note": "; ".join(notes),
        })
    for items in days.values():
        items.sort(key=lambda item: (item["start"], item["name"]))
    return days


def _window(today: date | None = None) -> tuple[str, str]:
    today = today or date.today()
    first = source_formats.week_monday(today) - timedelta(days=DAYS_BACK)
    return first.isoformat(), (today + timedelta(days=DAYS_AHEAD)).isoformat()


def _json(text: str) -> Any:
    try:
        return json.loads(text)
    except ValueError:
        raise ProviderUnavailable("УрФУ вернул не расписание (сайт поменял формат?)")


async def _index(fetch) -> dict[str, dict[str, Any]]:
    """{группа: {id, institute, course}} — все учебные группы всех подразделений и курсов."""
    divisions = _json(await fetch(f"{BASE}/divisions"))
    if not isinstance(divisions, list):
        return {}
    by_id = {d.get("id"): d for d in divisions if isinstance(d, dict)}
    root = next((d.get("id") for d in by_id.values() if d.get("parentId") is None), None)

    def institute(division_id) -> str:
        """Институт верхнего уровня (под корнем «УрФУ») — подпись группы в списке."""
        node, seen = by_id.get(division_id), set()
        while node and node.get("parentId") not in (None, root) and node.get("id") not in seen:
            seen.add(node.get("id"))
            node = by_id.get(node.get("parentId"))
        return _text((node or {}).get("title"))

    groups: dict[str, dict[str, Any]] = {}
    pairs = [(division["id"], course) for division in by_id.values() if division.get("parentId") is not None
             for course in COURSES]

    async def groups_page(pair):
        return _json(await fetch(f"{BASE}/divisions/{pair[0]}/groups?course={pair[1]}"))

    for (_division, course), found in await tolerant(pairs, groups_page, what="подразделение и курс"):
        for item in found if isinstance(found, list) else []:
            title = _text(item.get("title")) if isinstance(item, dict) else ""
            if not is_study_group(title) or not isinstance(item.get("id"), int):
                continue
            groups.setdefault(title, {"id": item["id"], "institute": institute(item.get("divisionId")),
                                      "course": item.get("course") or course})
    return groups


async def _schedule(fetch, group_id: int) -> dict[str, list[dict[str, Any]]]:
    first, last = _window()
    data = _json(await fetch(f"{BASE}/groups/{group_id}/schedule?date_gte={first}&date_lte={last}"))
    return parse_events((data or {}).get("events") if isinstance(data, dict) else [])


async def _live(group: str):
    """Одна группа без снимка: поиск id по названию (один запрос), затем пары."""
    name = group.strip()
    if len(name) < 3:
        raise ProviderUnavailable("Группа отсутствует в расписании УрФУ. Выберите группу из списка.")
    fetch = lambda url: _PROVIDER.source.fetch("GET", url)   # noqa: E731
    found = _json(await fetch(f"{BASE}/groups?search={quote(name)}"))
    match = next((g for g in found if isinstance(g, dict) and _text(g.get("title")).upper() == name.upper()), None) \
        if isinstance(found, list) else None
    if not match or not isinstance(match.get("id"), int):
        raise ProviderUnavailable("Группа отсутствует в расписании УрФУ. Выберите группу из списка.")
    days = await _schedule(fetch, match["id"])
    if not days:
        raise ProviderUnavailable("На сайте УрФУ пока нет расписания этой группы.")
    return days


# Обход раз в двое суток → снимок годен трое суток (запас на один неудачный обход).
_PROVIDER = SnapshotProvider("urfu", TITLE, max_age=3 * 86400, live=_live)
SNAPSHOT = True
groups = _PROVIDER.groups
group_details = _PROVIDER.group_details
lessons = _PROVIDER.lessons
range_lessons = _PROVIDER.range_lessons


async def crawl(log=print, only: list[str] | None = None) -> dict[str, Any]:
    """Полный обход для html_sync.py: список групп (~250 запросов) и по запросу на группу."""
    async with CrawlClient(concurrency=2, pause=0.3, proxy_key="urfu", timeout=60) as client:
        fetch = lambda url: client.request("GET", url, headers={"Accept": "application/json"})   # noqa: E731
        index = await _index(fetch)
        if not index:
            raise ProviderUnavailable("УрФУ не вернул список групп")
        names = sorted(index) if not only else [n for n in sorted(index) if n in set(only)]
        log(f"УрФУ: групп на сайте {len(index)}, к обходу {len(names)}")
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
            if done % 100 == 0 or done == len(names):
                log(f"  {done}/{len(names)} групп, запросов {client.pages}, сбоев {len(failed)}")

        await asyncio.gather(*(one(name) for name in names))
        details = [{"id": name, "name": name, "institute": index[name]["institute"], "course": index[name]["course"]}
                   for name in sorted(index)]
        # Группа без пар в окне — не сбой (практика, заочники между сессиями, выпускники).
        empty = [name for name, days in result.items() if not days]
        return {"groups": {n: d for n, d in result.items() if d}, "failed": failed, "pages": client.pages,
                "expected": len(names) - len(empty), "ranges": ranges, "details": details,
                "network": client.stats, "notes": {"groups_without_lessons": len(empty)}}
