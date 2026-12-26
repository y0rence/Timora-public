"""
Рассылка сообщений от администратора (13.10.2026): команда ./rasilka в Telegram-боте.

  ./rasilka 1032          — одному человеку (номер из профиля, @username, id в Telegram или «vk123»);
  ./rasilka 1032 1040     — нескольким (до 50);
  ./rasilka all           — всем, кто привязал Telegram или ВКонтакте.

Дальше бот просит прислать сообщение: текст, а если нужна картинка — фото с подписью (подпись станет текстом).
Перед отправкой — предпросмотр и счётчик получателей, отправка только по кнопке «Отправить».

Куда уходит: адресату по номеру — во все его мессенджеры; «всем» — в Telegram, а тем, у кого его нет, — во
ВКонтакте (чтобы человек с обоими не получил одно и то же дважды). Заблокировавшие бота пропускаются, в отчёте они
отдельной строкой. Текст отправляется как есть, без разметки (символы < и > безопасны). Каждая рассылка пишется в
журнал аудита: кто, скольким, длина текста — сам текст не сохраняется.
"""

from __future__ import annotations

import asyncio
import html
import json
import logging
from dataclasses import dataclass, field
from typing import Any, Optional

import httpx

import audit
import roles
import telegram_link
import users
import vk_link

log = logging.getLogger("native-api.broadcast")

MAX_TEXT = 3900                # лимит Telegram — 4096 знаков на сообщение
MAX_CAPTION = 1024             # подпись под фото; длиннее — текст уходит вторым сообщением
MAX_TARGETS = 50
PAUSE_TG = 0.05                # ≈20 сообщений в секунду: ниже лимита Telegram (30/с)
PAUSE_VK = 0.06
ALL_WORDS = {"all", "все", "всем", "everyone"}

_TG_BLOCKED = ("blocked by the user", "user is deactivated", "chat not found", "bot can't initiate", "forbidden")
_VK_BLOCKED = ("without permission", "privacy", "can't send messages", "user is blocked", "deactivated")


@dataclass
class Recipients:
    telegram: list[int] = field(default_factory=list)
    vk: list[int] = field(default_factory=list)
    unknown: list[str] = field(default_factory=list)
    everyone: bool = False

    @property
    def total(self) -> int:
        return len(self.telegram) + len(self.vk)


def is_all(text: str) -> bool:
    return (text or "").strip().lower() in ALL_WORDS


def parse_targets(text: str) -> list[str]:
    """«1032, @ivan vk55» → ['1032', '@ivan', 'vk55']."""
    parts = [part for part in (text or "").replace(",", " ").replace(";", " ").split() if part]
    return list(dict.fromkeys(parts))[:MAX_TARGETS + 1]


def _all_users() -> Recipients:
    connection = users._connection()
    if not connection:
        return Recipients(everyone=True)
    try:
        rows = connection.execute(
            "SELECT tg_user_id, vk_user_id FROM users WHERE tg_user_id IS NOT NULL OR vk_user_id IS NOT NULL").fetchall()
    finally:
        connection.close()
    found = Recipients(everyone=True)
    seen_tg, seen_vk = set(), set()
    for row in rows:
        tg, vk = row["tg_user_id"], row["vk_user_id"]
        if tg and int(tg) not in seen_tg:
            seen_tg.add(int(tg)); found.telegram.append(int(tg))
        elif not tg and vk and int(vk) not in seen_vk:
            seen_vk.add(int(vk)); found.vk.append(int(vk))
    return found


def _by_refs(refs: list[str]) -> Recipients:
    found = Recipients()
    seen_tg, seen_vk = set(), set()
    for ref in refs:
        user_id = roles.resolve(ref)
        profile = users.profile_by_id(user_id) if user_id else None
        if not profile or not (profile.get("telegramId") or profile.get("vkId")):
            found.unknown.append(ref)
            continue
        if profile.get("telegramId") and int(profile["telegramId"]) not in seen_tg:
            seen_tg.add(int(profile["telegramId"])); found.telegram.append(int(profile["telegramId"]))
        if profile.get("vkId") and int(profile["vkId"]) not in seen_vk:
            seen_vk.add(int(profile["vkId"])); found.vk.append(int(profile["vkId"]))
    return found


def resolve(target: str) -> Recipients:
    """Кому писать. «all» — всем; иначе список номеров и имён (профиль без Telegram и ВК — «не найден»)."""
    if is_all(target):
        return _all_users()
    return _by_refs(parse_targets(target)[:MAX_TARGETS])


def clean_text(text: str) -> str:
    return "\n".join(line.rstrip() for line in (text or "").replace("\r\n", "\n").strip().split("\n"))[:MAX_TEXT].strip()


def _blocked(error: Optional[str], markers: tuple[str, ...]) -> bool:
    return any(marker in (error or "").lower() for marker in markers)


