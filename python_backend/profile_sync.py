"""
Синхронизация профиля между приложением iOS и мини-аппами Telegram и ВКонтакте.

Сам профиль (имя, группа, логин и пароль ЭИОС, привязки) живёт в users.py — один человек,
одна запись, как бы он ни вошёл. Здесь — то, чего там не было:

- вуз: чтобы группа из мини-аппа открывалась в приложении того же вуза, и наоборот;
- общие настройки («окна между парами», «сколько осталось до конца пары», заметки, подсветка
  замен). У каждого ключа своё время изменения — побеждает последнее изменение, с какого бы
  устройства оно ни пришло, и старое устройство не затирает новое своим устаревшим значением;
- согласия на документы (правила, политика конфиденциальности, согласие на обработку персональных данных): принимаются
  один раз на АККАУНТ, а не на устройство. Вышел из всех привязанных аккаунтов и вошёл снова в аккаунт, где согласия уже
  есть, — повторно не спрашиваем; запись переезжает при слиянии дубликатов и стирается вместе с аккаунтом;
- аватар: фото из Telegram или ВКонтакте подтягивается само, фото, выбранное в приложении,
  главнее их. Картинку сервер скачивает только с серверов Telegram и ВК (защита от подмены
  адреса), не больше 2 МБ и только JPEG, PNG или WebP.
"""

from __future__ import annotations

import base64
import binascii
import io
import json
import logging
import re
import sqlite3
import time
from typing import Any, Optional
from urllib.parse import urljoin, urlparse

import users
import sqlite_db

log = logging.getLogger("native-api.profile-sync")

SETTINGS: dict[str, type] = {"windows": bool, "lessonCountdown": bool, "notes": bool, "highlightChanges": bool,
                             "groupNotes": bool, "certNotify": bool, "gradeNotify": bool, "gradePush": bool,
                             "teacherMode": bool}
# Языки интерфейса. Выбор хранится отдельно от общих настроек (settings): те — только «да/нет», и старые сборки
# приложения читают их как Bool. Пустой выбор — «как на телефоне».
LANGUAGES = ("ru", "en", "kk", "be", "hi", "zh")
# Документы, которые человек принимает при первом входе. Приложение присылает их кодами, сервер хранит версию и время.
CONSENT_DOCUMENTS = ("terms", "privacy", "personal-data")
_CONSENT_VERSION = re.compile(r"^\d{4}-\d{2}-\d{2}$")
MAX_AVATAR_BYTES = 2 * 1024 * 1024
AVATAR_RECHECK = 12 * 3600               # фото из мессенджера перепроверяем не чаще раза в 12 часов
AVATAR_HOSTS = {
    "telegram": ("t.me", "telegram.org", "telegram-cdn.org", "telesco.pe"),
    "vk": ("userapi.com", "vk.com", "vk.me", "vkuserphoto.ru", "vk-cdn.net", "mycdn.me"),
}
IMAGE_TYPES = {b"\xff\xd8\xff": ("jpg", "image/jpeg"), b"\x89PNG": ("png", "image/png")}
# Telegram отдаёт photo_url и как .svg; тот же userpic по .jpg — обычный JPEG (через свой CDN).
TELEGRAM_USERPIC = re.compile(r"^(https://t\.me/i/userpic/\d+/[^/?#]+)\.svg$")
SVG_RASTER = re.compile(rb"data:image/(?:jpeg|jpg|png|webp);base64,([A-Za-z0-9+/=\s]+)")
MAX_AVATAR_REDIRECTS = 3
# Фото перекодируем: сторона не больше 1024 px, без метаданных. Больше 40 Мпикс не разбираем (защита от
# «бомбы распаковки» — маленький файл, который разворачивается в гигабайты памяти).
MAX_AVATAR_SIDE = 1024
MAX_AVATAR_PIXELS = 40_000_000
# Неудачные попытки: (пользователь, адрес) -> время. Без этого фото, которое не скачать,
# пытались скачать заново при каждом открытии мини-аппа.
_AVATAR_MISSES: dict[tuple[str, str], float] = {}

_STATE: dict[str, Any] = {"db_path": ""}


class SyncError(Exception):
    """Ошибка, которую можно показать пользователю как есть."""


