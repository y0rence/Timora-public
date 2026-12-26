"""КемГУ: расписание первого семестра из снимка PDF-файлов вуза.

Вуз публикует расписание не страницей, а сотнями PDF (выгрузки из Excel) на
kemsu.ru/education/schedule/. Сайт открывается только с российских адресов,
поэтому файлы скачиваются и разбираются заранее (kemsu_build.py), а сюда
приходит готовый снимок: пары каждой группы на каждую дату семестра.

Институты КемГУ (ИБЭиПР, ИИМО, Юридический…) — это направления внутри одного
вуза: в приложении КемГУ один, а институт показывается подписью у группы.
"""
from __future__ import annotations

import asyncio
import json
import os
import re
from typing import Any

from provider_support import ProviderUnavailable, identified_lessons

DATA_PATH = os.environ.get("KEMSU_DATA", "/opt/timora/data/kemsu_semester.json")
# Пары считаются из локального снимка — сервер может отдавать сразу много дней (/api/schedule/range).
SNAPSHOT = True
_LOOKALIKE = str.maketrans("ABCEHKMOPTXYaceopxy", "АВСЕНКМОРТХУасеорху")
_STATE: dict[str, Any] = {"mtime": None, "data": None, "keys": {}}
_LOCK = asyncio.Lock()


def _key(name: str) -> str:
    return re.sub(r"\s+", "", (name or "").translate(_LOOKALIKE)).upper()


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
        raise ProviderUnavailable("Расписание КемГУ ещё загружается. Попробуйте позже.") from None
    if _STATE["mtime"] == mtime and _STATE["data"] is not None:
        return _STATE["data"]
    async with _LOCK:
        if _STATE["mtime"] != mtime or _STATE["data"] is None:
            data = await asyncio.to_thread(_read, DATA_PATH)
            keys: dict[str, str] = {}
            for name in data.get("groups", {}):
                # «СДО-251» (Институт образования) и «СДо-251» (ординатура) — разные группы:
                # при совпадении без учёта регистра остаётся первая, точное имя ищется отдельно.
                keys.setdefault(_key(name), name)
            _STATE.update(mtime=mtime, data=data, keys=keys)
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
    """Группы с подписью: институт, курс и направление подготовки."""
    data = await _snapshot()
    return [
        {"id": name, "name": name, "institute": meta.get("institute", ""),
         "course": meta.get("course"), "speciality": meta.get("speciality", "")}
        for name, meta in data.get("groups", {}).items()
    ]


async def lessons(group: str, date_iso: str) -> list[dict[str, Any]]:
    data = await _snapshot()
    name = _resolve(group)
    if not name:
        return []
    table = data.get("lessons", [])
    refs = data.get("days", {}).get(name, {}).get(date_iso, [])
    # v2: дни хранят номера пар в общей таблице; v1 — сами пары
    items = [table[ref] for ref in refs if isinstance(ref, int) and 0 <= ref < len(table)] if table else refs
    return identified_lessons("kemsu", name, date_iso, [
        {"start": item.get("start", ""), "end": item.get("end", ""), "name": item.get("name", ""),
         "type": item.get("type", ""), "teachers": list(item.get("teachers") or []), "room": item.get("room", "")}
        for item in items
    ])
