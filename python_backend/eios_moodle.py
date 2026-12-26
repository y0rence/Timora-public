"""
Курсы ЭИОС СибГУТИ (eios.sibsutis.ru, Moodle) для мини-аппа: материалы, файлы и тесты.

Работаем через официальный API мобильного приложения Moodle (сервис moodle_mobile_app) —
тот же, которым пользуется приложение Moodle для телефона. Вход повторяет его путь:
на этом сайте включён «вход через встроенный браузер», поэтому мы открываем
admin/tool/mobile/launch.php, входим обычной формой и получаем ключ доступа (token)
из перенаправления moodlemobile://token=… Если этот путь сайт не поддержит, пробуем
login/token.php.

Пароль студента уходит в ЭИОС один раз и нигде не сохраняется. Храним только ключ
доступа — в зашифрованном виде (AES-GCM, USER_DATA_KEY), по одному на пользователя
мессенджера. Выход из ЭИОС в мини-аппе удаляет ключ.

Сайт вуза отвечает только из России, поэтому все запросы идут через те же прокси, что
и к sibsutis.ru (PROXY_HOST, PROXY_HOST_2 …).

Всё содержимое курсов — HTML, который пишут преподаватели. Он попадает в страницу
мини-аппа, поэтому проходит через белый список тегов и атрибутов (clean_html): скрипты,
обработчики событий и опасные ссылки вырезаются, классы и id получают префикс «m-»,
чтобы не пересекаться с интерфейсом. Файлы и картинки отдаются через наш прокси по
подписанной ссылке (file_link): ключ доступа в браузер не попадает.
"""

from __future__ import annotations

from contextlib import closing
import asyncio
import base64
import binascii
import hashlib
import hmac
import json
import logging
import os
import re
import secrets
import sqlite3
import time
from typing import Any, AsyncIterator, Optional
from urllib.parse import parse_qs, quote, unquote, urljoin, urlparse

import aiohttp
from bs4 import BeautifulSoup, Comment

import eios_client
import users
import field_crypto
import sqlite_db

log = logging.getLogger("native-api.eios-moodle")

BASE = os.environ.get("EIOS_MOODLE_BASE", "https://eios.sibsutis.ru").rstrip("/")
HOST = urlparse(BASE).hostname or ""
SERVICE = "moodle_mobile_app"
URL_SCHEME = "moodlemobile"
FILE_PREFIX = "/api/mini/eios/file/"
FORGOT_URL = "https://sibsutis.ru/auth/?forgot_password=yes"

# Ссылка на файл живёт от 12 до 24 часов: срок округлён до половины суток, поэтому
# в пределах этого окна адрес одинаковый и браузер берёт картинки из кэша.
LINK_WINDOW = 12 * 3600
REQUEST_TIMEOUT = aiohttp.ClientTimeout(total=25, connect=12)
FILE_TIMEOUT = aiohttp.ClientTimeout(total=None, connect=15, sock_read=90)
UA = ("Mozilla/5.0 (Linux; Android 13; Pixel 7) AppleWebKit/537.36 (KHTML, like Gecko) "
      "Chrome/124.0 Mobile Safari/537.36")

_STATE: dict[str, Any] = {"db": ""}
_CACHE: dict[tuple, tuple[float, Any]] = {}
_CACHE_LIMIT = 400


class MoodleError(Exception):
    """Понятная студенту ошибка ЭИОС."""

    def __init__(self, message: str, code: str = ""):
        super().__init__(message)
        self.code = code


class MoodleAuthError(MoodleError):
    """Неверный e-mail или пароль."""


class MoodleThrottled(MoodleError):
    """Слишком много неверных входов по этому логину через Timora: в вуз не ходим — это защита от подбора пароля."""


class MoodleNoAccess(MoodleError):
    """ЭИОС не пускает именно эту учётную запись в API приложений: роль без права на мобильный ключ, не принято
    соглашение, требуется смена пароля. Это не сбой сервера — повтор через минуту не поможет, нужен шаг на сайте."""


# Коды token.php, которые означают «этой учётной записи нельзя», а не «ЭИОС не отвечает».
# cannotcreatetoken — у роли аккаунта на уровне всего сайта нет права moodle/webservice:createmobiletoken
# (lib/externallib.php, external_generate_token_for_current_user); usernotallowed и missingrequiredcapability —
# мобильный сервис ограничен списком людей или правом; остальные — аккаунт не готов: не подтверждена почта,
# не принято соглашение, требуется смена пароля. Это настройки ЭИОС: из приложения их не изменить.
_NO_ACCESS_CODES = frozenset({"cannotcreatetoken", "servicenotavailable", "usernotfullysetup", "forcepasswordchangenotice",
                              "sitepolicynotagreed", "restoredaccountresetpassword", "usernotallowed",
                              "missingrequiredcapability", "usernotconfirmed", "passwordisexpired"})
# Права сервиса: в сообщении Moodle к ним нет ничего личного (название сервиса или права) — его пишем в журнал.
_CAPABILITY_CODES = frozenset({"cannotcreatetoken", "usernotallowed", "missingrequiredcapability", "servicenotavailable"})
NO_MOBILE_ACCESS = ("ЭИОС не разрешает этой учётной записи вход из приложений: у её роли на сайте нет доступа "
                    "к мобильному API. Задания из курсов видны на сайте eios.sibsutis.ru, а для входа из "
                    "приложения доступ открывает администратор ЭИОС.")
_ACCOUNT_NOT_READY = {
    "usernotconfirmed": "Почта этого аккаунта не подтверждена в ЭИОС. Подтвердите её на сайте eios.sibsutis.ru "
                        "и повторите вход.",
    "passwordisexpired": "Срок действия пароля ЭИОС истёк. Смените его на сайте eios.sibsutis.ru и войдите снова.",
}


class MoodleTokenExpired(MoodleError):
    """Ключ доступа отозван или истёк — нужно войти заново."""

    def __init__(self):
        super().__init__("Вход в ЭИОС устарел. Войдите заново.", "invalidtoken")


class _Network(MoodleError):
    """Нет связи через этот прокси — можно попробовать следующий."""


# ── Хранение ключей доступа ─────────────────────────────────────────────────

def configure(db_path: str) -> None:
    _STATE["db"] = db_path or ""
    if not _STATE["db"]:
        return
    with closing(_db()) as db, db:
        db.execute(
            "CREATE TABLE IF NOT EXISTS eios_moodle("
            "owner TEXT PRIMARY KEY, username TEXT NOT NULL, token_enc TEXT NOT NULL, "
            "userid INTEGER NOT NULL, fullname TEXT, created_at REAL, used_at REAL)"
        )


def _db() -> sqlite3.Connection:
    connection = sqlite_db.connect(_STATE["db"], timeout=30, row=False)
    try:
        connection.execute("PRAGMA journal_mode=WAL")
    except BaseException:
        connection.close()
        raise
    return connection


def owner_key(user: dict[str, Any]) -> str:
    return f"{user['platform']}:{user['id']}"


def save_session(owner: str, username: str, token: str, userid: int, fullname: str) -> None:
    encrypted = users.encrypt(token)
    if not encrypted:
        # Без ключа шифрования ключ доступа не храним вовсе — открытым текстом нельзя.
        raise MoodleError("Вход в ЭИОС временно недоступен: сервер не настроен для хранения ключей.")
    now = time.time()
    with closing(_db()) as db, db:
        db.execute(
            "INSERT INTO eios_moodle(owner, username, token_enc, userid, fullname, created_at, used_at) "
            "VALUES(?,?,?,?,?,?,?) ON CONFLICT(owner) DO UPDATE SET username=excluded.username, "
            "token_enc=excluded.token_enc, userid=excluded.userid, fullname=excluded.fullname, "
            "created_at=excluded.created_at, used_at=excluded.used_at",
            (owner, field_crypto.seal(username), encrypted, int(userid), field_crypto.seal(fullname), now, now),
        )
    _drop_cache(owner)


def session(owner: str) -> Optional[dict[str, Any]]:
    """Сохранённый вход: {'token', 'userid', 'username', 'fullname'} или None."""
    if not _STATE["db"]:
        return None
    with closing(_db()) as db, db:
        row = db.execute(
            "SELECT username, token_enc, userid, fullname FROM eios_moodle WHERE owner=?", (owner,)
        ).fetchone()
    if not row:
        return None
    token = users.decrypt(row[1])
    if not token:
        return None
    return {"username": row[0], "token": token, "userid": int(row[2]), "fullname": row[3] or ""}


def drop_session(owner: str) -> None:
    if _STATE["db"]:
        with closing(_db()) as db, db:
            db.execute("DELETE FROM eios_moodle WHERE owner=?", (owner,))
    _drop_cache(owner)


def _cached(key: tuple, ttl: float):
    hit = _CACHE.get(key)
    return hit[1] if hit and hit[0] > time.time() else None


def _remember(key: tuple, value: Any, ttl: float) -> Any:
    if len(_CACHE) >= _CACHE_LIMIT:
        now = time.time()
        for stale in [k for k, (expires, _) in _CACHE.items() if expires <= now] or list(_CACHE)[:50]:
            _CACHE.pop(stale, None)
    _CACHE[key] = (time.time() + ttl, value)
    return value


def _drop_cache(owner: str) -> None:
    for cache_key in [k for k in _CACHE if k and k[0] == owner]:
        _CACHE.pop(cache_key, None)


# ── Подписанные ссылки на файлы ─────────────────────────────────────────────

def _link_cipher():
    from cryptography.hazmat.primitives.ciphers.aead import AESGCM

    key = users.derived_key(b"timora-eios-file-links-v1")
    if not key:
        raise MoodleError("Файлы ЭИОС временно недоступны.")
    return AESGCM(key), key


def _b64(data: bytes) -> str:
    return base64.urlsafe_b64encode(data).rstrip(b"=").decode()


def _unb64(text: str) -> bytes:
    return base64.urlsafe_b64decode(text + "=" * (-len(text) % 4))


def file_name(url: str) -> str:
    name = unquote(urlparse(url).path.rsplit("/", 1)[-1]) or "file"
    return re.sub(r"[\x00-\x1f/\\]+", "_", name)[:160]