def configure(db_path: str) -> None:
    _STATE["db_path"] = db_path or ""
    connection = _connection()
    if not connection:
        return
    try:
        connection.executescript(
            """
            CREATE TABLE IF NOT EXISTS profile_extras(
                user_id TEXT PRIMARY KEY,
                institution TEXT NOT NULL DEFAULT '', institution_at REAL NOT NULL DEFAULT 0,
                settings_json TEXT NOT NULL DEFAULT '{}',
                avatar_source TEXT NOT NULL DEFAULT '', avatar_ref TEXT NOT NULL DEFAULT '',
                avatar_at REAL NOT NULL DEFAULT 0, avatar_checked_at REAL NOT NULL DEFAULT 0);
            """
        )
        # Таблица уже есть на боевом сервере — недостающие колонки добавляем по одной.
        have = {row[1] for row in connection.execute("PRAGMA table_info(profile_extras)")}
        for column, ddl in (("consent_version", "TEXT NOT NULL DEFAULT ''"), ("consent_at", "REAL NOT NULL DEFAULT 0"),
                            ("consent_docs", "TEXT NOT NULL DEFAULT ''"),
                            ("language", "TEXT NOT NULL DEFAULT ''"), ("language_at", "REAL NOT NULL DEFAULT 0")):
            if column not in have:
                connection.execute(f"ALTER TABLE profile_extras ADD COLUMN {column} {ddl}")
        connection.commit()
    finally:
        connection.close()


def _connection() -> Optional[sqlite3.Connection]:
    path = _STATE.get("db_path")
    if not path:
        return None
    connection = sqlite_db.connect(path, timeout=10)
    return connection


def _row(connection: sqlite3.Connection, user_id: str) -> sqlite3.Row:
    connection.execute("INSERT OR IGNORE INTO profile_extras(user_id) VALUES(?)", (user_id,))
    return connection.execute("SELECT * FROM profile_extras WHERE user_id=?", (user_id,)).fetchone()


def _settings(row: Optional[sqlite3.Row]) -> dict[str, dict[str, Any]]:
    try:
        raw = json.loads(row["settings_json"]) if row else {}
    except (TypeError, ValueError):
        raw = {}
    return {key: value for key, value in raw.items()
            if key in SETTINGS and isinstance(value, dict) and "value" in value}


# ── Что отдаём клиентам ─────────────────────────────────────────────────────

def public(user_id: str) -> dict[str, Any]:
    """Вуз, настройки и версия аватара — для сессии мини-аппа и профиля приложения."""
    if not user_id:
        return {"institution": "", "settings": {}, "avatar": {"version": 0, "source": ""}, "consent": None}
    try:
        connection = _connection()
        if not connection:
            raise sqlite3.Error("no database")
        try:
            row = connection.execute("SELECT * FROM profile_extras WHERE user_id=?", (user_id,)).fetchone()
        finally:
            connection.close()
    except sqlite3.Error:
        row = None
    return {
        "institution": row["institution"] if row else "",
        "settings": _settings(row),
        "avatar": {"version": row["avatar_at"] if row else 0, "source": row["avatar_source"] if row else ""},
        "consent": _consent(row),
        "language": {"value": row["language"] if row else "", "at": row["language_at"] if row else 0},
    }


def setting(user_id: str, key: str, default: bool) -> bool:
    """Одна общая настройка человека; пока он её не трогал — значение по умолчанию (certNotify включена сразу)."""
    try:
        connection = _connection()
        if not connection:
            return default
        try:
            row = connection.execute("SELECT * FROM profile_extras WHERE user_id=?", (user_id,)).fetchone()
        finally:
            connection.close()
    except sqlite3.Error:
        return default
    entry = _settings(row).get(key)
    return bool(entry["value"]) if entry else default


def _consent(row: Optional[sqlite3.Row]) -> Optional[dict[str, Any]]:
    """Принятые документы аккаунта; None — человек ещё ничего не принимал (приложение покажет согласия)."""
    if not row or not row["consent_at"]:
        return None
    return {"version": row["consent_version"], "at": row["consent_at"],
            "documents": [name for name in row["consent_docs"].split(",") if name]}


