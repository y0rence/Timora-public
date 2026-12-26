"""
Реклама в мини-аппе и приложениях.

Баннеры независимы: у верхнего и у центрального своя картинка и своя ссылка.
- верхний баннер — тонкая полоска в самом верху главной, 1200×200 px (6:1), статичный;
- центральный баннер — карточка посреди главной, 1200×600 px (2:1). В нём несколько
  «слотов» — разных реклам, которые сами сменяют друг друга каждые N секунд
  (по умолчанию 10 — просьба владельца 29.09, меняется командой /time или /timerslot). Слоты всегда
  едут в одну сторону по кругу: 1 → 2 → 1 → 2…, без прокрутки назад. У слота свой номер (#1, #2, …):
  по нему слот удаляют (/deleteslot), номера не переиспользуются.

Администратор добавляет рекламу через бота (/newslot, /high): две картинки — для светлой и для тёмной
темы (просьба владельца 29.09), потом ссылка. Клиент показывает ту, что подходит к его теме; у баннеров,
созданных раньше, тёмной версии нет — им остаётся светлая. Картинки пережимаются в JPEG
без метаданных исходника и отдаются по неизменяемым адресам — клиент кэширует их надолго.
Рекламу можно показывать не всем: на последнем шаге бот спрашивает, для каких вузов она (несколько
или «для всех» — просьба владельца 01.10). Пустой список вузов — для всех. Новые клиенты получают все
баннеры с полем `institutions` и сами берут подходящие к выбранному вузу (смена вуза — без перезагрузки);
старым приложениям сервер отбирает баннеры сам по вузу из профиля.
Показы и переходы считаются. Студент может отключить рекламу в настройках профиля;
этот выбор хранится на сервере, чтобы действовать на всех его устройствах.
"""

from __future__ import annotations

import io
import logging
import re
import secrets
import sqlite3
import time
from contextlib import closing
from datetime import datetime, timedelta
from pathlib import Path
from typing import Any, Optional
from urllib.parse import urlsplit
from zoneinfo import ZoneInfo
import sqlite_db

log = logging.getLogger("native-api.promo")

PROMO_ZONE = ZoneInfo("Asia/Novosibirsk")
PROMO_DAYS = 120

MAX_BANNERS = 5          # верхних баннеров
MAX_SLOTS = 10           # слотов центрального баннера
PLACES = ("top", "main")
ROTATE_KEY = "promo_rotate_seconds"
ROTATE_DEFAULT = 10
ROTATE_MIN, ROTATE_MAX = 2, 120
MAX_SOURCE_BYTES = 12 * 1024 * 1024
MEDIA_PREFIX = "/api/mini/media/banners/"
# «…t» — верхний баннер, «…p» — версия для iPad, «…d» — тёмная версия картинки.
FILE_NAME = re.compile(r"^[0-9a-f]{16}t?p?d?\.jpg$")

# Размер, под который вёрстка мини-аппа рассчитана, и допустимый разброс пропорций.
SIZES = {
    "top": {"width": 1200, "height": 200, "min_ratio": 4.0, "max_ratio": 9.0, "title": "верхнего"},
    "main": {"width": 1200, "height": 600, "min_ratio": 1.6, "max_ratio": 2.6, "title": "центрального"},
    # iPad (с 14.10.2026): экран шире — баннер ниже и длиннее, иначе одна реклама занимала бы пол-экрана.
    "top_ipad": {"width": 2400, "height": 240, "min_ratio": 8.0, "max_ratio": 12.5, "title": "верхнего (iPad)"},
    "main_ipad": {"width": 2400, "height": 800, "min_ratio": 2.6, "max_ratio": 3.4, "title": "центрального (iPad)"},
}


def ipad_kind(place: str) -> str:
    """Размер iPad-версии для места: «top» → «top_ipad»."""
    return f"{place}_ipad"

_STATE: dict[str, Any] = {"db_path": "", "media_dir": ""}


class BannerError(ValueError):
    """Понятная администратору причина, по которой реклама не создана."""


