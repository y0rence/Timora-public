"""
«Войти через Timora» в боте Telegram: студент подтверждает код стороннего приложения и видит, каким
приложениям дал доступ (/apps). Аккаунт Timora определяется по Telegram — тот же, что в мини-аппе
и в приложении, если Telegram к нему привязан. Данные и токены — в developer_api.py.
"""

from __future__ import annotations

import asyncio
import html
import json
import logging
from typing import Any

import developer_api
import telegram_link
import users

log = logging.getLogger("native-api.developer-bot")

APPS_COMMANDS = ("/apps", "/приложения")


def _account_id(user: dict[str, Any]) -> str:
    identity = {"tg_user_id": int(user["id"])}
    found = users.profile(identity) or users.sync(identity, {})
    return str(found.get("id") or "")


def _consent_text(info: dict[str, Any]) -> str:
    items = "\n".join(f"• {html.escape(title)}" for title in info["scopeTitles"])
    return (f"🔐 Приложение <b>«{html.escape(info['app'])}»</b> просит доступ к вашему аккаунту Timora:\n{items}\n\n"
            "Только чтение. Пароли приложению не передаются.\n"
            "Подтверждайте, только если сами начали вход в этом приложении. Отозвать доступ можно в любой "
            "момент: /apps")


async def handle_start(chat_id: int, user: dict[str, Any], code: str) -> None:
    info = await asyncio.to_thread(developer_api.connect_info, code)
    if not info:
        await telegram_link.send_message(chat_id, "Код не найден или уже истёк. Вернитесь в приложение и начните "
                                                  "вход через Timora заново.")
        return
    plain = info["code"].replace("-", "")
    await telegram_link.send_message(chat_id, _consent_text(info), keyboard=[[
        {"text": "✅ Разрешить", "callback_data": f"dev_allow:{plain}"},
        {"text": "Отклонить", "callback_data": f"dev_deny:{plain}"},
    ]])


async def handle_apps(chat_id: int, user: dict[str, Any]) -> None:
    items = await asyncio.to_thread(developer_api.connections, await asyncio.to_thread(_account_id, user))
    if not items:
        await telegram_link.send_message(chat_id, "Вы не давали доступ к Timora сторонним приложениям.")
        return
    lines = [f"<b>{html.escape(item['app'])}</b> — {html.escape(', '.join(item['scopeTitles']))}" for item in items]
    keyboard = [[{"text": f"Отключить «{item['app'][:40]}»", "callback_data": f"dev_revoke:{item['id']}"}]
                for item in items]
    await telegram_link.send_message(chat_id, "Приложения с доступом к вашему аккаунту Timora:\n\n"
                                     + "\n".join(lines), keyboard=keyboard)


async def _edit(callback: dict[str, Any], text: str) -> None:
    message = callback.get("message") or {}
    chat_id = (message.get("chat") or {}).get("id")
    if chat_id and message.get("message_id"):
        await telegram_link._call("editMessageText", {"chat_id": chat_id, "message_id": message["message_id"],
                                                      "text": text, "parse_mode": "HTML",
                                                      "reply_markup": json.dumps({"inline_keyboard": []})})


async def handle_callback(callback: dict[str, Any]) -> bool:
    data = callback.get("data") or ""
    if not data.startswith(("dev_allow:", "dev_deny:", "dev_revoke:")):
        return False
    user = callback.get("from") or {}
    callback_id = callback.get("id", "")
    if not user.get("id"):
        return True
    action, value = data.split(":", 1)
    account = await asyncio.to_thread(_account_id, user)
    if action == "dev_revoke":
        ok = await asyncio.to_thread(developer_api.disconnect, value, account)
        await telegram_link.answer_callback(callback_id, "Доступ отозван" if ok else "Уже отключено")
        if ok:
            await _edit(callback, "Доступ приложения к вашему аккаунту Timora отозван. Остальные — /apps")
        return True
    allow = action == "dev_allow"
    try:
        result = await asyncio.to_thread(developer_api.connect_decide, value, account, allow)
    except developer_api.DeveloperError as error:
        await telegram_link.answer_callback(callback_id, str(error)[:180])
        await _edit(callback, html.escape(str(error)))
        return True
    await telegram_link.answer_callback(callback_id, "Готово")
    if allow:
        await _edit(callback, f"✅ «{html.escape(result['app'])}» получило доступ. Вернитесь в приложение.\n"
                              "Отозвать доступ: /apps")
    else:
        await _edit(callback, f"Вход в «{html.escape(result['app'])}» отклонён.")
    return True