def record_consent(user_id: str, version: str, documents: list[str], at: Optional[float] = None) -> dict[str, Any]:
    """Человек принял документы. Принимаются только все сразу: часть согласий не считается согласием на вход."""
    version = (version or "").strip()
    if not _CONSENT_VERSION.match(version):
        raise SyncError("Неверная версия документов.")
    accepted = {str(name).strip() for name in documents or []}
    missing = [name for name in CONSENT_DOCUMENTS if name not in accepted]
    if missing or accepted - set(CONSENT_DOCUMENTS):
        raise SyncError("Нужно принять все документы: правила, политику конфиденциальности и согласие на обработку данных.")
    if not user_id:
        raise SyncError("Профиль не найден.")
    connection = _connection()
    if not connection:
        raise SyncError("База недоступна, попробуйте позже.")
    try:
        _row(connection, user_id)
        connection.execute("UPDATE profile_extras SET consent_version=?, consent_at=?, consent_docs=? WHERE user_id=?",
                           (version, at if at is not None else time.time(), ",".join(CONSENT_DOCUMENTS), user_id))
        connection.commit()
        return _consent(connection.execute("SELECT * FROM profile_extras WHERE user_id=?", (user_id,)).fetchone())
    finally:
        connection.close()


def set_institution(user_id: str, institution: str, at: Optional[float] = None) -> None:
    institution = (institution or "").strip().lower()[:40]
    if not user_id or not institution:
        return
    connection = _connection()
    if not connection:
        return
    try:
        _row(connection, user_id)
        connection.execute("UPDATE profile_extras SET institution=?, institution_at=? WHERE user_id=?",
                           (institution, at or time.time(), user_id))
        connection.commit()
    finally:
        connection.close()


def set_study_selection(user_id: str, institution: str, group: str) -> bool:
    """Сохранить проверенную пару вуз/группа одной транзакцией."""
    if not user_id:
        return False
    connection = _connection()
    if not connection:
        return False
    now = time.time()
    try:
        with connection:
            updated = connection.execute("UPDATE users SET study_group=?, updated_at=? WHERE id=?",
                                         (group, now, user_id))
            if not updated.rowcount:
                return False
            _row(connection, user_id)
            connection.execute("UPDATE profile_extras SET institution=?, institution_at=? WHERE user_id=?",
                               (institution, now, user_id))
        return True
    except sqlite3.Error as error:
        log.warning("profile: study selection could not be saved (%s)", type(error).__name__)
        return False
    finally:
        connection.close()


def set_language(user_id: str, choice: str, at: Optional[float] = None) -> tuple[bool, dict[str, Any]]:
    """Язык интерфейса аккаунта: choice — код или «» («как на телефоне»). Как у настроек, побеждает последнее изменение:
    (изменилось ли, {"value", "at"}). Устаревшее значение (телефон, пролежавший офлайн) не применяется."""
    choice = (choice or "").strip().lower()
    if choice and choice not in LANGUAGES:
        raise SyncError("Такого языка нет.")
    if not user_id:
        raise SyncError("Профиль не найден.")
    stamp = min(at or time.time(), time.time() + 60)
    connection = _connection()
    if not connection:
        raise SyncError("Синхронизация временно недоступна.")
    try:
        connection.execute("BEGIN IMMEDIATE")
        row = _row(connection, user_id)
        changed = stamp >= float(row["language_at"] or 0)
        if changed:
            connection.execute("UPDATE profile_extras SET language=?, language_at=? WHERE user_id=?", (choice, stamp, user_id))
        connection.commit()
        row = connection.execute("SELECT * FROM profile_extras WHERE user_id=?", (user_id,)).fetchone()
        return changed, {"value": row["language"], "at": row["language_at"]}
    finally:
        connection.close()