def size_hint(kind: str) -> str:
    spec = SIZES[kind]
    ratio = round(spec["width"] / spec["height"])
    return f"{spec['width']}×{spec['height']} px ({ratio}:1)"


def configure(db_path: str, media_dir: str) -> None:
    _STATE["db_path"] = db_path or ""
    _STATE["media_dir"] = media_dir or ""
    if media_dir:
        Path(media_dir).mkdir(parents=True, exist_ok=True)
    connection = _connection()
    if not connection:
        return
    try:
        connection.execute("BEGIN IMMEDIATE")
        connection.execute(
            "CREATE TABLE IF NOT EXISTS promo_banners(id TEXT PRIMARY KEY, file TEXT NOT NULL, "
            "width INTEGER NOT NULL, height INTEGER NOT NULL, link TEXT NOT NULL, tg_file_id TEXT NOT NULL DEFAULT '', "
            "created_at REAL NOT NULL, active INTEGER NOT NULL DEFAULT 1, "
            "views INTEGER NOT NULL DEFAULT 0, clicks INTEGER NOT NULL DEFAULT 0)"
        )
        columns = {row[1] for row in connection.execute("PRAGMA table_info(promo_banners)")}
        for column, ddl in (("top_file", "TEXT NOT NULL DEFAULT ''"), ("top_tg_file_id", "TEXT NOT NULL DEFAULT ''"),
                            ("place", "TEXT NOT NULL DEFAULT 'main'"), ("slot", "INTEGER NOT NULL DEFAULT 0"),
                            ("dark_file", "TEXT NOT NULL DEFAULT ''"), ("dark_tg_file_id", "TEXT NOT NULL DEFAULT ''"),
                            ("institutions", "TEXT NOT NULL DEFAULT ''"), ("platforms", "TEXT NOT NULL DEFAULT ''"),
                            ("ipad_file", "TEXT NOT NULL DEFAULT ''"), ("ipad_dark_file", "TEXT NOT NULL DEFAULT ''"),
                            ("expires_at", "REAL NOT NULL DEFAULT 0"), ("view_limit", "INTEGER NOT NULL DEFAULT 0"),
                            ("billable_views", "INTEGER NOT NULL DEFAULT 0")):
            if column not in columns:
                connection.execute(f"ALTER TABLE promo_banners ADD COLUMN {column} {ddl}")
        # Раньше одна запись хранила обе картинки. Теперь это два самостоятельных
        # баннера: верхнюю картинку выносим в собственную запись с той же ссылкой.
        for row in connection.execute("SELECT id, top_file, top_tg_file_id, link, created_at, active "
                                      "FROM promo_banners WHERE top_file<>''").fetchall():
            connection.execute(
                "INSERT OR IGNORE INTO promo_banners(id, file, width, height, link, tg_file_id, created_at, active, place) "
                "VALUES(?,?,?,?,?,?,?,?,'top')",
                (row["id"] + "t", row["top_file"], SIZES["top"]["width"], SIZES["top"]["height"],
                 row["link"], row["top_tg_file_id"], row["created_at"], row["active"]))
            connection.execute("UPDATE promo_banners SET top_file='', top_tg_file_id='' WHERE id=?", (row["id"],))
        # Центральным баннерам, добавленным до слотов, выдаём номера по порядку добавления.
        for row in connection.execute("SELECT id FROM promo_banners WHERE place='main' AND slot=0 "
                                      "ORDER BY created_at").fetchall():
            connection.execute("UPDATE promo_banners SET slot=? WHERE id=?", (_next_slot(connection), row["id"]))
        connection.execute("CREATE TABLE IF NOT EXISTS settings(key TEXT PRIMARY KEY, value TEXT)")
        connection.execute(
            "CREATE TABLE IF NOT EXISTS promo_optout(platform TEXT NOT NULL, user_id INTEGER NOT NULL, "
            "updated_at REAL NOT NULL, PRIMARY KEY(platform, user_id))"
        )
        connection.execute(
            "CREATE TABLE IF NOT EXISTS promo_daily("
            "day TEXT NOT NULL, banner_id TEXT NOT NULL, platform TEXT NOT NULL, actor TEXT NOT NULL,"
            "views INTEGER NOT NULL DEFAULT 0, visible INTEGER NOT NULL DEFAULT 0, clicks INTEGER NOT NULL DEFAULT 0,"
            "last_view REAL NOT NULL DEFAULT 0, last_click REAL NOT NULL DEFAULT 0,"
            "PRIMARY KEY(day, banner_id, platform, actor))"
        )
        today = datetime.now(PROMO_ZONE).date()
        connection.execute("INSERT OR IGNORE INTO settings(key,value) VALUES('promo_daily_since',?)", (today.isoformat(),))
        cutoff = (today - timedelta(days=PROMO_DAYS)).isoformat()
        connection.execute("DELETE FROM promo_daily WHERE day < ?", (cutoff,))
        connection.commit()
    finally:
        connection.close()


