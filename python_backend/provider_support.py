"""Bounded shared fetches for public university schedule sources."""
from __future__ import annotations

import asyncio
from collections import OrderedDict
import ipaddress
import json
import logging
import os
import re
import ssl
import time
from email.utils import parsedate_to_datetime
from datetime import date, datetime, timedelta
from zoneinfo import ZoneInfo
from typing import Any
from urllib.parse import quote, urlsplit
from uuid import NAMESPACE_URL, uuid5

import certifi
import httpx
from fastapi import HTTPException

log = logging.getLogger("native-api.sources")

# Промежуточный сертификат GlobalSign GCC R3 DV TLS CA 2020 (открытый, не секрет). Сайт edu.sfu-kras.ru
# присылает только свой лист без него: браузеры достраивают цепочку сами, Python и curl на сервере — нет.
# SHA-256: 76:25:38:43:95:09:C4:11:C4:37:D3:C5:67:56:3E:13:78:67:12:81:FC:4A:14:64:AD:D0:31:87:08:43:67:6E
_GLOBALSIGN_INTERMEDIATE = """
-----BEGIN CERTIFICATE-----
MIIEsDCCA5igAwIBAgIQd70OB0LV2enQSdd00CpvmjANBgkqhkiG9w0BAQsFADBM
MSAwHgYDVQQLExdHbG9iYWxTaWduIFJvb3QgQ0EgLSBSMzETMBEGA1UEChMKR2xv
YmFsU2lnbjETMBEGA1UEAxMKR2xvYmFsU2lnbjAeFw0yMDA3MjgwMDAwMDBaFw0y
OTAzMTgwMDAwMDBaMFMxCzAJBgNVBAYTAkJFMRkwFwYDVQQKExBHbG9iYWxTaWdu
IG52LXNhMSkwJwYDVQQDEyBHbG9iYWxTaWduIEdDQyBSMyBEViBUTFMgQ0EgMjAy
MDCCASIwDQYJKoZIhvcNAQEBBQADggEPADCCAQoCggEBAKxnlJV/de+OpwyvCXAJ
IcxPCqkFPh1lttW2oljS3oUqPKq8qX6m7K0OVKaKG3GXi4CJ4fHVUgZYE6HRdjqj
hhnuHY6EBCBegcUFgPG0scB12Wi8BHm9zKjWxo3Y2bwhO8Fvr8R42pW0eINc6OTb
QXC0VWFCMVzpcqgz6X49KMZowAMFV6XqtItcG0cMS//9dOJs4oBlpuqX9INxMTGp
6EASAF9cnlAGy/RXkVS9nOLCCa7pCYV+WgDKLTF+OK2Vxw3RUJ/p8009lQeUARv2
UCcNNPCifYX1xIspvarkdjzLwzOdLahDdQbJON58zN4V+lMj0msg+c0KnywPIRp3
BMkCAwEAAaOCAYUwggGBMA4GA1UdDwEB/wQEAwIBhjAdBgNVHSUEFjAUBggrBgEF
BQcDAQYIKwYBBQUHAwIwEgYDVR0TAQH/BAgwBgEB/wIBADAdBgNVHQ4EFgQUDZjA
c3+rvb3ZR0tJrQpKDKw+x3wwHwYDVR0jBBgwFoAUj/BLf6guRSSuTVD6Y5qL3uLd
G7wwewYIKwYBBQUHAQEEbzBtMC4GCCsGAQUFBzABhiJodHRwOi8vb2NzcDIuZ2xv
YmFsc2lnbi5jb20vcm9vdHIzMDsGCCsGAQUFBzAChi9odHRwOi8vc2VjdXJlLmds
b2JhbHNpZ24uY29tL2NhY2VydC9yb290LXIzLmNydDA2BgNVHR8ELzAtMCugKaAn
hiVodHRwOi8vY3JsLmdsb2JhbHNpZ24uY29tL3Jvb3QtcjMuY3JsMEcGA1UdIARA
MD4wPAYEVR0gADA0MDIGCCsGAQUFBwIBFiZodHRwczovL3d3dy5nbG9iYWxzaWdu
LmNvbS9yZXBvc2l0b3J5LzANBgkqhkiG9w0BAQsFAAOCAQEAy8j/c550ea86oCkf
r2W+ptTCYe6iVzvo7H0V1vUEADJOWelTv07Obf+YkEatdN1Jg09ctgSNv2h+LMTk
KRZdAXmsE3N5ve+z1Oa9kuiu7284LjeS09zHJQB4DJJJkvtIbjL/ylMK1fbMHhAW
i0O194TWvH3XWZGXZ6ByxTUIv1+kAIql/Mt29PmKraTT5jrzcVzQ5A9jw16yysuR
XRrLODlkS1hyBjsfyTNZrmL1h117IFgntBA5SQNVl9ckedq5r4RSAU85jV8XK5UL
REjRZt2I6M9Po9QL7guFLu4sPFJpwR1sPJvubS2THeo7SxYoNDtdyBHs7euaGcMa
D/fayQ==
-----END CERTIFICATE-----
"""
_TLS: ssl.SSLContext | None = None