def set_settings(user_id: str, changes: dict[str, Any], at: Optional[float] = None) -> dict[str, dict[str, Any]]:
    """Меняет общие настройки. Значение с более ранним временем, чем уже сохранённое, отбрасываем:
    так телефон, пролежавший неделю офлайн, не вернёт старые значения."""
    if not user_id:
        raise SyncError("Профиль не найден.")
    stamp = min(at or time.time(), time.time() + 60)
    clean = {}
    for key, value in (changes or {}).items():
        kind = SETTINGS.get(key)
        if kind is None or not isinstance(value, kind):
            raise SyncError(f"Неизвестная настройка: {key}")
        clean[key] = value
    connection = _connection()
    if not connection:
        raise SyncError("Синхронизация временно недоступна.")
    try:
        connection.execute("BEGIN IMMEDIATE")
        current = _settings(_row(connection, user_id))
        for key, value in clean.items():
            if stamp >= float(current.get(key, {}).get("at", 0)):
                current[key] = {"value": value, "at": stamp}
        connection.execute("UPDATE profile_extras SET settings_json=? WHERE user_id=?",
                           (json.dumps(current, ensure_ascii=False), user_id))
        connection.commit()
    finally:
        connection.close()
    return current


# ── Аватар ──────────────────────────────────────────────────────────────────

def _image_kind(data: bytes) -> Optional[tuple[str, str]]:
    for magic, kind in IMAGE_TYPES.items():
        if data.startswith(magic):
            return kind
    if data[:4] == b"RIFF" and data[8:12] == b"WEBP":
        return "webp", "image/webp"
    return None


def _host_allowed(url: str, source: str) -> bool:
    parsed = urlparse(url or "")
    host = (parsed.hostname or "").lower()
    if parsed.scheme != "https" or not host or parsed.username or parsed.password:
        return False
    return any(host == allowed or host.endswith("." + allowed) for allowed in AVATAR_HOSTS.get(source, ()))


_IMAGE_FORMATS = ("JPEG", "PNG", "WEBP")      # другие декодеры Pillow до фото не доходят


def clean_image(data: bytes) -> tuple[bytes, tuple[str, str]]:
    """Перекодирует фото и возвращает (байты, (расширение, mime)).

    Так из файла уходят метаданные — EXIF с моделью телефона и GPS-координатами места съёмки — и всё, что
    дописано за картинкой (файл-«полиглот»: JPEG и одновременно HTML или архив). Прозрачные — в PNG, остальные — в JPEG.
    """
    from PIL import Image, ImageOps

    not_photo = SyncError("Это не фото (нужен JPEG, PNG или WebP).")
    if not _image_kind(data):
        raise not_photo
    try:
        with Image.open(io.BytesIO(data), formats=_IMAGE_FORMATS) as probe:
            if probe.width * probe.height > MAX_AVATAR_PIXELS:
                raise SyncError("Фото слишком большое: уменьшите его и загрузите снова.")
            probe.verify()
        with Image.open(io.BytesIO(data), formats=_IMAGE_FORMATS) as source:
            image = ImageOps.exif_transpose(source)          # поворот из EXIF применяем, сам EXIF — нет
            image.thumbnail((MAX_AVATAR_SIDE, MAX_AVATAR_SIDE))
            alpha = image.mode in ("RGBA", "LA", "PA") or (image.mode == "P" and "transparency" in image.info)
            out = io.BytesIO()
            if alpha:
                image.convert("RGBA").save(out, "PNG", optimize=True)
                return out.getvalue(), ("png", "image/png")
            image.convert("RGB").save(out, "JPEG", quality=88, optimize=True)
            return out.getvalue(), ("jpg", "image/jpeg")
    except SyncError:
        raise
    except (OSError, ValueError, SyntaxError, Image.DecompressionBombError) as error:
        raise not_photo from error


def _store(user_id: str, data: bytes, source: str, ref: str) -> float:
    if not _image_kind(data):
        raise SyncError("Это не фото (нужен JPEG, PNG или WebP).")
    if len(data) > MAX_AVATAR_BYTES:
        raise SyncError("Фото больше 2 МБ.")
    data, kind = clean_image(data)
    # Прежнее фото держим в памяти, пока новое не записано: сбой записи (нет места на диске, сбой ФС)
    # не должен уничтожать фото, которое профиль всё ещё показывает по старой версии.
    previous = users.load_avatar(user_id)
    users.remove_avatar_files(user_id)
    if not users.save_avatar(user_id, data, kind[0]):
        if previous:
            users.save_avatar(user_id, previous[0], previous[1])   # вернуть прежнее фото на место
        raise SyncError("Фото не сохранилось.")
    now = time.time()
    connection = _connection()
    if connection:
        try:
            _row(connection, user_id)
            connection.execute("UPDATE profile_extras SET avatar_source=?, avatar_ref=?, avatar_at=?, avatar_checked_at=? "
                               "WHERE user_id=?", (source, ref[:500], now, now, user_id))
            connection.commit()
        finally:
            connection.close()
    return now