def occupied(connection: sqlite3.Connection, now: float, place: str = "main") -> int:
    active_count = connection.execute(
        "SELECT COUNT(*) FROM promo_banners WHERE active=1 AND place=? AND (expires_at=0 OR expires_at>?)",
        (place, now),
    ).fetchone()[0]
    if place != "main" or not connection.execute(
        "SELECT 1 FROM sqlite_master WHERE type='table' AND name='ads_orders'"
    ).fetchone():
        return active_count
    has_formats = any(row[1] == "format" for row in connection.execute("PRAGMA table_info(ads_orders)"))
    reserved = connection.execute(
        "SELECT COALESCE(SUM(quantity),0) FROM ads_orders WHERE "
        "(state IN ('capturing','review') OR (state='checkout' AND hold_until>?))"
        + (" AND format<>'channel'" if has_formats else ""), (now,),
    ).fetchone()[0]
    return active_count + reserved


def _next_slot(connection: sqlite3.Connection) -> int:
    """Следующий номер слота. Считаем и по удалённым: номер не достаётся новой рекламе."""
    return int(connection.execute("SELECT COALESCE(MAX(slot), 0) FROM promo_banners WHERE place='main'").fetchone()[0]) + 1


def _connection() -> Optional[sqlite3.Connection]:
    path = _STATE.get("db_path") or ""
    if not path:
        return None
    try:
        connection = sqlite_db.connect(path, timeout=10)
        return connection
    except Exception as error:  # pragma: no cover - защита от битой БД
        log.warning("promo: db unavailable: %r", error)
        return None


def normalize_link(raw: str) -> str:
    """https-ссылка или t.me/…; «t.me/x» и «www.site.ru» дополняются схемой."""
    link = (raw or "").strip()
    if re.match(r"^(t\.me|telegram\.me|vk\.com|vk\.ru|www\.)", link, re.IGNORECASE):
        link = "https://" + link
    if not re.match(r"^https?://[^\s/$.?#][^\s]*$", link, re.IGNORECASE) or len(link) > 1000:
        raise BannerError("Это не похоже на ссылку. Пришлите адрес вида https://example.ru или t.me/канал.")
    return link


