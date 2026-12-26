"""
Справки через бота и уведомления о готовности (13.10.2026).

Если к аккаунту уже подключён ЭИОС и пароль хранится на сервере (в зашифрованном виде), справку можно
заказать прямо в чате с ботом — Telegram и ВКонтакте — не открывая мини-апп: кнопка «заказать справку» →
вид справки → число экземпляров → подтверждение. «мои справки» показывает статусы заявок.

Когда заявка в ЭИОС становится «Готова» (или её отклонили), бот сам пишет об этом. Уведомления включены у всех
по умолчанию; выключаются в мини-аппе: Профиль → Настройки → «Уведомлять, когда справка готова» (общая
настройка certNotify, она же в приложении).

Как узнаём о готовности: у каждого человека хранится снимок этапов заявок. Пока есть заявка в работе, ЭИОС
спрашиваем раз в 20 минут; когда ничего не ждём — раз в 6 часов (на случай заказа через сайт вуза). Первый снимок
уведомлений не шлёт: старые готовые справки не должны прийти пачкой. Пароль наружу не уходит и в базе
уведомлений не хранится — только id заявок и этапы.
"""

from __future__ import annotations

import asyncio
import html
import json
import logging
import sqlite3
import time
from typing import Any, Awaitable, Callable, Optional

import bot_i18n
import profile_sync
import sqlite_db
import users

log = logging.getLogger("native-api.cert-bot")

# Заполняет native_api: orders(login, password, force) -> [CertificateRequest], order(login, password, text, amount),
# types() -> [str].
HOOKS: dict[str, Callable[..., Any]] = {}
_STATE: dict[str, Any] = {"db_path": "", "task": None}

BUSY_EVERY = 20 * 60               # есть заявка в работе
IDLE_EVERY = 6 * 3600              # ничего не ждём
LOOP_EVERY = 300
MAX_PER_CYCLE = 40                 # ЭИОС отвечает медленно: за круг — не больше стольких людей
FAIL_AUTH_PAUSE = 24 * 3600         # неверный пароль ЭИОС — сутки тишины
FAIL_PAUSE_FIRST = 15 * 60          # прочие сбои: 15 мин, дальше вдвое…
FAIL_PAUSE_MAX = 6 * 3600           # …но не больше 6 часов
SHOWN = 8

LABEL_MINE = "мои справки"
LABEL_OK = "✅ Заказать"
LABEL_NO = "❌ Отмена"
AMOUNTS = ("1", "2", "3", "4")
MODES = ("cert_type", "cert_amount", "cert_confirm")

DEFAULT_INSTITUTION = "sibsutis"


def institution_of(profile: dict[str, Any]) -> str:
    """Вуз справок студента: у СибГУТИ — ЭИОС, у НГМУ — личный кабинет (учётные данные те же)."""
    return users.eios_institution(profile)


def _types(institution: str) -> list[str]:
    """Виды справок вуза. «types_for» — вуз-зависимый хук (native_api); старый общий «types»
    оставляем совместимым: его подменяют лямбдой тесты и сторонние сборки."""
    if "types_for" in HOOKS:
        return list(HOOKS["types_for"](institution))
    return list(HOOKS["types"]()) if "types" in HOOKS else []


def _extra(institution: str) -> dict[str, str]:
    """Вуз в хук передаём только когда он не основной: заказы СибГУТИ зовутся по-старому,
    сигнатуры хуков без вуза зафиксированы тестами."""
    return {"institution": institution} if institution != DEFAULT_INSTITUTION else {}


def configure(db_path: str) -> None:
    _STATE["db_path"] = db_path or ""
    connection = _connection()
    if not connection:
        return
    try:
        connection.execute(
            "CREATE TABLE IF NOT EXISTS cert_watch(user_id TEXT PRIMARY KEY, snapshot TEXT NOT NULL DEFAULT '{}', "
            "checked_at REAL NOT NULL DEFAULT 0, pending INTEGER NOT NULL DEFAULT 0)")
        for column in ("next_at REAL NOT NULL DEFAULT 0", "failures INTEGER NOT NULL DEFAULT 0"):
            try:
                connection.execute(f"ALTER TABLE cert_watch ADD COLUMN {column}")
            except sqlite3.OperationalError:
                pass      # колонка уже есть
        connection.commit()
    finally:
        connection.close()


def _connection() -> Optional[sqlite3.Connection]:
    path = _STATE.get("db_path")
    return sqlite_db.connect(path, timeout=10) if path else None


# ── Чьи данные ──────────────────────────────────────────────────────────────

class NotAvailable(Exception):
    """Нельзя заказать в чате: text — что сказать человеку."""