def tls_context() -> ssl.SSLContext:
    """Доверенные корни certifi плюс промежуточный сертификат GlobalSign. Проверка сертификата не отключена."""
    global _TLS
    if _TLS is None:
        context = ssl.create_default_context(cafile=certifi.where())
        context.load_verify_locations(cadata=_GLOBALSIGN_INTERMEDIATE)
        _TLS = context
    return _TLS


class ProviderUnavailable(HTTPException):
    """source_down=True — сайт вуза не ответил; False — ответил, но нужного дня нет.

    По этому признаку провайдер решает, можно ли отдать протухший снимок: пока
    сайт жив и говорит «такой недели нет», подменять его вчерашними данными нельзя.
    """
    def __init__(self, detail="Сайт вуза временно недоступен. Попробуйте обновить расписание позже.",
                 source_down=False):
        super().__init__(503, detail, headers={"Retry-After": "15"})
        self.source_down = source_down


def identified_lessons(institution, group, day, lessons):
    """The native Lesson schema requires a UUID, including HTML providers."""
    return [{"id": str(uuid5(NAMESPACE_URL, json.dumps(
                ["timora", institution, group, day, item], ensure_ascii=False, sort_keys=True))), **item}
            for item in lessons]


_PROXY_SCHEMES = ("http", "https")
_PROXY_BAD_LOGGED: set[str] = set()


def _proxy_from_parts(suffix: str) -> str | None:
    host, port = os.getenv("PROXY_HOST" + suffix, "").strip(), os.getenv("PROXY_PORT" + suffix, "").strip()
    if not host or not port:
        return None
    user, password = os.getenv("PROXY_USER" + suffix, "").strip(), os.getenv("PROXY_PASS" + suffix, "").strip()
    auth = f"{quote(user, safe='')}:{quote(password, safe='')}@" if user and password else ""
    return f"http://{auth}{host}:{port}"


def _valid_proxy(url: str, source: str) -> bool:
    """Только http(s)-прокси с хостом и портом. Ошибку пишем без самого адреса — в нём пароль."""
    try:
        parts = urlsplit(url)
        ok = parts.scheme in _PROXY_SCHEMES and bool(parts.hostname) and parts.port is not None \
            and not parts.path.strip("/") and not parts.query
    except ValueError:
        ok = False
    if not ok and source not in _PROXY_BAD_LOGGED:
        _PROXY_BAD_LOGGED.add(source)
        log.warning("прокси в %s пропущен: нужен вид http://логин:пароль@хост:порт", source)
    return ok


def proxies(key: str | None = None) -> list[str | None]:
    """Список прокси для запроса. [None] — идти напрямую.

    Откуда берётся (первое непустое):
      TIMORA_PROXIES_<ВУЗ>   — свои прокси вуза (например TIMORA_PROXIES_SIBSIU), через запятую;
      TIMORA_PROXIES         — общий список через запятую или пробел;
      PROXY_HOST/PORT/USER/PASS, *_2, *_3 — прежний способ, работает как раньше.
    В TIMORA_PROXIES_<ВУЗ> можно написать «direct» — этот вуз всегда напрямую.
    Адреса прокси (в них логин и пароль) никогда не попадают в журнал и ответы API.
    """
    if key:
        name = "TIMORA_PROXIES_" + re.sub(r"[^A-Z0-9]", "_", key.upper())
        raw = os.getenv(name, "").strip()
        if raw.lower() == "direct":
            return [None]
        found = [item for item in re.split(r"[\s,]+", raw) if item and _valid_proxy(item, name)]
        if found:
            return found
    raw = os.getenv("TIMORA_PROXIES", "").strip()
    result = [item for item in re.split(r"[\s,]+", raw) if item and _valid_proxy(item, "TIMORA_PROXIES")]
    for suffix in ("", "_2", "_3"):
        url = _proxy_from_parts(suffix)
        if url and url not in result and _valid_proxy(url, "PROXY_HOST" + suffix):
            result.append(url)
    return result or [None]


def proxy_label(proxy: str | None, pool: list[str | None]) -> str:
    """Подпись прокси для журнала: «прокси №2» или «напрямую» — без адреса и пароля."""
    if proxy is None:
        return "напрямую"
    try:
        return f"прокси №{pool.index(proxy) + 1}"
    except ValueError:
        return "прокси"


def is_proxy_fault(error: BaseException, proxied: bool) -> bool:
    """Ошибка на стороне прокси, а не сайта вуза.

    Через прокси TCP-соединение открывается к самому прокси, поэтому «не соединилось» —
    это прокси. ProxyError — прокси не открыл туннель (502/407 и т.п.). Таймаут чтения и
    обрыв ответа — уже разговор с сайтом вуза."""
    if isinstance(error, httpx.ProxyError):
        return True
    return proxied and isinstance(error, (httpx.ConnectError, httpx.ConnectTimeout))


