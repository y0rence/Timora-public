"""Защита от массового выкачивания расписаний (07.10.2026).

Студенту нужны своя группа и несколько чужих (друзья, поток, преподаватели). Чтобы выкачать вуз,
нужно пройти сотни групп подряд. Поэтому считаем не запросы, а РАЗНЫЕ группы и преподавателей,
которые запросил один субъект за час и за сутки:

* субъект — проверенный пользователь (подпись мини-аппа, токен устройства) или, если входа нет,
  IP-адрес;
* отдельно — общий потолок на IP: иначе парсер наберёт токенов устройств и обойдёт личный лимит.
  Потолок на IP с запасом: за одним адресом общежития или кампуса сидят сотни студентов.

Повторные запросы того же расписания бесплатны: приложение может обновлять свою группу сколько
угодно. Открытое API (/api/v1) сюда не входит — у него свои токены, лимиты и условия.

21.10.2026 — против парсеров с пулами прокси:
* потолок на подсеть (/24 для IPv4, /48 для IPv6): прокси из одного пула обычно соседи по адресам,
  а смена адреса внутри подсети больше не обнуляет счётчик. Потолок выше, чем на один адрес;
* без входа (анонимно) общедоступные данные не отдаются программам-скачивалкам: библиотеки вроде
  python-requests, curl, Scrapy и пустой User-Agent получают 403 со ссылкой на открытое API. Браузеры,
  приложения Timora (свои токены) и запросы с ключом приложения не затрагиваются.
"""
from __future__ import annotations

import ipaddress
import os
import re
import threading
import time
from collections import OrderedDict

# Пути, отдающие расписание группы или преподавателя, и где в теле лежит цель.
PATHS = frozenset({
    "/api/mini/schedule", "/api/mini/schedule/range", "/api/mini/exams", "/api/mini/teacher-schedule",
    "/api/schedule", "/api/schedule/range", "/api/exams", "/api/teacher-schedule",
})

HOUR, DAY = 3600, 86400


def _limit(name: str, default: int) -> int:
    try:
        return max(1, int(os.environ.get(name, default)))
    except ValueError:
        return default


# (за час, за сутки) разных расписаний
VERIFIED = (_limit("SCRAPE_USER_HOUR", 40), _limit("SCRAPE_USER_DAY", 150))
ANONYMOUS = (_limit("SCRAPE_ANON_HOUR", 30), _limit("SCRAPE_ANON_DAY", 120))
PER_IP = (_limit("SCRAPE_IP_HOUR", 300), _limit("SCRAPE_IP_DAY", 1200))
PER_NET = (_limit("SCRAPE_NET_HOUR", 900), _limit("SCRAPE_NET_DAY", 3600))

MESSAGE = ("Слишком много разных расписаний за короткое время. Своё расписание открывается как обычно, "
           "а чужие группы — снова через час.")
AUTOMATED_MESSAGE = ("Автоматическое скачивание данных Timora закрыто. Для ботов, сайтов и приложений есть бесплатное "
                     "открытое API: https://mytimora.ru/developers")
# Программы и библиотеки для скачивания. Браузеры, WebView мессенджеров и приложения Timora сюда не попадают;
# okhttp (Android) тоже нет — приложение Android ходит через него.
_AUTOMATED_UA = re.compile(
    r"python-requests|python-urllib|python-httpx|aiohttp|httpx/|curl/|wget/|go-http-client|scrapy|node-fetch|"
    r"undici|axios/|libwww-perl|lwp::|java/\d|apache-httpclient|okhttp-scraper|headlesschrome|phantomjs|"
    r"postmanruntime|insomnia|httpie|guzzlehttp|ruby|mechanize|colly|crawler|spider|scraper",
    re.IGNORECASE)

MAX_KEYS = 50_000


class _Window:
    """Для каждого ключа — разные цели с временем последнего запроса. Память ограничена: целей у
    ключа не больше лимита, ключей не больше MAX_KEYS (старые вытесняются)."""

    def __init__(self, seconds: int):
        self.seconds = seconds
        self.data: "OrderedDict[str, dict[str, float]]" = OrderedDict()

    def fits(self, key: str, target: str, limit: int, now: float) -> bool:
        seen = self.data.get(key) or {}
        if target in seen:
            return True
        cutoff = now - self.seconds
        return sum(1 for moment in seen.values() if moment > cutoff) < limit

    def add(self, key: str, target: str, now: float) -> None:
        cutoff = now - self.seconds
        seen = {t: moment for t, moment in (self.data.pop(key, None) or {}).items() if moment > cutoff}
        seen[target] = now
        self.data[key] = seen
        while len(self.data) > MAX_KEYS:
            self.data.popitem(last=False)


_LOCK = threading.Lock()
_ACTOR = (_Window(HOUR), _Window(DAY))
_IP = (_Window(HOUR), _Window(DAY))
_NET = (_Window(HOUR), _Window(DAY))


def subnet(ip: str) -> str:
    """Подсеть адреса: /24 для IPv4, /48 для IPv6 (IPv4 внутри IPv6 — как IPv4). Не адрес — как есть."""
    try:
        address = ipaddress.ip_address(ip)
    except ValueError:
        return ip
    if isinstance(address, ipaddress.IPv6Address) and address.ipv4_mapped:
        address = address.ipv4_mapped
    prefix = 24 if address.version == 4 else 48
    return str(ipaddress.ip_network(f"{address}/{prefix}", strict=False))


def automated(user_agent: str) -> bool:
    """Запрос сделан программой-скачивалкой (или без User-Agent вовсе)."""
    agent = (user_agent or "").strip()
    return not agent or bool(_AUTOMATED_UA.search(agent))


def target_of(path: str, body: object, query: dict[str, str] | None = None) -> str:
    """Что именно запрошено: «вуз|группа» или «teacher|ФИО». Пусто — считать нечего."""
    data = body if isinstance(body, dict) else {}
    if path.endswith("teacher-schedule"):
        teacher = str(data.get("teacher") or "").strip().lower()
        return f"teacher|{teacher[:120]}" if teacher else ""
    group = str(data.get("group") or (query or {}).get("group") or "").strip().lower()
    if not group:
        return ""
    institution = str(data.get("institution") or (query or {}).get("institution") or "sibsutis").strip().lower()
    return f"{institution[:40]}|{group[:80]}"


def allow(actor: str, ip: str, target: str, now: float | None = None) -> bool:
    """True — можно отдать (и запрос учтён); False — превышен лимит разных расписаний."""
    if not target:
        return True
    now = time.time() if now is None else now
    verified = not actor.startswith("ip:")
    hour, day = VERIFIED if verified else ANONYMOUS
    with _LOCK:
        checks = [(_ACTOR[0], actor, hour), (_ACTOR[1], actor, day)]
        if verified:      # анонимный субъект — это и есть IP, второй раз не считаем
            checks += [(_IP[0], f"ip:{ip}", PER_IP[0]), (_IP[1], f"ip:{ip}", PER_IP[1])]
        net = f"net:{subnet(ip)}"
        checks += [(_NET[0], net, PER_NET[0]), (_NET[1], net, PER_NET[1])]
        if not all(window.fits(key, target, limit, now) for window, key, limit in checks):
            return False
        for window, key, _ in checks:
            window.add(key, target, now)
    return True


def reset() -> None:
    """Для тестов."""
    with _LOCK:
        for window in (*_ACTOR, *_IP, *_NET):
            window.data.clear()
