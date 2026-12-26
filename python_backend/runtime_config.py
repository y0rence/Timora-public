"""Настройки, которые можно менять на работающем сервере.

Зачем: раньше токен расписания, границы семестра и ключи ИИ читались только из
`/etc/timora/timora.env` — поменять их можно было лишь по SSH с перезапуском сервиса.
Здесь те же настройки берутся из таблицы `settings` в SQLite, и значение из базы
ПЕРЕКРЫВАЕТ окружение. Приложение и мини-апп ходят за данными на сервер, поэтому
новое значение подхватывается везде сразу, без обновления клиентов.

Читается часто (на каждый запрос расписания), поэтому держим короткий кэш.
"""
from __future__ import annotations

import os
import sqlite3
import threading
import time
from typing import Any, Optional
import sqlite_db

DB_PATH = os.environ.get("DB_PATH", "")
_PREFIX = "cfg:"
_TTL = 15.0                      # столько секунд значение живёт в памяти
_CACHE: dict[str, tuple[float, str]] = {}
_LOCK = threading.Lock()

# Что вообще разрешено менять удалённо. Всё остальное трогать нельзя:
# случайная запись в произвольный ключ могла бы, например, подменить адрес прокси.
ALLOWED = {
    "SIBSUTIS_REFRESH_TOKEN": "Refresh-токен расписания СибГУТИ",
    "SCHEDULE_PARITY_BASE": "Понедельник первой (нечётной) недели семестра, ГГГГ-ММ-ДД",
    "SCHEDULE_TEACHING_END": "Последний день занятий семестра, ГГГГ-ММ-ДД",
    "AI_MODELS": "Модели ИИ через запятую, в порядке приоритета",
    "AI_REASONING_MODELS": "Модели для режима разбора задачи",
    "AI_KEYS": "Ключи ИИ через запятую — по одному на модель",
    "AI_BASES": "Адреса провайдеров ИИ через запятую (позиционно)",
    "RETAKES_DOC_ID": "Идентификатор Google-таблицы пересдач",
    "TIMORA_ENDPOINTS": "Адреса серверов через запятую — клиенты выбирают ближайший живой",
    "TIMORA_AI_BUTTON": "Кнопка «Открыть Timora AI» в /start бота: on или off (админ-команда /timoraai)",
    "AI_WINDOW_HOURS": "Через сколько часов обновляется лимит ИИ (24 = сутки)",
    "AI_LIMIT": "Сколько запросов к ИИ даётся на окно",
    "AI_MODEL_COSTS": "Стоимость моделей: «china-fable-5:2,china-sonnet-4-6:2»",
    "CLIENT_MIN_IOS_BUILD": "Минимальная сборка iOS (CFBundleVersion); 0 — без ограничений (client_versions.py)",
    "CLIENT_MIN_ANDROID_CODE": "Минимальный versionCode Android; 0 — без ограничений (client_versions.py)",
}


def _connect() -> Optional[sqlite3.Connection]:
    if not DB_PATH:
        return None
    try:
        connection = sqlite_db.connect(DB_PATH, timeout=10, row=False)
        connection.execute("PRAGMA journal_mode=WAL")
        connection.execute("CREATE TABLE IF NOT EXISTS settings(key TEXT PRIMARY KEY, value TEXT)")
        return connection
    except Exception:
        return None


def get(key: str, default: str = "") -> str:
    """Значение из базы, иначе из окружения, иначе default."""
    now = time.time()
    with _LOCK:
        cached = _CACHE.get(key)
        if cached and cached[0] > now:
            return cached[1]

    value = ""
    connection = _connect()
    if connection is not None:
        try:
            row = connection.execute("SELECT value FROM settings WHERE key=?", (_PREFIX + key,)).fetchone()
            value = (row[0] or "").strip() if row else ""
        except Exception:
            value = ""
        finally:
            connection.close()
    if not value:
        value = os.environ.get(key, "").strip()
    if not value:
        value = default

    with _LOCK:
        _CACHE[key] = (now + _TTL, value)
    return value


def set(key: str, value: str) -> bool:
    """Записывает значение в базу. Пустая строка убирает переопределение."""
    if key not in ALLOWED:
        return False
    connection = _connect()
    if connection is None:
        return False
    try:
        if value.strip():
            connection.execute(
                "INSERT INTO settings(key,value) VALUES(?,?) "
                "ON CONFLICT(key) DO UPDATE SET value=excluded.value",
                (_PREFIX + key, value.strip()),
            )
        else:
            connection.execute("DELETE FROM settings WHERE key=?", (_PREFIX + key,))
        connection.commit()
    except Exception:
        return False
    finally:
        connection.close()
    # Сбрасываем кэш, чтобы значение применилось со следующего запроса.
    with _LOCK:
        _CACHE.pop(key, None)
    # Часть кода (ai_chat, провайдеры) читает окружение напрямую — держим его в согласии.
    if value.strip():
        os.environ[key] = value.strip()
    return True


def snapshot() -> dict[str, Any]:
    """Что сейчас действует и откуда взято — для экрана администратора.
    Значения-секреты не отдаём целиком, только длину и хвост."""
    out = {}
    for key, title in ALLOWED.items():
        current = get(key)
        from_db = False
        connection = _connect()
        if connection is not None:
            try:
                row = connection.execute("SELECT 1 FROM settings WHERE key=?", (_PREFIX + key,)).fetchone()
                from_db = bool(row)
            except Exception:
                pass
            finally:
                connection.close()
        secret = "TOKEN" in key or "KEY" in key
        out[key] = {
            "title": title,
            "source": "база" if from_db else ("окружение" if current else "не задано"),
            "value": ("…" + current[-6:] if len(current) > 6 else "задано") if (secret and current) else current,
            "length": len(current),
        }
    return out
