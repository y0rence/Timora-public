"""Aggregated delivery and audience metrics for Timora Ads."""

from __future__ import annotations

from collections import defaultdict
from contextlib import closing
from dataclasses import dataclass, field
from datetime import datetime, time, timedelta

import promo_banners
import sqlite_db
import usage_stats

ZONE = promo_banners.PROMO_ZONE


@dataclass
class Delivery:
    views: int = 0
    clicks: int = 0
    visible: int = 0
    viewers: set[str] = field(default_factory=set)
    visitors: set[str] = field(default_factory=set)

    def add(self, event, person):
        self.views += event["views"]
        self.clicks += event["clicks"]
        self.visible += event["visible"]
        if event["views"]:
            self.viewers.add(person)
        if event["clicks"]:
            self.visitors.add(person)

    def summary(self):
        return {
            "views": self.views, "clicks": self.clicks, "visible": self.visible,
            "reach": len(self.viewers), "clickers": len(self.visitors),
        }


def day_start(day):
    return datetime.combine(day, time.min, tzinfo=ZONE).timestamp()


def full_days(started, expires, days):
    return {day for day in days if started <= day_start(day) and day_start(day + timedelta(days=1)) <= expires}


def days_before(today, count):
    return [today - timedelta(days=offset) for offset in range(count, 0, -1)]


def campaign_metrics(db_path, owner, order_id=None, *, now=None):
    now = datetime.now(ZONE) if now is None else now.astimezone(ZONE)
    today = now.date()
    days = days_before(today, promo_banners.PROMO_DAYS - 1)
    recent, previous = set(days[-7:]), set(days[-14:-7])
    where = "o.owner=?" + (" AND o.id=?" if order_id is not None else "")
    params = (owner, order_id) if order_id is not None else (owner,)
    with closing(sqlite_db.connect(db_path)) as db:
        db.execute("BEGIN")
        periods = db.execute(
            "SELECT o.id,o.started_at,o.expires_at,o.view_limit,COALESCE(MAX(b.active),0) AS running, "
            "COALESCE(SUM(b.billable_views),0) AS billable_views "
            "FROM ads_orders o LEFT JOIN ads_creatives c ON c.order_id=o.id "
            "LEFT JOIN promo_banners b ON b.id=c.banner_id "
            f"WHERE {where} AND o.started_at>0 GROUP BY o.id", params,
        ).fetchall()
        identity = usage_stats._person_maps(db, usage_stats._tables(db))
        events = db.execute(
            "SELECT o.id,p.day,p.actor,p.views,p.clicks,p.visible,b.active AS running FROM ads_orders o "
            "JOIN ads_creatives c ON c.order_id=o.id JOIN promo_banners b ON b.id=c.banner_id "
            "JOIN promo_daily p ON p.banner_id=c.banner_id "
            f"WHERE {where} AND p.day BETWEEN ? AND ?", (*params, days[0].isoformat(), today.isoformat()),
        )
        return summarize_campaigns(periods, events, identity, days, recent, previous, now)