def process_image(data: bytes, kind: str) -> bytes:
    """Проверяет пропорции под место в мини-аппе и пережимает в JPEG нужной ширины."""
    from PIL import Image, ImageOps, UnidentifiedImageError

    spec = SIZES[kind]
    if not data or len(data) > MAX_SOURCE_BYTES:
        raise BannerError("Картинка слишком большая — до 12 МБ.")
    try:
        with Image.open(io.BytesIO(data)) as probe:
            if probe.width * probe.height > 24_000_000:
                raise BannerError("Уменьшите разрешение баннера до 24 мегапикселей.")
            probe.verify()
        image = Image.open(io.BytesIO(data))
        image.load()
    except (UnidentifiedImageError, OSError, Image.DecompressionBombError):
        raise BannerError("Не получилось открыть картинку. Пришлите JPG или PNG.")
    image = ImageOps.exif_transpose(image)
    ratio = image.width / image.height
    if not spec["min_ratio"] <= ratio <= spec["max_ratio"] or image.width < spec["width"] // 2:
        raise BannerError(
            f"Для {spec['title']} баннера нужна картинка {size_hint(kind)}, "
            f"а пришла {image.width}×{image.height}. Пришлите картинку нужного размера.")
    if image.mode != "RGB":
        rgba = image.convert("RGBA")
        image = Image.new("RGB", rgba.size, (255, 255, 255))
        image.paste(rgba, mask=rgba.split()[-1])
    # Подгоняем под точные пропорции места: мини-апп показывает картинку без полей.
    target_ratio = spec["width"] / spec["height"]
    image = ImageOps.fit(image, (spec["width"], spec["height"]) if image.width >= spec["width"]
                         else (image.width, round(image.width / target_ratio)), Image.LANCZOS)
    out = io.BytesIO()
    # 80 — на глаз не отличить от 86, а весит заметно меньше: картинку тянут через границу.
    image.save(out, "JPEG", quality=80, optimize=True, progressive=True)
    return out.getvalue()


ALL = "*"              # запрос «все баннеры с вузами» — клиент сам отберёт под свой вуз


def normalize_institutions(values: Optional[list[str]]) -> list[str]:
    """Вузы показа: id в нижнем регистре, без повторов. Пустой список — для всех вузов."""
    seen: list[str] = []
    for value in values or []:
        item = str(value or "").strip().lower()
        if item and re.fullmatch(r"[a-z0-9_-]{1,40}", item) and item not in seen:
            seen.append(item)
    return seen


def targets(banner: dict[str, Any]) -> list[str]:
    return [item for item in str(banner.get("institutions") or "").split(",") if item]


def shown_for(banner: dict[str, Any], institution: str) -> bool:
    """Баннер «для всех» видят все; баннер для вузов — только студенты этих вузов."""
    chosen = targets(banner)
    return not chosen or (institution or "").strip().lower() in chosen


PLATFORM_LABELS = {
    "telegram": "Telegram Mini App",
    "vk": "ВКонтакте Mini App",
    "ios": "iOS и iPadOS",
    "android": "Android",
}


def platform_targets(banner: dict[str, Any]) -> list[str]:
    return [item for item in (banner.get("platforms") or "").split(",") if item]


def shown_on(banner: dict[str, Any], platform: str) -> bool:
    chosen = platform_targets(banner)
    return not chosen or platform in chosen


def _platform_selection(platforms: Optional[list[str]]) -> str:
    selected = set(platforms or [])
    if selected.difference(PLATFORM_LABELS):
        raise BannerError("Выберите площадки из списка платформ Timora.")
    return "" if selected == PLATFORM_LABELS.keys() else ",".join(key for key in PLATFORM_LABELS if key in selected)


def update_platforms(banner_id: str, platforms: list[str]) -> bool:
    selection = _platform_selection(platforms)
    connection = _connection()
    if connection is None:
        raise BannerError("База недоступна, попробуйте позже.")
    try:
        with closing(connection), connection:
            return connection.execute(
                "UPDATE promo_banners SET platforms=? WHERE id=? AND active=1 AND (expires_at=0 OR expires_at>?)",
                (selection, banner_id, time.time()),
            ).rowcount == 1
    except sqlite3.Error as error:
        log.warning("promo: could not update platforms for %s: %s", banner_id, error)
        raise BannerError("Не удалось сохранить площадки. Попробуйте ещё раз.") from error


