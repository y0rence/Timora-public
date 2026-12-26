"""Orders and inventory for advertising on Timora's home screen."""

from __future__ import annotations

import io
import re
import secrets
import time
from contextlib import closing, contextmanager
from pathlib import Path
from urllib.parse import parse_qsl, urlencode, urlsplit, urlunsplit

import ads_pricing
import ads_wallet
import promo_banners
import sqlite_db

HOLD_SECONDS = 30 * 60
DAY_SECONDS = 86_400
ERID = re.compile(r"[A-Za-z0-9_-]{4,80}")


class OrderError(ValueError):
    pass


class PriceChanged(OrderError):
    pass


def rubles(kopecks: int) -> str:
    whole, fraction = divmod(kopecks, 100)
    return f"{whole}.{fraction:02d}"


def ad_link(raw: str) -> str:
    try:
        link = promo_banners.normalize_link(raw)
        parts = urlsplit(link)
        if parts.scheme not in ("http", "https") or not parts.hostname or parts.username is not None or "\\" in link:
            raise ValueError()
        return link
    except ValueError as error:
        raise OrderError("Пришлите полную ссылку на сайт, например https://example.ru.") from error


def marked_link(link: str, erid: str) -> str:
    parts = urlsplit(link)
    query = [(key, value) for key, value in parse_qsl(parts.query, keep_blank_values=True) if key.lower() != "erid"]
    return urlunsplit(parts._replace(query=urlencode([*query, ("erid", erid)])))