def file_link(owner: str, url: str, name: str = "") -> str:
    """Адрес файла ЭИОС через наш прокси. Содержимое ссылки зашифровано: из неё не видно,
    чей это ключ и какой файл, а подделать или продлить её нельзя."""
    cipher, key = _link_cipher()
    expires = (int(time.time()) // LINK_WINDOW + 2) * LINK_WINDOW
    payload = json.dumps([owner, url, expires], ensure_ascii=False, separators=(",", ":")).encode()
    # Одинаковый файл в одном окне — одинаковая ссылка (nonce выводится из содержимого).
    nonce = hashlib.sha256(key + payload).digest()[:12]
    ref = _b64(nonce + cipher.encrypt(nonce, payload, b"eios-file"))
    return f"{FILE_PREFIX}{ref}/{quote(name or file_name(url), safe='')}"


def open_link(ref: str) -> Optional[tuple[str, str]]:
    """(owner, url) по ссылке или None, если она поддельная или истекла."""
    try:
        cipher, _ = _link_cipher()
        raw = _unb64(ref)
        owner, url, expires = json.loads(cipher.decrypt(raw[:12], raw[12:], b"eios-file"))
    except Exception:      # подделка, обрезанная ссылка, чужой ключ — для нас одно и то же
        return None
    if not isinstance(expires, int) or expires < time.time():
        return None
    if urlparse(url).hostname != HOST:
        return None
    return str(owner), str(url)


# ── HTTP ─────────────────────────────────────────────────────────────────────

def _proxies() -> list[Optional[str]]:
    found = eios_client._proxies()
    if found:
        # Выпавший прокси пропускаем, пока есть живой (eios_client.PROXY_COOLDOWN): запрос не ждёт его таймаута.
        return eios_client._without_paused(found)
    # Для локальной проверки без прокси (сайт доступен напрямую) — только по явному флагу.
    return [None] if os.environ.get("EIOS_MOODLE_DIRECT") == "1" else []


_CLIENTS: dict[Optional[str], aiohttp.ClientSession] = {}


def _client(proxy: Optional[str]) -> aiohttp.ClientSession:
    """Общая сессия на прокси: соединения переиспользуются, запрос не ждёт нового рукопожатия."""
    client = _CLIENTS.get(proxy)
    if client is None or client.closed:
        client = aiohttp.ClientSession(headers={"User-Agent": UA, "Accept-Language": "ru-RU,ru;q=0.9"})
        _CLIENTS[proxy] = client
    return client


async def close() -> None:
    for client in list(_CLIENTS.values()):
        await client.close()
    _CLIENTS.clear()


async def _post_form(url: str, fields: list[tuple[str, str]], retry: bool = True) -> str:
    """POST формы через прокси. Изменяющие запросы (ответы теста) повторяем только если
    соединение не установилось: иначе сервер мог уже принять их, и повтор задвоит действие."""
    proxies = _proxies()
    if not proxies:
        raise MoodleError("ЭИОС временно недоступен.")
    for proxy in proxies:
        try:
            async with _client(proxy).post(url, data=fields, proxy=proxy, timeout=REQUEST_TIMEOUT) as response:
                if response.status >= 500:
                    raise _Network(f"ЭИОС ответил ошибкой {response.status}")
                return await response.text(errors="replace")
        except (aiohttp.ClientConnectorError, aiohttp.ClientProxyConnectionError) as error:
            eios_client._pause_proxy(proxy, error)
            continue
        except (_Network, aiohttp.ClientError, asyncio.TimeoutError) as error:
            # _Network без причины — ошибка 5xx самого сайта: прокси при ней жив, на паузу его не ставим.
            eios_client._pause_proxy(proxy, error.__cause__ if isinstance(error, _Network) else error)
            if not retry:
                break
    raise MoodleError("Нет связи с ЭИОС. Попробуйте ещё раз.")


class _Browser:
    """Одна cookie-сессия через один прокси — как встроенный браузер приложения Moodle.
    Перенаправления проходим сами: последнее ведёт на moodlemobile://, а это не адрес сайта."""

    def __init__(self, proxy: Optional[str]):
        self.proxy = proxy
        self.session: Optional[aiohttp.ClientSession] = None

    async def __aenter__(self):
        self.session = aiohttp.ClientSession(
            headers={"User-Agent": UA, "Accept-Language": "ru-RU,ru;q=0.9",
                     "Accept": "text/html,application/xhtml+xml"},
            cookie_jar=aiohttp.CookieJar(unsafe=True),
        )
        return self

    async def __aexit__(self, *exc):
        await self.session.close()

    async def go(self, method: str, url: str, data: Optional[dict] = None) -> dict[str, Any]:
        for _ in range(10):
            try:
                async with self.session.request(method, url, data=data, proxy=self.proxy,
                                                allow_redirects=False, timeout=REQUEST_TIMEOUT) as response:
                    status = response.status
                    location = response.headers.get("Location", "")
                    text = await response.text(errors="replace")
            except (aiohttp.ClientError, asyncio.TimeoutError) as error:
                raise _Network("Нет связи с ЭИОС") from error
            if location.startswith(f"{URL_SCHEME}://"):
                return {"status": status, "url": url, "text": text, "app": location}
            if status in (301, 302, 303, 307, 308) and location:
                url = urljoin(url, location)
                if status in (301, 302, 303):
                    method, data = "GET", None
                continue
            if status >= 500:
                raise _Network(f"ЭИОС ответил ошибкой {status}")
            app = re.search(rf"{URL_SCHEME}://token=[A-Za-z0-9+/=]+", text)
            return {"status": status, "url": url, "text": text, "app": app.group(0) if app else ""}
        raise MoodleError("ЭИОС зациклил перенаправления при входе.")


# ── Вход ─────────────────────────────────────────────────────────────────────

_LOGIN_ERRORS = ("неверный логин", "неверное имя", "неправильный логин", "invalid login",
                 "неверный пароль", "неверный e-mail")


def _login_form(html: str) -> Optional[dict[str, Any]]:
    soup = BeautifulSoup(html, "html.parser")
    form = soup.find("form", id="login") or next(
        (f for f in soup.find_all("form") if f.find("input", attrs={"name": "password"})), None)
    if not form:
        return None
    hidden = {i["name"]: i.get("value", "") for i in form.find_all("input", attrs={"type": "hidden"}) if i.get("name")}
    return {"action": urljoin(BASE + "/login/index.php", form.get("action") or "/login/index.php"), "hidden": hidden}


def _login_error(html: str) -> str:
    soup = BeautifulSoup(html, "html.parser")
    box = soup.find(id="loginerrormessage") or soup.select_one(".loginerrors, .alert-danger")
    text = box.get_text(" ", strip=True) if box else ""
    if text:
        return text
    low = html.lower()
    return "Неверный e-mail или пароль ЭИОС" if any(m in low for m in _LOGIN_ERRORS) else ""


def _decode_app_token(app_url: str, passport: str) -> str:
    raw = app_url.split("token=", 1)[-1]
    try:
        parts = base64.b64decode(raw + "=" * (-len(raw) % 4)).decode().split(":::")
    except (binascii.Error, UnicodeDecodeError):
        raise MoodleError("ЭИОС вернул непонятный ответ при входе.")
    if len(parts) < 2 or not re.fullmatch(r"[0-9a-f]{32}", parts[1]):
        raise MoodleError("ЭИОС вернул непонятный ответ при входе.")
    signature = parts[0]
    expected = {hashlib.md5((root + passport).encode()).hexdigest() for root in (BASE, BASE.replace("https://", "http://"))}
    if signature not in expected:
        raise MoodleError("ЭИОС вернул ключ, который не относится к этому входу.")
    return parts[1]


class _NoBrowserLogin(Exception):
    """Сайт не отдал ключ через launch.php — пробуем token.php."""


async def _browser_login(proxy: Optional[str], username: str, password: str) -> str:
    passport = secrets.token_hex(8)
    launch = (f"{BASE}/admin/tool/mobile/launch.php?service={SERVICE}"
              f"&passport={passport}&urlscheme={URL_SCHEME}")
    async with _Browser(proxy) as browser:
        page = await browser.go("GET", launch)
        if page["app"]:
            return _decode_app_token(page["app"], passport)
        form = await asyncio.to_thread(_login_form, page["text"])
        if not form:
            raise _NoBrowserLogin()
        if "g-recaptcha" in page["text"] or "recaptcha" in form["hidden"]:
            raise MoodleError("На сайте ЭИОС включена проверка «я не робот». Войдите на сайте, а потом повторите.")
        page = await browser.go("POST", form["action"], {**form["hidden"], "username": username, "password": password})
        if page["app"]:
            return _decode_app_token(page["app"], passport)
        if await asyncio.to_thread(_login_form, page["text"]):
            raise MoodleAuthError(await asyncio.to_thread(_login_error, page["text"]) or "Неверный e-mail или пароль ЭИОС")
        final = page["url"]
        if "/user/policy.php" in final or "/admin/tool/policy/" in final:
            raise MoodleNoAccess("ЭИОС просит принять соглашение. Войдите один раз на сайте eios.sibsutis.ru, потом повторите.",
                                 "sitepolicynotagreed")
        if "change_password" in final:
            raise MoodleNoAccess("ЭИОС просит сменить пароль. Смените его на сайте и войдите снова.",
                                 "forcepasswordchangenotice")
        raise _NoBrowserLogin()


async def _token_login(username: str, password: str) -> str:
    text = await _post_form(f"{BASE}/login/token.php",
                            [("username", username), ("password", password), ("service", SERVICE)])
    try:
        payload = json.loads(text)
    except ValueError:
        raise MoodleError("ЭИОС вернул непонятный ответ при входе.")
    token = str(payload.get("token") or "")
    if re.fullmatch(r"[0-9a-f]{32}", token):
        return token
    code = str(payload.get("errorcode") or "")
    if code == "invalidlogin":
        raise MoodleAuthError("Неверный e-mail или пароль ЭИОС")
    if code in _CAPABILITY_CODES:
        # Что именно ответил ЭИОС о правах сервиса — в журнал: там название сервиса или права, ничего личного.
        log.info("ЭИОС token.php: %s (%s)", code, _plain(payload.get("message") or payload.get("error") or "")[:160])
        raise MoodleNoAccess(NO_MOBILE_ACCESS, code)
    if code in _NO_ACCESS_CODES:
        raise MoodleNoAccess(_ACCOUNT_NOT_READY.get(code) or _plain(payload.get("error") or "") or NO_MOBILE_ACCESS, code)
    raise MoodleError(_plain(payload.get("error") or "") or "ЭИОС не разрешил вход.", code)


async def login(username: str, password: str) -> dict[str, Any]:
    """Вход студента. Возвращает {'token', 'userid', 'fullname', 'username'}."""
    username = (username or "").strip()
    if not username or not password:
        raise MoodleAuthError("Введите e-mail и пароль ЭИОС")
    proxies = _proxies()
    if not proxies:
        raise MoodleError("ЭИОС временно недоступен.")
    # Подбор пароля через Timora не проходит и здесь: тот же счётчик неверных входов, что у оценок и справок.
    if eios_client.login_blocked(username):
        raise MoodleThrottled("Слишком много неверных попыток входа в ЭИОС. Подождите 15 минут и проверьте пароль.")
    token = ""
    try:
        for proxy in proxies:
            try:
                token = await _browser_login(proxy, username, password)
                break
            except _Network as error:
                eios_client._pause_proxy(proxy, error.__cause__)
                continue
            except _NoBrowserLogin:
                token = await _token_login(username, password)
                break
    except MoodleAuthError:
        eios_client.note_login_failure(username)
        raise
    if not token:
        raise MoodleError("Нет связи с ЭИОС. Попробуйте ещё раз.")
    eios_client.note_login_success(username)
    info = await call(token, "core_webservice_get_site_info")
    functions = {f.get("name") for f in info.get("functions") or [] if isinstance(f, dict)}
    if functions:
        log.info("ЭИОС: вход выполнен, доступно функций API: %d", len(functions))
    return {"token": token, "userid": int(info.get("userid") or 0),
            "fullname": str(info.get("fullname") or ""), "username": username}


# ── Вызовы API ──────────────────────────────────────────────────────────────

def _flatten(value: Any, prefix: str = "") -> list[tuple[str, str]]:
    """Параметры в виде, который понимает Moodle: courseids[0]=5, data[0][name]=…"""
    if isinstance(value, dict):
        out: list[tuple[str, str]] = []
        for key, item in value.items():
            out += _flatten(item, f"{prefix}[{key}]" if prefix else str(key))
        return out
    if isinstance(value, (list, tuple)):
        out = []
        for index, item in enumerate(value):
            out += _flatten(item, f"{prefix}[{index}]")
        return out
    if value is None:
        return []
    if isinstance(value, bool):
        return [(prefix, "1" if value else "0")]
    return [(prefix, str(value))]


async def call(token: str, function: str, _mutating: bool = False, **params: Any) -> Any:
    fields = [("wstoken", token), ("wsfunction", function), ("moodlewsrestformat", "json")] + _flatten(params)
    text = await _post_form(f"{BASE}/webservice/rest/server.php", fields, retry=not _mutating)
    try:
        payload = json.loads(text)
    except ValueError:
        raise MoodleError("ЭИОС вернул непонятный ответ. Попробуйте позже.")
    if isinstance(payload, dict) and payload.get("exception"):
        code = str(payload.get("errorcode") or "")
        if code in ("invalidtoken", "invalidtokensession"):
            raise MoodleTokenExpired()
        raise MoodleError(_plain(payload.get("message") or "") or "ЭИОС не выполнил запрос.", code)
    return payload


async def _call(owner: str, function: str, _mutating: bool = False, **params: Any) -> Any:
    saved = session(owner)
    if not saved:
        raise MoodleTokenExpired()
    try:
        return await call(saved["token"], function, _mutating, **params)
    except MoodleTokenExpired:
        drop_session(owner)
        raise


def _userid(owner: str) -> int:
    saved = session(owner)
    if not saved:
        raise MoodleTokenExpired()
    return saved["userid"]


# ── Очистка HTML ────────────────────────────────────────────────────────────

_ALLOWED = {
    "a", "abbr", "address", "b", "bdi", "bdo", "blockquote", "br", "caption", "center", "cite", "code",
    "col", "colgroup", "dd", "del", "details", "dfn", "div", "dl", "dt", "em", "fieldset", "figcaption",
    "figure", "font", "h1", "h2", "h3", "h4", "h5", "h6", "hr", "i", "img", "input", "ins", "kbd", "label",
    "legend", "li", "mark", "ol", "optgroup", "option", "p", "picture", "pre", "q", "rp", "rt", "ruby", "s",
    "samp", "select", "small", "source", "span", "strike", "strong", "sub", "summary", "sup", "table",
    "tbody", "td", "textarea", "tfoot", "th", "thead", "time", "tr", "track", "tt", "u", "ul", "var",
    "wbr", "audio", "video",
}
_MATHML = {
    "math", "mi", "mn", "mo", "ms", "mtext", "mspace", "mrow", "mfrac", "msqrt", "mroot", "mstyle", "merror",
    "mpadded", "mphantom", "mfenced", "menclose", "msub", "msup", "msubsup", "munder", "mover",
    "munderover", "mmultiscripts", "mprescripts", "none", "mtable", "mtr", "mtd", "mlabeledtr", "semantics",
    "annotation",
}
_DROP = ["script", "style", "noscript", "template", "object", "embed", "applet", "frame", "frameset",
         "head", "title", "meta", "link", "base", "svg", "canvas", "button", "dialog", "portal", "math-field"]
_GLOBAL_ATTRS = {"class", "id", "title", "dir", "lang", "aria-label", "aria-labelledby", "aria-describedby"}
_TAG_ATTRS = {
    "a": {"href", "name"},
    "img": {"src", "alt", "width", "height"},
    "td": {"colspan", "rowspan", "align", "valign"},
    "th": {"colspan", "rowspan", "scope", "align", "valign"},
    "col": {"span"}, "colgroup": {"span"},
    "ol": {"start", "type", "reversed"}, "li": {"value"},
    "input": {"type", "name", "value", "checked", "disabled", "readonly", "size", "maxlength", "placeholder"},
    "select": {"name", "disabled"},
    "option": {"value", "selected", "disabled"}, "optgroup": {"label", "disabled"},
    "textarea": {"name", "rows", "cols", "disabled", "readonly", "placeholder"},
    "label": {"for"},
    "audio": {"src", "preload", "loop"}, "video": {"src", "preload", "poster", "width", "height", "loop"},
    "source": {"src", "type"}, "track": {"src", "kind", "srclang", "label", "default"},
    "details": {"open"}, "blockquote": {"cite"}, "q": {"cite"}, "time": {"datetime"},
    "p": {"align"}, "div": {"align"}, "font": set(),
}
_INPUT_TYPES = {"radio", "checkbox", "hidden", "text", "number"}
_STYLE_KEEP = {"text-align", "font-weight", "font-style", "text-decoration", "vertical-align"}
_CLASS_RE = re.compile(r"[A-Za-z_][\w-]{0,60}")
_ID_RE = re.compile(r"[\w:.\-]{1,120}")
_FILE_PATHS = ("/pluginfile.php/", "/webservice/pluginfile.php/", "/draftfile.php/", "/tokenpluginfile.php/")
# Вопросы, которые держатся на перетаскивании по картинке: без скрипта Moodle их не собрать.
UNSUPPORTED_QTYPES = {"ddimageortext", "ddmarker", "ordering", "drawlines"}


def _plain(html: str) -> str:
    return re.sub(r"\s+", " ", BeautifulSoup(str(html or ""), "html.parser").get_text(" ")).strip()


def _abs(url: str, base: str = "") -> str:
    url = (url or "").strip()
    if not url:
        return ""
    return urljoin(base or BASE + "/", url)


def _is_eios(url: str) -> bool:
    return urlparse(url).hostname == HOST


def _is_file(url: str) -> bool:
    return _is_eios(url) and any(part in urlparse(url).path for part in _FILE_PATHS)


def _link_target(url: str) -> dict[str, str]:
    """Куда ведёт ссылка из материалов: файл, элемент курса, курс или внешний сайт."""
    parsed = urlparse(url)
    if parsed.scheme in ("mailto", "tel"):
        return {"href": url}
    if parsed.scheme not in ("http", "https"):
        return {}
    if _is_eios(url):
        query = parse_qs(parsed.query)
        module = re.fullmatch(r"/mod/(\w+)/view\.php", parsed.path)
        if module and query.get("id", [""])[0].isdigit():
            return {"href": url, "data-cm": query["id"][0], "data-mod": module.group(1)}
        if parsed.path == "/course/view.php" and query.get("id", [""])[0].isdigit():
            return {"href": url, "data-course": query["id"][0]}
    return {"href": url, "data-external": "1"}


def _clean_style(style: str) -> str:
    kept = []
    for part in str(style).split(";"):
        name, _, value = part.partition(":")
        name, value = name.strip().lower(), value.strip()
        if name in _STYLE_KEEP and value and re.fullmatch(r"[\w\s.%#-]{1,40}", value):
            kept.append(f"{name}: {value}")
    return "; ".join(kept)


def _prepare_quiz(soup: BeautifulSoup) -> None:
    """Разметка вопроса Moodle → то, что можно показать и заполнить без скриптов Moodle."""
    for selector in ("div.info", ".questionflag", "div.history", ".questionflagsaveform", ".im-feedback .accesshide"):
        for node in soup.select(selector):
            node.decompose()
    # «Проверить» в режиме с несколькими попытками: кнопку заменяем меткой, клиент отправит её имя.
    for button in soup.find_all("input", attrs={"type": "submit"}):
        name = button.get("name") or ""
        if re.fullmatch(r"q\d+:\d+_-\w+", name):
            mark = soup.new_tag("span", attrs={"class": "quiz-check", "data-submit": name})
            mark.string = button.get("value") or "Проверить"
            button.replace_with(mark)
        else:
            button.decompose()
    # Перетаскивание слов в текст (ddwtos): вместо перетаскивания — выпадающие списки.
    for hidden in soup.select("input.placeinput"):
        classes = hidden.get("class") or []
        place = next((c for c in classes if re.fullmatch(r"place\d+", c)), "")
        group = next((c for c in classes if re.fullmatch(r"group\d+", c)), "")
        choices: dict[str, str] = {}
        for home in soup.select(f"span.draghome.{group}") if group else []:
            number = next((c[6:] for c in home.get("class") or [] if re.fullmatch(r"choice\d+", c)), "")
            if number and number not in choices and "dragplaceholder" not in (home.get("class") or []):
                choices[number] = home.get_text(" ", strip=True)
        select = soup.new_tag("select", attrs={"name": hidden.get("name", ""), "class": "ddwtos-select"})
        if hidden.has_attr("disabled") or hidden.has_attr("readonly"):
            select["disabled"] = "disabled"
        empty = soup.new_tag("option", attrs={"value": ""})
        empty.string = "…"
        select.append(empty)
        for number, text in sorted(choices.items(), key=lambda item: int(item[0])):
            option = soup.new_tag("option", attrs={"value": number})
            option.string = text or number
            if str(hidden.get("value") or "") == number:
                option["selected"] = "selected"
            select.append(option)
        drop = soup.select_one(f"span.drop.{place}") if place else None
        if drop:
            drop.replace_with(select)
            hidden.decompose()
        else:
            hidden.replace_with(select)
    for home in soup.select("div.draghomes, span.draghome"):
        home.decompose()
    for upload in soup.find_all("input", attrs={"type": "file"}):
        note = soup.new_tag("div", attrs={"class": "quiz-note"})
        note.string = "Файл к ответу можно прикрепить только на сайте ЭИОС."
        upload.replace_with(note)


def clean_html(html: str, owner: str, *, base: str = "", quiz: bool = False) -> str:
    """HTML из ЭИОС → безопасный HTML для мини-аппа (см. описание модуля)."""
    if not html or not str(html).strip():
        return ""
    soup = BeautifulSoup(str(html), "html.parser")
    for node in soup.find_all(_DROP):
        node.decompose()
    for comment in soup.find_all(string=lambda s: isinstance(s, Comment)):
        comment.extract()
    if quiz:
        _prepare_quiz(soup)
    for frame in soup.find_all("iframe"):
        src = _abs(frame.get("src", ""), base)
        if urlparse(src).scheme in ("http", "https"):
            link = soup.new_tag("a", attrs={"href": src, "class": "embed"})
            link.string = "Открыть встроенный материал"
            frame.replace_with(link)
        else:
            frame.decompose()

    for tag in list(soup.find_all(True)):
        if getattr(tag, "decomposed", False) or tag.parent is None:
            continue
        name = tag.name.lower()
        if name in _MATHML:
            tag.attrs = {k: v for k, v in tag.attrs.items()
                         if not re.match(r"(on|xlink|href|src|style|xmlns:)", k.lower())}
            continue
        if name not in _ALLOWED:
            tag.unwrap()
            continue
        if name == "input" and str(tag.get("type") or "text").lower() not in _INPUT_TYPES:
            tag.decompose()
            continue
        attrs: dict[str, Any] = {}
        allowed = _TAG_ATTRS.get(name, set())
        for key, value in tag.attrs.items():
            key = key.lower()
            if isinstance(value, list):
                value = " ".join(value)
            value = str(value)
            if key.startswith("on"):
                continue
            if key == "style":
                style = _clean_style(value)
                if style:
                    attrs["style"] = style
            elif key in _GLOBAL_ATTRS or key in allowed or key == "data-submit":
                attrs[key] = value
        # Классы и id с префиксом: чужая разметка не должна задевать стили и элементы интерфейса.
        if "class" in attrs:
            attrs["class"] = " ".join("m-" + c for c in attrs["class"].split() if _CLASS_RE.fullmatch(c))
            if not attrs["class"]:
                del attrs["class"]
        for key in ("id", "for"):
            if key in attrs:
                if _ID_RE.fullmatch(attrs[key]):
                    attrs[key] = "m-" + attrs[key]
                else:
                    del attrs[key]
        for key in ("aria-labelledby", "aria-describedby"):
            if key in attrs:
                attrs[key] = " ".join("m-" + t for t in attrs[key].split() if _ID_RE.fullmatch(t))

        if name == "a":
            href = attrs.pop("href", "")
            if href and not href.startswith("#"):
                url = _abs(href, base)
                if _is_file(url):
                    attrs["href"] = file_link(owner, url)
                    attrs["data-file"] = file_name(url)
                else:
                    attrs.update(_link_target(url))
        elif name in ("img", "audio", "video", "source", "track"):
            src = attrs.pop("src", "")
            if src.startswith("data:image/") and name == "img" and ";base64," in src[:40]:
                attrs["src"] = src
            elif src:
                url = _abs(src, base)
                if _is_eios(url):
                    attrs["src"] = file_link(owner, url)
                elif name == "img" and url.startswith("https://"):
                    attrs["src"] = url
            if name == "video" and attrs.get("poster"):
                poster = _abs(attrs.pop("poster"), base)
                if _is_eios(poster):
                    attrs["poster"] = file_link(owner, poster)
            if name in ("audio", "video"):
                attrs["controls"] = "controls"
                attrs["preload"] = "metadata"
                attrs["playsinline"] = "playsinline"
            if name == "img":
                attrs["loading"] = "lazy"
                attrs["decoding"] = "async"
                if "src" not in attrs:
                    tag.decompose()
                    continue
        tag.attrs = attrs
    return str(soup).strip()


# ── Курсы и материалы ───────────────────────────────────────────────────────

MOD_TITLES = {
    "resource": "Файл", "folder": "Папка", "url": "Ссылка", "page": "Страница", "label": "Пояснение",
    "quiz": "Тест", "assign": "Задание", "forum": "Форум", "book": "Книга", "lesson": "Лекция",
    "scorm": "Учебный пакет", "h5pactivity": "Интерактив", "feedback": "Анкета", "choice": "Голосование",
    "glossary": "Глоссарий", "wiki": "Вики", "workshop": "Взаимооценка", "data": "База данных",
    "lti": "Внешний инструмент", "chat": "Чат", "attendance": "Посещаемость", "bigbluebuttonbn": "Вебинар",
    "imscp": "Учебный пакет", "survey": "Опрос", "questionnaire": "Анкета",
}
# Эти элементы мини-апп показывает сам; остальные — описание и ссылка на сайт.
NATIVE_MODS = {"resource", "folder", "url", "page", "label", "quiz", "assign", "book"}


def _file_entry(owner: str, item: dict[str, Any]) -> Optional[dict[str, Any]]:
    url = str(item.get("fileurl") or "")
    if item.get("type") not in (None, "file") or not _is_eios(url):
        return None
    name = str(item.get("filename") or file_name(url))
    return {
        "name": name,
        "path": str(item.get("filepath") or "/"),
        "size": int(item.get("filesize") or 0),
        "mime": str(item.get("mimetype") or ""),
        "url": file_link(owner, url, name),
        "modified": int(item.get("timemodified") or 0),
    }


def _course_image(owner: str, course: dict[str, Any]) -> str:
    for item in course.get("overviewfiles") or []:
        if str(item.get("mimetype") or "").startswith("image/") and _is_eios(str(item.get("fileurl") or "")):
            return file_link(owner, item["fileurl"], item.get("filename") or "")
    image = str(course.get("courseimage") or "")
    return file_link(owner, image) if _is_eios(image) and "pluginfile" in image else ""


def _format_courses(owner: str, rows: Any) -> list[dict[str, Any]]:
    """Курсы из core_enrol_get_users_courses — в том порядке, как на «Моих курсах»:
    избранные, затем текущие по недавности, завершённые — в конце."""
    now = time.time()
    out = []
    for course in rows if isinstance(rows, list) else []:
        end = int(course.get("enddate") or 0)
        progress = course.get("progress")
        out.append({
            "id": int(course["id"]),
            "name": _plain(course.get("displayname") or course.get("fullname") or ""),
            "short": _plain(course.get("shortname") or ""),
            "summary": _plain(course.get("summary") or "")[:220],
            "image": _course_image(owner, course),
            "progress": round(float(progress)) if isinstance(progress, (int, float)) else None,
            "favourite": bool(course.get("isfavourite")),
            "lastAccess": int(course.get("lastaccess") or 0),
            "past": bool(end and end < now),
        })
    out.sort(key=lambda c: (not c["favourite"], c["past"], -c["lastAccess"], c["name"].lower()))
    return out


async def courses(owner: str) -> list[dict[str, Any]]:
    cached = _cached((owner, "courses"), 120)
    if cached is not None:
        return cached
    rows = await _call(owner, "core_enrol_get_users_courses", userid=_userid(owner), returnusercount=0)
    return _remember((owner, "courses"), _format_courses(owner, rows), 120)


def _module(owner: str, module: dict[str, Any]) -> dict[str, Any]:
    kind = str(module.get("modname") or "")
    contents = [c for c in module.get("contents") or [] if isinstance(c, dict)]
    item: dict[str, Any] = {
        "id": int(module.get("id") or 0),
        "type": kind,
        "typeName": MOD_TITLES.get(kind) or _plain(module.get("modplural") or "") or "Элемент",
        "name": _plain(module.get("name") or ""),
        "instance": int(module.get("instance") or 0),
        "available": bool(module.get("uservisible", True)),
        "restriction": _plain(module.get("availabilityinfo") or ""),
        "description": clean_html(module.get("description") or "", owner),
        "native": kind in NATIVE_MODS,
        "site": str(module.get("url") or "") if _is_eios(str(module.get("url") or "")) else "",
        "dates": [{"label": _plain(d.get("label") or ""), "time": int(d.get("timestamp") or 0)}
                  for d in module.get("dates") or [] if isinstance(d, dict) and d.get("timestamp")],
        "completed": (module.get("completiondata") or {}).get("state") in (1, 2),
    }
    if kind in ("resource", "folder"):
        item["files"] = [f for f in (_file_entry(owner, c) for c in contents) if f]
    elif kind == "url":
        target = next((str(c.get("fileurl") or "") for c in contents if c.get("type") == "url"), "")
        item["link"] = target if urlparse(target).scheme in ("http", "https") else ""
    return item


async def course(owner: str, course_id: int) -> dict[str, Any]:
    cached = _cached((owner, "course", course_id), 60)
    if cached is not None:
        return cached
    rows = await _call(owner, "core_course_get_contents", courseid=int(course_id))
    sections = []
    for section in rows if isinstance(rows, list) else []:
        modules = [_module(owner, m) for m in section.get("modules") or [] if isinstance(m, dict)]
        modules = [m for m in modules if m["available"] or m["restriction"]]
        summary = clean_html(section.get("summary") or "", owner)
        if not modules and not summary:
            continue
        sections.append({
            "id": int(section.get("id") or 0),
            "name": _plain(section.get("name") or "") or f"Раздел {section.get('section', '')}".strip(),
            "summary": summary,
            "restriction": _plain(section.get("availabilityinfo") or ""),
            "modules": modules,
        })
    return _remember((owner, "course", course_id), {"id": int(course_id), "sections": sections}, 60)


async def _module_of(owner: str, course_id: int, cmid: int) -> dict[str, Any]:
    rows = await _call(owner, "core_course_get_contents", courseid=int(course_id))
    for section in rows if isinstance(rows, list) else []:
        for module in section.get("modules") or []:
            if int(module.get("id") or 0) == int(cmid):
                return module
    raise MoodleError("Материал не найден — возможно, его скрыли.")


async def _fetch_text(owner: str, url: str) -> str:
    chunks = []
    status, _, body = await open_file(owner, url)
    if status != 200:
        async for _ in body:
            break
        raise MoodleError("ЭИОС не отдал материал.")
    async for chunk in body:
        chunks.append(chunk)
        if sum(map(len, chunks)) > 3_000_000:
            break
    return b"".join(chunks).decode("utf-8", errors="replace")


async def page(owner: str, course_id: int, cmid: int) -> dict[str, Any]:
    """Страница курса (mod_page) или книга (mod_book): готовый к показу HTML."""
    module = await _module_of(owner, course_id, cmid)
    kind = module.get("modname")
    name = _plain(module.get("name") or "")
    if kind == "page":
        try:
            found = await _call(owner, "mod_page_get_pages_by_courses", courseids=[int(course_id)])
            for item in found.get("pages") or []:
                if int(item.get("coursemodule") or 0) == int(cmid):
                    return {"name": name, "html": clean_html(item.get("content") or "", owner),
                            "intro": clean_html(item.get("intro") or "", owner)}
        except MoodleTokenExpired:
            raise
        except MoodleError:
            pass    # функция закрыта — берём файл страницы напрямую
        index = next((c for c in module.get("contents") or [] if c.get("filename") == "index.html"), None)
        if not index:
            raise MoodleError("Страница пустая.")
        url = str(index["fileurl"])
        return {"name": name, "html": clean_html(await _fetch_text(owner, url), owner, base=url), "intro": ""}
    if kind == "book":
        contents = [c for c in module.get("contents") or [] if isinstance(c, dict)]
        titles: dict[str, str] = {}
        structure = next((c for c in contents if c.get("type") == "content" and c.get("content")), None)
        if structure:
            try:
                def walk(items):
                    for entry in items:
                        href = str(entry.get("href") or "")
                        titles[href.split("/")[0]] = _plain(entry.get("title") or "")
                        walk(entry.get("subitems") or [])
                walk(json.loads(structure["content"]))
            except (ValueError, AttributeError):
                pass
        chapters = []
        for entry in contents:
            if entry.get("filename") != "index.html" or entry.get("type") != "file":
                continue
            chapter = str(entry.get("filepath") or "").strip("/")
            url = str(entry["fileurl"])
            chapters.append({"title": titles.get(chapter) or f"Глава {len(chapters) + 1}",
                             "html": clean_html(await _fetch_text(owner, url), owner, base=url)})
            if len(chapters) >= 40:
                break
        return {"name": name, "chapters": chapters, "intro": clean_html(module.get("description") or "", owner)}
    raise MoodleError("Этот материал открывается только на сайте ЭИОС.")


_SUBMISSION = {"new": "Не отправлено", "draft": "Черновик — не отправлено", "submitted": "Отправлено на проверку",
               "reopened": "Открыто для повторной сдачи"}
_GRADING = {"graded": "Оценено", "notgraded": "Ещё не оценено"}


async def assignment(owner: str, course_id: int, cmid: int) -> dict[str, Any]:
    found = await _call(owner, "mod_assign_get_assignments", courseids=[int(course_id)])
    assign = None
    for course_row in found.get("courses") or []:
        for item in course_row.get("assignments") or []:
            if int(item.get("cmid") or 0) == int(cmid):
                assign = item
    if not assign:
        raise MoodleError("Задание не найдено.")
    files = [f for f in (_file_entry(owner, a) for a in assign.get("introattachments") or []) if f]
    result = {
        "name": _plain(assign.get("name") or ""),
        "intro": clean_html(assign.get("intro") or "", owner),
        "files": files,
        "due": int(assign.get("duedate") or 0),
        "cutoff": int(assign.get("cutoffdate") or 0),
        "opens": int(assign.get("allowsubmissionsfromdate") or 0),
        "status": "", "grading": "", "grade": "", "feedback": "",
    }
    try:
        status = await _call(owner, "mod_assign_get_submission_status", assignid=int(assign["id"]))
        attempt = status.get("lastattempt") or {}
        submission = attempt.get("submission") or attempt.get("teamsubmission") or {}
        result["status"] = _SUBMISSION.get(str(submission.get("status") or ""), "")
        result["grading"] = _GRADING.get(str(attempt.get("gradingstatus") or ""), "")
        feedback = status.get("feedback") or {}
        result["grade"] = _plain(feedback.get("gradefordisplay") or "")
        for plugin in feedback.get("plugins") or []:
            for field in plugin.get("editorfields") or []:
                if field.get("text"):
                    result["feedback"] += clean_html(field["text"], owner)
    except MoodleTokenExpired:
        raise
    except MoodleError:
        pass
    return result


async def module_info(owner: str, course_id: int, cmid: int) -> dict[str, Any]:
    """Описание любого элемента курса — для тех, что показываются на сайте."""
    module = await _module_of(owner, course_id, cmid)
    return _module(owner, module)


# ── Тесты ────────────────────────────────────────────────────────────────────

_GRADE_METHOD = {1: "Высшая оценка", 2: "Средняя оценка", 3: "Первая попытка", 4: "Последняя попытка"}
_ATTEMPT_STATE = {"inprogress": "В процессе", "overdue": "Время вышло", "finished": "Завершена",
                  "abandoned": "Не отправлена"}
_FIELD_RE = re.compile(r"(q\d+:\d+_[\w:\-]{0,60}|slots)")


def _grade(sumgrades: Any, quiz: dict[str, Any]) -> Optional[float]:
    try:
        total, maximum = float(quiz.get("sumgrades") or 0), float(quiz.get("grade") or 0)
        return round(float(sumgrades) / total * maximum, 2) if total and sumgrades is not None else None
    except (TypeError, ValueError):
        return None


async def _quiz_by_cm(owner: str, course_id: int, cmid: int) -> dict[str, Any]:
    cached = _cached((owner, "quizzes", course_id), 60)
    if cached is None:
        found = await _call(owner, "mod_quiz_get_quizzes_by_courses", courseids=[int(course_id)])
        cached = _remember((owner, "quizzes", course_id), found.get("quizzes") or [], 60)
    for quiz in cached:
        if int(quiz.get("coursemodule") or 0) == int(cmid):
            return quiz
    raise MoodleError("Тест не найден — возможно, его закрыли.")


def _preflight(password: str) -> list[dict[str, str]]:
    return [{"name": "quizpassword", "value": password}] if password else []


async def quiz(owner: str, course_id: int, cmid: int) -> dict[str, Any]:
    info = await _quiz_by_cm(owner, course_id, cmid)
    quiz_id = int(info["id"])
    attempts_raw, access, attempt_access, best, qtypes = await asyncio.gather(
        _call(owner, "mod_quiz_get_user_attempts", quizid=quiz_id, status="all", includepreviews=0),
        _call(owner, "mod_quiz_get_quiz_access_information", quizid=quiz_id),
        _call(owner, "mod_quiz_get_attempt_access_information", quizid=quiz_id, attemptid=0),
        _call(owner, "mod_quiz_get_user_best_grade", quizid=quiz_id),
        _call(owner, "mod_quiz_get_quiz_required_qtypes", quizid=quiz_id),
        return_exceptions=True,
    )
    for result in (attempts_raw, access, attempt_access, best, qtypes):
        if isinstance(result, MoodleTokenExpired):
            raise result
    attempts = []
    for attempt in (attempts_raw.get("attempts") if isinstance(attempts_raw, dict) else None) or []:
        attempts.append({
            "id": int(attempt["id"]), "number": int(attempt.get("attempt") or 0),
            "state": str(attempt.get("state") or ""),
            "stateName": _ATTEMPT_STATE.get(str(attempt.get("state") or ""), ""),
            "start": int(attempt.get("timestart") or 0), "finish": int(attempt.get("timefinish") or 0),
            "grade": _grade(attempt.get("sumgrades"), info) if attempt.get("state") == "finished" else None,
            # С этой страницы продолжаем: при последовательной навигации вернуться назад Moodle не даст.
            "page": max(0, int(attempt.get("currentpage") or 0)),
        })
    attempts.sort(key=lambda a: a["number"])
    access = access if isinstance(access, dict) else {}
    attempt_access = attempt_access if isinstance(attempt_access, dict) else {}
    reasons = [_plain(r) for r in (access.get("preventaccessreasons") or []) + (attempt_access.get("preventnewattemptreasons") or [])]
    rules = [_plain(r) for r in access.get("accessrules") or []]
    kinds = set(qtypes.get("questiontypes") or []) if isinstance(qtypes, dict) else set()
    active = set(access.get("activerulenames") or [])
    current = next((a for a in attempts if a["state"] in ("inprogress", "overdue")), None)
    in_progress = current["id"] if current else None
    return {
        "quiz": {
            "id": quiz_id, "cmid": int(cmid), "name": _plain(info.get("name") or ""),
            "intro": clean_html(info.get("intro") or "", owner),
            "opens": int(info.get("timeopen") or 0), "closes": int(info.get("timeclose") or 0),
            "timeLimit": int(info.get("timelimit") or 0), "attemptsAllowed": int(info.get("attempts") or 0),
            "gradeMethod": _GRADE_METHOD.get(int(info.get("grademethod") or 0), ""),
            "maxGrade": float(info.get("grade") or 0),
            "sequential": info.get("navmethod") == "sequential",
            "hasQuestions": bool(info.get("hasquestions", 1)),
        },
        "attempts": attempts,
        "best": float(best["grade"]) if isinstance(best, dict) and best.get("hasgrade") and best.get("grade") is not None else None,
        "canAttempt": bool(access.get("canattempt", True)) and not reasons,
        "canReview": bool(access.get("canreviewmyattempts", True)),
        "reasons": [r for r in reasons if r],
        "rules": [r for r in rules if r],
        "inProgress": in_progress,
        "inProgressPage": current["page"] if current else 0,
        "needsPassword": "quizaccess_password" in active,
        "sebRequired": bool({"quizaccess_seb", "quizaccess_safebrowser"} & active),
        "unsupported": sorted(kinds & UNSUPPORTED_QTYPES),
    }


async def start_attempt(owner: str, quiz_id: int, password: str = "") -> dict[str, Any]:
    try:
        started = await _call(owner, "mod_quiz_start_attempt", True, quizid=int(quiz_id),
                              preflightdata=_preflight(password), forcenew=0)
    except MoodleError as error:
        if error.code == "attemptstillinprogress":
            found = await _call(owner, "mod_quiz_get_user_attempts", quizid=int(quiz_id), status="unfinished")
            for attempt in found.get("attempts") or []:
                return {"attemptId": int(attempt["id"])}
        if error.code == "preflightdataerror":
            raise MoodleError("Неверный пароль теста." if password else "Для этого теста нужен пароль.", "needpassword")
        raise
    return {"attemptId": int(started["attempt"]["id"])}


def _status_answered(state: str) -> bool:
    return state in ("complete", "invalid") or state.startswith("graded") or state.startswith("mangr")


async def attempt_page(owner: str, quiz_id: int, attempt_id: int, page_no: int, password: str = "") -> dict[str, Any]:
    preflight = _preflight(password)
    data, summary, access = await asyncio.gather(
        _call(owner, "mod_quiz_get_attempt_data", attemptid=int(attempt_id), page=int(page_no), preflightdata=preflight),
        _call(owner, "mod_quiz_get_attempt_summary", attemptid=int(attempt_id), preflightdata=preflight),
        _call(owner, "mod_quiz_get_attempt_access_information", quizid=int(quiz_id), attemptid=int(attempt_id)),
        return_exceptions=True,
    )
    if isinstance(data, Exception):
        raise data
    for result in (summary, access):
        if isinstance(result, MoodleTokenExpired):
            raise result
    questions = []
    for question in data.get("questions") or []:
        kind = str(question.get("type") or "")
        questions.append({
            "slot": int(question["slot"]),
            "number": question.get("number") if question.get("number") not in (None, "") else None,
            "type": kind,
            "html": clean_html(question.get("html") or "", owner, quiz=True),
            "status": _plain(question.get("status") or ""),
            "state": str(question.get("state") or ""),
            "maxMark": question.get("maxmark"),
            "blocked": bool(question.get("blockedbyprevious")),
            "supported": kind not in UNSUPPORTED_QTYPES,
        })
    nav = []
    for question in (summary.get("questions") if isinstance(summary, dict) else None) or []:
        if question.get("number") in (None, ""):
            continue
        nav.append({"slot": int(question["slot"]), "number": question.get("number"),
                    "page": int(question.get("page") or 0),
                    "answered": _status_answered(str(question.get("state") or "")),
                    "status": _plain(question.get("status") or "")})
    attempt = data.get("attempt") or {}
    pages = max([q["page"] for q in nav] + [int(page_no)]) + 1 if nav else int(page_no) + 1
    end_time = int(access.get("endtime") or 0) if isinstance(access, dict) else 0
    return {
        "attempt": {"id": int(attempt_id), "state": str(attempt.get("state") or "inprogress"),
                    "page": int(page_no), "nextPage": int(data.get("nextpage", -1)), "pages": pages},
        "questions": questions,
        "nav": nav,
        "endTime": end_time,
        "now": int(time.time()),
        "messages": [_plain(m) for m in data.get("messages") or [] if m],
    }


def _answer_pairs(pairs: Any) -> list[dict[str, str]]:
    clean = []
    for pair in pairs if isinstance(pairs, list) else []:
        if not isinstance(pair, dict):
            continue
        name, value = str(pair.get("name") or ""), pair.get("value")
        if not _FIELD_RE.fullmatch(name) or len(clean) >= 600:
            continue
        clean.append({"name": name, "value": str(value if value is not None else "")[:50000]})
    return clean


async def save_attempt(owner: str, attempt_id: int, pairs: Any, *, finish: bool = False,
                       timeup: bool = False, password: str = "") -> dict[str, Any]:
    result = await _call(owner, "mod_quiz_process_attempt", True, attemptid=int(attempt_id),
                         data=_answer_pairs(pairs), finishattempt=bool(finish), timeup=bool(timeup),
                         preflightdata=_preflight(password))
    return {"state": str(result.get("state") or "")}


async def review(owner: str, quiz_id: int, attempt_id: int) -> dict[str, Any]:
    try:
        data = await _call(owner, "mod_quiz_get_attempt_review", attemptid=int(attempt_id), page=-1)
    except MoodleTokenExpired:
        raise
    except MoodleError as error:
        return {"canReview": False, "message": str(error) or "Преподаватель пока закрыл просмотр попытки."}
    attempt = data.get("attempt") or {}
    questions = []
    for question in data.get("questions") or []:
        questions.append({
            "slot": int(question.get("slot") or 0),
            "number": question.get("number") if question.get("number") not in (None, "") else None,
            "html": clean_html(question.get("html") or "", owner, quiz=True),
            "status": _plain(question.get("status") or ""),
            "state": str(question.get("state") or ""),
            "mark": question.get("mark"), "maxMark": question.get("maxmark"),
        })
    feedback = [{"title": _plain(item.get("title") or ""), "html": clean_html(item.get("content") or "", owner)}
                for item in data.get("additionaldata") or [] if item.get("content")]
    grade = data.get("grade")
    return {
        "canReview": True,
        "grade": _plain(str(grade)) if grade not in (None, "") else "",
        "state": str(attempt.get("state") or ""),
        "start": int(attempt.get("timestart") or 0), "finish": int(attempt.get("timefinish") or 0),
        "feedback": feedback,
        "questions": questions,
    }


# ── Дедлайны: несданные задания и тесты ─────────────────────────────────────
#
# Приложение показывает их в «Ближайших дедлайнах» рядом с сессией. Обходим все курсы студента
# (как на eios.sibsutis.ru/my/) и в каждом смотрим задания и тесты: задание не сдано, если в
# ЭИОС нет отправленного ответа и оценки; тест — если нет ни одной завершённой попытки.
# Вход — по данным ЭИОС студента, которые приложение уже использует для оценок. Пароль не
# храним и здесь: ключ Moodle лежит зашифрованным под именем, выведенным из логина и пароля
# ключом сервера (HMAC), — сменил пароль в ЭИОС, и старый ключ больше не подходит.

DEADLINE_TTL = 20 * 60              # столько держим готовый список; «Обновить» — не чаще раза в 2 минуты
DEADLINE_FORCE_GAP = 2 * 60
# Отказ «этой учётной записи нельзя» помним час: приложения спрашивают задания при каждом открытии, а вход в ЭИОС
# медленный. «Обновить» вручную проверяет заново — студент мог как раз принять соглашение на сайте.
NO_ACCESS_TTL = 60 * 60
# «Мобильный API закрыт»: у роли аккаунта на уровне сайта нет права на ключ приложений (cannotcreatetoken и
# родственные коды прав сервиса). Это решение администратора ЭИОС — студент его не изменит, а повторный вход через
# прокси раз в час давал только лишние запросы с паролем студента (журнал сервера: с 22.12.2026 — 143 отказа,
# за 10 дней — ни одного успешного ответа). Такой отказ помним дольше; «Обновить» (force) по-прежнему спрашивает
# ЭИОС заново.
MOBILE_API_CLOSED_TTL = 6 * 60 * 60
# Машинные коды отказа для клиентов (их добавляет к ответу native_api._moodle_http_error).
MOBILE_API_CLOSED = "eios_mobile_api_closed"
EIOS_NO_ACCESS = "eios_no_access"
DEADLINE_OVERDUE_DAYS = 30          # просроченное, но ещё принимаемое задание показываем месяц
DEADLINE_AHEAD_DAYS = 365
DEADLINE_TOKEN_AGE = 14 * 86400     # старше — входим заново, чтобы не копить ключи
DEADLINE_CONCURRENCY = 6
_DEADLINE_LOCKS: dict[str, asyncio.Lock] = {}

_TASK_STATUS = {
    "new": "Не отправлено",
    "draft": "Черновик — не отправлен",
    "reopened": "Нужна повторная сдача",
    "notstarted": "Тест не пройден",
    "inprogress": "Попытка не завершена",
}


def account_owner(username: str, password: str) -> str:
    """Ключ записи для входа по логину и паролю ЭИОС (не по мессенджеру). Пустая строка — без
    USER_DATA_KEY: тогда ключ Moodle не храним и входим каждый раз."""
    key = users.derived_key(b"eios-moodle-account")
    if not key:
        return ""
    login = " ".join((username or "").strip().lower().split())
    digest = hmac.new(key, f"{login}\x00{password}".encode("utf-8"), hashlib.sha256).hexdigest()
    return "acct:" + digest[:40]


def _prune_accounts(now: float) -> None:
    if not _STATE["db"]:
        return
    with closing(_db()) as db, db:
        db.execute("DELETE FROM eios_moodle WHERE owner LIKE 'acct:%' AND created_at < ?", (now - DEADLINE_TOKEN_AGE,))


async def _account_session(username: str, password: str, *, fresh: bool = False) -> str:
    """Возвращает owner с действующим ключом Moodle; входит в ЭИОС, если ключа нет."""
    owner = account_owner(username, password)
    now = time.time()
    if owner and not fresh:
        await asyncio.to_thread(_prune_accounts, now)
        if await asyncio.to_thread(session, owner):
            return owner
    info = await login(username, password)
    if not owner:
        # Без ключа шифрования держим вход только в памяти на время одного обхода.
        owner = "mem:" + secrets.token_hex(12)
        _MEM_SESSIONS[owner] = {"username": info["username"], "token": info["token"],
                                "userid": info["userid"], "fullname": info["fullname"]}
        return owner
    await asyncio.to_thread(save_session, owner, info["username"], info["token"], info["userid"], info["fullname"])
    return owner


_MEM_SESSIONS: dict[str, dict[str, Any]] = {}


def _task_url(kind: str, cmid: int) -> str:
    return f"{BASE}/mod/{kind}/view.php?id={int(cmid)}"


def _current_course(course: dict[str, Any], now: float) -> bool:
    end = int(course.get("enddate") or 0)
    return not (end and end < now - 7 * 86400)


def _assign_candidate(item: dict[str, Any], course: dict[str, Any], now: float) -> bool:
    if item.get("nosubmissions"):
        return False
    due, cutoff = int(item.get("duedate") or 0), int(item.get("cutoffdate") or 0)
    if cutoff and cutoff < now:
        return False                                   # приём закрыт — сдать уже нельзя
    if due:
        return now - DEADLINE_OVERDUE_DAYS * 86400 <= due <= now + DEADLINE_AHEAD_DAYS * 86400
    return not course.get("hidden")                    # без срока — только из видимых курсов


def _quiz_candidate(item: dict[str, Any], course: dict[str, Any], now: float) -> bool:
    if not item.get("hasquestions", 1) or item.get("visible") in (0, False):
        return False
    close = int(item.get("timeclose") or 0)
    if close:
        return now <= close <= now + DEADLINE_AHEAD_DAYS * 86400
    return not course.get("hidden")


def _assign_state(status: dict[str, Any], team: bool) -> Optional[tuple[str, int]]:
    """(код статуса, продлённый срок) для несданного задания; None — сдано, оценено или сдавать нечего."""
    attempt = status.get("lastattempt") or {}
    if attempt.get("submissionsenabled") is False:
        return None
    feedback = status.get("feedback") or {}
    if attempt.get("graded") or attempt.get("gradingstatus") == "graded" or _plain(feedback.get("gradefordisplay") or ""):
        return None
    submission = (attempt.get("teamsubmission") if team else None) or attempt.get("submission") or {}
    code = str(submission.get("status") or "new")
    if code == "submitted":
        return None
    if code not in ("new", "draft", "reopened"):
        code = "new"
    return code, int(attempt.get("extensionduedate") or 0)


def _quiz_state(attempts: Any) -> Optional[str]:
    rows = (attempts.get("attempts") if isinstance(attempts, dict) else None) or []
    states = {str(a.get("state") or "") for a in rows if isinstance(a, dict)}
    if "finished" in states:
        return None
    return "inprogress" if states & {"inprogress", "overdue"} else "notstarted"


def _task(kind: str, item: dict[str, Any], course: dict[str, Any], code: str, due: int, opens: int,
          now: float) -> dict[str, Any]:
    cmid = int(item.get("cmid") or item.get("coursemodule") or 0)
    return {
        "id": f"{kind}:{int(item['id'])}",
        "kind": kind,
        "title": _plain(item.get("name") or "") or ("Тест" if kind == "quiz" else "Задание"),
        "course": _plain(course.get("displayname") or course.get("fullname") or ""),
        "courseId": int(course.get("id") or 0),
        "cmid": cmid,
        "due": int(due or 0),
        "opens": int(opens or 0) if opens and opens > now else 0,
        "status": code,
        "statusText": _TASK_STATUS.get(code, "Не сдано"),
        "overdue": bool(due and due < now),
        "url": _task_url(kind, cmid) if cmid else f"{BASE}/course/view.php?id={int(course.get('id') or 0)}",
    }


async def _collect_tasks(owner: str) -> tuple[list[dict[str, Any]], bool]:
    now = time.time()
    userid = _MEM_SESSIONS[owner]["userid"] if owner in _MEM_SESSIONS else _userid(owner)
    rows = await _owner_call(owner, "core_enrol_get_users_courses", userid=userid, returnusercount=0)
    courses_by_id = {int(c["id"]): c for c in rows if isinstance(c, dict) and c.get("id") and _current_course(c, now)} \
        if isinstance(rows, list) else {}
    if not courses_by_id:
        return [], False
    ids = sorted(courses_by_id)
    assigns_raw, quizzes_raw = await asyncio.gather(
        _owner_call(owner, "mod_assign_get_assignments", courseids=ids),
        _owner_call(owner, "mod_quiz_get_quizzes_by_courses", courseids=ids),
        return_exceptions=True,
    )
    for result in (assigns_raw, quizzes_raw):
        if isinstance(result, MoodleTokenExpired):
            raise result
    partial = isinstance(assigns_raw, Exception) or isinstance(quizzes_raw, Exception)

    checks: list[tuple[str, dict[str, Any], dict[str, Any]]] = []
    if isinstance(assigns_raw, dict):
        for course_row in assigns_raw.get("courses") or []:
            course = courses_by_id.get(int(course_row.get("id") or 0))
            for item in (course_row.get("assignments") or []) if course else []:
                if isinstance(item, dict) and item.get("id") and _assign_candidate(item, course, now):
                    checks.append(("assign", item, course))
    if isinstance(quizzes_raw, dict):
        for item in quizzes_raw.get("quizzes") or []:
            course = courses_by_id.get(int(item.get("course") or 0)) if isinstance(item, dict) else None
            if course and item.get("id") and _quiz_candidate(item, course, now):
                checks.append(("quiz", item, course))

    gate = asyncio.Semaphore(DEADLINE_CONCURRENCY)

    async def check(kind: str, item: dict[str, Any], course: dict[str, Any]) -> Optional[dict[str, Any]]:
        async with gate:
            if kind == "assign":
                status = await _owner_call(owner, "mod_assign_get_submission_status", assignid=int(item["id"]))
                state = _assign_state(status if isinstance(status, dict) else {}, bool(item.get("teamsubmission")))
                if not state:
                    return None
                code, extension = state
                due = max(int(item.get("duedate") or 0), extension)   # продление срока — своё у студента
                return _task("assign", item, course, code, due, int(item.get("allowsubmissionsfromdate") or 0), now)
            attempts = await _owner_call(owner, "mod_quiz_get_user_attempts", quizid=int(item["id"]),
                                         status="all", includepreviews=0)
            code = _quiz_state(attempts)
            if not code:
                return None
            return _task("quiz", item, course, code, int(item.get("timeclose") or 0), int(item.get("timeopen") or 0), now)

    results = await asyncio.gather(*(check(*entry) for entry in checks), return_exceptions=True)
    tasks: list[dict[str, Any]] = []
    for result in results:
        if isinstance(result, MoodleTokenExpired):
            raise result
        if isinstance(result, Exception):
            partial = True                      # один курс не ответил — остальное всё равно показываем
            continue
        if result:
            tasks.append(result)
    # Сначала со сроком (просроченные — первыми, дальше по дате), затем без срока — по курсу.
    tasks.sort(key=lambda t: (0 if t["due"] else 1, t["due"] or 0, t["course"].lower(), t["title"].lower()))
    return tasks, partial


async def _owner_call(owner: str, function: str, **params: Any) -> Any:
    memory = _MEM_SESSIONS.get(owner)
    if memory:
        return await call(memory["token"], function, **params)
    return await _call(owner, function, **params)


async def deadlines(username: str, password: str, *, force: bool = False) -> dict[str, Any]:
    """Несданные задания и тесты из всех курсов студента: {'items', 'updated', 'partial'}."""
    username = (username or "").strip()
    if not username or not password:
        raise MoodleAuthError("Введите e-mail и пароль ЭИОС")
    cache_key = (account_key(username, password), "deadlines")
    cached = _cached(cache_key, DEADLINE_TTL)
    if cached is not None and (not force or time.time() - cached["updated"] < DEADLINE_FORCE_GAP):
        return cached
    refused = _cached((cache_key[0], "noaccess"), NO_ACCESS_TTL)
    if refused is not None and not force:
        raise MoodleNoAccess(refused[0], refused[1])
    lock = _DEADLINE_LOCKS.setdefault(cache_key[0], asyncio.Lock())
    async with lock:
        cached = _cached(cache_key, DEADLINE_TTL)
        if cached is not None and (not force or time.time() - cached["updated"] < DEADLINE_FORCE_GAP):
            return cached                       # пока ждали, соседний запрос уже всё собрал
        try:
            session_owner = await _account_session(username, password)
        except MoodleNoAccess as refusal:
            _remember((cache_key[0], "noaccess"), (str(refusal), refusal.code), _refusal_ttl(refusal.code))
            _log_refusal(refusal)
            raise
        try:
            try:
                items, partial = await _collect_tasks(session_owner)
            except MoodleTokenExpired:
                # Ключ отозвали (выход на сайте, смена пароля) — входим заново один раз.
                session_owner = await _account_session(username, password, fresh=True)
                items, partial = await _collect_tasks(session_owner)
        finally:
            _MEM_SESSIONS.pop(session_owner, None)
        result = {"items": items, "updated": int(time.time()), "partial": partial}
    if len(_DEADLINE_LOCKS) > 2000:
        for key in [k for k, held in _DEADLINE_LOCKS.items() if not held.locked()]:
            _DEADLINE_LOCKS.pop(key, None)
    return _remember(cache_key, result, DEADLINE_TTL)


def _refusal_ttl(code: str) -> int:
    """Сколько помнить отказ: закрытый мобильный API — подольше (MOBILE_API_CLOSED_TTL), остальное — час."""
    return MOBILE_API_CLOSED_TTL if code in _CAPABILITY_CODES else NO_ACCESS_TTL


def refusal_code(refusal: "MoodleNoAccess") -> str:
    """Машинный код отказа «этой учётной записи нельзя»: закрытый вузом мобильный API отличаем от того,
    что студент исправляет сам на сайте (подтвердить почту, принять соглашение)."""
    return MOBILE_API_CLOSED if refusal.code in _CAPABILITY_CODES else EIOS_NO_ACCESS


def _log_refusal(refusal: "MoodleNoAccess") -> None:
    """Почему ЭИОС не пускает учётную запись в API приложений. В журнале — только код и наш текст, без логина."""
    log.warning("ЭИОС не пускает учётную запись в API приложений (код: %s): %s", refusal.code or "-", refusal)


def account_key(username: str, password: str) -> str:
    """Ключ учетной записи студента в кэше (тот же, что у списка дедлайнов).

    Без USER_DATA_KEY ключа учётной записи нет. Кэш по одному логину отдавал бы задания студента
    любому, кто знает логин: пароль в таком ключе не участвует. Поэтому без ключа каждый запрос
    получает одноразовый ключ — данные ни с кем не переиспользуются."""
    return account_owner(username, password) or "once:" + secrets.token_hex(12)


async def run_with_account(username: str, password: str, work, *, force: bool = False) -> Any:
    """work(owner) с ключом студента: входит в ЭИОС, если ключа нет; ключ отозван — один раз входим заново.
    Так приложение (по токену устройства) открывает курсы, материалы и тесты теми же данными ЭИОС,
    что и для оценок. Отказ «этой учётной записи нельзя» помним столько же, сколько в deadlines()."""
    username = (username or "").strip()
    if not username or not password:
        raise MoodleAuthError("Введите e-mail и пароль ЭИОС")
    key = account_key(username, password)
    refused = _cached((key, "noaccess"), NO_ACCESS_TTL)
    if refused is not None and not force:
        raise MoodleNoAccess(refused[0], refused[1])
    try:
        owner = await _account_session(username, password)
    except MoodleNoAccess as refusal:
        _remember((key, "noaccess"), (str(refusal), refusal.code), _refusal_ttl(refusal.code))
        _log_refusal(refusal)
        raise
    try:
        try:
            return await work(owner)
        except MoodleTokenExpired:
            # Ключ отозвали (выход на сайте, смена пароля) — входим заново один раз.
            owner = await _account_session(username, password, fresh=True)
            return await work(owner)
    finally:
        _MEM_SESSIONS.pop(owner, None)


# ── Все работы студента: задания и тесты по каждому курсу ───────────────────
#
# Экран «Задания и тесты ЭИОС» показывает не только несданное: студент открывает
# оцененную работу, чтобы прочитать отзыв, или пройденный тест — чтобы посмотреть
# попытку. Поэтому по каждой работе её состояние: не отправлено, отправлено, оценено,
# приём закрыт; тест — не начат, попытка не завершена, пройден, закрыт.

WORK_TTL = 15 * 60               # готовый список живёт 15 минут; «Обновить» — не чаще раза в 2 минуты
WORK_FORCE_GAP = 2 * 60
_WORK_LOCKS: dict[str, asyncio.Lock] = {}
# Что студенту ещё сделать; остальное — сделанное и закрытое.
_ACTIONABLE = frozenset({"new", "draft", "reopened", "inprogress", "notstarted"})
_WORK_STATUS = {
    "new": "Не отправлено", "draft": "Черновик — не отправлен", "reopened": "Нужна повторная сдача",
    "submitted": "Отправлено на проверку", "graded": "Оценено", "closed": "Приём закрыт",
    "offline": "Без отправки — отметка преподавателя",
    "notstarted": "Не начат", "inprogress": "Попытка не завершена", "finished": "Пройден", "quizclosed": "Закрыт",
}


def _assign_full_state(status: dict[str, Any], team: bool) -> str:
    """Состояние задания по ответу mod_assign_get_submission_status — для каждой работы, не только несданной."""
    attempt = status.get("lastattempt") or {}
    if attempt.get("submissionsenabled") is False:
        return "offline"
    feedback = status.get("feedback") or {}
    submission = (attempt.get("teamsubmission") if team else None) or attempt.get("submission") or {}
    if attempt.get("graded") or attempt.get("gradingstatus") == "graded" or _plain(feedback.get("gradefordisplay") or ""):
        return "graded"
    code = str(submission.get("status") or "new")
    return code if code in ("new", "draft", "reopened", "submitted") else "new"


def _quiz_full_state(attempts: Any, quiz: dict[str, Any]) -> tuple[str, int, Optional[float]]:
    """(состояние, число завершённых попыток, лучшая оценка) теста — без лишнего запроса:
    оценка считается из сумм баллов завершённых попыток."""
    rows = (attempts.get("attempts") if isinstance(attempts, dict) else None) or []
    finished = [a for a in rows if isinstance(a, dict) and a.get("state") == "finished"]
    grades = [g for g in (_grade(a.get("sumgrades"), quiz) for a in finished) if g is not None]
    states = {str(a.get("state") or "") for a in rows if isinstance(a, dict)}
    if states & {"inprogress", "overdue"}:
        return "inprogress", len(finished), max(grades) if grades else None
    if finished:
        return "finished", len(finished), max(grades) if grades else None
    return "notstarted", 0, None


def _work_item(kind: str, item: dict[str, Any], course: dict[str, Any], code: str, due: int, opens: int,
               now: float, **extra: Any) -> dict[str, Any]:
    cmid = int(item.get("cmid") or item.get("coursemodule") or 0)
    course_id = int(course.get("id") or 0)
    actionable = code in _ACTIONABLE
    return {
        "id": f"{kind}:{int(item['id'])}",
        "kind": kind,
        "title": _plain(item.get("name") or "") or ("Тест" if kind == "quiz" else "Задание"),
        "course": _plain(course.get("displayname") or course.get("fullname") or ""),
        "courseId": course_id,
        "cmid": cmid,
        "due": int(due or 0),
        "opens": int(opens or 0) if opens and opens > now else 0,
        "status": code,
        "statusText": _WORK_STATUS.get(code, ""),
        "overdue": bool(actionable and due and due < now),
        "actionable": actionable,
        "url": _task_url(kind, cmid) if cmid else f"{BASE}/course/view.php?id={course_id}",
        **extra,
    }


def _work_sort_key(task: dict[str, Any]) -> tuple:
    """Сначала то, что нужно сделать: просроченное, затем со сроком, затем без срока;
    сделанное и закрытое — ниже, самые свежие сверху."""
    name = (task["course"].lower(), task["title"].lower())
    if task["actionable"]:
        if task["due"]:
            return (0 if task["overdue"] else 1, task["due"], *name)
        return (2, 0, *name)
    return (3, -task["due"], *name)


async def _collect_work(owner: str) -> tuple[list[dict[str, Any]], list[dict[str, Any]], bool]:
    """Обходит, как студент на «Моих курсах», каждый текущий видимый курс и собирает
    все задания и тесты с их состоянием. Возвращает (работы, список курсов, частичный сбой)."""
    now = time.time()
    userid = _MEM_SESSIONS[owner]["userid"] if owner in _MEM_SESSIONS else _userid(owner)
    rows = await _owner_call(owner, "core_enrol_get_users_courses", userid=userid, returnusercount=0)
    listing = _remember((owner, "courses"), _format_courses(owner, rows), 120)
    visible = {int(c["id"]): c for c in rows if isinstance(c, dict) and c.get("id")
               and _current_course(c, now) and not c.get("hidden")} if isinstance(rows, list) else {}
    if not visible:
        return [], listing, False
    ids = sorted(visible)
    assigns_raw, quizzes_raw = await asyncio.gather(
        _owner_call(owner, "mod_assign_get_assignments", courseids=ids),
        _owner_call(owner, "mod_quiz_get_quizzes_by_courses", courseids=ids),
        return_exceptions=True,
    )
    for result in (assigns_raw, quizzes_raw):
        if isinstance(result, MoodleTokenExpired):
            raise result
    partial = isinstance(assigns_raw, Exception) or isinstance(quizzes_raw, Exception)

    checks: list[tuple[str, dict[str, Any], dict[str, Any]]] = []
    if isinstance(assigns_raw, dict):
        for course_row in assigns_raw.get("courses") or []:
            course = visible.get(int(course_row.get("id") or 0))
            for item in (course_row.get("assignments") or []) if course else []:
                if isinstance(item, dict) and item.get("id"):
                    checks.append(("assign", item, course))
    if isinstance(quizzes_raw, dict):
        for item in quizzes_raw.get("quizzes") or []:
            course = visible.get(int(item.get("course") or 0)) if isinstance(item, dict) else None
            if course and item.get("id") and item.get("hasquestions", 1) and item.get("visible") not in (0, False):
                checks.append(("quiz", item, course))

    gate = asyncio.Semaphore(DEADLINE_CONCURRENCY)

    async def check(kind: str, item: dict[str, Any], course: dict[str, Any]) -> dict[str, Any]:
        async with gate:
            if kind == "assign":
                status = await _owner_call(owner, "mod_assign_get_submission_status", assignid=int(item["id"]))
                code = _assign_full_state(status if isinstance(status, dict) else {}, bool(item.get("teamsubmission")))
                cutoff = int(item.get("cutoffdate") or 0)
                if code in ("new", "draft", "reopened") and cutoff and cutoff < now:
                    code = "closed"                        # сдать уже нельзя — показываем как закрытое
                due = max(int(item.get("duedate") or 0),
                          int(((status or {}).get("lastattempt") or {}).get("extensionduedate") or 0))
                return _work_item("assign", item, course, code, due, int(item.get("allowsubmissionsfromdate") or 0), now)
            attempts = await _owner_call(owner, "mod_quiz_get_user_attempts", quizid=int(item["id"]),
                                         status="all", includepreviews=0)
            code, finished, best = _quiz_full_state(attempts, item)
            if code in ("notstarted", "inprogress") and int(item.get("timeclose") or 0) and int(item["timeclose"]) < now:
                code = "quizclosed"
            return _work_item("quiz", item, course, code, int(item.get("timeclose") or 0), int(item.get("timeopen") or 0),
                              now, attempts=finished, allowed=int(item.get("attempts") or 0), best=best,
                              grade=float(item.get("grade") or 0))

    results = await asyncio.gather(*(check(*entry) for entry in checks), return_exceptions=True)
    tasks: list[dict[str, Any]] = []
    for result in results:
        if isinstance(result, MoodleTokenExpired):
            raise result
        if isinstance(result, Exception):
            partial = True                      # один курс не ответил — остальное всё равно показываем
            continue
        tasks.append(result)
    tasks.sort(key=_work_sort_key)
    return tasks, listing, partial


async def work_list(username: str, password: str, *, force: bool = False) -> dict[str, Any]:
    """Все задания и тесты студента из всех курсов и список его курсов:
    {'items', 'courses', 'updated', 'partial'}."""
    username = (username or "").strip()
    if not username or not password:
        raise MoodleAuthError("Введите e-mail и пароль ЭИОС")
    cache_key = (account_key(username, password), "work")
    cached = _cached(cache_key, WORK_TTL)
    if cached is not None and (not force or time.time() - cached["updated"] < WORK_FORCE_GAP):
        return cached
    lock = _WORK_LOCKS.setdefault(cache_key[0], asyncio.Lock())
    async with lock:
        cached = _cached(cache_key, WORK_TTL)
        if cached is not None and (not force or time.time() - cached["updated"] < WORK_FORCE_GAP):
            return cached                     # пока ждали, соседний запрос уже всё собрал
        result = await run_with_account(username, password, _collect_work)
    items, listing, partial = result
    if len(_WORK_LOCKS) > 2000:
        for key in [k for k, held in _WORK_LOCKS.items() if not held.locked()]:
            _WORK_LOCKS.pop(key, None)
    answer = {"items": items, "courses": listing, "updated": int(time.time()), "partial": partial}
    return _remember(cache_key, answer, WORK_TTL)


# ── Файлы ────────────────────────────────────────────────────────────────────

_INLINE = ("image/png", "image/jpeg", "image/gif", "image/webp", "image/bmp", "image/svg+xml",
           "application/pdf", "text/plain")


def _with_token(url: str, token: str) -> str:
    parsed = urlparse(url)
    path = parsed.path
    if path.startswith("/pluginfile.php/"):
        path = "/webservice" + path
    if not path.startswith("/webservice/pluginfile.php/"):
        return url
    query = parsed.query
    query = "&".join(p for p in query.split("&") if p and not p.startswith("token=") and not p.startswith("forcedownload="))
    query = (query + "&" if query else "") + f"token={token}"
    return parsed._replace(path=path, query=query).geturl()


async def open_file(owner: str, url: str, range_header: str = "") -> tuple[int, dict[str, str], AsyncIterator[bytes]]:
    """Файл ЭИОС потоком: (статус, заголовки, тело). Ключ доступа добавляем только к файлам сайта."""
    if not _safe_file_origin(url):
        raise MoodleError("Файл не из ЭИОС.")
    saved = session(owner)
    if not saved:
        raise MoodleTokenExpired()
    target = _with_token(url, saved["token"]) if _is_file(url) else url
    headers = {"Range": range_header} if range_header and re.fullmatch(r"bytes=[\d\-, ]{1,60}", range_header) else {}
    for proxy in _proxies():
        try:
            response = await _get_file(target, proxy, headers)
        except (aiohttp.ClientError, asyncio.TimeoutError) as error:
            eios_client._pause_proxy(proxy, error)
            continue
        kind = response.headers.get("Content-Type", "application/octet-stream").split(";")[0].strip().lower()
        if response.status not in (200, 206):
            response.release()
            return 404, {}, _empty()
        first = b""
        if kind == "application/json" and _is_file(url):
            # Вместо файла Moodle может прислать JSON с ошибкой (ключ отозван, нет доступа).
            first = await response.content.read(4096)
            if b'"errorcode"' in first or b'"exception"' in first:
                response.release()
                return 404, {}, _empty()
        out = {"Content-Type": kind}
        for name in ("Content-Length", "Content-Range", "Accept-Ranges", "Last-Modified", "ETag"):
            if response.headers.get(name):
                out[name] = response.headers[name]

        async def body() -> AsyncIterator[bytes]:
            try:
                if first:
                    yield first
                async for chunk in response.content.iter_chunked(65536):
                    yield chunk
            finally:
                response.release()
        return response.status, out, body()
    raise MoodleError("Нет связи с ЭИОС. Попробуйте ещё раз.")


def _safe_file_origin(url: str) -> bool:
    try:
        parsed = urlparse(url)
        return (parsed.scheme == "https" and parsed.hostname == HOST and parsed.port in (None, 443)
                and parsed.username is None and parsed.password is None)
    except ValueError:
        return False


async def _get_file(target: str, proxy: Optional[str], headers: dict[str, str]) -> aiohttp.ClientResponse:
    client = _client(proxy)
    for _ in range(5):
        response = await client.get(target, proxy=proxy, headers=headers, timeout=FILE_TIMEOUT, allow_redirects=False)
        if response.status not in (301, 302, 303, 307, 308):
            return response
        location = response.headers.get("Location")
        response.release()
        if not location:
            raise MoodleError("ЭИОС вернул пустое перенаправление.")
        try:
            target = urljoin(target, location)
        except ValueError:
            raise MoodleError("ЭИОС вернул некорректное перенаправление.") from None
        if not _safe_file_origin(target):
            raise MoodleError("Файл перенаправлен за пределы ЭИОС.")
    raise MoodleError("Слишком много перенаправлений файла в ЭИОС.")


async def _empty() -> AsyncIterator[bytes]:
    if False:
        yield b""


def response_headers(kind: str, name: str, download: bool, upstream: dict[str, str]) -> dict[str, str]:
    """Заголовки ответа мини-аппу. Всё, что браузер мог бы исполнить (HTML, SVG, скрипты),
    отдаётся только на скачивание и в песочнице — иначе файл из курса выполнил бы код
    на домене мини-аппа."""
    inline = not download and kind in _INLINE
    safe_type = kind if kind in _INLINE or kind.startswith(("audio/", "video/", "image/")) else "application/octet-stream"
    if kind.startswith(("audio/", "video/")) and not download:
        inline = True
    disposition = "inline" if inline else "attachment"
    headers = {
        "Content-Type": safe_type,
        "Content-Disposition": f"{disposition}; filename*=UTF-8''{quote(name, safe='')}",
        "Cache-Control": "private, max-age=43200",
        "X-Content-Type-Options": "nosniff",
    }
    if safe_type != "application/pdf":
        headers["Content-Security-Policy"] = "default-src 'none'; img-src 'self' data:; media-src 'self'; style-src 'unsafe-inline'; sandbox"
    for key in ("Content-Length", "Content-Range", "Accept-Ranges", "Last-Modified", "ETag"):
        if upstream.get(key):
            headers[key] = upstream[key]
    return headers