def upload_avatar(user_id: str, data: bytes) -> float:
    """Фото, выбранное в приложении: главнее фото из мессенджеров."""
    return _store(user_id, data, "upload", "upload")


def delete_avatar(user_id: str) -> None:
    users.clear_avatar(user_id)
    connection = _connection()
    if not connection:
        return
    try:
        _row(connection, user_id)
        # Удалили сами — фото из мессенджера не подставляем снова, пока его не сменят там.
        connection.execute("UPDATE profile_extras SET avatar_source='removed', avatar_at=?, avatar_checked_at=? "
                           "WHERE user_id=?", (time.time(), time.time(), user_id))
        connection.commit()
    finally:
        connection.close()


def needs_messenger_avatar(user_id: str, source: str, url: str) -> bool:
    """Стоит ли скачивать фото из мессенджера: своё фото главнее, то же фото не качаем повторно."""
    if not user_id or not _host_allowed(url, source):
        return False
    # Заглушки ВК «нет фото» (фотоаппарат, «страница удалена») аватаром не делаем.
    if any(stub in url for stub in ("/images/camera_", "/images/deactivated", "/images/community_")):
        return False
    connection = _connection()
    if not connection:
        return False
    try:
        row = connection.execute("SELECT * FROM profile_extras WHERE user_id=?", (user_id,)).fetchone()
    finally:
        connection.close()
    if not row or not row["avatar_source"]:
        return True
    if row["avatar_source"] == "upload":
        return False
    if row["avatar_source"] == "removed":
        return row["avatar_ref"] != url             # поменял фото в мессенджере — покажем новое
    if row["avatar_ref"] == url:
        return False
    return time.time() - row["avatar_checked_at"] > AVATAR_RECHECK or row["avatar_source"] != source


def _download_url(source: str, url: str) -> str:
    match = TELEGRAM_USERPIC.match(url) if source == "telegram" else None
    return match.group(1) + ".jpg" if match else url


def _raster_from_svg(data: bytes) -> Optional[bytes]:
    """SVG не храним и не рисуем; бывает, что внутри лежит JPEG или PNG — берём только его."""
    head = data[:1024].lstrip().lower()
    if not (head.startswith(b"<svg") or head.startswith(b"<?xml")):
        return None
    found = SVG_RASTER.search(data)
    if not found:
        raise SyncError("в мессенджере нет фото (пришла заглушка SVG)")
    try:
        raster = base64.b64decode(re.sub(rb"\s", b"", found.group(1)), validate=True)
    except (ValueError, binascii.Error):
        return None
    return raster if _image_kind(raster) else None


async def fetch_messenger_avatar(user_id: str, source: str, url: str) -> bool:
    """Скачивает фото из Telegram или ВК. Перенаправления проходим сами (Telegram отправляет
    на свой CDN): каждый следующий адрес снова сверяется со списком серверов."""
    import httpx

    if not needs_messenger_avatar(user_id, source, url):
        return False
    key = (user_id, url)
    missed = _AVATAR_MISSES.get(key)
    if missed and time.time() - missed < AVATAR_RECHECK:
        return False
    try:
        target, data = _download_url(source, url), b""
        async with httpx.AsyncClient(timeout=10, follow_redirects=False) as client:
            for _ in range(MAX_AVATAR_REDIRECTS + 1):
                async with client.stream("GET", target) as response:
                    if response.status_code in (301, 302, 303, 307, 308):
                        target = urljoin(target, response.headers.get("location", ""))
                        if not _host_allowed(target, source):
                            raise SyncError("фото ведёт на сервер не из списка")
                        continue
                    if response.status_code != 200:
                        raise SyncError(f"HTTP {response.status_code}")
                    chunks, size = [], 0
                    async for chunk in response.aiter_bytes():
                        size += len(chunk)
                        if size > MAX_AVATAR_BYTES:
                            raise SyncError("Фото больше 2 МБ.")
                        chunks.append(chunk)
                    data = b"".join(chunks)
                    break
            else:
                raise SyncError("слишком много перенаправлений")
        if not _image_kind(data):
            data = _raster_from_svg(data) or data
        _store(user_id, data, source, url)
        _AVATAR_MISSES.pop(key, None)
        return True
    except (httpx.HTTPError, SyncError) as error:
        if len(_AVATAR_MISSES) > 5000:
            _AVATAR_MISSES.clear()
        _AVATAR_MISSES[key] = time.time()
        log.info("profile_sync: фото из %s не скачано: %r", source, error)
        return False