def create(data: bytes, link: str, place: str, tg_file_id: str = "", dark: Optional[bytes] = None,
           dark_tg_file_id: str = "", institutions: Optional[list[str]] = None,
           ipad: Optional[bytes] = None, ipad_dark: Optional[bytes] = None,
           platforms: Optional[list[str]] = None) -> dict[str, Any]:
    """Один баннер: картинки для телефона и iPad (светлая и тёмная), ссылка, место (верх или центр) и вузы."""
    chosen = normalize_institutions(institutions)
    selection = _platform_selection(platforms)
    if place not in PLACES:
        raise BannerError("Выберите место баннера: верхний или центральный.")
    link = normalize_link(link)
    limit = MAX_SLOTS if place == "main" else MAX_BANNERS
    jpeg = process_image(data, place)
    dark_jpeg = process_image(dark, place) if dark else b""
    ipad_jpeg = process_image(ipad, ipad_kind(place)) if ipad else b""
    ipad_dark_jpeg = process_image(ipad_dark, ipad_kind(place)) if ipad_dark else b""
    banner_id = secrets.token_hex(8) + ("t" if place == "top" else "")
    file_name = f"{banner_id}.jpg"
    dark_name = f"{banner_id}d.jpg" if dark_jpeg else ""
    ipad_name = f"{banner_id}p.jpg" if ipad_jpeg else ""
    ipad_dark_name = f"{banner_id}pd.jpg" if ipad_dark_jpeg else ""
    created = []
    saved = False
    try:
        for name, content in ((file_name, jpeg), (dark_name, dark_jpeg), (ipad_name, ipad_jpeg),
                              (ipad_dark_name, ipad_dark_jpeg)):
            if name:
                with (Path(_STATE["media_dir"]) / name).open("xb") as file:
                    created.append(name)
                    file.write(content)
        connection = _connection()
        if not connection:
            raise BannerError("База недоступна, попробуйте позже.")
        with closing(connection), connection:
            connection.execute("BEGIN IMMEDIATE")
            active_count = occupied(connection, time.time(), place)
            if active_count >= limit:
                raise BannerError(f"Уже есть {limit} слотов — сначала удалите один (/deleteslot)." if place == "main"
                                  else f"На это место уже добавлено {limit} баннеров — сначала уберите один.")
            slot = _next_slot(connection) if place == "main" else 0
            connection.execute(
                "INSERT INTO promo_banners(id, file, width, height, link, tg_file_id, created_at, place, slot, "
                "dark_file, dark_tg_file_id, institutions, ipad_file, ipad_dark_file, platforms) VALUES(?,?,?,?,?,?,?,?,?,?,?,?,?,?,?)",
                (banner_id, file_name, SIZES[place]["width"], SIZES[place]["height"], link, tg_file_id,
                 time.time(), place, slot, dark_name, dark_tg_file_id, ",".join(chosen), ipad_name, ipad_dark_name, selection),
            )
        saved = True
    except (OSError, sqlite3.Error) as error:
        log.warning("promo: could not save banner: %s", error)
        raise BannerError("Не удалось сохранить баннер, попробуйте позже.") from error
    finally:
        if not saved:
            for name in created:
                try:
                    _delete_files(name)
                except OSError as error:
                    log.warning("promo: could not remove unused image %s: %s", name, error)
    log.info("promo: banner %s created (%s, slot %s, тёмная версия: %s, iPad: %s, вузы: %s)", banner_id, place,
             slot, bool(dark_name), bool(ipad_name), ",".join(chosen) or "все")
    return {"id": banner_id, "link": link, "place": place, "slot": slot, "dark": bool(dark_name),
            "ipad": bool(ipad_name), "institutions": chosen, "platforms": platform_targets({"platforms": selection})}


def active(place: str = "") -> list[dict[str, Any]]:
    connection = _connection()
    if not connection:
        return []
    try:
        query = ("SELECT id, file, dark_file, place, slot, link, tg_file_id, dark_tg_file_id, created_at, views, clicks, "
                 "institutions, ipad_file, ipad_dark_file, platforms FROM promo_banners WHERE active=1 AND (expires_at=0 OR expires_at>?)")
        now = time.time()
        rows = connection.execute(query + (" AND place=?" if place else "") + " ORDER BY place, slot, created_at",
                                  (now, place) if place else (now,)).fetchall()
    except sqlite3.Error:
        return []
    finally:
        connection.close()
    return [dict(row) for row in rows]


