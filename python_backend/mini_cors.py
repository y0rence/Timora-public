"""Мини-апп открыт на одном домене, а запросы при смене сети (VPN включили или выключили) могут уйти на другой.

Домены Timora — одно и то же приложение (mytimora.ru, miniapp.timoraspace.dev, ru.mytimora.ru…): страница с одного
из них вправе обратиться к API на другом. Подпись мессенджера (initData) лежит в теле запроса, куки и вход по
паролю не используются, поэтому чужой сайт получить данные не может: любой запрос всё равно требует подписи.
Разрешение выдаётся только для /api/mini/* и только этим доменам (MINIAPP_CORS_ORIGINS — свой список через запятую).
"""
from __future__ import annotations

import os

DEFAULT_ORIGINS = (
    "https://mytimora.ru",
    "https://miniapp.timoraspace.dev",
    "https://timoraspace.dev",
    "https://timora.pryvexacloud.online",
    "https://ru.mytimora.ru",
    "https://ru.timoraspace.dev",
    "https://vk.mytimora.ru",
)

PREFLIGHT_MAX_AGE = "600"


def origins() -> set[str]:
    raw = os.environ.get("MINIAPP_CORS_ORIGINS", "")
    custom = {item.strip().rstrip("/") for item in raw.split(",") if item.strip().startswith("https://")}
    return custom or set(DEFAULT_ORIGINS)


def applies(path: str) -> bool:
    return path in ("/health/ready", "/api/mini") or path.startswith("/api/mini/")


def headers(path: str, origin: str, preflight: bool = False) -> dict[str, str] | None:
    """Заголовки ответа для разрешённого домена или None (чужой домен и не мини-апп — без изменений)."""
    if not origin or not applies(path) or origin.rstrip("/") not in origins():
        return None
    result = {"Access-Control-Allow-Origin": origin.rstrip("/"), "Vary": "Origin"}
    if preflight:
        result.update({
            "Access-Control-Allow-Methods": "GET, POST, OPTIONS",
            "Access-Control-Allow-Headers": "Content-Type, X-Telegram-Init-Data",
            "Access-Control-Max-Age": PREFLIGHT_MAX_AGE,
        })
    return result


def csp_connect_sources() -> str:
    """Что дописать в connect-src страницы мини-аппа: сам домен и остальные домены Timora."""
    return " ".join(sorted(origins()))
