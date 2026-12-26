"""
Минимальные версии приложений: устаревшие сборки iOS и Android можно отключить от API одной командой.

По умолчанию ограничений нет (0) — работает любая сборка, включая ту, что сейчас в App Store. Владелец включает
порог, когда выпустит новую версию: `./minversion ios <номер сборки>` в боте администратора (runtime_config,
без перезапуска). Сборка ниже порога получает на запросы к API ответ 426 с текстом «обновите приложение»,
а на /api/status — баннер «Обновите Timora» (его показывают и старые версии). Мини-аппы и сайт не затрагиваются.

Версию клиента берём из заголовка `X-Timora-Client: ios/<CFBundleVersion>` или `android/<versionCode>`
(новые сборки), а у старых iOS — из стандартного User-Agent URLSession: «UniqIOS/<CFBundleVersion> CFNetwork/…».
Сборка, версию которой узнать нельзя, не блокируется: лучше пропустить старый клиент, чем отрезать неизвестный.
"""

from __future__ import annotations

import re
from typing import Any, Mapping, Optional

import runtime_config

IOS_KEY = "CLIENT_MIN_IOS_BUILD"
ANDROID_KEY = "CLIENT_MIN_ANDROID_CODE"
KEYS = {"ios": IOS_KEY, "android": ANDROID_KEY}
STORE_URLS = {
    "ios": "https://apps.apple.com/us/app/timora-table/id6809709036",
    "android": "https://mytimora.ru/android",
}
MESSAGE = "Эта версия Timora больше не поддерживается — обновите приложение."

_HEADER = re.compile(r"^(ios|android)/(\d{1,14})$", re.IGNORECASE)
_IOS_AGENT = re.compile(r"^(?:UniqIOS|Timora)/(\d{1,14})\b")


def client_of(headers: Mapping[str, str]) -> tuple[str, int]:
    """(платформа, номер сборки) или ("", 0), если клиент не назвался."""
    declared = (headers.get("x-timora-client") or "").strip()
    match = _HEADER.match(declared)
    if match:
        return match.group(1).lower(), int(match.group(2))
    match = _IOS_AGENT.match((headers.get("user-agent") or "").strip())
    if match:
        return "ios", int(match.group(1))
    return "", 0


def minimum(platform: str) -> int:
    key = KEYS.get(platform)
    if not key:
        return 0
    raw = runtime_config.get(key, "0")
    return int(raw) if raw.isdigit() else 0


def outdated(headers: Mapping[str, str]) -> Optional[dict[str, Any]]:
    """Описание отказа для устаревшей сборки или None — клиент проходит."""
    platform, build = client_of(headers)
    if not platform or not build:
        return None
    floor = minimum(platform)
    if not floor or build >= floor:
        return None
    return {"detail": MESSAGE, "platform": platform, "build": build, "minimum": floor,
            "update": STORE_URLS.get(platform, "")}


def status_notice(headers: Mapping[str, str]) -> Optional[dict[str, Any]]:
    """Баннер для /api/status: устаревшая сборка видит его через обычный механизм технических работ."""
    refused = outdated(headers)
    if not refused:
        return None
    return {"title": "Обновите Timora", "message": "Эта версия больше не поддерживается", "sinceSeconds": 0,
            "scheduleWorks": False, "update": refused["update"]}


def public() -> dict[str, int]:
    return {"ios": minimum("ios"), "android": minimum("android")}


def set_minimum(platform: str, build: int) -> bool:
    key = KEYS.get(platform)
    if not key or build < 0:
        return False
    # «0» пишем явно, а не пустой строкой: пустая убирает запись из базы, и снова действовало бы окружение,
    # куда runtime_config.set копирует прошлое значение.
    return runtime_config.set(key, str(build))


def describe() -> str:
    """Ответ на ./minversion без аргументов."""
    lines = ["<b>Минимальные версии приложений</b>"]
    for platform, title in (("ios", "iOS (номер сборки)"), ("android", "Android (versionCode)")):
        floor = minimum(platform)
        lines.append(f"{title}: {floor if floor else 'без ограничений'}")
    lines.append("")
    lines.append("Отключить старые сборки: <code>./minversion ios 202610140000</code> или "
                 "<code>./minversion android 15</code>. Снять порог: <code>./minversion ios 0</code>.")
    return "\n".join(lines)