def public_list(institution: str = ALL, platform: str = "") -> list[dict[str, Any]]:
    """То, что уходит клиентам: адреса картинок (светлая и тёмная тема), ссылка, место, номер слота и вузы.

    `image` — светлая версия (её понимают и старые клиенты), `imageDark` — тёмная; у старых баннеров без
    тёмной версии там та же светлая картинка. `imageIpad` / `imageIpadDark` — версии для iPad (есть только у
    баннеров с 14.10.2026; без них iPad показывает телефонную). `institutions` — для каких вузов баннер.
    institution: ALL — все баннеры (клиент отберёт сам), id вуза — только подходящие ему,
    пустая строка (вуз неизвестен) — только баннеры для всех.
    """
    return [{"id": b["id"], "image": MEDIA_PREFIX + b["file"],
             "imageDark": MEDIA_PREFIX + (b["dark_file"] or b["file"]), "link": b["link"], "place": b["place"],
             "slot": b["slot"], "institutions": targets(b), **_ipad_images(b)}
            for b in active() if shown_on(b, platform) and (institution == ALL or shown_for(b, institution))]


def _ipad_images(banner: dict[str, Any]) -> dict[str, str]:
    if not banner.get("ipad_file"):
        return {}
    return {"imageIpad": MEDIA_PREFIX + banner["ipad_file"],
            "imageIpadDark": MEDIA_PREFIX + (banner.get("ipad_dark_file") or banner["ipad_file"])}


def public_payload(off: bool, institution: str = ALL, platform: str = "") -> dict[str, Any]:
    """Ответ клиентам: выбор студента, баннеры и как часто менять слоты."""
    return {"adsOff": off, "banners": [] if off else public_list(institution, platform), "rotateSeconds": rotate_seconds()}


def slots() -> list[dict[str, Any]]:
    return active("main")


def find_slot(ref: str) -> Optional[dict[str, Any]]:
    """Слот по номеру («3», «#3») или по полному id."""
    ref = (ref or "").strip().lstrip("#№").strip()
    for banner in slots():
        if ref == str(banner["slot"]) or ref == banner["id"]:
            return banner
    return None


def rotate_seconds() -> int:
    connection = _connection()
    if not connection:
        return ROTATE_DEFAULT
    try:
        row = connection.execute("SELECT value FROM settings WHERE key=?", (ROTATE_KEY,)).fetchone()
    except sqlite3.Error:
        return ROTATE_DEFAULT
    finally:
        connection.close()
    try:
        return min(ROTATE_MAX, max(ROTATE_MIN, int(row["value"]))) if row else ROTATE_DEFAULT
    except (TypeError, ValueError):
        return ROTATE_DEFAULT


def set_rotate_seconds(raw: str) -> int:
    try:
        seconds = int(str(raw).strip().lower().rstrip("сsек. "))
    except ValueError:
        raise BannerError(f"Нужно число секунд от {ROTATE_MIN} до {ROTATE_MAX}, например /time 7.")
    if not ROTATE_MIN <= seconds <= ROTATE_MAX:
        raise BannerError(f"Время смены — от {ROTATE_MIN} до {ROTATE_MAX} секунд.")
    connection = _connection()
    if not connection:
        raise BannerError("База недоступна, попробуйте позже.")
    try:
        connection.execute("INSERT INTO settings(key, value) VALUES(?, ?) "
                           "ON CONFLICT(key) DO UPDATE SET value=excluded.value", (ROTATE_KEY, str(seconds)))
        connection.commit()
    finally:
        connection.close()
    log.info("promo: slots rotate every %s s", seconds)
    return seconds


def _delete_files(*names: str) -> None:
    for name in names:
        if name:
            (Path(_STATE["media_dir"]) / name).unlink(missing_ok=True)


