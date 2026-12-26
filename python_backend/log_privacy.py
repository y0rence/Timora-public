"""
Маскирование персональных данных и секретов в логах.

Ставится один раз на процесс (install()): оборачивает фабрику LogRecord, поэтому работает для
всех логгеров — приложения, uvicorn, httpx — без настройки каждого обработчика.
Почта → «i***@mail.ru», телефоны, токены ботов, Bearer, параметры вида password=…/token=…/hash=…,
длинные hex-строки → «<скрыто>». Логи — для диагностики, а не для хранения ПДн.
"""

from __future__ import annotations

import logging
import re

_HIDDEN = "<скрыто>"


def _email(match: re.Match) -> str:
    local, _, domain = match.group(0).partition("@")
    return f"{local[:1]}***@{domain}"


_RULES: tuple[tuple[re.Pattern, object], ...] = (
    # Токен Telegram-бота: 123456789:AA…
    (re.compile(r"\b\d{6,12}:[A-Za-z0-9_-]{30,}\b"), _HIDDEN),
    (re.compile(r"(?i)\b(bearer|basic)\s+[A-Za-z0-9._~+/=-]{8,}"), r"\1 " + _HIDDEN),
    (re.compile(r"(?i)\b(password|passwd|pwd|pass|token|access_token|refresh_token|secret|api_key|apikey|key|hash|"
                r"signature|sign|sig|init_?data|tgwebappdata|vk_sign|auth|code)=([^&\s\"',;]+)"), r"\1=" + _HIDDEN),
    (re.compile(r"(?i)([\"'](?:password|token|secret|api_key|initData|hash|sign)[\"']\s*:\s*[\"'])[^\"']*([\"'])"),
     r"\1" + _HIDDEN + r"\2"),
    (re.compile(r"[A-Za-z0-9._%+-]+@[A-Za-z0-9-]+(?:\.[A-Za-z0-9-]+)*\.[A-Za-z]{2,}"), _email),
    (re.compile(r"(?<![\d.])(?:\+7|8)[\s(-]*\d{3}[\s)-]*\d{3}[\s-]*\d{2}[\s-]*\d{2}(?![\d.])"), "<телефон>"),
    (re.compile(r"\b[A-Fa-f0-9]{40,}\b"), _HIDDEN),
)


def redact(text: str) -> str:
    for pattern, replacement in _RULES:
        text = pattern.sub(replacement, text)
    return text


_INSTALLED = {"done": False}


def install() -> None:
    if _INSTALLED["done"]:
        return
    _INSTALLED["done"] = True
    previous = logging.getLogRecordFactory()

    def factory(*args, **kwargs) -> logging.LogRecord:
        record = previous(*args, **kwargs)
        try:
            if record.name == "uvicorn.access" and isinstance(record.args, tuple):
                # Форматтер доступа ждёт кортеж (клиент, метод, путь, версия, код) — чистим элементы на месте.
                record.args = tuple(redact(item) if isinstance(item, str) else item for item in record.args)
                return record
            message = record.getMessage()
            clean = redact(message)
            if clean != message:
                record.msg, record.args = clean, None
        except Exception:        # логирование не должно падать из-за маскировки
            pass
        return record

    logging.setLogRecordFactory(factory)