async def _tg_send(chat_id: int, text: str, photo: str) -> tuple[bool, bool]:
    """(доставлено, писать запрещено)."""
    body = html.escape(text)
    if photo:
        caption = body if text and len(text) <= MAX_CAPTION else ""
        result, error = await telegram_link._call_raw("sendPhoto", {"chat_id": chat_id, "photo": photo, "caption": caption,
                                                                    "parse_mode": "HTML"})
        if result is None:
            return False, _blocked(error, _TG_BLOCKED)
        if not text or caption:
            return True, False
    result, error = await telegram_link._call_raw("sendMessage", {"chat_id": chat_id, "text": body, "parse_mode": "HTML",
                                                                  "disable_web_page_preview": True})
    return result is not None, result is None and _blocked(error, _TG_BLOCKED)


async def _vk_send(peer_id: int, text: str, attachment: str) -> tuple[bool, bool]:
    params: dict[str, Any] = {"peer_id": peer_id, "message": text, "random_id": int(asyncio.get_running_loop().time() * 1000) % 2_000_000_000
                              + peer_id % 1000, "dont_parse_links": 1}
    if attachment:
        params["attachment"] = attachment
    result, error = await vk_link.call("messages.send", params, token=vk_link.group_token())
    return result is not None, result is None and _blocked(error, _VK_BLOCKED)


async def download_telegram_photo(file_id: str) -> bytes:
    info, error = await telegram_link._call_raw("getFile", {"file_id": file_id})
    path = (info or {}).get("file_path")
    if not path:
        raise RuntimeError(error or "Telegram не отдал файл")
    response = await telegram_link.http_client().get(f"{telegram_link.TELEGRAM_API}/file/bot{telegram_link.token()}/{path}", timeout=30)
    if response.status_code != 200:
        raise RuntimeError("не удалось скачать картинку из Telegram")
    return response.content


async def vk_attachment(data: bytes, peer_id: int) -> str:
    """Картинка для сообщений сообщества ВК: загрузка на их сервер, один раз на всю рассылку. Пусто — не вышло."""
    token = vk_link.group_token()
    server, error = await vk_link.call("photos.getMessagesUploadServer", {"peer_id": peer_id}, token=token)
    if not server or not server.get("upload_url"):
        log.info("broadcast: vk upload server unavailable (%s)", error)
        return ""
    try:
        async with httpx.AsyncClient(timeout=30) as client:
            uploaded = (await client.post(server["upload_url"], files={"photo": ("image.jpg", data, "image/jpeg")})).json()
    except Exception as failure:
        log.info("broadcast: vk upload failed (%s)", type(failure).__name__)
        return ""
    saved, error = await vk_link.call("photos.saveMessagesPhoto", {"server": uploaded.get("server"), "photo": uploaded.get("photo"),
                                                                    "hash": uploaded.get("hash")}, token=token)
    if not saved:
        log.info("broadcast: vk save photo failed (%s)", error)
        return ""
    item = saved[0]
    return f"photo{item['owner_id']}_{item['id']}"


async def deliver(recipients: Recipients, text: str, photo: str = "") -> dict[str, int]:
    """Отправка с паузами. photo — file_id фото в Telegram. Возвращает счётчики по каждому мессенджеру."""
    report = {"tg_sent": 0, "tg_failed": 0, "tg_blocked": 0, "vk_sent": 0, "vk_failed": 0, "vk_blocked": 0, "vk_photo_missing": 0}
    for chat_id in recipients.telegram:
        ok, blocked = await _tg_send(chat_id, text, photo)
        report["tg_sent" if ok else "tg_blocked" if blocked else "tg_failed"] += 1
        await asyncio.sleep(PAUSE_TG)
    if recipients.vk:
        attachment = ""
        if photo:
            try:
                attachment = await vk_attachment(await download_telegram_photo(photo), recipients.vk[0])
            except Exception as failure:
                log.info("broadcast: photo for vk failed (%s)", type(failure).__name__)
            if not attachment:
                report["vk_photo_missing"] = 1            # текст дойдёт, картинки у ВК не будет — скажем в отчёте
        for peer_id in recipients.vk:
            ok, blocked = await _vk_send(peer_id, text, attachment)
            report["vk_sent" if ok else "vk_blocked" if blocked else "vk_failed"] += 1
            await asyncio.sleep(PAUSE_VK)
    return report


def audit_entry(admin_id: int, recipients: Recipients, text: str, photo: str) -> None:
    audit.record("admin_broadcast", None, {"admin": admin_id, "everyone": recipients.everyone, "telegram": len(recipients.telegram),
                                           "vk": len(recipients.vk), "text_length": len(text), "photo": bool(photo)})


def report_text(report: dict[str, int], recipients: Recipients) -> str:
    sent = report["tg_sent"] + report["vk_sent"]
    lines = [f"✅ Доставлено: <b>{sent}</b> из {recipients.total} (Telegram {report['tg_sent']}, ВКонтакте {report['vk_sent']})."]
    blocked = report["tg_blocked"] + report["vk_blocked"]
    failed = report["tg_failed"] + report["vk_failed"]
    if blocked:
        lines.append(f"Не доставлено — запретили сообщения от бота: {blocked}.")
    if failed:
        lines.append(f"Не доставлено из-за ошибки: {failed}.")
    if report["vk_photo_missing"]:
        lines.append("⚠️ Картинку во ВКонтакте загрузить не вышло — туда ушёл только текст.")
    return "\n".join(lines)