def mark_image(jpeg: bytes, advertiser: str, font_path: str) -> bytes:
    from PIL import Image, ImageDraw, ImageFont

    with Image.open(io.BytesIO(jpeg)) as image:
        draw = ImageDraw.Draw(image)
        font = ImageFont.truetype(font_path, max(14, image.width // 55))
        label = f"Реклама · {advertiser}"
        margin = max(8, image.width // 80)
        while draw.textlength(label, font=font) + 4 * margin > image.width:
            label = label[:-2].rstrip("…") + "…"
        _, _, _, height = draw.textbbox((0, 0), label, font=font, anchor="lt")
        width = round(draw.textlength(label, font=font))
        draw.rounded_rectangle((margin, margin, width + 3 * margin, height + 3 * margin),
                               radius=margin // 2, fill="#131313")
        draw.text((2 * margin, 2 * margin), label, font=font, fill="white", anchor="lt")
        output = io.BytesIO()
        image.save(output, "JPEG", quality=86, optimize=True)
        return output.getvalue()


class Orders:
    def __init__(self, db_path: str, media_dir: str, catalog: dict[str, str], font_path: str):
        self.db_path = db_path
        self.media_dir = Path(media_dir)
        self.catalog = catalog
        self.font_path = font_path
        promo_banners.configure(db_path, media_dir)
        with self.transaction() as db:
            db.execute("""
                CREATE TABLE IF NOT EXISTS ads_orders (
                    id TEXT PRIMARY KEY, owner INTEGER NOT NULL, state TEXT NOT NULL,
                    quantity INTEGER NOT NULL DEFAULT 0, days INTEGER NOT NULL DEFAULT 0,
                    audience TEXT NOT NULL DEFAULT '', audience_done INTEGER NOT NULL DEFAULT 0,
                    advertiser TEXT NOT NULL DEFAULT '', total INTEGER NOT NULL DEFAULT 0,
                    created_at REAL NOT NULL, hold_until REAL NOT NULL DEFAULT 0,
                    payment_id TEXT UNIQUE, payment_url TEXT, refund_id TEXT UNIQUE,
                    started_at REAL NOT NULL DEFAULT 0, expires_at REAL NOT NULL DEFAULT 0,
                    moderated_by INTEGER, reject_reason TEXT, alerted_at REAL NOT NULL DEFAULT 0
                )
            """)
            db.execute("""
                CREATE TABLE IF NOT EXISTS ads_creatives (
                    order_id TEXT NOT NULL, position INTEGER NOT NULL, jpeg BLOB NOT NULL,
                    link TEXT NOT NULL DEFAULT '', banner_id TEXT UNIQUE, erid TEXT,
                    PRIMARY KEY(order_id, position)
                )
            """)
            columns = {row[1] for row in db.execute("PRAGMA table_info(ads_orders)")}
            for column, definition in (
                ("edit_field", "TEXT NOT NULL DEFAULT ''"), ("edit_slot", "INTEGER NOT NULL DEFAULT 0"),
                ("revision", "INTEGER NOT NULL DEFAULT 0"), ("format", "TEXT NOT NULL DEFAULT 'rent'"),
                ("view_limit", "INTEGER NOT NULL DEFAULT 0"), ("payment_method", "TEXT NOT NULL DEFAULT 'card'"),
                ("platforms", "TEXT NOT NULL DEFAULT ''"), ("platforms_done", "INTEGER NOT NULL DEFAULT 1"),
                ("post_text", "TEXT NOT NULL DEFAULT ''"), ("channel_slug", "TEXT"),
                ("channel_message", "INTEGER"), ("stars_charge", "TEXT"), ("stars_query", "TEXT"),
            ):
                if column not in columns:
                    db.execute(f"ALTER TABLE ads_orders ADD COLUMN {column} {definition}")
            db.execute("CREATE INDEX IF NOT EXISTS ads_orders_owner ON ads_orders(owner, created_at)")
            db.execute("CREATE INDEX IF NOT EXISTS ads_orders_state ON ads_orders(state, hold_until)")
            db.execute("CREATE UNIQUE INDEX IF NOT EXISTS ads_stars_charge ON ads_orders(stars_charge) WHERE stars_charge IS NOT NULL")
            ads_wallet.configure(db)
            db.execute("CREATE TABLE IF NOT EXISTS ads_extra_star_refunds (charge TEXT PRIMARY KEY,owner INTEGER NOT NULL)")

    @contextmanager
    def transaction(self):
        with closing(sqlite_db.connect(self.db_path)) as db, db:
            db.execute("BEGIN IMMEDIATE")
            yield db

    @staticmethod
    def _order(db, order_id, owner=None):
        row = db.execute("SELECT * FROM ads_orders WHERE id=?", (order_id,)).fetchone()
        if row is None or owner is not None and row["owner"] != owner:
            raise OrderError("Кампания не найдена.")
        return dict(row)

    @classmethod
    def _draft(cls, db, order_id, owner):
        order = cls._order(db, order_id, owner)
        if order["state"] != "draft":
            raise OrderError("Этот заказ уже закрыт для изменений.")
        return order

    @staticmethod
    def _slots(db, order_id, include_image=False):
        fields = "*" if include_image else "position, link, banner_id, erid"
        return [dict(row) for row in db.execute(
            f"SELECT {fields} FROM ads_creatives WHERE order_id=? ORDER BY position", (order_id,)
        )]

    def available(self):
        with closing(sqlite_db.connect(self.db_path)) as db:
            return max(0, promo_banners.MAX_SLOTS - promo_banners.occupied(db, time.time()))

    def get(self, order_id, owner=None):
        with closing(sqlite_db.connect(self.db_path)) as db:
            return self._order(db, order_id, owner)

    def draft(self, owner, create=False, kind="rent"):
        with self.transaction() as db:
            current = db.execute(
                "SELECT * FROM ads_orders WHERE owner=? AND state='draft' ORDER BY created_at DESC LIMIT 1", (owner,)
            ).fetchone()
            if current is not None:
                return dict(current)
            if create:
                order_id = secrets.token_hex(10)
                if kind not in ("rent", "views", "channel"):
                    raise OrderError("Выберите формат размещения.")
                quantity = 0 if kind == "rent" else 1
                days = 1 if kind == "channel" else 0
                channel = int(kind == "channel")
                db.execute("INSERT INTO ads_orders(id,owner,state,created_at,format,quantity,days,audience_done,platforms_done) "
                           "VALUES(?,?,'draft',?,?,?,?,?,?)",
                           (order_id, owner, time.time(), kind, quantity, days, channel, channel))
                return self._order(db, order_id)
        return None

    def choose_views(self, order_id, owner, limit):
        with self.transaction() as db:
            order = self._draft(db, order_id, owner)
            if order["format"] != "views" or limit not in ads_pricing.VIEWS_PRICES:
                raise OrderError("Выберите доступный пакет показов.")
            db.execute("UPDATE ads_orders SET view_limit=?,days=? WHERE id=?",
                       (limit, ads_pricing.PLACEMENT_DAYS, order_id))
            self._touch(db, order_id)

    def post_text(self, order_id, owner, text):
        text = text.strip()
        if len(text) < 10 or len(text.encode("utf-16-le")) // 2 > 650:
            raise OrderError("Текст поста должен содержать от 10 до 650 символов.")
        with self.transaction() as db:
            order = self._draft(db, order_id, owner)
            if order["format"] != "channel":
                raise OrderError("Текст нужен только для публикации в канале.")
            db.execute("UPDATE ads_orders SET post_text=? WHERE id=?", (text, order_id))
            self._touch(db, order_id)

    def choose_quantity(self, order_id, owner, quantity):
        tariff = ads_pricing.current_tariff(self.db_path)
        with self.transaction() as db:
            order = self._draft(db, order_id, owner)
            if order["format"] != "rent":
                raise OrderError("В этом формате доступен один баннер.")
            if order["quantity"] and order["quantity"] == quantity:
                return
            if not 1 <= quantity <= promo_banners.MAX_SLOTS - promo_banners.occupied(db, time.time()):
                raise OrderError("Выберите доступное количество слотов в текущем заказе.")
            if len(self._slots(db, order_id)) > quantity:
                raise OrderError("Уберите лишние баннеры в предпросмотре перед сокращением числа слотов.")
            total = tariff.price(order["days"]) * quantity if order["days"] else 0
            db.execute("UPDATE ads_orders SET quantity=?, total=? WHERE id=?", (quantity, total, order_id))
            self._touch(db, order_id)

    def choose_days(self, order_id, owner, days):
        tariff = ads_pricing.current_tariff(self.db_path)
        with self.transaction() as db:
            order = self._draft(db, order_id, owner)
            if order["format"] != "rent" or not order["quantity"] or days not in ads_pricing.BASE_PRICES:
                raise OrderError("Выберите срок размещения.")
            if order["days"] == days:
                return
            db.execute("UPDATE ads_orders SET days=?, total=? WHERE id=?",
                       (days, tariff.price(days) * order["quantity"], order_id))
            self._touch(db, order_id)

    @staticmethod
    def _touch(db, order_id):
        db.execute("UPDATE ads_orders SET revision=revision+1, edit_field='', edit_slot=0 WHERE id=?", (order_id,))

    def reopen_targets(self, order_id, owner):
        with self.transaction() as db:
            order = self._draft(db, order_id, owner)
            if order["format"] == "channel" or not order["days"]:
                raise OrderError("Выбор вузов доступен для баннеров в приложении.")
            db.execute("UPDATE ads_orders SET audience_done=0 WHERE id=?", (order_id,))
            self._touch(db, order_id)

    def set_edit(self, order_id, owner, field, position=0):
        with self.transaction() as db:
            order = self._draft(db, order_id, owner)
            rows = self._slots(db, order_id)
            if field in ("image", "link") and not any(row["position"] == position for row in rows):
                raise OrderError("Баннер не найден в черновике.")
            if field == "advertiser" and not order["advertiser"]:
                raise OrderError("Укажите рекламодателя на последнем шаге.")
            if field == "post" and order["format"] != "channel":
                raise OrderError("Текст нужен только для публикации в канале.")
            if field not in ("image", "link", "advertiser", "post", ""):
                raise OrderError("Выберите, что хотите изменить.")
            db.execute("UPDATE ads_orders SET edit_field=?, edit_slot=? WHERE id=?", (field, position, order_id))

    def toggle_target(self, order_id, owner, institution):
        with self.transaction() as db:
            order = self._draft(db, order_id, owner)
            if not order["days"] or order["audience_done"] or institution not in self.catalog:
                raise OrderError("Выберите вуз из списка для текущего заказа.")
            audience = set(filter(None, order["audience"].split(",")))
            audience.symmetric_difference_update({institution})
            db.execute("UPDATE ads_orders SET audience=? WHERE id=?", (",".join(sorted(audience)), order_id))

    def confirm_targets(self, order_id, owner, everyone):
        with self.transaction() as db:
            order = self._draft(db, order_id, owner)
            if order["audience_done"]:
                return
            if not order["days"] or not (everyone or order["audience"]):
                raise OrderError("Отметьте хотя бы один вуз или выберите «Все вузы».")
            db.execute("UPDATE ads_orders SET audience=?, audience_done=1 WHERE id=?",
                       ("" if everyone else order["audience"], order_id))
            self._touch(db, order_id)

    def reopen_platforms(self, order_id, owner):
        with self.transaction() as db:
            order = self._draft(db, order_id, owner)
            if order["format"] == "channel" or not order["audience_done"]:
                raise OrderError("Площадки можно выбрать после вузов для рекламы в Timora.")
            if order["platforms_done"]:
                selection = order["platforms"] or ",".join(promo_banners.PLATFORM_LABELS)
                db.execute("UPDATE ads_orders SET platforms=?, platforms_done=0 WHERE id=?", (selection, order_id))
                self._touch(db, order_id)

    def choose_platforms(self, order_id, owner, action, revision):
        with self.transaction() as db:
            order = self._draft(db, order_id, owner)
            if order["format"] == "channel" or not order["audience_done"]:
                raise OrderError("Площадки можно выбрать после вузов для рекламы в Timora.")
            if order["platforms_done"] or revision != order["revision"]:
                raise OrderError("Выбор площадок обновился. Откройте свежий черновик.")
            choices = promo_banners.PLATFORM_LABELS
            chosen = set(promo_banners.platform_targets(order))
            done = action in ("all", "save")
            if action in choices:
                chosen.symmetric_difference_update({action})
            elif action in ("clear", "all"):
                chosen.clear()
            elif action != "save" or not chosen:
                raise OrderError("Отметьте хотя бы одну площадку или выберите «Все площадки».")
            selection = "" if done and chosen == choices.keys() else ",".join(item for item in choices if item in chosen)
            db.execute("UPDATE ads_orders SET platforms=?, platforms_done=? WHERE id=?", (selection, int(done), order_id))
            self._touch(db, order_id)
            return self._order(db, order_id)

    def creatives(self, order_id, owner=None, *, include_image=False):
        with closing(sqlite_db.connect(self.db_path)) as db:
            self._order(db, order_id, owner)
            return self._slots(db, order_id, include_image)

    def creative_preview(self, order_id, owner, position):
        with closing(sqlite_db.connect(self.db_path)) as db:
            self._draft(db, order_id, owner)
            row = db.execute("SELECT c.*, (SELECT COUNT(*) FROM ads_creatives WHERE order_id=?) AS amount "
                             "FROM ads_creatives c WHERE c.order_id=? AND c.position=?",
                             (order_id, order_id, position)).fetchone()
            if row is None:
                raise OrderError("Баннер ещё не добавлен.")
            return dict(row)

    def add_image(self, order_id, owner, data):
        jpeg = promo_banners.process_image(data, "main")
        with self.transaction() as db:
            order = self._draft(db, order_id, owner)
            rows = self._slots(db, order_id)
            if order["edit_field"] == "image":
                db.execute("UPDATE ads_creatives SET jpeg=? WHERE order_id=? AND position=?",
                           (jpeg, order_id, order["edit_slot"]))
            else:
                if (order["edit_field"] or not order["audience_done"] or not order["platforms_done"]
                        or len(rows) >= order["quantity"] or (rows and not rows[-1]["link"])):
                    raise OrderError("Сейчас в заказе ожидается ссылка или подтверждение.")
                db.execute("INSERT INTO ads_creatives(order_id, position, jpeg) VALUES(?,?,?)",
                           (order_id, len(rows) + 1, jpeg))
            self._touch(db, order_id)

    def add_link(self, order_id, owner, raw):
        link = ad_link(raw)
        with self.transaction() as db:
            order = self._draft(db, order_id, owner)
            rows = self._slots(db, order_id)
            if order["edit_field"] == "link":
                position = order["edit_slot"]
            else:
                if order["edit_field"] or not rows or rows[-1]["link"]:
                    raise OrderError("Сначала пришлите баннер для этого слота.")
                position = rows[-1]["position"]
            db.execute("UPDATE ads_creatives SET link=? WHERE order_id=? AND position=?", (link, order_id, position))
            self._touch(db, order_id)

    def advertiser(self, order_id, owner, name):
        name = " ".join(name.split())
        if not 2 <= len(name) <= 120 or not all(char.isprintable() for char in name):
            raise OrderError("Введите имя рекламодателя или название организации, от 2 до 120 символов.")
        with self.transaction() as db:
            order = self._draft(db, order_id, owner)
            rows = self._slots(db, order_id)
            if order["edit_field"] not in ("", "advertiser") or not rows or not all(row["link"] for row in rows):
                raise OrderError("Добавьте баннеры и ссылки или завершите текущее изменение.")
            if not order["advertiser"] and len(rows) != order["quantity"]:
                raise OrderError("Добавьте все баннеры и ссылки.")
            db.execute("UPDATE ads_orders SET advertiser=? WHERE id=?", (name, order_id))
            self._touch(db, order_id)

    def copy_last(self, order_id, owner, revision):
        with self.transaction() as db:
            order = self._draft(db, order_id, owner)
            if revision != order["revision"]:
                raise OrderError("Черновик изменился. Откройте свежую версию заказа.")
            rows = self._slots(db, order_id)
            if (order["edit_field"] or not order["audience_done"] or not order["platforms_done"]
                    or not rows or not rows[-1]["link"] or len(rows) >= order["quantity"]):
                raise OrderError("Можно скопировать заполненный баннер в следующий свободный слот.")
            previous = rows[-1]["position"]
            db.execute("INSERT INTO ads_creatives(order_id,position,jpeg,link) "
                       "SELECT order_id,?,jpeg,link FROM ads_creatives WHERE order_id=? AND position=?",
                       (previous + 1, order_id, previous))
            self._touch(db, order_id)

    def remove_last(self, order_id, owner, position, revision):
        with self.transaction() as db:
            order = self._draft(db, order_id, owner)
            if revision != order["revision"]:
                raise OrderError("Черновик изменился. Откройте свежий предпросмотр.")
            rows = self._slots(db, order_id)
            if not rows or rows[-1]["position"] != position:
                raise OrderError("Можно убрать последний баннер из черновика.")
            db.execute("DELETE FROM ads_creatives WHERE order_id=? AND position=?", (order_id, position))
            self._touch(db, order_id)

    def discard(self, order_id, owner):
        with self.transaction() as db:
            self._draft(db, order_id, owner)
            db.execute("DELETE FROM ads_creatives WHERE order_id=?", (order_id,))
            db.execute("DELETE FROM ads_orders WHERE id=?", (order_id,))

    def _checked_quote(self, db, order, expected_total, expected_revision, now):
        if expected_revision is not None and order["revision"] != expected_revision:
            raise PriceChanged("Черновик изменился. Проверьте сумму и материалы перед оплатой.")
        rows = self._slots(db, order["id"])
        if (order["state"] != "draft" or not order["advertiser"] or not order["days"] or not order["audience_done"]
                or not order["platforms_done"] or order["edit_field"] or not rows
                or len(rows) != order["quantity"] or not all(row["link"] for row in rows)
                or order["format"] == "channel" and not order["post_text"]):
            raise OrderError("Сначала заполните заказ и завершите редактирование.")
        total, _ = ads_pricing.quote(self.db_path, order, now)
        if expected_total is not None and expected_total != total:
            raise PriceChanged("Тариф обновился. Проверьте стоимость перед оплатой.")
        if order["format"] != "channel" and promo_banners.occupied(db, now) + order["quantity"] > promo_banners.MAX_SLOTS:
            raise OrderError("Доступных слотов стало меньше. Проверьте наличие в черновике позже.")
        return total

    def reserve(self, order_id, owner, *, expected_total=None, expected_revision=None, at=None):
        now = time.time() if at is None else at
        with self.transaction() as db:
            order = self._order(db, order_id, owner)
            if order["format"] != "rent":
                raise OrderError("Для этого формата предусмотрен другой способ оплаты.")
            if order["state"] == "checkout" and order["hold_until"] > now:
                return order
            total = self._checked_quote(db, order, expected_total if expected_total is not None else order["total"],
                                        expected_revision, now)
            if db.execute("SELECT 1 FROM ads_orders WHERE owner=? AND "
                          "(state='capturing' OR (state='checkout' AND hold_until>?))", (owner, now)).fetchone():
                raise OrderError("У вас есть заказ, который ожидает оплаты. Откройте личный кабинет.")
            db.execute("UPDATE ads_orders SET state='checkout', hold_until=?, total=? WHERE id=?",
                       (now + HOLD_SECONDS, total, order_id))
            return self._order(db, order_id)

    def pay_balance(self, order_id, owner, expected_total, revision):
        now = time.time()
        with self.transaction() as db:
            order = self._order(db, order_id, owner)
            if order["format"] == "channel":
                raise OrderError("Публикация в канале оплачивается в Telegram Stars.")
            if order["payment_method"] == "wallet" and order["state"] != "draft":
                return order
            total = self._checked_quote(db, order, expected_total, revision, now)
            if ads_wallet.balance(db, owner) < total:
                raise OrderError("На рекламном балансе недостаточно средств.")
            ads_wallet.entry(db, owner, "campaign", order_id, -total, now)
            db.execute("UPDATE ads_orders SET state='review',payment_method='wallet',total=? WHERE id=?", (total, order_id))
            return self._order(db, order_id)

    def prepare_stars(self, order_id, owner, expected_total, revision):
        now = time.time()
        with self.transaction() as db:
            order = self._order(db, order_id, owner)
            if order["format"] != "channel":
                raise OrderError("Счёт в Stars доступен для поста в канале.")
            total = self._checked_quote(db, order, expected_total, revision, now)
            return total

    def approve_stars_checkout(self, order_id, owner, total, revision, query):
        now = time.time()
        with self.transaction() as db:
            order = self._order(db, order_id, owner)
            if order["format"] != "channel":
                raise OrderError("Этот счёт не относится к публикации в канале.")
            if order["state"] == "stars_pending" and order["stars_query"] == query:
                return
            if order["state"] == "stars_pending":
                # Повторная попытка оплаты: Telegram присылает новый query id на каждое
                # нажатие «Оплатить», поэтому по одному id счёт не привязать. Пока счёт
                # ждёт подтверждения, заказ забронирован за этим владельцем и закрыт от
                # изменений — возвращаем его в черновик и проходим все проверки заново,
                # иначе честный ретрай до конца брони отклоняется с требованием «заполнить
                # заказ». Ошибка проверки откатит транзакцию к прежней брони.
                db.execute("UPDATE ads_orders SET state='draft',stars_query=NULL WHERE id=?", (order_id,))
                order = self._order(db, order_id, owner)
            amount = self._checked_quote(db, order, total, revision, now)
            db.execute("UPDATE ads_orders SET state='stars_pending',total=?,stars_query=?,hold_until=?,payment_method='stars' WHERE id=?",
                       (amount, query, now + HOLD_SECONDS, order_id))

    def stars_paid(self, order_id, owner, total, revision, charge):
        with self.transaction() as db:
            order = self._order(db, order_id, owner)
            if order["stars_charge"] == charge:
                return None
            if (order["format"] != "channel" or order["state"] not in ("stars_pending", "draft")
                    or order["revision"] != revision or order["total"] != total or order["stars_charge"]):
                raise OrderError("Платёж не соответствует заказу.")
            db.execute("UPDATE ads_orders SET state='review',stars_charge=?,payment_method='stars' WHERE id=?",
                       (charge, order_id))
            return self._order(db, order_id)

    def payment_created(self, order_id, payment_id, payment_url):
        with self.transaction() as db:
            order = self._order(db, order_id)
            if order["payment_id"] is None and order["state"] in ("checkout", "expired"):
                db.execute("UPDATE ads_orders SET payment_id=?, payment_url=? WHERE id=?",
                           (payment_id, payment_url, order_id))
            elif order["payment_id"] != payment_id:
                raise OrderError("Платёж не соответствует заказу.")
            return self._order(db, order_id)

    def start_capture(self, order_id, *, at=None):
        now = time.time() if at is None else at
        with self.transaction() as db:
            order = self._order(db, order_id)
            if order["state"] == "checkout" and order["hold_until"] > now and order["payment_id"]:
                db.execute("UPDATE ads_orders SET state='capturing' WHERE id=?", (order_id,))
                return True
            return order["state"] == "capturing"

    def payment_succeeded(self, order_id):
        with self.transaction() as db:
            order = self._order(db, order_id)
            if order["state"] not in ("checkout", "capturing", "expired"):
                return order
            if order["state"] == "capturing":
                db.execute("UPDATE ads_orders SET state='review', payment_url=NULL WHERE id=?", (order_id,))
            else:
                db.execute("UPDATE ads_orders SET state='refunding', payment_url=NULL, reject_reason=? WHERE id=?",
                           ("Оплата пришла без действующей брони слотов.", order_id))
            return self._order(db, order_id)

    def payment_canceled(self, order_id):
        with self.transaction() as db:
            db.execute("UPDATE ads_orders SET state='canceled', payment_url=NULL "
                       "WHERE id=? AND state IN ('checkout','capturing','expired')", (order_id,))

    def pending(self):
        now = time.time()
        with self.transaction() as db:
            db.execute("UPDATE ads_orders SET state='expired', payment_url=NULL "
                       "WHERE state='checkout' AND hold_until<=?", (now,))
            db.execute("UPDATE ads_orders SET state='draft',stars_query=NULL "
                       "WHERE state='stars_pending' AND hold_until<=?", (now,))
            return [dict(row) for row in db.execute(
                "SELECT * FROM ads_orders WHERE state IN ('checkout','capturing','refunding') "
                "OR (state='expired' AND payment_id IS NOT NULL AND hold_until>?) ORDER BY hold_until",
                (now - 8 * DAY_SECONDS,),
            )]

    def moderation(self, *, alert=False):
        with closing(sqlite_db.connect(self.db_path)) as db:
            where = " AND alerted_at=0" if alert else ""
            return [dict(row) for row in db.execute(
                "SELECT * FROM ads_orders WHERE state='review'" + where + " ORDER BY created_at"
            )]

    def mark_alerted(self, order_id):
        with self.transaction() as db:
            db.execute("UPDATE ads_orders SET alerted_at=? WHERE id=?", (time.time(), order_id))

    def reject(self, order_id, moderator, reason):
        reason = " ".join(reason.split())[:400]
        if not reason:
            raise OrderError("Укажите причину отказа для рекламодателя.")
        with self.transaction() as db:
            order = self._order(db, order_id)
            if order["state"] != "review":
                raise OrderError("Кампания уже рассмотрена или ещё не оплачена.")
            method = order["payment_method"]
            if method == "wallet":
                ads_wallet.entry(db, order["owner"], "refund", order_id, order["total"], time.time())
            state = {"wallet": "refunded", "stars": "stars_refunding"}.get(method, "refunding")
            db.execute("UPDATE ads_orders SET state=?,moderated_by=?,reject_reason=? WHERE id=?",
                       (state, moderator, reason, order_id))

    def refund_status(self, order_id, refund_id, status):
        state = {"pending": "refunding", "succeeded": "refunded", "canceled": "refund_failed"}.get(status)
        if not state:
            raise OrderError("Неизвестный статус возврата.")
        with self.transaction() as db:
            db.execute("UPDATE ads_orders SET state=?, refund_id=? WHERE id=? AND state='refunding' "
                       "AND (refund_id IS NULL OR refund_id=?)", (state, refund_id, order_id, refund_id))

    def approve(self, order_id, moderator, erids, *, at=None):
        now = time.time() if at is None else at
        order = self.get(order_id)
        if order["state"] != "review":
            raise OrderError("Кампания уже рассмотрена или ещё не оплачена.")
        if order["format"] == "channel":
            raise OrderError("Пост в канале публикуется отдельной командой.")
        if len(erids) != order["quantity"] or not all(ERID.fullmatch(erid) for erid in erids):
            raise OrderError("Укажите по одному erid для каждого слота в порядке баннеров.")
        creatives = self.creatives(order_id, include_image=True)
        images = [mark_image(row["jpeg"], order["advertiser"], self.font_path) for row in creatives]
        expiry = now + DAY_SECONDS * order["days"]
        files = []
        committed = False
        try:
            with self.transaction() as db:
                if self._order(db, order_id)["state"] != "review":
                    raise OrderError("Кампания уже рассмотрена.")
                slot = promo_banners._next_slot(db)
                for row, erid, jpeg in zip(creatives, erids, images, strict=True):
                    banner_id = secrets.token_hex(8)
                    filename = banner_id + ".jpg"
                    path = self.media_dir / filename
                    with path.open("xb") as file:
                        files.append(path)
                        file.write(jpeg)
                    db.execute("""
                        INSERT INTO promo_banners(id,file,width,height,link,created_at,place,slot,institutions,platforms,expires_at,view_limit)
                        VALUES(?,?,?,?,?,?,'main',?,?,?,?,?)
                    """, (banner_id, filename, *image_size(jpeg), marked_link(row["link"], erid), now,
                          slot, order["audience"], order["platforms"], expiry, order["view_limit"]))
                    db.execute("UPDATE ads_creatives SET banner_id=?, erid=?, jpeg=x'' WHERE order_id=? AND position=?",
                               (banner_id, erid, order_id, row["position"]))
                    slot += 1
                db.execute("UPDATE ads_orders SET state='active', started_at=?, expires_at=?, moderated_by=? WHERE id=?",
                           (now, expiry, moderator, order_id))
            committed = True
        finally:
            if not committed:
                for path in files:
                    path.unlink(missing_ok=True)
        return self.get(order_id)

    def begin_post(self, order_id, moderator, erid, slug):
        if not ERID.fullmatch(erid):
            raise OrderError("Укажите рекламный идентификатор erid.")
        with self.transaction() as db:
            order = self._order(db, order_id)
            if order["format"] != "channel" or order["state"] != "review":
                raise OrderError("Пост не ожидает модерации или отправка уже началась.")
            creative = self._slots(db, order_id, include_image=True)[0]
            image = mark_image(creative["jpeg"], order["advertiser"], self.font_path)
            db.execute("UPDATE ads_orders SET state='publishing',moderated_by=?,channel_slug=? WHERE id=?", (moderator, slug, order_id))
            db.execute("UPDATE ads_creatives SET erid=? WHERE order_id=?", (erid, order_id))
            return order, image, marked_link(creative["link"], erid)

    def finish_post(self, order_id, message_id):
        with self.transaction() as db:
            order = self._order(db, order_id)
            if order["state"] != "publishing" or message_id <= 0:
                raise OrderError("Пост не ожидает подтверждения публикации.")
            db.execute("UPDATE ads_orders SET state='published',channel_message=?,started_at=? WHERE id=?",
                       (message_id, time.time(), order_id))
            db.execute("UPDATE ads_creatives SET jpeg=x'' WHERE order_id=?", (order_id,))
            return self._order(db, order_id)

    def failed_post(self, order_id):
        with self.transaction() as db:
            db.execute("UPDATE ads_orders SET state='review' WHERE id=? AND state='publishing'", (order_id,))

    def queue_extra_star_refund(self, owner, charge):
        with self.transaction() as db:
            if not db.execute("SELECT 1 FROM ads_orders WHERE stars_charge=?", (charge,)).fetchone():
                db.execute("INSERT OR IGNORE INTO ads_extra_star_refunds(charge,owner) VALUES(?,?)", (charge, owner))

    def stars_refunds(self):
        with closing(sqlite_db.connect(self.db_path)) as db:
            return [dict(row) for row in db.execute(
                "SELECT stars_charge AS charge, owner FROM ads_orders WHERE state='stars_refunding' "
                "UNION SELECT charge,owner FROM ads_extra_star_refunds"
            )]

    def refunded_stars(self, charge):
        with self.transaction() as db:
            db.execute("UPDATE ads_orders SET state='refunded' WHERE stars_charge=? AND state='stars_refunding'", (charge,))
            db.execute("DELETE FROM ads_extra_star_refunds WHERE charge=?", (charge,))

    def settle_views(self):
        now = time.time()
        with self.transaction() as db:
            rows = db.execute("""
                SELECT o.id,o.owner,o.total,o.view_limit,b.billable_views FROM ads_orders o
                JOIN ads_creatives c ON c.order_id=o.id JOIN promo_banners b ON b.id=c.banner_id
                WHERE o.format='views' AND o.state='active'
                    AND (b.billable_views>=o.view_limit OR b.expires_at<=? OR b.active=0)
            """, (now,)).fetchall()
            for row in rows:
                remainder = max(0, row["view_limit"] - row["billable_views"])
                refund = row["total"] * remainder // row["view_limit"]
                ads_wallet.entry(db, row["owner"], "unused_views", row["id"], refund, now)
                db.execute("UPDATE ads_orders SET state='completed' WHERE id=?", (row["id"],))

    def list_campaigns(self, owner, page=0):
        with closing(sqlite_db.connect(self.db_path)) as db:
            rows = db.execute("SELECT * FROM ads_orders WHERE owner=? AND state!='draft' "
                              "ORDER BY created_at DESC LIMIT 9 OFFSET ?", (owner, 8 * page))
            return [dict(row) for row in rows]

    def totals(self, owner):
        with closing(sqlite_db.connect(self.db_path)) as db:
            row = db.execute("""
                SELECT COALESCE(SUM(b.views),0) AS views, COALESCE(SUM(b.clicks),0) AS clicks
                FROM ads_orders o JOIN ads_creatives c ON c.order_id=o.id
                JOIN promo_banners b ON b.id=c.banner_id WHERE o.owner=?
            """, (owner,)).fetchone()
            return row["views"], row["clicks"]

    def report(self, order_id, owner):
        now = time.time()
        with closing(sqlite_db.connect(self.db_path)) as db:
            order = self._order(db, order_id, owner)
            slots = [dict(row) for row in db.execute("""
                SELECT c.position,c.link,b.slot,COALESCE(b.views,0) AS views,COALESCE(b.clicks,0) AS clicks,COALESCE(b.billable_views,0) AS billable_views,
                    b.platforms, COALESCE(b.active=1 AND b.expires_at>?,0) AS running
                FROM ads_creatives c LEFT JOIN promo_banners b ON b.id=c.banner_id
                WHERE c.order_id=? ORDER BY c.position
            """, (now, order_id))]
            platforms = [dict(row) for row in db.execute("""
                SELECT p.platform,SUM(p.views) AS views,SUM(p.visible) AS visible,SUM(p.clicks) AS clicks,
                    COUNT(DISTINCT CASE WHEN p.views>0 THEN p.actor END) AS viewers
                FROM ads_creatives c JOIN promo_daily p ON p.banner_id=c.banner_id
                WHERE c.order_id=? GROUP BY p.platform ORDER BY views DESC
            """, (order_id,))]
            return order, slots, platforms


def image_size(jpeg: bytes):
    from PIL import Image

    with Image.open(io.BytesIO(jpeg)) as image:
        return image.size