def summarize_campaigns(periods, events, identity, days, recent, previous, now):
    periods_by_id = {row["id"]: row for row in periods}
    campaign_days = {key: full_days(row["started_at"], row["expires_at"], days)
                     for key, row in periods_by_id.items()}
    active_days = set().union(*campaign_days.values())
    overall, weekly, prior, averages = Delivery(), Delivery(), Delivery(), Delivery()
    rows_by_day = {day.isoformat(): day for day in (*days, now.date())}
    week_start = min(recent)
    forecast = defaultdict(Delivery)
    earlier_viewers = set()
    for event in events:
        day = rows_by_day[event["day"]]
        person = usage_stats._person(event["actor"], *identity)
        overall.add(event, person)
        if day in recent:
            weekly.add(event, person)
        if day in previous:
            prior.add(event, person)
        if day < week_start and event["views"]:
            earlier_viewers.add(person)
        if day in active_days:
            averages.add(event, person)
        if event["running"] and day in recent and day in campaign_days.get(event["id"], ()):
            forecast[event["id"]].add(event, person)

    projected = {"views": 0.0, "clicks": 0.0}
    projected_orders = 0
    active_orders = 0
    for key, row in periods_by_id.items():
        remaining = row["expires_at"] - now.timestamp()
        if not row["running"] or remaining <= 0:
            continue
        active_orders += 1
        observed = len(recent & campaign_days[key])
        if observed < 3:
            continue
        horizon = min(7, remaining / 86_400)
        expected = forecast[key].views / observed * horizon
        if row["view_limit"]:
            available = max(0, row["view_limit"] - row["billable_views"])
            if expected > available:
                horizon *= available / expected
        for column in projected:
            projected[column] += getattr(forecast[key], column) / observed * horizon
        projected_orders += 1
    return {
        "total": overall.summary(), "week": weekly.summary(), "previous": prior.summary(),
        "average": averages.summary(), "average_days": len(active_days),
        "previous_days": len(previous & active_days), "recent_days": len(recent & active_days),
        "estimate": {column: round(value) for column, value in projected.items()} if projected_orders else None,
        "estimated_orders": projected_orders, "active_orders": active_orders,
        "new_viewers": len(weekly.viewers - earlier_viewers),
        "returning_viewers": len(weekly.viewers & earlier_viewers),
    }


def campaign_chart_data(db_path, order, owner, *, now=None):
    today = (now or datetime.now(ZONE)).astimezone(ZONE).date()
    days = days_before(today, 7)
    started = datetime.fromtimestamp(order["started_at"], ZONE).date()
    expires = datetime.fromtimestamp(order["expires_at"], ZONE).date()
    with closing(sqlite_db.connect(db_path)) as db:
        rows = {row["day"]: (row["views"], row["clicks"]) for row in db.execute("""
            SELECT p.day,SUM(p.views) AS views,SUM(p.clicks) AS clicks
            FROM ads_orders o JOIN ads_creatives c ON c.order_id=o.id
            JOIN promo_daily p ON p.banner_id=c.banner_id
            WHERE o.id=? AND o.owner=? AND p.day>=? AND p.day<? GROUP BY p.day
        """, (order["id"], owner, days[0].isoformat(), today.isoformat()))}
    return [(day, *rows.get(day.isoformat(), (0, 0))) for day in days if started <= day <= expires]


def market_metrics(db_path, *, now=None):
    today = (now or datetime.now(ZONE)).astimezone(ZONE).date()
    recent = (today - timedelta(days=7)).isoformat()
    last_day = today - timedelta(days=1)
    with closing(sqlite_db.connect(db_path)) as db:
        db.execute("BEGIN")
        tables = usage_stats._tables(db)
        identity = usage_stats._person_maps(db, tables)
        flagged = {f"user:{key}" for key in usage_stats.suspicious_accounts(db, tables)}
        audience = usage_stats.completed_audience(db, last_day, identity, flagged)
        delivered = db.execute("""
            SELECT p.banner_id,p.day,SUM(p.views) AS views,SUM(p.clicks) AS clicks
            FROM promo_daily p JOIN promo_banners b ON b.id=p.banner_id
            WHERE p.day BETWEEN ? AND ? AND b.place='main' GROUP BY p.banner_id,p.day
        """, (recent, last_day.isoformat())).fetchall()
    views = sum(row["views"] for row in delivered)
    clicks = sum(row["clicks"] for row in delivered)
    slots = len({row["banner_id"] for row in delivered})
    slot_days = len(delivered)
    return {
        **audience,
        "slots": slots, "slot_days": slot_days, "views": views, "clicks": clicks,
        "average_views": views / slot_days if slot_days else None,
        "average_clicks": clicks / slot_days if slot_days else None,
    }