def retry_after(response: httpx.Response, cap: float = 120.0) -> float | None:
    """Сколько секунд просит подождать сайт (429/503 с Retry-After); None — не просит."""
    value = (response.headers.get("Retry-After") or "").strip()
    if value.isdigit():
        return min(float(value), cap)
    if value:
        try:
            return min(max(0.0, parsedate_to_datetime(value).timestamp() - time.time()), cap)
        except (ValueError, TypeError, OverflowError):
            pass
    return None


SNAPSHOT_DIR = os.getenv("TIMORA_SNAPSHOT_DIR", "/opt/timora/data")
SNAPSHOT_MAX_AGE = float(os.getenv("TIMORA_SNAPSHOT_MAX_AGE", str(36 * 3600)))
USER_AGENT = "Mozilla/5.0 (compatible; TimoraSchedule/1.0)"


class Snapshot:
    """Ежедневный полный снимок расписания вуза (html_sync.py).

    Формат компактный: уникальные пары один раз в "lessons", у групп — даты со
    ссылками-номерами. Файл перечитывается, когда меняется, — перезапуск не нужен.
    Снимок старше SNAPSHOT_MAX_AGE не используется: тогда провайдер идёт на сайт.
    """
    def __init__(self, institution, max_age=None):
        self.path = os.path.join(SNAPSHOT_DIR, f"{institution}_snapshot.json")
        # Срок годности снимка. По умолчанию — общий SNAPSHOT_MAX_AGE (ночной обход);
        # вузам с обходом раз в неделю нужен свой, иначе на второй день провайдер
        # бросит снимок и пойдёт на сайт на каждый запрос студента.
        self.max_age = max_age
        self.mtime = None
        self.data = None
        self.keys = {}
        self.lock = asyncio.Lock()

    def _read(self):
        with open(self.path, encoding="utf-8") as fh:
            return json.load(fh)

    async def load(self, allow_stale=False):
        try:
            mtime = os.stat(self.path).st_mtime
        except OSError:
            return None
        if mtime != self.mtime:
            async with self.lock:
                if mtime != self.mtime:
                    try:
                        data = await asyncio.to_thread(self._read)
                    except (OSError, ValueError):
                        data = None
                    if isinstance(data, dict):
                        self.data, self.mtime = data, mtime
                        self.keys = {name.upper().replace(" ", ""): name for name in (data.get("groups") or {})}
        data = self.data
        if not isinstance(data, dict):
            return None
        # Протухший снимок обычным путём не отдаём, но он остаётся последним
        # рубежом, когда сайт вуза лежит: allow_stale=True просит именно его.
        limit = SNAPSHOT_MAX_AGE if self.max_age is None else self.max_age
        if not allow_stale and time.time() - float(data.get("generated_at") or 0) > limit:
            return None
        return data

    async def group_names(self, allow_stale=False):
        data = await self.load(allow_stale)
        return sorted(data.get("groups") or {}) if data else None

    async def _record(self, group, allow_stale=False):
        data = await self.load(allow_stale)
        if not data:
            return None, None
        groups = data.get("groups") or {}
        name = group.strip()
        record = groups.get(name) or groups.get(self.keys.get(name.upper().replace(" ", ""), ""))
        return (data, record) if isinstance(record, dict) else (data, None)

    async def dates(self, group, allow_stale=False):
        """{yyyy-mm-dd: [пары]} группы из снимка; None — снимка нет или группы в нём нет."""
        data, record = await self._record(group, allow_stale)
        if record is None:
            return None
        table = data.get("lessons") or []
        result = {iso: [table[i] for i in refs if isinstance(i, int) and 0 <= i < len(table)]
                  for iso, refs in (record.get("dates") or {}).items()}
        verified = record.get("verified_at")
        if not verified and allow_stale:
            generated = data.get("generated_at")
            limit = SNAPSHOT_MAX_AGE if self.max_age is None else self.max_age
            if isinstance(generated, (int, float)) and time.time() - generated > limit:
                verified = generated
        if isinstance(verified, (float, int)) and verified > 0:
            stamp = datetime.fromtimestamp(verified, ZoneInfo("Asia/Novosibirsk")).strftime("%d.%m.%Y")
            note = f"Сохранённое расписание от {stamp}"
            return {iso: [{**item, "note": "; ".join(filter(None, (item.get("note"), note)))} for item in items]
                    for iso, items in result.items()}
        return result

    async def published_range(self, group, allow_stale=False):
        """(первый, последний) день, за который вуз опубликовал расписание группы; дни внутри
        без пар — настоящие дни без занятий, а не «нет данных». None — диапазон не записан."""
        _, record = await self._record(group, allow_stale)
        span = (record or {}).get("range")
        if isinstance(span, list) and len(span) == 2 and all(isinstance(x, str) for x in span):
            return span[0], span[1]
        return None

    async def no_pairs(self, group, allow_stale=False):
        """Явная запись «группа известна, вуз не показал ни одной пары» (метка no_pairs в снимке).

        html_sync пишет её для групп каталога, которые обход скачал, но без пар (сессия):
        студент такой группы должен получать «пар нет», а не «расписание обновляется».
        Протухший снимок здесь как отсутствующий: fresh-путь (allow_stale=False)."""
        _, record = await self._record(group, allow_stale)
        return bool(record and record.get("no_pairs"))

    async def details(self, allow_stale=False):
        """Подписи групп (институт, курс), если обход их записал."""
        data = await self.load(allow_stale)
        details = (data or {}).get("details")
        return details if isinstance(details, list) else None