def account(platform: str, messenger_id: int) -> dict[str, Any]:
    """Профиль человека с подключённым ЭИОС и сохранённым на сервере паролем — иначе NotAvailable."""
    key = "vk_user_id" if platform == "vk" else "tg_user_id"
    found = users.profile({key: int(messenger_id)}, include_secrets=True)
    if not found or not found.get("eiosLogin"):
        raise NotAvailable("Чтобы заказывать справки в чате, подключите ЭИОС в Timora: Профиль → ЭИОС. "
                           "Пока справку можно заказать в мини-приложении.")
    if not found.get("eiosPassword"):
        raise NotAvailable("Пароль ЭИОС не хранится на сервере, поэтому в чате заказать нельзя. Включите "
                           "«Пароль ЭИОС на сервере» в настройках Timora — или закажите справку в мини-приложении.")
    return found


def _stage_icon(stage: str) -> str:
    return {"ready": "✅", "issued": "📦", "rejected": "❌", "processing": "⏳"}.get(stage, "📨")


def _status_word(stage: str) -> str:
    return {"ready": "готова", "issued": "выдана", "rejected": "отклонена", "processing": "в работе"}.get(stage, "подана")


def orders_text(items: list[Any]) -> str:
    if not items:
        return "📄 Заявок на справки пока нет."
    lines = ["📄 <b>Ваши справки</b>"]
    for item in items[:SHOWN]:
        amount = f" × {html.escape(str(item.amount))}" if item.amount and str(item.amount) != "1" else ""
        lines.append(f"{_stage_icon(item.stage)} {html.escape(item.text)}{amount} — {_status_word(item.stage)}")
    return "\n".join(lines)


# ── Диалог в чате ───────────────────────────────────────────────────────────

Send = Callable[..., Awaitable[Any]]


def _rows(labels: list[str], per_row: int = 1) -> list[list[dict[str, Any]]]:
    return [[{"text": label} for label in labels[i:i + per_row]] for i in range(0, len(labels), per_row)]


def _keyboard(rows: list[list[dict[str, Any]]], placeholder: str) -> dict[str, Any]:
    return {"keyboard": rows, "resize_keyboard": True, "is_persistent": True, "input_field_placeholder": placeholder}


def known_labels() -> list[str]:
    """Подписи кнопок диалога (для перевода входящих нажатий на русский) — все вузы со справками."""
    labels: list[str] = []
    for institution in (DEFAULT_INSTITUTION, "ngmu"):
        for label in _types(institution):
            if label not in labels:
                labels.append(label)
    return [LABEL_MINE, LABEL_OK, LABEL_NO, *labels]


async def start(platform: str, chat_id: int, user_id: int, send: Send, go: Callable[..., Awaitable[None]],
                home: dict[str, Any]) -> None:
    """Нажали «заказать справку»."""
    try:
        found = await asyncio.to_thread(account, platform, user_id)
    except NotAvailable as error:
        await go("main")
        await send(chat_id, f"ℹ️ {error}", home)
        return
    types = _types(institution_of(found))
    await go("cert_type")
    whom = "кабинет НГМУ" if institution_of(found) == "ngmu" else "ЭИОС"
    await send(chat_id, f"📄 Какую справку заказать? Заявка уйдёт в {whom} от вашего имени.",
               _keyboard([*_rows(types), [{"text": LABEL_MINE}], [{"text": LABEL_NO}]], "Вид справки"))


async def handle(platform: str, chat_id: int, user_id: int, text: str, mode: str, target: str, send: Send,
                 go: Callable[..., Awaitable[None]], home: dict[str, Any]) -> bool:
    """Сообщение внутри диалога справок. True — обработано."""
    if mode not in MODES and text != LABEL_MINE:
        return False
    if text == LABEL_NO:
        await go("main")
        await send(chat_id, "Хорошо, ничего не заказываю.", home)
        return True
    try:
        found = await asyncio.to_thread(account, platform, user_id)
    except NotAvailable as error:
        await go("main")
        await send(chat_id, f"ℹ️ {error}", home)
        return True
    if text == LABEL_MINE:
        await _mine(platform, chat_id, found, send, go, home)
        return True
    types = _types(institution_of(found))
    if mode == "cert_type":
        if text not in types:
            await send(chat_id, "Выберите вид справки кнопкой ниже.", None)
            return True
        await go("cert_amount", text)
        await send(chat_id, f"Сколько экземпляров «{html.escape(text)}» нужно? (до 4)",
                   _keyboard([[{"text": label} for label in AMOUNTS], [{"text": LABEL_NO}]], "Количество"))
        return True
    if mode == "cert_amount":
        if text not in AMOUNTS:
            await send(chat_id, "Выберите число от 1 до 4 кнопкой ниже.", None)
            return True
        await go("cert_confirm", f"{target}|{text}")
        await send(chat_id, f"Заказать «{html.escape(target)}» — {text} шт.?",
                   _keyboard([[{"text": LABEL_OK}, {"text": LABEL_NO}]], "Подтвердите заказ"))
        return True
    if mode == "cert_confirm":
        kind, _, amount = target.rpartition("|")
        if text != LABEL_OK or kind not in types or amount not in AMOUNTS:
            await send(chat_id, "Нажмите «✅ Заказать» или «❌ Отмена».", None)
            return True
        await go("main")
        await _place(platform, chat_id, found, kind, int(amount), send, home)
        return True
    return False