def remove(banner_id: str) -> bool:
    connection = _connection()
    if not connection:
        return False
    try:
        row = connection.execute("SELECT file, dark_file, ipad_file, ipad_dark_file FROM promo_banners "
                                 "WHERE id=? AND active=1", (banner_id,)).fetchone()
        if not row:
            return False
        connection.execute("UPDATE promo_banners SET active=0 WHERE id=?", (banner_id,))
        connection.commit()
    finally:
        connection.close()
    # Картинки удаляем сразу: снятая реклама больше нигде не показывается.
    _delete_files(row["file"], row["dark_file"], row["ipad_file"], row["ipad_dark_file"])
    log.info("promo: banner %s removed", banner_id)
    return True


def count(banner_id: str, kind: str) -> None:
    if kind not in ("views", "clicks"):
        return
    connection = _connection()
    if not connection:
        return
    try:
        connection.execute(f"UPDATE promo_banners SET {kind}={kind}+1 WHERE id=? AND active=1 "
                           "AND (expires_at=0 OR expires_at>?)", (banner_id, time.time()))
        connection.commit()
    except sqlite3.Error:
        pass
    finally:
        connection.close()


def record_delivery(banner_id: str, kind: str, actor: str, platform: str, *,
                    visible: bool = False, at: float | None = None) -> bool:
    """Событие рекламы, которое пришло из аутентифицированного клиента. Суммы и дедупликация переживают рестарт."""
    if kind not in {"view", "click"} or not actor or platform not in {"ios", "android", "telegram", "vk", "app"}:
        return False
    connection = _connection()
    if connection is None:
        return False
    now = time.time() if at is None else at
    today = datetime.fromtimestamp(now, PROMO_ZONE).date()
    yesterday = today - timedelta(days=1)
    column, stamp, gap = ("views", "last_view", 1800) if kind == "view" else ("clicks", "last_click", 60)
    with closing(connection), connection:
        connection.execute("BEGIN IMMEDIATE")
        row = connection.execute(
            "SELECT view_limit,billable_views,platforms FROM promo_banners WHERE id=? AND active=1 AND (expires_at=0 OR expires_at>?)",
            (banner_id, now),
        ).fetchone()
        if not row or not shown_on(dict(row), platform) or (row["view_limit"] and kind == "view" and not visible):
            return False
        previous = connection.execute(
            f"SELECT MAX({stamp}) FROM promo_daily WHERE day IN (?,?) AND banner_id=? AND platform=? AND actor=?",
            (today.isoformat(), yesterday.isoformat(), banner_id, platform, actor),
        ).fetchone()[0]
        if previous is not None and previous > 0 and now - previous < gap:
            return False
        connection.execute(
            f"INSERT INTO promo_daily(day,banner_id,platform,actor,{column},visible,{stamp}) VALUES(?,?,?,?,1,?,?) "
            f"ON CONFLICT(day,banner_id,platform,actor) DO UPDATE SET {column}={column}+1,"
            f"visible=visible+excluded.visible,{stamp}=excluded.{stamp}",
            (today.isoformat(), banner_id, platform, actor, int(visible and kind == "view"), now),
        )
        if row["view_limit"] and kind == "view":
            delivered = row["billable_views"] + 1
            connection.execute("UPDATE promo_banners SET views=views+1,billable_views=?,active=? WHERE id=?",
                               (delivered, int(delivered < row["view_limit"]), banner_id))
        else:
            connection.execute(f"UPDATE promo_banners SET {column}={column}+1 WHERE id=?", (banner_id,))
    return True