MAX_REDIRECTS = 5


def _site(host: str) -> str:
    return ".".join(host.lower().rstrip(".").split(".")[-2:])


def redirect_allowed(origin: str, target: str, extra_sites: tuple[str, ...] = ()) -> bool:
    """Редирект — только в пределах сайта вуза (тот же домен второго уровня) или явно названных
    сайтов (extra_sites: CDN облака), по http(s), без понижения https → http и без IP-адресов.
    Иначе взломанный или подменённый сайт мог бы направить сервер на внутренние адреса
    (127.0.0.1, сеть хостинга), а ответ — попасть в снимок."""
    source, dest = urlsplit(origin), urlsplit(target)
    host = (dest.hostname or "").lower()
    if dest.scheme not in ("http", "https") or not host or (source.scheme == "https" and dest.scheme != "https"):
        return False
    try:
        ipaddress.ip_address(host)
        return False
    except ValueError:
        pass
    sites = [_site(source.hostname or ""), *extra_sites]
    return any("." in site and (host == site or host.endswith("." + site)) for site in sites)


async def read_checked(client: httpx.AsyncClient, method: str, url: str, max_bytes: int,
                       too_big: Exception, extra_sites: tuple[str, ...] = (), **kwargs) -> tuple[httpx.Response, bytes]:
    """Запрос с редиректами вручную (redirect_allowed) → (ответ, тело). Тело читается только у 200
    и не больше max_bytes (иначе too_big)."""
    origin = url
    for _ in range(MAX_REDIRECTS + 1):
        async with client.stream(method, url, **kwargs) as response:
            if response.is_redirect:
                target = str(response.url.join(response.headers.get("location", "")))
                if not redirect_allowed(origin, target, extra_sites):
                    log.warning("%s: перенаправление на чужой адрес отклонено", urlsplit(origin).netloc)
                    raise ProviderUnavailable("Сайт вуза перенаправил на чужой адрес.", source_down=False)
                url = target
                if response.status_code == 303 or (method == "POST" and response.status_code in (301, 302)):
                    method = "GET"
                    kwargs = {k: v for k, v in kwargs.items() if k not in ("data", "json", "content", "files")}
                continue
            data = bytearray()
            if response.status_code == 200:
                async for part in response.aiter_bytes():
                    data.extend(part)
                    if len(data) > max_bytes:
                        raise too_big
            return response, bytes(data)
    raise ProviderUnavailable("Сайт вуза перенаправляет по кругу.", source_down=False)


# Что пропустил последний обход при сборе каталога (факультеты, кафедры, курсы). html_sync.py читает
# список после обхода: если он не пуст, группы, которых нет в новом обходе, берутся из прошлого снимка —
# иначе сбой одного факультета на сутки оставлял бы его студентов без расписания.
CATALOG_SKIPPED: list[str] = []


async def tolerant(items, fetch_one, *, what: str, max_fail_share: float = 0.5) -> list[tuple[Any, Any]]:
    """Запросы каталога по списку: сбой одного пункта пропускается (повторит следующий обход).

    Возвращает [(пункт, результат)] удачных. Падает, только если не ответила большая часть списка —
    тогда это сбой сайта, и обход повторит systemd (Restart=on-failure в timora-html-sync@.service).
    """
    items = list(items)
    done: list[tuple[Any, Any]] = []
    skipped = 0
    for item in items:
        try:
            done.append((item, await fetch_one(item)))
        except Exception as error:   # noqa: BLE001 — один факультет не роняет весь каталог
            skipped += 1
            note = f"{what} {item}: {getattr(error, 'detail', None) or type(error).__name__}"[:160]
            CATALOG_SKIPPED.append(note)
            log.warning("каталог: пропущено — %s", note)
    if items and skipped > max_fail_share * len(items):
        raise ProviderUnavailable(f"{what}: не ответили {skipped} из {len(items)}", source_down=True)
    return done


