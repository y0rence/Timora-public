import sys
import tempfile
import unittest
from contextlib import closing
from datetime import datetime, timedelta
from pathlib import Path

sys.path.insert(0, str(Path(__file__).resolve().parents[1]))

import ads_metrics
import promo_banners
import sqlite_db
import usage_stats
from ads_orders import Orders


class AdsMetricsTests(unittest.TestCase):
    def setUp(self):
        tmp = tempfile.TemporaryDirectory()
        self.addCleanup(tmp.cleanup)
        self.db_path = str(Path(tmp.name) / "ads.db")
        self.addCleanup(promo_banners._STATE.update, promo_banners._STATE.copy())
        Orders(self.db_path, str(Path(tmp.name) / "banners"), {}, "")
        self.now = datetime(2026, 12, 16, 12, tzinfo=ads_metrics.ZONE)

    def test_scoped_report_counts_unique_people_sparse_days_and_projects_remaining_delivery(self):
        start = (self.now - timedelta(days=14, hours=12)).timestamp()
        end = (self.now + timedelta(days=2)).timestamp()
        yesterday = (self.now.date() - timedelta(days=1)).isoformat()
        prior = (self.now.date() - timedelta(days=8)).isoformat()
        with closing(sqlite_db.connect(self.db_path)) as db, db:
            db.execute("CREATE TABLE users(id,device_id,tg_user_id,vk_user_id)")
            db.execute("INSERT INTO users VALUES('student','12345678-1234-1234-1234-123456789011',42,NULL)")
            for order_id, owner, banner_id in [("owned", 1, "mine"), ("other", 2, "other")]:
                db.execute("INSERT INTO ads_orders(id,owner,state,created_at,started_at,expires_at) "
                           "VALUES(?,?,'active',?,?,?)", (order_id, owner, start, start, end))
                db.execute("INSERT INTO ads_creatives(order_id,position,jpeg,banner_id) VALUES(?,1,x'',?)",
                           (order_id, banner_id))
                db.execute("INSERT INTO promo_banners(id,file,width,height,link,created_at,expires_at) "
                           "VALUES(?,'banner.jpg',1200,600,'https://example.ru',?,?)", (banner_id, start, end))
            db.executemany("INSERT INTO promo_daily(day,banner_id,platform,actor,views,visible,clicks) "
                           "VALUES(?,?,?,?,?,?,?)", [
                               (yesterday, "mine", "ios", "device:12345678-1234-1234-1234-123456789011", 10, 8, 2),
                               (yesterday, "mine", "telegram", "mini:telegram:42", 4, 2, 1),
                               (prior, "mine", "ios", "device:12345678-1234-1234-1234-123456789011", 7, 5, 1),
                               (self.now.date().isoformat(), "mine", "ios", "device:12345678-1234-1234-1234-123456789011", 3, 3, 0),
                               (yesterday, "other", "ios", "device:other-device", 80, 80, 10),
                           ])
        metrics = ads_metrics.campaign_metrics(self.db_path, 1, now=self.now)
        self.assertEqual(metrics["total"], {"views": 24, "clicks": 4, "visible": 18, "reach": 1, "clickers": 1})
        self.assertEqual((metrics["week"]["views"], metrics["previous"]["views"]), (14, 7))
        self.assertEqual(metrics["average_days"], 14)
        self.assertEqual(metrics["estimate"], {"views": 6, "clicks": 1})
        other = ads_metrics.campaign_metrics(self.db_path, 1, "other", now=self.now)
        self.assertEqual(other["total"]["views"], 0)
        with closing(sqlite_db.connect(self.db_path)) as db, db:
            db.execute("UPDATE ads_orders SET format='views', view_limit=30 WHERE id='owned'")
            db.execute("UPDATE promo_banners SET view_limit=30, billable_views=29 WHERE id='mine'")
        capped = ads_metrics.campaign_metrics(self.db_path, 1, now=self.now)
        self.assertEqual(capped["estimate"], {"views": 1, "clicks": 0})

    def test_projection_uses_four_completed_weeks_and_preserves_a_negative_trend(self):
        self.assertEqual(usage_stats.growth_projection([50, 60, 55, 85]),
                         {7: (80, 95, 115), 30: (64, 128, 214)})
        self.assertEqual(usage_stats.growth_projection([95, 62, 43, 26])[30], (0, 0, 0))
        self.assertEqual(usage_stats.growth_projection([10, 30, 40, 50]), {})
        self.assertEqual(usage_stats.growth_projection([30, 40, 50]), {})

    def test_market_excludes_today_and_uses_reported_slot_days(self):
        yesterday = (self.now.date() - timedelta(days=1)).isoformat()
        prior = (self.now.date() - timedelta(days=8)).isoformat()
        today = self.now.date().isoformat()
        with closing(sqlite_db.connect(self.db_path)) as db, db:
            db.execute("CREATE TABLE usage_daily(day, actor)")
            db.executemany("INSERT INTO usage_daily VALUES(?,?)", [
                (yesterday, "device:12345678-1234-1234-1234-123456789011"), (yesterday, "device:12345678-1234-1234-1234-123456789011"),
                (prior, "device:12345678-1234-1234-1234-123456789012"), (today, "device:12345678-1234-1234-1234-123456789013"),
            ])
            db.execute("INSERT INTO promo_banners(id,file,width,height,link,created_at) "
                       "VALUES('example','banner.jpg',1200,600,'https://example.ru',0)")
            db.executemany("INSERT INTO promo_daily(day,banner_id,platform,actor,views,visible,clicks) "
                           "VALUES(?,'example','ios','device:12345678-1234-1234-1234-123456789011',?,0,?)", [
                               (yesterday, 12, 2),
                               ((self.now.date() - timedelta(days=3)).isoformat(), 6, 1),
                               ((self.now.date() - timedelta(days=4)).isoformat(), 0, 3),
                               (today, 40, 4),
                           ])
        metrics = ads_metrics.market_metrics(self.db_path, now=self.now)
        self.assertEqual((metrics["audience_7"], metrics["previous_7"], metrics["audience_30"]), (1, 1, 2))
        self.assertEqual((metrics["slots"], metrics["slot_days"], metrics["average_views"]), (1, 2, 9.0))
        self.assertEqual((metrics["clicks"], metrics["average_clicks"]), (6, 1.5))
        self.assertEqual(usage_stats.format_change(5, 0), "+5")
        self.assertEqual(usage_stats.format_change(14, 7), "+7 (+100,0 %)")


if __name__ == "__main__":
    unittest.main()
