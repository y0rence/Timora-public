"""
Справочник мест СибГУТИ и построение маршрутов.

Данные о точках — из OpenStreetMap (ODbL, выгрузка через Overpass API), лежат в
`data/places.json`. Векторная карта города — `miniapp/data/novosibirsk.geojson`.

Маршруты строятся двумя способами:
  • линия внутри приложения — OSRM (открытый маршрутизатор на данных OSM);
  • переход в 2ГИС / Яндекс.Карты / Google Maps / Apple Карты — по официальным
    ссылкам этих сервисов. Их данные мы не выкачиваем: это запрещено их правилами,
    вместо этого отдаём пользователя в их же приложение с готовой точкой.
"""

from __future__ import annotations

import json
import logging
import math
import os
from typing import Any, Optional
from urllib.parse import quote

import httpx

log = logging.getLogger("native-api.places")

DATA_PATH = os.path.join(os.path.dirname(__file__), "data", "places.json")
CITY_MAP_PATH = os.path.join(os.path.dirname(__file__), "miniapp", "data", "novosibirsk.geojson")
OSRM_BASE = os.environ.get("OSRM_BASE", "https://router.project-osrm.org").rstrip("/")

_CACHE: dict[str, Any] = {}

TYPE_TITLES = {
    "building": "Учебный корпус",
    "dormitory": "Общежитие",
    "socialService": "Социальная служба",
    "militaryOffice": "Военкомат",
    "medicalCenter": "Медицина",
    "deanOffice": "Деканат",
    "library": "Библиотека",
    "food": "Где поесть",
    "pharmacy": "Аптека",
    "transport": "Транспорт",
    "other": "Другое",

}


def dataset() -> dict[str, Any]:
    if _CACHE.get("data"):
        return _CACHE["data"]
    try:
        with open(DATA_PATH, encoding="utf-8") as file:
            _CACHE["data"] = json.load(file)
    except Exception as error:
        log.warning("places: справочник не прочитан: %r", error)
        _CACHE["data"] = {"city": {}, "places": []}
    return _CACHE["data"]


def places(query: str = "", kind: str = "") -> list[dict[str, Any]]:
    items = dataset().get("places", [])
    needle = (query or "").strip().lower()
    result = []
    for item in items:
        if kind and item.get("type") != kind:
            continue
        if needle:
            blob = " ".join(
                str(item.get(key, "")) for key in ("name", "address", "note", "type")
            ).lower()
            if needle not in blob:
                continue
        result.append({**item, "typeTitle": TYPE_TITLES.get(item.get("type", "other"), "Другое")})
    return result


def city() -> dict[str, Any]:
    data = dataset()
    return {**data.get("city", {}), "source": data.get("source", "")}


def city_map_path() -> Optional[str]:
    return CITY_MAP_PATH if os.path.isfile(CITY_MAP_PATH) else None


def haversine(lat1: float, lon1: float, lat2: float, lon2: float) -> float:
    """Расстояние по прямой, метры."""
    radius = 6_371_000
    phi1, phi2 = math.radians(lat1), math.radians(lat2)
    dphi = math.radians(lat2 - lat1)
    dlambda = math.radians(lon2 - lon1)
    a = math.sin(dphi / 2) ** 2 + math.cos(phi1) * math.cos(phi2) * math.sin(dlambda / 2) ** 2
    return 2 * radius * math.asin(math.sqrt(a))


def external_links(from_lat: float, from_lon: float, to_lat: float, to_lon: float, mode: str) -> dict[str, str]:
    """Официальные ссылки на построение маршрута в сторонних картах."""
    yandex_mode = {"foot": "pd", "car": "auto", "transit": "mt"}.get(mode, "pd")
    google_mode = {"foot": "walking", "car": "driving", "transit": "transit"}.get(mode, "walking")
    apple_flag = {"foot": "w", "car": "d", "transit": "r"}.get(mode, "w")
    return {
        "twogis": f"https://2gis.ru/novosibirsk/directions/points/%7C{from_lon},{from_lat}%3B%7C{to_lon},{to_lat}",
        "yandex": f"https://yandex.ru/maps/?rtext={from_lat},{from_lon}~{to_lat},{to_lon}&rtt={yandex_mode}",
        "google": f"https://www.google.com/maps/dir/?api=1&origin={from_lat},{from_lon}"
                  f"&destination={to_lat},{to_lon}&travelmode={google_mode}",
        "apple": f"http://maps.apple.com/?saddr={from_lat},{from_lon}&daddr={to_lat},{to_lon}&dirflg={apple_flag}",
    }


async def route(
    from_lat: float, from_lon: float, to_lat: float, to_lon: float, mode: str = "foot"
) -> dict[str, Any]:
    """Маршрут по данным OSM. Если маршрутизатор недоступен — отдаём прямую линию."""
    profile = {"foot": "foot", "car": "driving", "transit": "foot"}.get(mode, "foot")
    links = external_links(from_lat, from_lon, to_lat, to_lon, mode)
    straight = haversine(from_lat, from_lon, to_lat, to_lon)

    url = (
        f"{OSRM_BASE}/route/v1/{profile}/{from_lon},{from_lat};{to_lon},{to_lat}"
        "?overview=full&geometries=geojson&alternatives=false&steps=false"
    )
    try:
        async with httpx.AsyncClient(timeout=20) as client:
            response = await client.get(url)
        payload = response.json()
        if payload.get("code") == "Ok" and payload.get("routes"):
            best = payload["routes"][0]
            coordinates = best["geometry"]["coordinates"]
            distance = best.get("distance", straight)
            # Публичный демо-сервер OSRM считает время только для автомобиля,
            # поэтому пешее и транспортное время считаем сами по средней скорости.
            speed = {"foot": 1.35, "transit": 4.2}.get(mode)
            duration = distance / speed if speed else best.get("duration", distance / 8.0)
            return {
                "ok": True,
                "mode": mode,
                "distance": round(distance),
                "duration": round(duration),
                "geometry": [[round(lat, 6), round(lon, 6)] for lon, lat in coordinates],
                "links": links,
                "engine": "osrm",
            }
        log.warning("places: osrm ответил %s", payload.get("code"))
    except Exception as error:
        log.warning("places: маршрут не построен: %r", error)

    # Фолбэк: честная прямая линия, чтобы карта не осталась пустой.
    return {
        "ok": True,
        "mode": mode,
        "distance": round(straight),
        "duration": round(straight / 1.35),
        "geometry": [[round(from_lat, 6), round(from_lon, 6)], [round(to_lat, 6), round(to_lon, 6)]],
        "links": links,
        "engine": "straight",
        "note": "Маршрутизатор недоступен — показано прямое направление.",
    }