class CrawlClient:
    """HTTP-клиент полного обхода: свои соединения, повторы и смена прокси.

    Общий кэш и лимиты Source не трогает — обход не мешает запросам студентов.
    Вежливость к сайту вуза: не больше `concurrency` запросов сразу, пауза `pause` после
    каждого, при 429/503 — ждём столько, сколько попросил сайт (Retry-After), и дальше
    идём медленнее. Повторов конечное число; сбой прокси и сбой сайта считаются отдельно.
    """
    MAX_BYTES = 25 * 1024 * 1024        # файл расписания больше этого — не расписание

    def __init__(self, concurrency=4, timeout=40, retries=3, pause=0.1, direct=False, proxy_key=None,
                 max_bytes=None, redirect_sites=(), headers=None, direct_fallback=False):
        self.headers = {"User-Agent": USER_AGENT} if headers is None else headers
        self.proxy_list = [None] if direct else proxies(proxy_key)
        if direct_fallback and None not in self.proxy_list:
            self.proxy_list.append(None)
        self.redirect_sites = tuple(redirect_sites)   # чужие сайты, куда можно перенаправлять (CDN)
        self.preferred = 0
        self.semaphore = asyncio.Semaphore(concurrency)
        self.timeout, self.retries, self.pause = timeout, retries, pause
        self.max_bytes = max_bytes or self.MAX_BYTES
        self.clients = {}
        self.pages = 0
        # Счётчики для отчёта обхода: чьи это сбои — прокси или сайта вуза.
        self.stats = {"proxy_errors": 0, "site_errors": 0, "rate_limited": 0, "retries": 0}
        self.proxy_down_until: dict[int, float] = {}
        self.proxy_failures: dict[int, int] = {}
        self.paused_until = 0.0

    async def __aenter__(self):
        return self

    async def __aexit__(self, *exc):
        for client in self.clients.values():
            await client.aclose()

    def _client(self, proxy):
        key = proxy or "direct"
        if key not in self.clients:
            # Редиректы — вручную, только в пределах сайта вуза (read_checked).
            self.clients[key] = httpx.AsyncClient(proxy=proxy, timeout=self.timeout, follow_redirects=False, verify=tls_context(),
                                                  headers=self.headers)
        return self.clients[key]

    def _pick(self, attempt: int) -> int | None:
        """Следующий прокси по кругу, пропуская тех, кто только что падал."""
        count = len(self.proxy_list)
        now = time.monotonic()
        for shift in range(count):
            index = (self.preferred + attempt + shift) % count
            if self.proxy_down_until.get(index, 0) <= now:
                return index
        return None

    def _cool_proxy(self, index: int, *, denied: bool = False) -> None:
        self.stats["proxy_errors"] += 1
        misses = self.proxy_failures.get(index, 0) + 1
        self.proxy_failures[index] = misses
        seconds = 1800 if denied else 120 * (2 ** min(misses - 1, 4))
        self.proxy_down_until[index] = time.monotonic() + seconds

    async def _read(self, method, url, proxy, **kwargs):
        return await read_checked(self._client(proxy), method, url, self.max_bytes,
                                  ProviderUnavailable("сайт вернул слишком большой ответ", source_down=False),
                                  self.redirect_sites, **kwargs)

    async def request(self, method, url, binary=False, **kwargs):
        """Текст страницы; binary=True — сырые байты (файлы расписаний, например Excel или PDF)."""
        last = "нет ответа"
        attempts = self.retries * max(1, len(self.proxy_list))
        for attempt in range(attempts):
            wait = min(2 ** attempt, 15)
            async with self.semaphore:
                delay = self.paused_until - time.monotonic()
                if delay > 120:
                    raise ProviderUnavailable("сайт временно отложил запросы", source_down=True)
                if delay > 0:
                    await asyncio.sleep(delay)
                index = self._pick(attempt)
                if index is None:
                    raise ProviderUnavailable("все настроенные прокси на паузе после сбоев", source_down=True)
                proxy = self.proxy_list[index]
                try:
                    response, data = await self._read(method, url, proxy, **kwargs)
                except httpx.HTTPError as error:
                    if is_proxy_fault(error, proxy is not None):
                        self._cool_proxy(index)
                        last = f"{proxy_label(proxy, self.proxy_list)} не отвечает ({type(error).__name__})"
                        wait = 1
                    else:
                        self.stats["site_errors"] += 1
                        last = f"сайт не ответил ({type(error).__name__})"
                else:
                    status = response.status_code
                    asked = retry_after(response, cap=float("inf")) if status in (429, 503) else None
                    last = f"HTTP {status}"
                    if status == 407 and proxy is not None:
                        self._cool_proxy(index, denied=True)
                        last = f"{proxy_label(proxy, self.proxy_list)}: нужна авторизация (407)"
                    elif status == 429 or (status == 503 and asked is not None):
                        self.stats["rate_limited"] += 1
                        wait = max(wait, asked if asked is not None else 30)
                        self.paused_until = max(self.paused_until, time.monotonic() + wait)
                        self.pause = min(max(self.pause * 2, 1.0), 10.0)
                        if wait > 120:
                            raise ProviderUnavailable("сайт временно отложил запросы", source_down=True)
                    elif status == 404:
                        raise ProviderUnavailable("страницы нет на сайте (404)", source_down=False)
                    elif status == 200 and data:
                        self.proxy_failures.pop(index, None)
                        self.preferred = index
                        self.pages += 1
                        await asyncio.sleep(self.pause)
                        return data if binary else data.decode(response.encoding or "utf-8", errors="replace")
                    else:
                        self.stats["site_errors"] += 1
            if attempt + 1 < attempts:
                self.stats["retries"] += 1
                await asyncio.sleep(wait)
        log.warning("обход: %s — %s", urlsplit(url).netloc, last)
        raise ProviderUnavailable(f"страница не загрузилась: {last}", source_down=True)


