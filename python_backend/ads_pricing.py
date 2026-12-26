"""Public tariff for Timora Ads, updated from completed Novosibirsk weeks."""

from __future__ import annotations

from dataclasses import dataclass
from datetime import date, datetime, time
from functools import lru_cache

from ads_metrics import ZONE, market_metrics

BASE_PRICES = {7: 16_310, 30: 69_900, 90: 209_700}
AUDIENCE_STEPS = ((500, 5), (750, 10), (1000, 15), (1500, 20))
NEW_YEAR_PERCENT = 10


@dataclass(frozen=True)
class Tariff:
    audience: int
    audience_percent: int
    season_percent: int

    def price(self, days: int) -> int:
        return (BASE_PRICES[days] * (100 + self.audience_percent + self.season_percent) + 50) // 100


def tariff_for(today: date, recent_audience: int, prior_audience: int) -> Tariff:
    audience = min(recent_audience, prior_audience)
    adjustment = max((percent for threshold, percent in AUDIENCE_STEPS if audience >= threshold), default=0)
    seasonal = (today.month, today.day) >= (12, 20) or (today.month, today.day) <= (1, 10)
    return Tariff(audience, adjustment, NEW_YEAR_PERCENT if seasonal else 0)


@lru_cache(maxsize=8)
def _daily_tariff(db_path: str, today: date) -> Tariff:
    data = market_metrics(db_path, now=datetime.combine(today, time.min, tzinfo=ZONE))
    return tariff_for(today, data["audience_7"], data["previous_7"])


def current_tariff(db_path: str, at: float | None = None) -> Tariff:
    now = datetime.now(ZONE) if at is None else datetime.fromtimestamp(at, ZONE)
    return _daily_tariff(db_path, now.date())

VIEWS_PRICES = {1000: 24_900, 3000: 59_900, 10000: 149_900}
CHANNEL_STARS = 500
PLACEMENT_DAYS = 30


@lru_cache(maxsize=8)
def _university_rates(db_path: str, today: date) -> dict[str, int]:
    from collections import Counter
    from contextlib import closing
    from datetime import timedelta

    import sqlite_db
    import usage_stats

    with closing(sqlite_db.connect(db_path)) as db:
        db.execute("BEGIN")
        tables = usage_stats._tables(db)
        if not {"usage_daily", "profile_extras"} <= tables:
            return {}
        devices, social = usage_stats._person_maps(db, tables)
        blocked = usage_stats.suspicious_accounts(db, tables)
        institutions = usage_stats._profile_institutions(db, tables)
        seen = set()
        for row in db.execute("SELECT DISTINCT actor FROM usage_daily WHERE day>=? AND day<?",
                              ((today - timedelta(days=7)).isoformat(), today.isoformat())):
            if usage_stats.trackable(row[0]):
                person = usage_stats._person(row[0], devices, social)
                if person.startswith("user:") and person[5:] not in blocked:
                    seen.add(person[5:])
        counts = Counter(institutions[user] for user in seen if user in institutions)
    return {key: 15 if count >= 80 else 10 if count >= 40 else 5 if count >= 15 else 0
            for key, count in counts.items()}


def university_rates(db_path, at=None):
    now = datetime.now(ZONE) if at is None else datetime.fromtimestamp(at, ZONE)
    return _university_rates(db_path, now.date())


def quote(db_path, order, at=None):
    """Return the amount per order in kopecks, or in Stars for a channel order."""
    kind = order["format"]
    if kind == "channel":
        return CHANNEL_STARS, 0
    rates = university_rates(db_path, at) if order["audience"] else {}
    premium = max((rates.get(key, 0) for key in order["audience"].split(",")), default=0)
    tariff = current_tariff(db_path, at)
    base = BASE_PRICES[order["days"]] if kind == "rent" else VIEWS_PRICES[order["view_limit"]]
    amount = (base * (100 + tariff.audience_percent + tariff.season_percent + premium) + 50) // 100
    return amount * order["quantity"], premium