def delivery_report(connection: sqlite3.Connection, iso: str, resolve_person, flagged: set[str]) -> dict[str, Any]:
    totals: dict[str, Any] = {"views": 0, "visible": 0, "clicks": 0}
    viewers: set[str] = set()
    platforms: dict[str, dict[str, Any]] = {}
    banners: dict[str, dict[str, Any]] = {}
    for row in connection.execute(
        "SELECT d.*, b.place, b.slot, b.link FROM promo_daily d LEFT JOIN promo_banners b ON b.id=d.banner_id WHERE d.day=?",
        (iso,),
    ):
        person = resolve_person(row["actor"])
        if person in flagged:
            continue
        banner = banners.get(row["banner_id"])
        if banner is None:
            host = urlsplit(row["link"] or "").hostname or ""
            place = "Верхний" if row["place"] == "top" else f"Слот {row['slot']}" if row["slot"] else "Баннер"
            label = f"{place} · {host}" if host else f"{place} {row['banner_id'][:8]}"
            banner = {"label": label, "views": 0, "visible": 0, "clicks": 0, "viewers": set()}
            banners[row["banner_id"]] = banner
        platform = platforms.setdefault(row["platform"], {"views": 0, "visible": 0, "clicks": 0, "viewers": set()})
        for column in ("views", "visible", "clicks"):
            for bucket in (totals, banner, platform):
                bucket[column] += row[column]
        if row["views"]:
            viewers.add(person)
            banner["viewers"].add(person)
            platform["viewers"].add(person)
    def with_reach(bucket: dict[str, Any]) -> dict[str, Any]:
        return {key: value for key, value in bucket.items() if key != "viewers"} | {"reach": len(bucket["viewers"])}
    totals["reach"] = len(viewers)
    totals["platforms"] = {key: with_reach(value) for key, value in platforms.items()}
    totals["banners"] = sorted((with_reach(item) for item in banners.values()),
                               key=lambda item: (-item["views"], -item["clicks"], item["label"]))
    return totals


def media_path(name: str) -> Optional[Path]:
    if not FILE_NAME.match(name or "") or not _STATE.get("media_dir"):
        return None
    path = Path(_STATE["media_dir"]) / name
    return path if path.is_file() else None


# ── Отключение рекламы студентом ────────────────────────────────────────────

def ads_off(platform: str, user_id: int) -> bool:
    connection = _connection()
    if not connection:
        return False
    try:
        return connection.execute("SELECT 1 FROM promo_optout WHERE platform=? AND user_id=?",
                                  (platform, int(user_id))).fetchone() is not None
    except sqlite3.Error:
        return False
    finally:
        connection.close()


def set_ads_off(platform: str, user_id: int, off: bool) -> None:
    connection = _connection()
    if not connection:
        raise RuntimeError("database unavailable")
    try:
        if off:
            connection.execute("INSERT OR REPLACE INTO promo_optout(platform, user_id, updated_at) VALUES(?,?,?)",
                               (platform, int(user_id), time.time()))
        else:
            connection.execute("DELETE FROM promo_optout WHERE platform=? AND user_id=?", (platform, int(user_id)))
        connection.commit()
    finally:
        connection.close()


def optout_count() -> int:
    connection = _connection()
    if not connection:
        return 0
    try:
        return int(connection.execute("SELECT COUNT(*) FROM promo_optout").fetchone()[0])
    except sqlite3.Error:
        return 0
    finally:
        connection.close()


# ── Приложения iOS и Android ────────────────────────────────────────────────
# У приложения нет id мессенджера: выбор храним по профилю (если устройство привязано
# к аккаунту — действует на всех его устройствах), иначе по самому устройству.
# Таблица та же, платформа «app», а в user_id лежит строковый ключ.

def app_ads_off(key: str) -> bool:
    connection = _connection()
    if not connection or not key:
        return False
    try:
        return connection.execute("SELECT 1 FROM promo_optout WHERE platform='app' AND user_id=?",
                                  (key,)).fetchone() is not None
    except sqlite3.Error:
        return False
    finally:
        connection.close()


def set_app_ads_off(key: str, off: bool) -> None:
    connection = _connection()
    if not connection or not key:
        raise RuntimeError("database unavailable")
    try:
        if off:
            connection.execute("INSERT OR REPLACE INTO promo_optout(platform, user_id, updated_at) VALUES('app',?,?)",
                               (key, time.time()))
        else:
            connection.execute("DELETE FROM promo_optout WHERE platform='app' AND user_id=?", (key,))
        connection.commit()
    finally:
        connection.close()