async def _place(platform: str, chat_id: int, found: dict[str, Any], kind: str, amount: int, send: Send,
                 home: dict[str, Any]) -> None:
    try:
        items = await HOOKS["order"](found["eiosLogin"], found["eiosPassword"], kind, amount,
                                     **_extra(institution_of(found)))
    except Exception as error:                     # HTTPException от заказа: detail — готовый текст для человека
        detail = getattr(error, "detail", None)
        if not isinstance(detail, str) or not detail:
            log.warning("cert order failed: %r", error)
            detail = "ЭИОС сейчас не отвечает. Попробуйте через несколько минут."
        await send(chat_id, f"⚠️ {html.escape(detail)}", home)
        return
    await asyncio.to_thread(_remember, found["id"], items)
    await send(chat_id, f"✅ Заявка отправлена: «{html.escape(kind)}», {amount} шт.\n"
                        "Как только справка будет готова, я напишу. Статусы — кнопка «мои справки».", home)


async def _mine(platform: str, chat_id: int, found: dict[str, Any], send: Send, go: Callable[..., Awaitable[None]],
                home: dict[str, Any]) -> None:
    try:
        items = await HOOKS["orders"](found["eiosLogin"], found["eiosPassword"], True,
                                      **_extra(institution_of(found)))
    except Exception as error:
        detail = getattr(error, "detail", None)
        await send(chat_id, f"⚠️ {html.escape(detail) if isinstance(detail, str) and detail else 'ЭИОС сейчас не отвечает.'}", home)
        return
    await asyncio.to_thread(_remember, found["id"], items)
    await go("main")
    await send(chat_id, orders_text(items), home)


# ── Снимок заявок и уведомления ─────────────────────────────────────────────

def _sig(item: Any) -> str:
    """Заявку узнаём по содержимому, а не по id: без номера из ЭИОС id зависит от места в списке и «плывёт»,
    когда сверху добавляется новая заявка — старые готовые справки тогда пришли бы как новые."""
    return f"{item.text}|{item.created}|{item.amount}"


def _stages(items: list[Any]) -> dict[str, str]:
    return {_sig(item): str(item.stage) for item in items}


def _remember(user_id: str, items: list[Any]) -> None:
    """Запомнить текущие этапы без уведомлений (после заказа и просмотра списка)."""
    stages = _stages(items)
    connection = _connection()
    if not connection:
        return
    try:
        pending = int(any(stage in ("submitted", "processing") for stage in stages.values()))
        connection.execute(
            "INSERT INTO cert_watch(user_id, snapshot, checked_at, pending) VALUES(?,?,?,?) "
            "ON CONFLICT(user_id) DO UPDATE SET snapshot=excluded.snapshot, checked_at=excluded.checked_at, "
            "pending=excluded.pending, next_at=0, failures=0", (user_id, json.dumps(stages), time.time(), pending))
        connection.commit()
    finally:
        connection.close()


def _failed(user_id: str, failures: int, next_at: float) -> None:
    """Сбой проверки: снимок не трогаем (у новой строки он пустой — «ещё не снимали»), запоминаем
    число сбоев подряд и время следующей попытки."""
    connection = _connection()
    if not connection:
        return
    try:
        connection.execute(
            "INSERT INTO cert_watch(user_id, snapshot, checked_at, pending, next_at, failures) VALUES(?, '', 0, 0, ?, ?) "
            "ON CONFLICT(user_id) DO UPDATE SET next_at=excluded.next_at, failures=excluded.failures",
            (user_id, next_at, failures))
        connection.commit()
    finally:
        connection.close()


def changes(previous: Optional[dict[str, str]], items: list[Any]) -> list[Any]:
    """Заявки, которые с прошлого снимка стали готовы или отклонены. Первый снимок (None) — ничего."""
    if previous is None:
        return []
    news = []
    for item in items:
        before = previous.get(_sig(item))
        if item.stage in ("ready", "rejected") and before != item.stage and before != "issued":
            news.append(item)
    return news