def avatar_payload(user_id: str) -> Optional[dict[str, Any]]:
    """Фото для клиента: base64 и тип. Клиент кэширует его по версии (времени изменения)."""
    found = users.load_avatar(user_id)
    if not found:
        return None
    data, extension = found
    kind = _image_kind(data)
    mime = kind[1] if kind else f"image/{'jpeg' if extension == 'jpg' else extension}"
    return {"mime": mime, "data": base64.b64encode(data).decode(), "version": public(user_id)["avatar"]["version"]}


# ── Объединение и удаление аккаунтов (вызывается из users.py) ────────────────

def avatar_newer(connection: sqlite3.Connection, first_id: str, second_id: str) -> bool:
    """Фото first_id свежее, чем у second_id (по времени изменения)."""
    tables = {row[0] for row in connection.execute("SELECT name FROM sqlite_master WHERE type='table'")}
    if "profile_extras" not in tables:
        return False
    stamps = {row["user_id"]: row["avatar_at"] for row in connection.execute(
        "SELECT user_id, avatar_at FROM profile_extras WHERE user_id IN (?, ?)", (first_id, second_id))}
    return stamps.get(first_id, 0) > stamps.get(second_id, 0)


def merge_rows(connection: sqlite3.Connection, primary_id: str, other_id: str) -> None:
    """Дубликаты профиля: настройки — по времени изменения, вуз и аватар — более свежие."""
    tables = {row[0] for row in connection.execute("SELECT name FROM sqlite_master WHERE type='table'")}
    if "profile_extras" not in tables:
        return
    mine = connection.execute("SELECT * FROM profile_extras WHERE user_id=?", (primary_id,)).fetchone()
    theirs = connection.execute("SELECT * FROM profile_extras WHERE user_id=?", (other_id,)).fetchone()
    if not theirs:
        return
    if not mine:
        connection.execute("UPDATE profile_extras SET user_id=? WHERE user_id=?", (primary_id, other_id))
        return
    settings = _settings(mine)
    for key, value in _settings(theirs).items():
        if float(value.get("at", 0)) > float(settings.get(key, {}).get("at", 0)):
            settings[key] = value
    institution, institution_at = mine["institution"], mine["institution_at"]
    if theirs["institution_at"] > institution_at and theirs["institution"]:
        institution, institution_at = theirs["institution"], theirs["institution_at"]
    avatar = (mine["avatar_source"], mine["avatar_ref"], mine["avatar_at"], mine["avatar_checked_at"])
    if theirs["avatar_at"] > mine["avatar_at"] and theirs["avatar_source"]:
        avatar = (theirs["avatar_source"], theirs["avatar_ref"], theirs["avatar_at"], theirs["avatar_checked_at"])
    # Согласие: остаётся самое свежее — вошедший в старый аккаунт с новым устройством не должен принимать всё заново.
    consent = (mine["consent_version"], mine["consent_at"], mine["consent_docs"])
    if theirs["consent_at"] > mine["consent_at"]:
        consent = (theirs["consent_version"], theirs["consent_at"], theirs["consent_docs"])
    connection.execute(
        "UPDATE profile_extras SET institution=?, institution_at=?, settings_json=?, avatar_source=?, avatar_ref=?, "
        "avatar_at=?, avatar_checked_at=?, consent_version=?, consent_at=?, consent_docs=? WHERE user_id=?",
        (institution, institution_at, json.dumps(settings, ensure_ascii=False), *avatar, *consent, primary_id))
    connection.execute("DELETE FROM profile_extras WHERE user_id=?", (other_id,))