class Source:
    """One task per key, finite queue/cache, and a separate network limit."""
    def __init__(self, *, cache_size=256, task_limit=16, network_limit=4, deadline=18, direct=False,
                 proxy_key=None, max_bytes=4 * 1024 * 1024, headers=None):
        self.headers = {"User-Agent": USER_AGENT} if headers is None else headers
        self.cache = OrderedDict()
        self.tasks = {}
        self.cache_size, self.task_limit, self.deadline = cache_size, task_limit, deadline
        self.network = asyncio.Semaphore(network_limit)
        self.preferred_proxy = None
        # direct=True — сайт вуза открыт с любого адреса (needs_proxy=False в реестре).
        # Через прокси такой сайт может вообще не отвечать, как kuzstu.ru.
        self.direct = direct
        # proxy_key — id вуза: его собственные прокси из TIMORA_PROXIES_<ВУЗ>, если заданы.
        self.proxy_key = proxy_key
        self.max_bytes = max_bytes

    def _store(self, key, value, ttl, failed=False, down=False):
        self.cache.pop(key, None)
        self.cache[key] = (time.monotonic() + ttl, value, failed, down)
        while len(self.cache) > self.cache_size:
            self.cache.popitem(last=False)

    async def cached(self, key, loader, ttl=1800):
        previous = self.cache.get(key)
        if previous is not None and previous[0] > time.monotonic():
            self.cache.move_to_end(key)
            if previous[2]:
                raise ProviderUnavailable(previous[1], source_down=previous[3])
            return previous[1]
        task = self.tasks.get(key)
        if task is None:
            if len(self.tasks) >= self.task_limit:
                raise ProviderUnavailable("Сайт вуза занят. Повторите запрос через несколько секунд.",
                                          source_down=True)
            async def load():
                try:
                    async with asyncio.timeout(self.deadline):
                        value = await loader()
                    self._store(key, value, ttl)
                    return value
                except (TimeoutError, httpx.HTTPError, ProviderUnavailable) as error:
                    detail = error.detail if isinstance(error, ProviderUnavailable) else "Сайт вуза не ответил вовремя. Попробуйте ещё раз."
                    down = getattr(error, "source_down", True)   # таймаут и сетевая ошибка — всегда сбой сайта
                    self._store(key, detail, 15, failed=True, down=down)
                    raise ProviderUnavailable(detail, source_down=down) from None
            task = asyncio.create_task(load())
            self.tasks[key] = task
            def complete(finished):
                if self.tasks.get(key) is finished:
                    self.tasks.pop(key, None)
                # A timed-out/disconnected waiter must not produce unobserved
                # task exceptions while the shared request completes.
                if not finished.cancelled():
                    finished.exception()
            task.add_done_callback(complete)
        return await asyncio.shield(task)

    async def fetch(self, method, url, binary=False, **kwargs):
        candidates = [None] if self.direct else proxies(self.proxy_key)
        pool = list(candidates)
        if self.preferred_proxy in candidates:
            candidates.remove(self.preferred_proxy)
            candidates.insert(0, self.preferred_proxy)
        not_found = False
        async with asyncio.timeout(self.deadline):
            async with self.network:
                for proxy in candidates:
                    try:
                        async with httpx.AsyncClient(timeout=6, proxy=proxy, follow_redirects=False, verify=tls_context(),
                                                     headers=self.headers) as client:
                            response, data = await read_checked(
                                client, method, url, self.max_bytes,
                                ProviderUnavailable("Сайт вуза вернул слишком большой ответ.", source_down=True), **kwargs)
                        if response.status_code == 404:
                            not_found = True
                            break            # страницы нет — другой прокси её не найдёт
                        if response.status_code != 200 or not data:
                            continue
                        self.preferred_proxy = proxy
                        if binary:
                            return data
                        return data.decode(response.encoding or "utf-8", errors="replace")
                    except httpx.HTTPError as error:
                        # Never log exception repr or the proxy URL: they may include proxy userinfo.
                        if is_proxy_fault(error, proxy is not None):
                            log.warning("%s: %s не отвечает (%s)", urlsplit(url).netloc,
                                        proxy_label(proxy, pool), type(error).__name__)
                        continue
        if not_found:
            raise ProviderUnavailable("На сайте вуза нет такой страницы расписания.", source_down=False)
        raise ProviderUnavailable(source_down=True)


