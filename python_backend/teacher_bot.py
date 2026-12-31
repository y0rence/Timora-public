"""Уведомления преподавателю: приглашение старосты и снятие доступа — в Telegram и ВКонтакте.

Преподаватель может не быть студентом, поэтому канал берём из профиля (users), а не из карточки ролей.
Приглашение, пришедшее до входа в ЭИОС, уходит в момент проверки — см. mini_app.teacher_verify.
"""
from __future__ import annotations

import asyncio
import html
import logging

import telegram_link
import users
import vk_link
from roles_bot import vk_keyboard

log = logging.getLogger(__name__)
MENU = "Откройте Timora → Профиль → Преподаватель."


def invite_text(group: str, discipline: str) -> str:
    return (f"Староста группы {group} приглашает вас преподавателем предмета «{discipline}». "
            f"Приглашение можно принять или отклонить. {MENU}")


def pending_text(count: int) -> str:
    return f"У вас приглашений преподавателя: {count}. Они ждут ответа. {MENU}"


def revoked_text(group: str, discipline: str) -> str:
    return (f"Староста группы {group} снял ваш доступ к журналу предмета «{discipline}». "
            "Если это ошибка, напишите старосте.")


async def notify(user_id: str, text: str) -> bool:
    """Сообщение туда, где у человека подключён бот. Ошибка одного канала не мешает другому."""
    profile = await asyncio.to_thread(users.profile_by_id, str(user_id))
    if not profile:
        return False
    delivered = False
    if profile.get("telegramId"):
        try:
            delivered = bool(await telegram_link.send_message(int(profile["telegramId"]), html.escape(text)))
        except Exception as error:  # noqa: BLE001 — сбой отправки не должен ронять ответ мини-аппа
            log.warning("teacher: telegram notice failed: %r", error)
    if profile.get("vkId"):
        try:
            accepted = await vk_link.send(int(profile["vkId"]), text,
                                          await asyncio.to_thread(vk_keyboard, int(profile["vkId"])))
            delivered = bool(accepted) or delivered
        except Exception as error:  # noqa: BLE001
            log.warning("teacher: vk notice failed: %r", error)
    return delivered
