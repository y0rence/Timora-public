"""Бот Timora Ads: кампании и кабинет рекламодателя."""

from __future__ import annotations

import argparse
import asyncio
import json
import logging
import os
import re
import time
from datetime import datetime
from pathlib import Path
from urllib.parse import urlencode

import httpx

import ads_charts
import ads_metrics
import ads_pricing
import ads_wallet
import institutions
import promo_banners
import usage_stats
from ads_orders import OrderError, Orders, PriceChanged, rubles
from ads_payments import PaymentError, YooKassa

ASSETS = Path(__file__).with_name("ads_assets")
SUPPORT = "https://t.me/timora_support"
SUPPORT_PAGE = "https://mytimora.ru/ai/support/"
SUPPORT_EMAIL = "timora-supp@yandex.ru"
DEFAULT_CHANNEL = "@TimoraTable"
PRIVACY = "https://mytimora.ru/privacy"
TERMS = "https://mytimora.ru/terms"
ADS_TERMS = "https://mytimora.ru/ads-terms"
PLACEMENT = "https://mytimora.ru/ads#format"
PAGE_SIZE = 8
STATUSES = {
    "draft": "Черновик", "checkout": "Ожидает оплаты", "capturing": "Оплата проверяется",
    "review": "На модерации", "active": "Идут показы", "expired": "Бронь истекла",
    "canceled": "Платёж отменён", "refunding": "Оформляется возврат",
    "refunded": "Возврат проведён", "refund_failed": "Возврат требует проверки",
    "stars_pending": "Ожидает подтверждения Telegram Stars", "stars_refunding": "Возвращаются Telegram Stars",
    "publishing": "Публикация подтверждается", "published": "Пост опубликован", "completed": "Показ завершён",
}
PLATFORMS = {**promo_banners.PLATFORM_LABELS, "app": "Приложение"}
log = logging.getLogger("timora.ads")


def button(label, value):
    return {"text": label, "callback_data": value}


def link(label, url):
    return {"text": label, "url": url}


def count(number):
    return f"{number:,}".replace(",", " ")


def money(kopecks):
    return rubles(kopecks).removesuffix(".00").replace(".", ",") + " ₽"


def decimal(value, digits=1):
    return f"{value:.{digits}f}".replace(".", ",")


def percentage(numerator, denominator):
    return decimal(100 * numerator / denominator, 2) + " %" if denominator else "—"


def growth(current, previous, comparable=True):
    if not comparable:
        return ""
    if current == previous:
        return ""
    return f" ({usage_stats.format_change(current, previous)})"


def metrics_lines(analytics):
    total = analytics["total"]
    weekly, before = analytics["week"], analytics["previous"]
    days = analytics["average_days"]
    comparable = analytics["recent_days"] == analytics["previous_days"] == 7
    trends = {key: growth(weekly[key], before[key], comparable) for key in ('views', 'clicks', 'reach')}
    text = [
        f"Охват ≈ {total['reach']} · Зрителей, перешедших по рекламе ≈ {total['clickers']}",
        f"Частота показов: {decimal(total['views'] / total['reach']) if total['reach'] else '—'} на зрителя",
        f"Доля подтверждённых видимых показов: {percentage(total['visible'], total['views'])}",
        "",
        "Последние 7 полных дней · по Новосибирску",
        f"Показы: {weekly['views']}{trends['views']} · Переходы: {weekly['clicks']}{trends['clicks']}",
        f"Охват ≈ {weekly['reach']}{trends['reach']} · CTR {percentage(weekly['clicks'], weekly['views'])}",
    ]
    if weekly["reach"]:
        text.append(f"Впервые за период хранения статистики ≈ {analytics['new_viewers']} · были показы ранее в этом периоде ≈ {analytics['returning_viewers']}.")
    if comparable:
        text.append("Изменения рассчитаны к предыдущим 7 дням.")
    if days:
        mean = analytics["average"]
        text.append(f"В среднем за день показа ({days} дн.): "
                    f"{decimal(mean['views'] / days)} показа и {decimal(mean['clicks'] / days)} перехода.")
    if estimate := analytics["estimate"]:
        text.append(f"Ориентир на ближайшие 7 дней: ≈ {estimate['views']} показов и {estimate['clicks']} переходов. "
                    f"В расчёте {analytics['estimated_orders']} из {analytics['active_orders']} активных кампаний.")
    elif analytics["active_orders"]:
        text.append("Ориентир появится после трёх полных дней показа.")
    return text


def date_at(stamp):
    return datetime.fromtimestamp(stamp, promo_banners.PROMO_ZONE).strftime("%d.%m.%Y %H:%M")


class TelegramError(RuntimeError):
    def __init__(self, status, description=""):
        super().__init__(f"Telegram HTTP {status}")
        self.status = status
        self.description = description


class Telegram:
    def __init__(self, client, token):
        if not re.fullmatch(r"[0-9]+:[A-Za-z0-9_-]+", token):
            raise ValueError("Invalid Timora Ads token")
        self.client = client
        self.api = "https://api.telegram.org/bot" + token + "/"
        self.files = "https://api.telegram.org/file/bot" + token + "/"

    async def call(self, method, data=None, *, file=None, timeout=15):
        if file:
            response = await self.client.post(self.api + method, data=data, files=file, timeout=timeout)
        else:
            response = await self.client.post(self.api + method, json=data, timeout=timeout)
        if not response.is_success:
            try:
                description = str(response.json().get("description") or "")
            except ValueError:
                description = ""
            raise TelegramError(response.status_code, description)
        body = response.json()
        if not body.get("ok"):
            raise TelegramError(body.get("error_code", 500), body.get("description", ""))
        return body["result"]

    async def send(self, chat, text, rows=None):
        data = {"chat_id": chat, "text": text, "link_preview_options": {"is_disabled": True}}
        if rows:
            data["reply_markup"] = {"inline_keyboard": rows}
        return await self.call("sendMessage", data)

    async def photo(self, chat, data, caption, rows=None):
        payload = {"chat_id": str(chat), "caption": caption}
        if rows:
            payload["reply_markup"] = json.dumps({"inline_keyboard": rows})
        return await self.call("sendPhoto", payload, file={"photo": ("banner.jpg", data, "image/jpeg")})

    async def image(self, media):
        limit = promo_banners.MAX_SOURCE_BYTES
        if media.get("file_size", 0) > limit:
            raise OrderError("Картинка должна весить до 12 МБ.")
        remote = await self.call("getFile", {"file_id": media["file_id"]})
        path = remote.get("file_path", "")
        if not re.fullmatch(r"(?:[a-zA-Z0-9_-]+/)+[a-zA-Z0-9_.-]+", path):
            raise OrderError("Telegram не вернул файл изображения. Пришлите его снова.")
        data = bytearray()
        async with self.client.stream("GET", self.files + path, timeout=25) as response:
            if not response.is_success:
                raise TelegramError(response.status_code)
            async for chunk in response.aiter_bytes():
                if len(data) + len(chunk) > limit:
                    raise OrderError("Картинка должна весить до 12 МБ.")
                data.extend(chunk)
        return bytes(data)

    async def menu(self):
        await self.call("setMyCommands", {"commands": [
            {"command": "start", "description": "Главное меню Timora Ads"},
            {"command": "order", "description": "Разместить рекламу"},
            {"command": "cabinet", "description": "Личный кабинет рекламодателя"},
            {"command": "campaigns", "description": "Кампании и статистика"},
            {"command": "audience", "description": "Аудитория и прогноз роста Timora"},
            {"command": "docs", "description": "Документы и поддержка"},
            {"command": "paysupport", "description": "Помощь с оплатой и возвратом"},
            {"command": "cancel", "description": "Удалить черновик"},
        ]})

    async def brand(self):
        await self.call("setMyName", {"name": "Timora Ads"})
        await self.call("setMyShortDescription", {"short_description": "Размещение рекламы в Timora и отчёты по кампаниям."})
        await self.call("setMyDescription", {
            "description": "Выберите вузы и площадки показа, загрузите баннеры и следите за показами и переходами в Timora Ads."
        })
        await self.menu()
        await self.call("setMyProfilePhoto", {
            "photo": json.dumps({"type": "static", "photo": "attach://avatar"})
        }, file={"avatar": ("avatar.jpg", (ASSETS / "avatar.jpg").read_bytes(), "image/jpeg")})