# Нерабочие праздничные дни (повтор прошлого цикла и шаблоны семестра пар на них не ставят).
# Фиксированные даты по ст. 112 ТК РФ — одни и те же каждый год, известны на ЛЮБОЙ год:
# 1–8 января (новогодние каникулы), 23 февраля, 8 марта, 1 мая, 9 мая, 12 июня, 4 ноября.
_FIXED_HOLIDAY_DAYS = frozenset({(1, d) for d in range(1, 9)}
                                | {(2, 23), (3, 8), (5, 1), (5, 9), (6, 12), (11, 4)})
# Переносы выходных — ежегодным постановлением правительства: свой список на каждый год.
# Известно: 2026 — 31 декабря стало выходным указом. Когда выйдет постановление на очередной
# год, допишите его даты сюда (когда-то список вели целиком, от чего он и протухал: кончался
# 12.06.2027, и шаблонные пары попадали в праздники сезона 2027/28).
_HOLIDAY_TRANSFERS: dict[int, frozenset] = {2026: frozenset({date(2026, 12, 31)})}


def is_ru_holiday(day: date) -> bool:
    """Нерабочий праздничный день РФ для любого года.

    Фиксированные даты известны всегда; переносы — только за известные годы. За горизонтом
    переносов считаем, что их нет (не выдумываем декреты заранее): шаблонная пара в такой
    день показывается, если вуз её поставил, — показать пару, которую вуз реально написал,
    безопаснее, чем скрыть настоящий день занятий.
    """
    if (day.month, day.day) in _FIXED_HOLIDAY_DAYS:
        return True
    return day in _HOLIDAY_TRANSFERS.get(day.year, frozenset())


def ru_holidays_between(first: date, last: date) -> set:
    """Праздники в диапазоне дат — как skip для source_formats.semester_days и шаблонов вуза."""
    result = set()
    for year in range(first.year, last.year + 1):
        result |= {date(year, month, day) for month, day in _FIXED_HOLIDAY_DAYS
                   if first <= date(year, month, day) <= last}
        result |= {day for day in _HOLIDAY_TRANSFERS.get(year, ()) if first <= day <= last}
    return result


REPEAT_TAIL_DAYS = 2      # окно цикла может кончаться раньше на выходные: суббота и воскресенье без пар
REPEAT_NOTE = "Как в прошлые недели: сайт {title} сейчас не отдаёт расписание, сверяйтесь с кафедрой"


def _is_outage(error) -> bool:
    """Сайт не ответил (таймаут, сеть, прокси) — в отличие от «такой недели нет»."""
    return isinstance(error, TimeoutError) or getattr(error, "source_down", False)


