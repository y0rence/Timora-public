"""Личный аккаунт Telegram пересылает посты из источников без админки (Telethon, MTProto).

Нужен, когда бот не может быть админом в канале-источнике: аккаунт сам подписан на канал и видит
новые посты. Пересылка — forward_messages, текст не разбирается. Посты, которые сами являются
пересылками, не пересылаются (как и в боте), чтобы не было петель.

Команды:
    python channel_userbot.py login   — один раз, в терминале: телефон, код из Telegram и пароль 2FA
                                        вводит владелец; сессия сохраняется в файл, в код и чат она не попадает
    python channel_userbot.py run     — служба (timora-channel-userbot.service)

Настройки (окружение, в /etc/timora/timora.env): TG_USERBOT_API_ID, TG_USERBOT_API_HASH,
TG_USERBOT_SESSION (путь к файлу сессии, права 600), DB_PATH.
Ключи API получаются на my.telegram.org — их выдаёт владелец аккаунта.
"""
from __future__ import annotations

import asyncio
import logging
import os
import sys
from typing import Any

log = logging.getLogger("channel-userbot")
ROUTES_TTL = 60
_JOINED: set[str] = set()


async def forward_new(client: Any, event: Any, routes: dict[int, list[int]]) -> int:
    """Новый пост источника → пересылка во все его каналы-получатели. Возвращает число пересылок."""
    targets = routes.get(int(event.chat_id)) or []
    message = event.message
    if not targets or getattr(message, "fwd_from", None):
        return 0
    done = 0
    for target in targets:
        try:
            await client.forward_messages(target, message)
            done += 1
        except Exception as error:  # noqa: BLE001 — сбой одного канала не останавливает остальные
            log.warning("не переслано в %s: %s", target, type(error).__name__)
    return done


async def _join_public(client: Any, sources: list[dict[str, Any]]) -> None:
    from telethon.tl.functions.channels import JoinChannelRequest

    for source in sources:
        username = (source.get("username") or "").strip()
        if not username or username in _JOINED:
            continue
        try:
            entity = await client.get_entity(f"@{username}")
            await client(JoinChannelRequest(entity))
            _JOINED.add(username)
            log.info("подписан на @%s", username)
        except Exception as error:  # noqa: BLE001
            log.warning("не удалось подписаться на @%s: %s", username, type(error).__name__)


def _settings() -> tuple[int, str, str]:
    api_id = int(os.environ.get("TG_USERBOT_API_ID", "0") or 0)
    api_hash = os.environ.get("TG_USERBOT_API_HASH", "")
    session = os.environ.get("TG_USERBOT_SESSION", "")
    if not api_id or not api_hash or not session:
        raise SystemExit("Задайте TG_USERBOT_API_ID, TG_USERBOT_API_HASH и TG_USERBOT_SESSION.")
    return api_id, api_hash, session


async def login() -> None:
    from telethon import TelegramClient

    api_id, api_hash, session = _settings()
    client = TelegramClient(session, api_id, api_hash)
    await client.start()          # спросит телефон, код и пароль двухфазной защиты в терминале
    me = await client.get_me()
    print(f"Вход выполнен: {getattr(me, 'first_name', '')}. Сессия сохранена в {session}.")
    await client.disconnect()


async def run() -> None:
    import channel_relay
    from telethon import TelegramClient, events

    channel_relay.configure(os.environ.get("DB_PATH", ""))
    api_id, api_hash, session = _settings()
    client = TelegramClient(session, api_id, api_hash)
    await client.connect()
    if not await client.is_user_authorized():
        raise SystemExit("Сессия не авторизована. Выполните: python channel_userbot.py login")
    state: dict[str, Any] = {"routes": {}}

    @client.on(events.NewMessage())
    async def on_new(event: Any) -> None:
        if event.is_channel:
            await forward_new(client, event, state["routes"])

    async def refresh() -> None:
        while True:
            try:
                state["routes"] = await asyncio.to_thread(channel_relay.user_routes)
                await _join_public(client, await asyncio.to_thread(channel_relay.user_sources))
            except Exception as error:  # noqa: BLE001 — база недоступна на минуту — подождём
                log.warning("обновление маршрутов: %s", type(error).__name__)
            await asyncio.sleep(ROUTES_TTL)

    logging.basicConfig(level=logging.INFO)
    await asyncio.gather(client.run_until_disconnected(), refresh())


if __name__ == "__main__":
    command = sys.argv[1] if len(sys.argv) > 1 else ""
    if command == "login":
        asyncio.run(login())
    elif command == "run":
        asyncio.run(run())
    else:
        raise SystemExit("использование: channel_userbot.py login | run")