class AdsBot:
    def __init__(self, telegram, orders, payments, admins, seller="", channel=DEFAULT_CHANNEL, publisher=None):
        self.telegram = telegram
        self.publisher = publisher or telegram
        self.orders = orders
        self.payments = payments
        self.admins = admins
        self.seller = seller
        self.channel = channel if re.fullmatch(r"@[A-Za-z0-9_]{5,32}", channel) else ""
        self.channel_access = (0.0, False)
        self.wallet = ads_wallet.Wallet(orders)
        self.institutions = list(orders.catalog)
        self.payment_lock = asyncio.Lock()

    def audience(self, order):
        return ", ".join(self.orders.catalog.get(part, part) for part in order["audience"].split(",") if part) or "Все вузы"

    @staticmethod
    def platforms_label(record):
        return ", ".join(PLATFORMS.get(key, key) for key in promo_banners.platform_targets(record)) or "Все площадки"

    def summary(self, order):
        kind = order["format"]
        if kind == "channel":
            product = f"Пост в канале {self.channel} · {order['total']} ⭐"
            scope = ""
        elif kind == "views":
            product = f"{count(order['view_limit'])} видимых показов · до {order['days']} дн. · {money(order['total'])}"
            scope = f"\nВузы: {self.audience(order)}"
        else:
            product = f"{order['quantity']} слот(а) · {order['days']} дн. · {money(order['total'])}"
            scope = f"\nВузы: {self.audience(order)}"
        if kind != "channel":
            chosen = self.platforms_label(order) if order["platforms_done"] else "Выбор ещё не подтверждён"
            scope += f"\nПлощадки: {chosen}"
        return f"Кампания {order['id']}\n{product}{scope}\nРекламодатель: {order['advertiser']}"

    async def notify(self, owner, text, rows=None):
        try:
            await self.telegram.send(owner, text, rows)
            return True
        except TelegramError as error:
            if error.status != 403:
                raise
            return False

    async def welcome(self, owner):
        free = await asyncio.to_thread(self.orders.available)
        tariff = await asyncio.to_thread(ads_pricing.current_tariff, self.orders.db_path)
        draft = await asyncio.to_thread(self.orders.draft, owner)
        caption = (f"Реклама для студентов в Timora\n\n"
                   "Арендуйте баннер, закажите пакет видимых показов или подготовьте пост в канале Timora. "
                   "Цены, материалы, оплата и статистика — в личном кабинете.\n\n"
                   f"Базовый тариф сейчас: {money(tariff.price(30))} за слот на 30 дней. "
                   f"Свободно {free} из {promo_banners.MAX_SLOTS} слотов.")
        rows = [
            [button("Продолжить черновик" if draft else "Создать кампанию", "new")],
            [button("Тарифы и что входит", "tariff"), button("Как проходит заказ", "guide")],
            [button("Личный кабинет", "cabinet")],
            [button("Документы и поддержка", "docs")],
        ]
        await self.telegram.photo(owner, (ASSETS / "welcome.jpg").read_bytes(), caption, rows)

    async def can_publish(self, *, fresh=False):
        if not self.channel:
            return False
        now = time.monotonic()
        expires, known = self.channel_access
        if not fresh and expires > now:
            return known
        try:
            me = await self.publisher.call("getMe", timeout=3)
            member = await self.publisher.call("getChatMember", {"chat_id": self.channel, "user_id": me["id"]}, timeout=3)
            can_post = member.get("status") == "administrator" and bool(member.get("can_post_messages"))
        except (TelegramError, httpx.HTTPError):
            can_post = False
        self.channel_access = (now + 90, can_post)
        return can_post

    async def open_order(self, owner, kind=None):
        existing = await asyncio.to_thread(self.orders.draft, owner)
        if existing:
            await self.show_draft(owner, existing)
            return
        if kind:
            await self.show_draft(owner, await asyncio.to_thread(self.orders.draft, owner, True, kind))
            return
        await self.telegram.send(owner, "Выберите формат кампании\n\n"
            "Аренда — баннер на 7, 30 или 90 дней.\n"
            "Пакет — один баннер до указанного числа видимых показов.\n"
            f"Пост — одна публикация в канале {self.channel or DEFAULT_CHANNEL}.", [
                [button("Аренда баннера", "format:rent")],
                [button("Пакет показов", "format:views")],
                [button("Пост в канале Timora", "format:channel")],
                [button("Материалы и условия", "guide"), button("Личный кабинет", "cabinet")],
            ])

    async def cabinet(self, owner):
        amount, _, _ = await asyncio.to_thread(self.wallet.summary, owner)
        views, clicks = await asyncio.to_thread(self.orders.totals, owner)
        draft = await asyncio.to_thread(self.orders.draft, owner)
        await self.telegram.send(owner, f"Личный кабинет Timora Ads\n\n"
            f"Рекламный баланс · {money(amount)}\n"
            f"Ваши кампании · {count(views)} показов · {count(clicks)} переходов · CTR {percentage(clicks, views)}", [
                [button("Продолжить черновик" if draft else "Создать кампанию", "new")],
                [button("Кампании", "list:0"), button("Баланс и платежи", "wallet")],
                [button("Аудитория и прогноз", "market"), button("Статистика рекламы", "metrics")],
                [button("Документы и поддержка", "docs")],
            ])

    async def wallet_page(self, owner):
        amount, operations, pending = await asyncio.to_thread(self.wallet.summary, owner)
        text = [f"Рекламный баланс · {money(amount)}", "",
                "С баланса можно оплатить аренду баннера и пакет показов. Публикация в канале оплачивается в Telegram Stars."]
        rows = []
        if self.payments:
            if pending:
                total = money(pending["total"])
                text.append(f"Ожидает оплаты счёт на {total}.")
                if pending["payment_url"]:
                    rows.append([link(f"Оплатить {total}", pending["payment_url"])])
                rows.append([button("Проверить пополнение", f"refreshwallet:{pending['id']}")])
            else:
                rows.append([button("Пополнить на " + money(kopecks), f"topup:{kopecks}")
                             for kopecks in ads_wallet.TOPUP_AMOUNTS[:2]])
                rows.append([button("Пополнить на " + money(kopecks), f"topup:{kopecks}")
                             for kopecks in ads_wallet.TOPUP_AMOUNTS[2:]])
        else:
            text.append("Онлайн-пополнение сейчас недоступно.")
        names = {"topup": "Пополнение", "campaign": "Кампания", "refund": "Возврат", "unused_views": "Возврат за оставшиеся показы"}
        if operations:
            text += ["", "Последние операции"]
            text += [f"{date_at(row['created_at'])} · {names[row['kind']]} · "
                     f"{'+' if row['amount'] > 0 else '−'}{money(abs(row['amount']))}" for row in operations]
        rows.append([button("Личный кабинет", "cabinet"), self.support_link()])
        await self.telegram.send(owner, "\n".join(text), rows)

    async def wallet_action(self, owner, action, value):
        if not self.payments:
            await self.wallet_page(owner)
            return
        async with self.payment_lock:
            if action == "topup":
                if not value.isdecimal() or int(value) not in ads_wallet.TOPUP_AMOUNTS:
                    raise OrderError("Выберите сумму пополнения.")
                row = await asyncio.to_thread(self.wallet.start, owner, int(value))
                if row["total"] == int(value):
                    await self.payments.refresh_topup(self.wallet, row, create=True)
            else:
                row = await asyncio.to_thread(self.wallet.get, value, owner)
                if not row:
                    raise OrderError("Пополнение не найдено.")
                await self.payments.refresh_topup(self.wallet, row, create=True)
        await self.wallet_page(owner)

    async def audience_menu(self, owner, order, page, message_id=None):
        last_page = max(0, (len(self.institutions) - 1) // PAGE_SIZE)
        page = min(page, last_page)
        order_id = order["id"]
        selected = set(filter(None, order["audience"].split(",")))
        rates = await asyncio.to_thread(ads_pricing.university_rates, self.orders.db_path)
        rows = [[button(("✓ " if item in selected else "") + self.orders.catalog[item]
                        + (f" +{rates[item]}%" if rates.get(item) else ""), f"toggle:{order_id}:{index}:{page}")]
                for index, item in enumerate(self.institutions)
                if page * PAGE_SIZE <= index < page * PAGE_SIZE + PAGE_SIZE]
        navigation = []
        if page > 0:
            navigation.append(button("‹ Назад", f"aud:{order_id}:{page - 1}"))
        if page < last_page:
            navigation.append(button("Далее ›", f"aud:{order_id}:{page + 1}"))
        if navigation:
            rows.append(navigation)
        rows.extend([[button(f"Продолжить · выбрано {len(selected)}", "target:" + order_id)],
                     [button("Все вузы", "all:" + order_id)]])
        views_package = order["format"] == "views"
        edit = button("Изменить пакет", f"editviews:{order_id}") if views_package else button("Изменить срок", f"editdays:{order_id}")
        rows.append([edit, button("Сохранить и выйти", "home")])
        step = "Шаг 2 из 5" if views_package else "Шаг 3 из 6"
        text = (f"{step} · Вузы\n\n"
                "Отметьте нужные вузы или выберите «Все вузы». При выборе нескольких вузов применяется наибольшая из указанных надбавок. "
                f"Выбрано {len(selected)}. Страница {page + 1} из {last_page + 1}.")
        if message_id:
            try:
                await self.telegram.call("editMessageText", {"chat_id": owner, "message_id": message_id, "text": text,
                                                             "reply_markup": {"inline_keyboard": rows}})
                return
            except TelegramError as error:
                if error.status != 400:
                    raise
        await self.telegram.send(owner, text, rows)

    async def platforms_menu(self, owner, order, message_id=None):
        order_id, revision = order["id"], order["revision"]
        selected = set(promo_banners.platform_targets(order))
        labels = promo_banners.PLATFORM_LABELS
        rows = [[button(("✓ " if item in selected else "") + label, f"plat:{order_id}:{revision}:{item}")]
                for item, label in labels.items()]
        rows += [[button("Все площадки", f"plat:{order_id}:{revision}:all"),
                  button("Снять выбор", f"plat:{order_id}:{revision}:clear")],
                 [button(f"Продолжить · выбрано {len(selected)}", f"plat:{order_id}:{revision}:save")],
                 [button("Изменить вузы", f"editaud:{order_id}"), button("Сохранить и выйти", "home")]]
        step = "Шаг 3 из 5" if order["format"] == "views" else "Шаг 4 из 6"
        text = (f"{step} · Площадки показа\n\n"
                "Отметьте, где показывать баннеры, или выберите «Все площадки». "
                "Выбор применяется ко всем баннерам кампании. "
                "Чем уже выбор, тем меньше людей смогут увидеть рекламу.")
        if message_id:
            try:
                await self.telegram.call("editMessageText", {"chat_id": owner, "message_id": message_id, "text": text,
                                                             "reply_markup": {"inline_keyboard": rows}})
                return
            except TelegramError as error:
                if error.status != 400:
                    raise
        await self.telegram.send(owner, text, rows)

    def support_link(self, order=None):
        if order:
            query = urlencode({"text": f"Здравствуйте! Хочу обсудить размещение в Timora Ads. Номер черновика {order['id']}."})
            return link("Обсудить кампанию с поддержкой", f"{SUPPORT}?{query}")
        return link("Спросить поддержку", SUPPORT)

    async def guide(self, owner):
        await self.telegram.send(owner, "Как разместить рекламу\n\n"
            "1. Выберите число слотов и срок — 7, 30 или 90 дней. Один слот — один баннер в ротации главного экрана.\n"
            "2. Выберите вузы и площадки: Telegram Mini App, ВКонтакте Mini App, iOS и iPadOS, Android.\n"
            "3. Загрузите JPG или PNG размером 1200 × 600 и добавьте ссылку. Для нескольких слотов можно скопировать баннер.\n"
            "4. Проверьте сумму, материалы и имя рекламодателя. Черновик можно закрыть и продолжить позже.\n"
            "5. Когда доступна оплата, бот бронирует слоты на 30 минут. После оплаты кампания проходит проверку. "
            "Показы начинаются после одобрения. При отклонении оформляется полный возврат.\n"
            "Пакет показов: нужен один баннер и ссылка. Считаются видимые показы. Если за 30 дней показов меньше пакета, "
            "остаток возвращается на рекламный баланс.\n"
            "Пост в канале: картинка 1200 × 600, ссылка и текст 10–650 символов. Оплата — в Telegram Stars.\n"
            "Ход кампании и статистика доступны в личном кабинете.", [
                [button("Начать или продолжить", "new")],
                [link("Посмотреть формат", PLACEMENT), self.support_link()],
            ])

    async def quantity_menu(self, owner, order):
        order_id = order["id"]
        free = await asyncio.to_thread(self.orders.available)
        if not free:
            await self.telegram.send(owner, "Сейчас все слоты заняты. Черновик можно продолжить, когда освободится место.", [
                [button("Проверить свободные слоты", f"editqty:{order_id}")], [self.support_link(order)], [button("В меню", "home")]
            ])
            return
        slots = await asyncio.to_thread(self.orders.creatives, order_id, owner)
        minimum = max(1, len(slots))
        options = [button(f"{number} сл." + (" ✓" if number == order["quantity"] else ""), f"qty:{order_id}:{number}")
                   for number in range(minimum, free + 1)]
        rows = [options[index:index + 5] for index in range(0, len(options), 5)]
        if slots:
            rows.append([button("Посмотреть и убрать лишние баннеры", f"preview:{order_id}:1")])
        rows.append([button("Сохранить и выйти", "home")])
        await self.telegram.send(owner, "Шаг 1 из 6 · Количество слотов\n\n"
            f"Свободно {free} из {promo_banners.MAX_SLOTS}. Для первой кампании можно начать с одного слота. "
            "Несколько слотов позволяют показать разные баннеры или повторить один.", rows)

    async def duration_menu(self, owner, order):
        order_id = order["id"]
        prices = await asyncio.to_thread(lambda: {
            days: ads_pricing.quote(self.orders.db_path, {**order, "days": days})[0] for days in ads_pricing.BASE_PRICES
        })
        rows = [[button(f"{days} дн. · {money(price)}" +
                        (" ✓" if days == order["days"] else ""), f"days:{order_id}:{days}")]
                for days, price in prices.items()]
        rows += [[button("Изменить число слотов", f"editqty:{order_id}")], [button("Сохранить и выйти", "home")]]
        await self.telegram.send(owner, "Шаг 2 из 6 · Срок размещения\n\n"
            f"Количество слотов: {order['quantity']}. На кнопках указана сумма за все слоты. Итог зависит от выбранных вузов. "
            "Срок отсчитывается с начала показов после модерации.", rows)

    async def views_menu(self, owner, order):
        rows = [[button(f"{count(limit)} показов · базово {money(price)}", f"views:{order['id']}:{limit}")]
                for limit, price in ads_pricing.VIEWS_PRICES.items()]
        rows += [[button("Материалы и условия", "guide")], [button("Сохранить и выйти", "home")]]
        await self.telegram.send(owner, "Шаг 1 из 5 · Пакет видимых показов\n\n"
            "Понадобятся один баннер JPG/PNG 1200 × 600 и ссылка. Срок доставки — до 30 дней. "
            "За недоставленные показы средства вернутся на рекламный баланс.", rows)

    async def show_draft(self, owner, order):
        order_id = order["id"]
        exit_row = [button("Сохранить и выйти", "home")]
        kind = order["format"]
        if field := order["edit_field"]:
            instructions = {
                "image": f"Пришлите новую картинку для баннера {order['edit_slot']}. Лучше 1200 × 600 px.",
                "link": f"Отправьте новую ссылку для баннера {order['edit_slot']}.",
                "advertiser": "Отправьте новое имя рекламодателя или название организации.",
                "post": "Отправьте новую версию текста поста (10–650 символов).",
            }
            await self.telegram.send(owner, instructions[field], [[button("Отменить изменение", f"stopedit:{order_id}")], exit_row])
            return
        if kind == "views" and not order["view_limit"]:
            await self.views_menu(owner, order)
            return
        if not order["quantity"]:
            await self.quantity_menu(owner, order)
            return
        if not order["days"]:
            await self.duration_menu(owner, order)
            return
        if not order["audience_done"]:
            await self.audience_menu(owner, order, 0)
            return
        if not order["platforms_done"]:
            await self.platforms_menu(owner, order)
            return
        slots = await asyncio.to_thread(self.orders.creatives, order_id, owner)
        platforms_row = [[button("Изменить площадки", f"editplat:{order_id}")]] if kind != "channel" else []
        material_step = {"rent": "Шаг 5 из 6 · ", "views": "Шаг 4 из 5 · ", "channel": ""}[kind]
        settings = ([button("Изменить слоты", f"editqty:{order_id}"), button("Изменить вузы", f"editaud:{order_id}")]
                    if kind == "rent" else [button("Изменить вузы", f"editaud:{order_id}")] if kind == "views" else [])
        footer = ([settings] if settings else []) + platforms_row + [exit_row]
        if slots and not slots[-1]["link"]:
            await self.telegram.send(owner, f"{material_step}Ссылка для баннера {len(slots)} из {order['quantity']}\n\n"
                "Пришлите ссылку на сайт, канал или сообщество. Лучше вести сразу на страницу предложения.", [
                    [button("Посмотреть баннер", f"preview:{order_id}:{len(slots)}")], *footer
                ])
        elif len(slots) < order["quantity"]:
            rows = ([[button("Повторить предыдущий баннер и ссылку", f"copy:{order_id}:{order['revision']}")]] if slots else [])
            rows += [[link("Как выглядит размещение", PLACEMENT)], *footer]
            await self.telegram.send(owner, f"{material_step}Баннер {len(slots) + 1} из {order['quantity']}\n\n"
                f"Пришлите JPG или PNG до 12 МБ. Рекомендуемый размер — {promo_banners.size_hint('main')}. "
                "Разместите самое важное ближе к центру. Для заказа достаточно одной версии картинки на слот.", rows)
        elif kind == "channel" and not order["post_text"]:
            await self.telegram.send(owner, "Текст публикации\n\n"
                "Пришлите готовый текст от 10 до 650 символов. Ссылку и пометку о рекламе бот добавит при публикации.",
                [[button("Предпросмотр баннера", f"preview:{order_id}:1")], exit_row])
        elif not order["advertiser"]:
            advertiser_step = {"rent": "Шаг 6 из 6 · ", "views": "Шаг 5 из 5 · ", "channel": ""}[kind]
            await self.telegram.send(owner, f"{advertiser_step}Рекламодатель\n\n"
                "Напишите имя или название организации. Эти сведения используются при маркировке рекламы.", [
                    [button("Предпросмотр баннеров", f"preview:{order_id}:1")], *footer
                ])
        else:
            total, university = await asyncio.to_thread(ads_pricing.quote, self.orders.db_path, order)
            order = {**order, "total": total}
            details = [button("Рекламодатель", f"editname:{order_id}")]
            if kind == "channel":
                details.insert(0, button("Изменить текст", f"editpost:{order_id}"))
            if kind == "rent":
                settings.append(button("Изменить срок", f"editdays:{order_id}"))
            elif kind == "views":
                settings.append(button("Изменить пакет", f"editviews:{order_id}"))
            rows = [[button("Посмотреть материалы", f"preview:{order_id}:1")]]
            if settings:
                rows.append(settings)
            rows += platforms_row
            rows.extend([details, [link("Условия заказа", ADS_TERMS), self.support_link(order)],
                         [*exit_row, button("Удалить", f"discardask:{order_id}")]])
            suffix = f"{order_id}:{total}:{order['revision']}"
            if kind == "channel":
                if self.seller and await self.can_publish():
                    rows.insert(0, [button(f"Счёт в Telegram Stars · {total} ⭐", f"stars:{suffix}")])
                    status = "После оплаты пост поступит на модерацию. Затем в кабинете появится ссылка на публикацию."
                else:
                    status = "Черновик поста сохранён. Онлайн-оплата публикаций пока недоступна. Можно обсудить заказ с поддержкой."
            else:
                balance, _, _ = await asyncio.to_thread(self.wallet.summary, owner)
                if balance >= total:
                    rows.insert(0, [button(f"Оплатить с баланса · {money(total)}", f"walletpay:{suffix}")])
                elif self.payments:
                    rows.insert(0, [button("Пополнить рекламный баланс", "wallet")])
                if self.payments and kind == "rent":
                    rows.insert(0, [button(f"Оплатить картой · {money(total)}", f"buy:{suffix}")])
                status = f"Баланс: {money(balance)}. " + (
                    "После оплаты кампания поступит на модерацию."
                    if balance >= total or self.payments else "Черновик сохранён. Онлайн-пополнение пока недоступно."
                )
            factor = f"\nНадбавка за выбранные вузы: +{university} % к базовой цене." if university else ""
            seller = f"\nИсполнитель: {self.seller}" if self.seller else ""
            await self.telegram.send(owner, "Проверьте кампанию\n\n" + self.summary(order) + factor + seller + "\n\n" + status, rows)

    async def preview(self, owner, order, position):
        order_id = order["id"]
        creative = await asyncio.to_thread(self.orders.creative_preview, order_id, owner, position)
        size = creative["amount"]
        rows = [[button("Заменить картинку", f"editimage:{order_id}:{position}"),
                 button("Изменить ссылку", f"editlink:{order_id}:{position}")]]
        navigation = [button(label, f"preview:{order_id}:{next_position}") for label, next_position in
                      (("‹ Предыдущий", position - 1), ("Следующий ›", position + 1)) if 1 <= next_position <= size]
        if navigation:
            rows.append(navigation)
        if position == size:
            rows.append([button("Убрать баннер", f"removeask:{order_id}:{position}")])
        if order["format"] != "channel":
            rows.append([button("Изменить площадки", f"editplat:{order_id}")])
        rows.append([button("К черновику", f"draft:{order_id}")])
        platform_note = ""
        if order["format"] != "channel":
            when = self.platforms_label(order) if order["platforms_done"] else "Выбор ещё не подтверждён"
            platform_note = f"\nПлощадки: {when}"
        post = f"\n\n{order['post_text'][:500]}" if order["format"] == "channel" and order["post_text"] else ""
        await self.telegram.photo(owner, creative["jpeg"], f"Предпросмотр · баннер {position} из {size}\n"
            "Ссылка: " + (creative["link"] if creative["link"] else "ещё не добавлена")[:340] + post + platform_note +
            "\nМаркировка будет добавлена при публикации.", rows)

    async def documents(self, owner):
        await self.telegram.send(owner, "Документы и поддержка Timora Ads\n\n"
                                 "По вопросам кампаний, оплаты и возврата напишите в Telegram или на почту "
                                 + SUPPORT_EMAIL + ".", [
            [link("Политика конфиденциальности", PRIVACY)],
            [link("Пользовательское соглашение", TERMS)],
            [link("Условия размещения и оплаты", ADS_TERMS)],
            [link("Поддержка в Telegram", SUPPORT), link("Другие контакты", SUPPORT_PAGE)],
        ])

    async def tariff(self, owner):
        tariff = await asyncio.to_thread(ads_pricing.current_tariff, self.orders.db_path)
        lines = ["Текущая стоимость одного слота"]
        lines += [f"{days} дн. — {money(tariff.price(days))}" for days in ads_pricing.BASE_PRICES]
        lines += [
            "",
            f"Надбавка за аудиторию: +{tariff.audience_percent} %. "
            f"Расчётное число активных пользователей — {tariff.audience}.",
            f"Новогодняя надбавка: +{tariff.season_percent} % сейчас. "
            "С 20 декабря по 10 января включительно действует +10 %.",
            "Бот берёт меньшую аудиторию из двух последних полных семидневных периодов.",
            "Надбавки по аудитории: " + ", ".join(
                f"от {threshold} — +{percent} %" for threshold, percent in ads_pricing.AUDIENCE_STEPS
            ) + ".",
            "Цена фиксируется на 30 минут после перехода к оплате.",
        ]
        lines += ["", "В стоимость входит один баннер на выбранный срок, выбор вузов и площадок, отчёт по показам, переходам и охвату."]
        await self.telegram.send(owner, "\n".join(lines), [
            [button("Создать или продолжить кампанию", "new")], [button("Как проходит заказ", "guide")],
        ])

    async def list_campaigns(self, owner, page):
        campaigns = await asyncio.to_thread(self.orders.list_campaigns, owner, page)
        draft = await asyncio.to_thread(self.orders.draft, owner)
        rows = [[button(f"{date_at(row['created_at'])[:5]} · {self.status(row)} · {row['quantity']} сл.", "order:" + row["id"])]
                for row in campaigns[:8]]
        navigation = ([button("‹ Назад", f"list:{page - 1}")] if page else []) + (
            [button("Далее ›", f"list:{page + 1}")] if len(campaigns) > 8 else []
        )
        if navigation:
            rows.append(navigation)
        rows.append([button("Продолжить черновик" if draft else "Создать кампанию", "new")])
        views, clicks = await asyncio.to_thread(self.orders.totals, owner)
        text = (f"Личный кабинет · Кампании\nВсего показов: {views} · переходов: {clicks}"
                if campaigns or page else "Здесь появятся ваши рекламные кампании.")
        rows.insert(0, [button("Статистика рекламы", "metrics"), button("Личный кабинет", "cabinet")])
        await self.telegram.send(owner, text, rows)

    async def metrics(self, owner):
        data = await asyncio.to_thread(ads_metrics.campaign_metrics, self.orders.db_path, owner)
        views, clicks = await asyncio.to_thread(self.orders.totals, owner)
        lines = ["Общая статистика ваших кампаний", f"Показы: {views} · Переходы: {clicks} · CTR {percentage(clicks, views)}",
                 "", *metrics_lines(data)]
        await self.telegram.send(owner, "\n".join(lines), [[button("Личный кабинет", "cabinet")]])

    async def market(self, owner):
        data = await asyncio.to_thread(ads_metrics.market_metrics, self.orders.db_path)
        lines = ["Аудитория Timora"]
        if data["usage_available"]:
            week = data["audience_7"]
            last = data["weekly_audience"][-1]
            lines += [f"Активная аудитория за 7 дней ({last['start']:%d.%m}–{last['end']:%d.%m}) ≈ {week}",
                      f"За 30 дней ≈ {data['audience_30']}"]
            if data["days_recorded_30"] < 30:
                lines.append(f"Покрытие статистики: {last['days_recorded']} из 7 и {data['days_recorded_30']} из 30 дней.")
            if data["average_dau"] is not None:
                lines.append(f"В среднем в день ≈ {decimal(data['average_dau'])}")
            if averages := data["weekend_averages"]:
                lines.append(f"Средняя дневная аудитория: будни ≈ {decimal(averages['workday'])} · суббота ≈ "
                             f"{decimal(averages['saturday'])} · воскресенье ≈ {decimal(averages['sunday'])}.")
            if data["comparable"]:
                delta = usage_stats.format_change(week, data["previous_7"], " чел.")
                lines += [f"Фактическое изменение к предыдущим 7 дням: {delta} · было {data['previous_7']}",
                          f"Активны в обе недели: ≈ {data['returning']} · только в последнюю: ≈ {data['entered']} "
                          f"· только в предыдущую: ≈ {data['left']}."]
            else:
                lines.append("Сравнение недель появится, когда будут данные за все 14 завершённых дней.")
            lines.append("Связанные устройства учитываются вместе. Отдельные гостевые устройства могут принадлежать одному человеку.")
        if data["slots"]:
            lines += ["", "Центральная реклама за последние 7 полных дней",
                      f"На слот за день с измеренными показами: в среднем {decimal(data['average_views'])} показа и {decimal(data['average_clicks'])} перехода.",
                      f"Общий CTR: {percentage(data['clicks'], data['views'])} · Слотов с данными: {data['slots']}"]
        if not data["usage_available"] and not data["slots"]:
            lines.append("Данные пока собираются.")
        await self.telegram.send(owner, "\n".join(lines), [
            [button("График аудитории", "chart"), button("Прогноз роста", "forecast")],
            [button("Создать кампанию", "new"), button("Личный кабинет", "cabinet")],
        ])

    async def audience_graph(self, owner):
        data = await asyncio.to_thread(ads_metrics.market_metrics, self.orders.db_path)
        weeks = data["weekly_audience"]
        if not any(week["days_recorded"] == 7 for week in weeks):
            await self.market(owner)
            return
        chart = await asyncio.to_thread(ads_charts.audience_chart, weeks, self.orders.font_path)
        await self.telegram.photo(owner, chart,
            "Активная аудитория за четыре семидневных периода по Новосибирску. "
            "Одна учётная запись учитывается один раз за период.", [
                [button("К прогнозу", "forecast"), button("Личный кабинет", "cabinet")],
            ])

    async def forecast(self, owner):
        data = await asyncio.to_thread(ads_metrics.market_metrics, self.orders.db_path)
        lines = ["Динамика аудитории и прогноз Timora", "Активная аудитория за каждую полную неделю по Новосибирску"]
        for week in data["weekly_audience"]:
            coverage = week["days_recorded"]
            label = f"≈ {week['people']}" if coverage else "нет данных"
            if 0 < coverage < 7:
                label += f" · данные за {coverage} из 7 дней"
            lines.append(f"{week['start']:%d.%m}–{week['end']:%d.%m} · {label}")
        current = data["audience_7"]
        if data["comparable"]:
            delta = usage_stats.format_change(current, data["previous_7"], " чел.")
            lines.append(f"Фактическое изменение к предыдущей неделе: {delta}.")
        lines.append("")
        projections = data["growth_projection"]
        if projections:
            lines.append("Прогноз относительно последней завершённой недели")
            for days, (low, center, high) in projections.items():
                delta = usage_stats.format_change(center, current, " чел.")
                lines.append(f"Через {days} дн. ≈ {center} · ожидаемое изменение {delta} · диапазон {low}–{high}.")
            if weekend := usage_stats.weekend_forecast_text(data):
                lines.append(weekend + ". Прогноз на каждый день учитывает его обычную долю в недельной аудитории.")
            lines.append("Недельные периоды включают по пять будней и два выходных. Диапазон использует "
                         "минимальное и максимальное наблюдавшиеся недельные изменения за четыре недели. "
                         "Сессия, праздники и новые вузы могут повлиять на результат.")
        else:
            lines.append("Для прогноза нужны четыре полные недели с данными и аудиторией от 20 человек в каждой.")
        await self.telegram.send(owner, "\n".join(lines), [[button("Аудитория Timora", "market")]])

    @staticmethod
    def status(order, slots=None):
        now = time.time()
        state = order["state"]
        if state == "active" and (order["expires_at"] <= now or slots is not None and not any(s["running"] for s in slots)):
            return "Показы завершены"
        if state == "checkout" and order["hold_until"] <= now:
            return STATUSES["expired"]
        return STATUSES[state]

    async def campaign_graph(self, owner, order_id):
        order = await asyncio.to_thread(self.orders.get, order_id, owner)
        if not order["started_at"] or order["format"] == "channel":
            await self.campaign(owner, order_id)
            return
        days = await asyncio.to_thread(ads_metrics.campaign_chart_data, self.orders.db_path, order, owner)
        picture = await asyncio.to_thread(ads_charts.campaign_chart, days, self.orders.font_path)
        await self.telegram.photo(owner, picture, "Показы и переходы по кампании за последние семь завершённых дней "
            "с момента публикации, по Новосибирску.", [[button("К отчёту", f"order:{order_id}"), button("Личный кабинет", "cabinet")]])

    async def campaign(self, owner, order_id):
        order, slots, platforms = await asyncio.to_thread(self.orders.report, order_id, owner)
        views = sum(s["views"] for s in slots)
        clicks = sum(s["clicks"] for s in slots)
        ratio = (f"{100 * clicks / views:.2f}%" if views else "—").replace(".", ",")
        text = [self.summary(order), self.status(order, slots)]
        if order["format"] == "channel":
            if order["channel_message"]:
                text.append(f"Публикация: https://t.me/{order['channel_slug'].lstrip('@')}/{order['channel_message']}")
                text.append("Показы и реакции поста доступны в Telegram по ссылке на публикацию.")
        elif order["started_at"]:
            text.extend([
                f"Период (Новосибирск): {date_at(order['started_at'])} — {date_at(order['expires_at'])}",
                f"Показы: {views} · Переходы: {clicks} · CTR: {ratio}",
                f"Подтверждённые видимые показы: {sum(p['visible'] for p in platforms)}",
            ])
            data = await asyncio.to_thread(ads_metrics.campaign_metrics, self.orders.db_path, owner, order_id)
            text += metrics_lines(data)
            for slot in slots:
                effective = (f" · {self.platforms_label(slot)}" if slot["platforms"] is not None
                             and slot["platforms"] != order["platforms"] else "")
                text.append(f"Слот {slot['position']}: {slot['views']} показов, {slot['clicks']} переходов{effective}")
            if platforms:
                text.append("По площадкам · показы / переходы / уникальные зрители")
                text += [f"{PLATFORMS.get(p['platform'], p['platform'])}: {p['views']} / {p['clicks']} / {p['viewers']}"
                         for p in platforms]
        if order["format"] == "views" and order["started_at"]:
            delivered = sum(slot["billable_views"] for slot in slots)
            limit = order["view_limit"]
            filled = min(10, delivered * 10 // limit) if limit else 0
            text.append(f"{'■' * filled}{'□' * (10 - filled)} · {delivered} из {limit} видимых показов")
            if order["state"] == "completed" and delivered < limit:
                text.append(f"На баланс возвращено {money(order['total'] * (limit - delivered) // limit)} за оставшиеся показы.")
        if order["reject_reason"]:
            text.append(order["reject_reason"])
        rows = []
        if order["state"] in ("checkout", "capturing") and self.payments:
            if order["state"] == "checkout" and order["hold_until"] > time.time():
                if order["payment_url"]:
                    rows.append([link("Оплатить", order["payment_url"])])
                else:
                    rows.append([button("Получить ссылку на оплату", f"buy:{order_id}")])
                text.append(f"Бронь до {date_at(order['hold_until'])} по Новосибирску.")
            rows.append([button("Проверить оплату", f"check:{order_id}")])
        else:
            rows.append([button("Обновить статистику", f"order:{order_id}")])
        if order["started_at"] and order["format"] != "channel":
            rows.insert(0, [button("График показов и переходов", f"chartorder:{order_id}")])
        rows.append([button("Личный кабинет", "cabinet"), link("Поддержка", SUPPORT)])
        await self.telegram.send(owner, "\n".join(text), rows)

    async def buy(self, owner, order_id, quoted, revision):
        async with self.payment_lock:
            order = await asyncio.to_thread(self.orders.get, order_id, owner)
            if order["state"] == "draft" and (not self.payments or not quoted.isdecimal() or not revision.isdecimal()):
                await self.show_draft(owner, order)
                return
            booked = order["state"] == "checkout" and order["hold_until"] > time.time()
            if self.payments and (order["state"] == "draft" or booked):
                try:
                    order = await asyncio.to_thread(self.orders.reserve, order_id, owner,
                                                   expected_total=int(quoted) if quoted.isdecimal() else None,
                                                   expected_revision=int(revision) if revision.isdecimal() else None)
                except PriceChanged as error:
                    await self.telegram.send(owner, str(error))
                    await self.show_draft(owner, order)
                    return
                await self.payments.checkout(self.orders, order)
        await self.campaign(owner, order_id)

    async def pay_wallet(self, owner, order_id, total, revision):
        try:
            order = await asyncio.to_thread(self.orders.pay_balance, order_id, owner, total, revision)
        except PriceChanged as error:
            await self.telegram.send(owner, str(error))
            await self.show_draft(owner, await asyncio.to_thread(self.orders.get, order_id, owner))
            return
        await self.campaign(owner, order["id"])

    async def send_stars_invoice(self, owner, order_id, total, revision):
        if not self.seller:
            raise OrderError("Онлайн-оплата публикаций пока недоступна.")
        if not await self.can_publish():
            raise OrderError("Канал пока недоступен для размещения. Черновик сохранён.")
        try:
            total = await asyncio.to_thread(self.orders.prepare_stars, order_id, owner, total, revision)
        except PriceChanged as error:
            await self.telegram.send(owner, str(error))
            await self.show_draft(owner, await asyncio.to_thread(self.orders.get, order_id, owner))
            return
        await self.telegram.call("sendInvoice", {
            "chat_id": owner, "title": "Рекламный пост Timora",
            "description": f"Одна публикация в канале {self.channel} после модерации.",
            "payload": f"post:{order_id}:{revision}", "start_parameter": f"post_{order_id}", "currency": "XTR",
            "prices": [{"label": "Пост в канале Timora", "amount": total}],
        })

    async def precheckout(self, query):
        payment = {"pre_checkout_query_id": query["id"], "ok": False}
        match = re.fullmatch(r"post:([0-9a-f]{20}):([0-9]+)", query.get("invoice_payload", ""))
        try:
            if not match or not self.seller or query.get("currency") != "XTR" or not await self.can_publish():
                raise OrderError("Счёт устарел или размещение в канале временно недоступно.")
            await asyncio.to_thread(self.orders.approve_stars_checkout, match[1], query["from"]["id"],
                                    query["total_amount"], int(match[2]), query["id"])
            payment["ok"] = True
        except OrderError as error:
            payment["error_message"] = str(error)
        await self.telegram.call("answerPreCheckoutQuery", payment)

    async def stars_receipt(self, owner, receipt):
        charge = receipt.get("telegram_payment_charge_id")
        if not charge or receipt.get("currency") != "XTR":
            return
        match = re.fullmatch(r"post:([0-9a-f]{20}):([0-9]+)", receipt.get("invoice_payload", ""))
        try:
            if not match:
                raise OrderError("Неизвестный счёт.")
            order = await asyncio.to_thread(self.orders.stars_paid, match[1], owner, receipt["total_amount"], int(match[2]), charge)
        except OrderError:
            await asyncio.to_thread(self.orders.queue_extra_star_refund, owner, charge)
            await self.notify(owner, "Счёт устарел. Возврат Telegram Stars поставлен в очередь.", [[self.support_link()]])
            return
        if order:
            await self.notify(owner, "Оплата Telegram Stars подтверждена. Пост в очереди на модерацию.",
                              [[button("Открыть кампанию", f"order:{order['id']}")]])

    async def publish_post(self, order_id, moderator, erid):
        if not await self.can_publish(fresh=True):
            raise OrderError("У бота нет права публиковать сообщения в основном канале Timora.")
        order, image, url = await asyncio.to_thread(self.orders.begin_post, order_id, moderator, erid, self.channel)
        caption = f"Реклама · {order['advertiser']}\n\n{order['post_text']}\n\nerid: {erid}"
        try:
            posted = await self.publisher.photo(self.channel, image, caption, [[link("Подробнее", url)]])
        except TelegramError as error:
            if 400 <= error.status < 500:
                await asyncio.to_thread(self.orders.failed_post, order_id)
                raise OrderError("Telegram отклонил публикацию. Проверьте права бота и параметры поста.") from error
            raise OrderError("Telegram не подтвердил публикацию. Проверьте канал перед повторной отправкой.") from error
        except httpx.HTTPError as error:
            raise OrderError("Telegram не подтвердил публикацию. Проверьте канал перед повторной отправкой.") from error
        return await asyncio.to_thread(self.orders.finish_post, order_id, posted["message_id"])

    async def callback(self, owner, value, message_id):
        action, *args = value.split(":")
        pages = {"home": self.welcome, "guide": self.guide, "tariff": self.tariff, "docs": self.documents,
                 "forecast": self.forecast, "market": self.market, "metrics": self.metrics,
                 "cabinet": self.cabinet, "wallet": self.wallet_page, "chart": self.audience_graph}
        if action in pages and not args:
            await pages[action](owner)
            return
        if action == "new" and not args:
            await self.open_order(owner)
            return
        if action == "format" and len(args) == 1 and args[0] in ("rent", "views", "channel"):
            await self.open_order(owner, args[0])
            return
        if action in ("topup", "refreshwallet") and len(args) == 1:
            await self.wallet_action(owner, action, args[0])
            return
        if action == "list" and len(args) == 1 and args[0].isdigit():
            await self.list_campaigns(owner, min(int(args[0]), 1000))
            return
        if not args or not re.fullmatch(r"[0-9a-f]{20}", args[0]):
            return
        order_id, *params = args
        if action == "chartorder" and not params:
            await self.campaign_graph(owner, order_id)
            return
        if action == "buy" and len(params) <= 2:
            quoted, revision = (params + ["", ""])[:2]
            await self.buy(owner, order_id, quoted, revision)
            return
        if action in ("walletpay", "stars") and len(params) == 2 and all(value.isdecimal() for value in params):
            method = self.pay_wallet if action == "walletpay" else self.send_stars_invoice
            await method(owner, order_id, int(params[0]), int(params[1]))
            return
        order = await asyncio.to_thread(self.orders.get, order_id, owner)
        if order["state"] != "draft":
            if action == "check" and not params and self.payments and order["state"] in ("checkout", "capturing"):
                async with self.payment_lock:
                    await self.payments.refresh(self.orders, await asyncio.to_thread(self.orders.get, order_id, owner))
            await self.campaign(owner, order_id)
            return
        await self.draft_callback(owner, order, action, params, message_id)

    async def draft_callback(self, owner, order, action, params, message_id):
        order_id = order["id"]
        confirmation = [[button("К черновику", f"draft:{order_id}")]]
        menus = {"editqty": self.quantity_menu, "editdays": self.duration_menu, "editviews": self.views_menu}
        if action in menus and not params:
            await menus[action](owner, order)
            return
        if action == "preview" and len(params) == 1 and params[0].isdigit():
            await self.preview(owner, order, int(params[0]))
            return
        if action in ("aud", "toggle") and not order["audience_done"]:
            if action == "toggle" and len(params) == 2 and all(value.isdigit() for value in params):
                index = int(params[0])
                if index >= len(self.institutions):
                    return
                await asyncio.to_thread(self.orders.toggle_target, order_id, owner, self.institutions[index])
                order = await asyncio.to_thread(self.orders.get, order_id, owner)
            elif action != "aud" or len(params) != 1 or not params[0].isdigit():
                return
            await self.audience_menu(owner, order, int(params[-1]), message_id)
            return
        if action == "plat" and len(params) == 2 and params[0].isdecimal():
            order = await asyncio.to_thread(self.orders.choose_platforms, order_id, owner, params[1], int(params[0]))
            if order["platforms_done"]:
                await self.show_draft(owner, order)
            else:
                await self.platforms_menu(owner, order, message_id)
            return
        if action == "discardask" and not params:
            await self.telegram.send(owner, "Удалить черновик вместе с загруженными баннерами?",
                                     [[button("Удалить черновик", f"discard:{order_id}:{order['revision']}")], *confirmation])
            return
        if action == "discard" and params == [str(order["revision"])]:
            await asyncio.to_thread(self.orders.discard, order_id, owner)
            await self.telegram.send(owner, "Черновик удалён.", [[button("Создать кампанию", "new")]])
            return
        if action == "removeask" and len(params) == 1 and params[0].isdigit():
            await self.telegram.send(owner, f"Убрать баннер {int(params[0])} из черновика?",
                [[button("Убрать баннер", f"remove:{order_id}:{params[0]}:{order['revision']}")], *confirmation])
            return
        if action in ("qty", "days", "views") and len(params) == 1 and params[0].isdigit():
            method = {"qty": self.orders.choose_quantity, "days": self.orders.choose_days, "views": self.orders.choose_views}[action]
            await asyncio.to_thread(method, order_id, owner, int(params[0]))
        elif action in ("all", "target") and not params:
            await asyncio.to_thread(self.orders.confirm_targets, order_id, owner, action == "all")
        elif action == "editaud" and not params:
            await asyncio.to_thread(self.orders.reopen_targets, order_id, owner)
        elif action == "editplat" and not params:
            await asyncio.to_thread(self.orders.reopen_platforms, order_id, owner)
        elif action in ("editimage", "editlink") and len(params) == 1 and params[0].isdigit():
            await asyncio.to_thread(self.orders.set_edit, order_id, owner, action[4:], int(params[0]))
        elif action in ("editname", "editpost", "stopedit") and not params:
            field = {"editname": "advertiser", "editpost": "post", "stopedit": ""}[action]
            await asyncio.to_thread(self.orders.set_edit, order_id, owner, field)
        elif action == "copy" and len(params) == 1 and params[0].isdigit():
            await asyncio.to_thread(self.orders.copy_last, order_id, owner, int(params[0]))
        elif action == "remove" and len(params) == 2 and all(value.isdigit() for value in params):
            await asyncio.to_thread(self.orders.remove_last, order_id, owner, int(params[0]), int(params[1]))
        elif action not in ("draft", "discard") or (action == "draft" and params):
            return
        await self.show_draft(owner, await asyncio.to_thread(self.orders.get, order_id, owner))

    async def moderate(self, owner, command, arguments):
        if owner not in self.admins:
            raise OrderError("Эта команда доступна администратору.")
        order_id, _, detail = arguments.partition(" ")
        if command == "/moderation":
            rows = await asyncio.to_thread(self.orders.moderation)
            for record in rows[:20]:
                await self.telegram.send(owner, self.summary(record) + f"\nОткрыть баннеры: /review {record['id']}")
            if not rows:
                await self.telegram.send(owner, "Нет кампаний на модерации.")
        elif command == "/draftinfo":
            order = await asyncio.to_thread(self.orders.get, order_id)
            if order["state"] != "draft" or not order["days"]:
                raise OrderError("По этому номеру нет черновика с выбранным сроком.")
            order["total"], _ = await asyncio.to_thread(ads_pricing.quote, self.orders.db_path, order)
            slots = await asyncio.to_thread(self.orders.creatives, order_id)
            ready = sum(bool(slot["link"]) for slot in slots)
            await self.telegram.send(owner, self.summary(order) + f"\nЗаполнено баннеров и ссылок: {ready} из {order['quantity']}.")
        elif command == "/review":
            order = await asyncio.to_thread(self.orders.get, order_id)
            if order["state"] != "review":
                raise OrderError("Эта кампания не ожидает модерации.")
            await self.telegram.send(owner, self.summary(order))
            for row in await asyncio.to_thread(self.orders.creatives, order_id, include_image=True):
                await self.telegram.photo(owner, row["jpeg"], f"Баннер {row['position']}\n{row['link']}")
            if order["format"] == "channel":
                await self.telegram.send(owner, f"Текст поста\n{order['post_text']}\n\n"
                                         f"/publish {order_id} <erid>\n/reject {order_id} <причина>")
            else:
                await self.telegram.send(owner,
                    f"Проверьте баннеры, ссылки и рекламодателя. Для публикации укажите erid в порядке баннеров.\n"
                    f"/approve {order_id} <erid>\n/reject {order_id} <причина>")
        elif command in ("/publish", "/postconfirm", "/postretry"):
            if command == "/postretry":
                await asyncio.to_thread(self.orders.failed_post, order_id)
                await self.telegram.send(owner, "Если поста в канале нет, заказ можно снова открыть через /review.")
                return
            if command == "/publish":
                order = await self.publish_post(order_id, owner, detail.strip())
            elif detail.isdecimal():
                order = await asyncio.to_thread(self.orders.finish_post, order_id, int(detail))
            else:
                raise OrderError("Укажите подтверждённый номер сообщения в канале.")
            url = f"https://t.me/{order['channel_slug'].lstrip('@')}/{order['channel_message']}"
            await self.telegram.send(owner, f"Пост опубликован · {url}")
            await self.notify(order["owner"], f"Ваш пост опубликован · {url}")
        elif command == "/approve":
            order = await asyncio.to_thread(self.orders.approve, order_id, owner, detail.split())
            await self.telegram.send(owner, f"Кампания опубликована до {date_at(order['expires_at'])} по Новосибирску.")
            await self.notify(order["owner"], "Реклама прошла модерацию. Показы начались.",
                              [[button("Открыть отчёт", "order:" + order_id)]])
        elif command == "/reject":
            await asyncio.to_thread(self.orders.reject, order_id, owner, detail)
            order = await asyncio.to_thread(self.orders.get, order_id)
            result = "Средства возвращены на рекламный баланс." if order["payment_method"] == "wallet" else "Оформляется возврат."
            await self.telegram.send(owner, "Кампания отклонена. " + result)
            await self.notify(order["owner"], f"Кампания отклонена. {order['reject_reason']} {result}",
                              [[button("Статус возврата", "order:" + order_id)]])

    async def message(self, owner, message):
        text = (message.get("text") or "").strip()
        head, _, arguments = text.partition(" ")
        command = head.split("@", 1)[0].lower()
        if command == "/start" and arguments.strip() == "prices":
            await self.tariff(owner)
            return
        if command == "/start" and arguments.strip() != "order":
            await self.welcome(owner)
            return
        if command in ("/order", "/start"):
            await self.open_order(owner)
            return
        if command == "/cabinet":
            await self.cabinet(owner)
            return
        if command == "/paysupport":
            await self.telegram.send(owner, f"Вопросы об оплате и возврате: {SUPPORT_EMAIL}. Укажите номер кампании.",
                                     [[self.support_link()], [button("Личный кабинет", "cabinet")]])
            return
        if command == "/campaigns":
            await self.list_campaigns(owner, 0)
            return
        if command in ("/docs", "/help"):
            await self.documents(owner)
            return
        if command == "/audience":
            await self.market(owner)
            return
        if command in ("/moderation", "/draftinfo", "/review", "/approve", "/reject", "/publish", "/postconfirm", "/postretry"):
            await self.moderate(owner, command, arguments.strip())
            return
        order = await asyncio.to_thread(self.orders.draft, owner)
        if command == "/cancel":
            if order:
                await asyncio.to_thread(self.orders.discard, order["id"], owner)
            await self.telegram.send(owner, "Черновик удалён." if order else "Нет черновика для удаления.")
            return
        if not order:
            await self.telegram.send(owner, "Начните с нового заказа.", [[button("Разместить рекламу", "new")]])
            return
        order_id = order["id"]
        if (order["audience_done"] and order["platforms_done"]) or order["edit_field"]:
            slots = await asyncio.to_thread(self.orders.creatives, order_id, owner)
            photos = message.get("photo") or []
            document = message.get("document") or {}
            media = photos[-1] if photos else document if document.get("mime_type") in {"image/jpeg", "image/png"} else None
            field = order["edit_field"]
            if not field:
                if slots and not slots[-1]["link"]:
                    field = "link"
                elif len(slots) < order["quantity"]:
                    field = "image"
                elif order["format"] == "channel" and not order["post_text"]:
                    field = "post"
                elif not order["advertiser"]:
                    field = "advertiser"
            if field == "link" and text and not text.startswith("/"):
                await asyncio.to_thread(self.orders.add_link, order_id, owner, text)
            elif field == "image" and media:
                await asyncio.to_thread(self.orders.add_image, order_id, owner, await self.telegram.image(media))
            elif field == "advertiser" and text and not text.startswith("/"):
                await asyncio.to_thread(self.orders.advertiser, order_id, owner, text)
            elif field == "post" and text and not text.startswith("/"):
                await asyncio.to_thread(self.orders.post_text, order_id, owner, text)
        await self.show_draft(owner, await asyncio.to_thread(self.orders.get, order_id, owner))

    async def update(self, update):
        if query := update.get("pre_checkout_query"):
            await self.precheckout(query)
            return
        callback = update.get("callback_query")
        message = callback.get("message", {}) if callback else update.get("message", {})
        sender = callback.get("from", {}) if callback else message.get("from", {})
        chat = message.get("chat", {})
        owner = sender.get("id")
        if not owner or chat.get("type") != "private" or chat.get("id") != owner:
            return
        try:
            if callback:
                await self.telegram.call("answerCallbackQuery", {"callback_query_id": callback["id"]})
                await self.callback(owner, callback.get("data", ""), message.get("message_id"))
            elif receipt := message.get("successful_payment"):
                await self.stars_receipt(owner, receipt)
            else:
                await self.message(owner, message)
        except (OrderError, promo_banners.BannerError) as error:
            await self.telegram.send(owner, str(error), [[button("Личный кабинет", "cabinet"), button("Продолжить заказ", "new")]])
        except (httpx.HTTPError, PaymentError):
            log.warning("Advertiser request could not be completed")
            await self.telegram.send(owner, "Не удалось связаться с сервисом. Попробуйте ещё раз через «Личный кабинет».",
                                     [[button("Личный кабинет", "cabinet")]])

    async def reconcile(self):
        while True:
            await asyncio.to_thread(self.orders.settle_views)
            for refund in await asyncio.to_thread(self.orders.stars_refunds):
                try:
                    await self.telegram.call("refundStarPayment", {"user_id": refund["owner"],
                                                                   "telegram_payment_charge_id": refund["charge"]})
                except TelegramError as error:
                    if "CHARGE_ALREADY_REFUNDED" not in error.description.upper():
                        log.warning("Telegram Stars refund needs attention")
                        continue
                except httpx.HTTPError:
                    continue
                await asyncio.to_thread(self.orders.refunded_stars, refund["charge"])
            pending = await asyncio.to_thread(self.orders.pending)
            if self.payments:
                for topup in await asyncio.to_thread(self.wallet.pending):
                    try:
                        async with self.payment_lock:
                            current = await asyncio.to_thread(self.wallet.get, topup["id"], topup["owner"])
                            if current and current["payment_id"]:
                                await self.payments.refresh_topup(self.wallet, current)
                    except (httpx.HTTPError, PaymentError):
                        log.warning("Wallet topup reconciliation failed")
                for order in pending:
                    try:
                        async with self.payment_lock:
                            current = await asyncio.to_thread(self.orders.get, order["id"])
                            if current["state"] in ("checkout", "capturing", "refunding", "expired"):
                                await self.payments.refresh(self.orders, current)
                    except (httpx.HTTPError, PaymentError, OrderError) as error:
                        log.warning("Payment reconciliation %s (%s)", order["id"], type(error).__name__)
            for order in await asyncio.to_thread(self.orders.moderation, alert=True):
                alerted = False
                for admin in self.admins:
                    try:
                        alerted |= await self.notify(admin, f"Оплаченная кампания ожидает модерации.\n/review {order['id']}")
                    except (TelegramError, httpx.HTTPError):
                        log.warning("Moderation notification failed for %s", order["id"])
                if alerted:
                    await asyncio.to_thread(self.orders.mark_alerted, order["id"])
                    try:
                        await self.notify(order["owner"], "Оплата подтверждена. Кампания передана на модерацию.",
                                          [[button("Открыть кампанию", "order:" + order["id"])]])
                    except (TelegramError, httpx.HTTPError):
                        log.warning("Customer notification failed for %s", order["id"])
            await asyncio.sleep(20)

    async def polling(self):
        offset = 0
        while True:
            try:
                updates = await self.telegram.call("getUpdates", {"offset": offset, "timeout": 25,
                    "allowed_updates": ["message", "callback_query", "pre_checkout_query"]}, timeout=35)
                for update in sorted(updates, key=lambda item: "pre_checkout_query" not in item):
                    try:
                        await self.update(update)
                    except (httpx.HTTPError, TelegramError):
                        log.warning("Could not reply to Telegram update")
                    offset = max(offset, update["update_id"] + 1)
            except TelegramError as error:
                if error.status in (401, 409):
                    raise
                log.warning("Telegram polling unavailable")
                await asyncio.sleep(3)
            except httpx.HTTPError:
                log.warning("Telegram polling unavailable")
                await asyncio.sleep(3)


async def main(brand, menu=False):
    token = os.environ.get("TIMORA_ADS_BOT_TOKEN", "")
    if not token:
        raise SystemExit("Set TIMORA_ADS_BOT_TOKEN in the service environment")
    async with httpx.AsyncClient(follow_redirects=False) as client:
        telegram = Telegram(client, token)
        if brand or menu:
            await (telegram.brand() if brand else telegram.menu())
            return
        db_path = os.environ.get("DB_PATH", "")
        admins = {int(part) for part in os.environ.get("TIMORA_ADS_ADMINS", "").split(",") if part.strip()}
        if not db_path or not admins:
            raise SystemExit("Set DB_PATH and TIMORA_ADS_ADMINS in the service environment")
        catalog = {key: entry["short"] for key, entry in institutions.INSTITUTIONS.items()
                   if "schedule" in entry.get("features", []) and key != "demo"}
        font = os.environ.get("TIMORA_ADS_FONT", "/usr/share/fonts/truetype/dejavu/DejaVuSans.ttf")
        if not Path(font).is_file():
            raise SystemExit("Set TIMORA_ADS_FONT to a font with Cyrillic glyphs")
        orders = Orders(db_path, str(Path(db_path).parent / "banners"), catalog, font)
        payments = None
        seller_name = os.environ.get("TIMORA_ADS_SELLER_NAME", "").strip()
        inn = os.environ.get("TIMORA_ADS_SELLER_INN", "").strip()
        seller = f"{seller_name}, ИНН {inn}" if seller_name and re.fullmatch(r"[0-9]{10}|[0-9]{12}", inn) else ""
        if os.environ.get("TIMORA_ADS_PAYMENTS") == "yookassa":
            if not seller:
                raise SystemExit("Set the Timora Ads seller name and taxpayer number before enabling checkout")
            payments = YooKassa(client, os.environ.get("YOOKASSA_SHOP_ID", ""),
                               os.environ.get("YOOKASSA_SECRET_KEY", ""), os.environ.get("TIMORA_ADS_RETURN_URL", ""))
        channel = os.environ.get("TIMORA_ADS_CHANNEL", DEFAULT_CHANNEL)
        main_channel = os.environ.get("TELEGRAM_CHANNEL", DEFAULT_CHANNEL)
        publisher_token = os.environ.get("TELEGRAM_BOT_TOKEN", "").strip()
        publisher = Telegram(client, publisher_token) if publisher_token and channel.casefold() == main_channel.casefold() else None
        bot = AdsBot(telegram, orders, payments, admins, seller, channel, publisher)
        async with asyncio.TaskGroup() as tasks:
            tasks.create_task(bot.polling())
            tasks.create_task(bot.reconcile())


if __name__ == "__main__":
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument("--brand", action="store_true", help="Apply Timora Ads Telegram name, avatar and menu")
    parser.add_argument("--menu", action="store_true", help="Update the Telegram command menu")
    options = parser.parse_args()
    logging.basicConfig(level=logging.WARNING, format="%(levelname)s %(name)s: %(message)s")
    try:
        asyncio.run(main(options.brand, options.menu))
    except (httpx.HTTPError, TelegramError):
        raise SystemExit("Timora Ads could not contact Telegram") from None