class SnapshotProvider:
    """groups / lessons / range_lessons для вуза, чьё расписание собирает обход (html_sync).

    Ответ берётся из снимка на диске — сайт вуза студент не дёргает. Свежесть снимка задаёт
    max_age (обход раз в двое суток → трое суток с запасом на один неудачный обход). Если
    снимка нет или он протух — `live(group)` скачивает одну группу с сайта (если вуз это
    позволяет), а когда сайт не ответил — отдаётся последний удачный снимок, каким бы
    старым он ни был: прошлое расписание лучше пустого экрана.

    Пары отдаются во внутреннем виде; общий вид (слияние, подгруппы, тип) делает
    schedule_normalize в native_api — одинаково для всех вузов.

    repeat_days — у вуза, который публикует окно ровно в один цикл (ИрГУПС: две недели, чётная и нечётная),
    после конца снимка, пока сайт лежит, дни берутся из того же дня прошлого цикла — с пометкой в note,
    без праздников и не дальше repeat_limit дней от конца окна. 27.10.2026 сайт ИрГУПС переезжал на новый
    движок, страница расписания отвечала 404, а снимок кончался 02.11 — дальше студенты видели бы только ошибку.
    """
    def __init__(self, institution, title, max_age, live=None, live_groups=None, deadline=30,
                 repeat_days=0, repeat_limit=28):
        self.institution, self.title = institution, title
        self.repeat_days, self.repeat_limit = repeat_days, repeat_limit
        self.snapshot = Snapshot(institution, max_age=max_age)
        self.live, self.live_groups = live, live_groups
        self.source = Source(proxy_key=institution, deadline=deadline)
        self.SNAPSHOT = True

    async def _day(self, group, date_iso, allow_stale=False):
        dates = await self.snapshot.dates(group, allow_stale)
        if dates is None:
            return None
        if date_iso in dates:
            return dates[date_iso]
        span = await self.snapshot.published_range(group, allow_stale)
        if span and span[0] <= date_iso <= span[1]:
            return []
        return None

    async def _repeated(self, group, date_iso):
        """День после конца снимка — как тот же день прошлого цикла; None — повторять нельзя или нечего."""
        if not self.repeat_days:
            return None
        dates = await self.snapshot.dates(group, allow_stale=True)
        span = await self.snapshot.published_range(group, allow_stale=True)
        if dates is None or not span:
            return None
        first, last, day = date.fromisoformat(span[0]), date.fromisoformat(span[1]), date.fromisoformat(date_iso)
        gap = (day - last).days
        # Окно в снимке кончается последним днём с парами: у ИрГУПС это пятница, 12 дней вместо 14 — выходные
        # в конце цикла не записаны. Такое окно считаем полным циклом (REPEAT_TAIL_DAYS), а эти дни — без пар.
        if gap <= 0 or gap > self.repeat_limit or (last - first).days + 1 < self.repeat_days - REPEAT_TAIL_DAYS:
            return None
        if is_ru_holiday(day):
            return []
        source = first + timedelta(days=(day - first).days % self.repeat_days)
        while source >= first and is_ru_holiday(source):     # праздник внутри окна — берём цикл раньше
            source -= timedelta(days=self.repeat_days)
        if source < first:
            return None
        if source > last:
            return []                                        # выходные в конце цикла
        note = REPEAT_NOTE.format(title=self.title)
        return [{**item, "note": "; ".join(text for text in (item.get("note"), note) if text)}
                for item in dates.get(source.isoformat(), [])]

    async def _live(self, group):
        if self.live is None:
            names = await self.snapshot.group_names(allow_stale=True)
            if names and group not in names:
                # Снимок есть, а группы в нём нет — это не «обновляется», а неверная группа.
                raise ProviderUnavailable(f"Такой группы нет в расписании {self.title}. Выберите группу из списка.")
            raise ProviderUnavailable(f"Расписание {self.title} обновляется. Попробуйте чуть позже.",
                                      source_down=True)
        return await self.source.cached(("live", group), lambda: self.live(group), ttl=6 * 3600)

    async def groups(self):
        names = await self.snapshot.group_names()
        if names:
            return names
        if self.live_groups is not None:
            try:
                return await self.source.cached("groups", self.live_groups, ttl=86400)
            except (TimeoutError, ProviderUnavailable) as error:
                if not _is_outage(error):
                    raise
        stale = await self.snapshot.group_names(allow_stale=True)
        if stale:
            return stale
        raise ProviderUnavailable(f"Список групп {self.title} пока не загружен. Попробуйте позже.",
                                  source_down=True)

    async def group_details(self):
        details = await self.snapshot.details(allow_stale=True)
        if details:
            return details
        return [{"id": name, "name": name} for name in await self.groups()]

    async def lessons(self, group, date_iso):
        group = group.strip()
        items = await self._day(group, date_iso)
        if items is not None:
            return items
        fresh = await self.snapshot.dates(group)
        if fresh is not None:
            if await self.snapshot.no_pairs(group):
                return []        # «пар нет»: вуз показал группу каталога, но без пар — ответ, а не сбой
            raise ProviderUnavailable(f"На сайте {self.title} пока нет расписания на выбранный день.")
        try:
            data = await self._live(group)
        except (TimeoutError, ProviderUnavailable) as error:
            stale = await self._day(group, date_iso, allow_stale=True) if _is_outage(error) else None
            if stale is None and _is_outage(error):
                stale = await self._repeated(group, date_iso)
            if stale is not None:
                return stale
            raise
        if date_iso in (data or {}):
            return data[date_iso]
        raise ProviderUnavailable(f"На сайте {self.title} пока нет расписания на выбранный день.")

    async def range_lessons(self, group, start_iso, end_iso):
        """Опубликованные дни периода; неизвестные даты не выдаём как дни без занятий."""
        group = group.strip()
        start, end = sorted((start_iso, end_iso))
        if await self.snapshot.no_pairs(group):
            # У группы явная запись «известна, пар нет»: весь период — дни без занятий,
            # а не ошибка «расписание на период недоступно».
            current, days = date.fromisoformat(start), {}
            while current <= date.fromisoformat(end):
                days[current.isoformat()] = []
                current += timedelta(days=1)
            return days
        result = {}

        async def collect(allow_stale):
            dates = await self.snapshot.dates(group, allow_stale)
            if dates is None:
                return False
            span = await self.snapshot.published_range(group, allow_stale)
            for iso, items in dates.items():
                if start <= iso <= end:
                    result[iso] = items
            if span:
                first, last = max(start, span[0]), min(end, span[1])
                current = date.fromisoformat(first) if first <= last else None
                while current is not None and current.isoformat() <= last:
                    result.setdefault(current.isoformat(), [])
                    current += timedelta(days=1)
            return True

        if not await collect(False):
            try:
                data = await self._live(group)
                for iso, items in (data or {}).items():
                    if start <= iso <= end:
                        result[iso] = items
            except (TimeoutError, ProviderUnavailable) as error:
                if not _is_outage(error) or not await collect(True):
                    raise
                if self.repeat_days:
                    current, stop = date.fromisoformat(start), date.fromisoformat(end)
                    while current <= stop:
                        if current.isoformat() not in result:
                            repeated = await self._repeated(group, current.isoformat())
                            if repeated is not None:
                                result[current.isoformat()] = repeated
                        current += timedelta(days=1)
        if not result:
            raise ProviderUnavailable(f"На сайте {self.title} пока нет расписания на выбранный период.")
        return dict(sorted(result.items()))