def ready_message(item: Any) -> str:
    if item.stage == "rejected":
        return (f"❌ Заявку «{html.escape(item.text)}» в ЭИОС отклонили. Причину можно посмотреть в ЭИОС "
                "или заказать справку заново.")
    return f"✅ Справка «{html.escape(item.text)}» готова — можно забирать, возьмите студенческий."


def _due(now: float) -> list[sqlite3.Row]:
    """Люди с ЭИОС и паролем на сервере, которых пора проверить."""
    connection = users._connection()
    if not connection:
        return []
    try:
        ids = [row["id"] for row in connection.execute(
            "SELECT id FROM users WHERE eios_password_enc IS NOT NULL AND eios_password_enc<>'' "
            "AND (tg_user_id IS NOT NULL OR vk_user_id IS NOT NULL)").fetchall()]
    finally:
        connection.close()
    watch = _connection()
    if not watch:
        return []
    try:
        seen = {row["user_id"]: row for row in watch.execute("SELECT * FROM cert_watch").fetchall()}
    finally:
        watch.close()
    due = []
    for user_id in ids:
        row = seen.get(user_id)
        wait = 0 if row is None else (BUSY_EVERY if row["pending"] else IDLE_EVERY)
        if row is not None and now < (row["next_at"] or 0):
            continue      # пауза после сбоя ЭИОС у этого человека
        if row is None or now - row["checked_at"] >= wait:
            due.append((row["checked_at"] if row else 0, user_id, row))
    due.sort(key=lambda item: item[0])
    return [(user_id, row) for _, user_id, row in due[:MAX_PER_CYCLE]]


async def check_user(user_id: str, row: Optional[sqlite3.Row], send: Callable[[str, int, str], Awaitable[Any]]) -> int:
    """Проверить заявки человека и написать, если что-то стало готово. Возвращает число отправленных сообщений."""
    found = await asyncio.to_thread(users.profile_by_id, user_id, True)
    if not found or not found.get("eiosLogin") or not found.get("eiosPassword"):
        return 0
    try:
        items = await HOOKS["orders"](found["eiosLogin"], found["eiosPassword"], True,
                                      **_extra(institution_of(found)))
    except Exception as error:                      # ЭИОС недоступен или пароль устарел — пауза, не каждый круг
        code = getattr(error, "status_code", None)
        auth = code in (401, 403)
        failures = (row["failures"] if row is not None and "failures" in row.keys() else 0) + 1
        wait = FAIL_AUTH_PAUSE if auth else min(FAIL_PAUSE_MAX, FAIL_PAUSE_FIRST * 2 ** (failures - 1))
        await asyncio.to_thread(_failed, user_id, failures, time.time() + wait)
        log.info("cert watch: eios failed (%s), pause %d min", f"HTTP {code}" if code else type(error).__name__,
                 wait // 60)
        return 0
    try:
        previous = json.loads(row["snapshot"]) if row else None
    except (TypeError, ValueError):
        previous = None
    news = changes(previous, items)
    await asyncio.to_thread(_remember, user_id, items)
    if not news or not await asyncio.to_thread(profile_sync.setting, user_id, "certNotify", True):
        return 0
    sent = 0
    for platform, messenger in (("telegram", found.get("telegramId")), ("vk", found.get("vkId"))):
        if not messenger:
            continue
        for item in news:
            try:
                with bot_i18n.speaking(platform, int(messenger)):
                    await send(platform, int(messenger), ready_message(item))
                sent += 1
            except Exception as error:
                log.info("cert watch: send failed (%s)", type(error).__name__)
    return sent


async def run_once(send: Callable[[str, int, str], Awaitable[Any]], now: Optional[float] = None) -> int:
    total = 0
    for user_id, row in await asyncio.to_thread(_due, now or time.time()):
        total += await check_user(user_id, row, send)
    return total


async def _loop(send: Callable[[str, int, str], Awaitable[Any]]) -> None:
    await asyncio.sleep(60)
    while True:
        try:
            await run_once(send)
        except asyncio.CancelledError:
            raise
        except Exception as error:
            log.warning("cert watch: run failed: %r", error)
        await asyncio.sleep(LOOP_EVERY)


def start_watch(send: Callable[[str, int, str], Awaitable[Any]]) -> None:
    if _STATE.get("task") is None:
        _STATE["task"] = asyncio.create_task(_loop(send))


async def stop() -> None:
    task = _STATE.get("task")
    _STATE["task"] = None
    if task and not task.done():
        task.cancel()
        try:
            await task
        except BaseException:
            pass
