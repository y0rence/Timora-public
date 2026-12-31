"""Регрессии журнала, заявок старосте и доставки. Только временные базы."""
from contextlib import closing
from datetime import datetime
from pathlib import Path
import sqlite3
import tempfile
import unittest
from unittest.mock import AsyncMock, patch

import attendance
import notification_outbox
import roles_bot
import scheduled_broadcast


class AttendanceChecks(unittest.TestCase):
    def setUp(self):
        tmp = tempfile.TemporaryDirectory()
        self.addCleanup(tmp.cleanup)
        self.db = str(Path(tmp.name) / "test.sqlite")
        old = attendance._STATE.copy()
        self.addCleanup(lambda: attendance._STATE.update(old))
        attendance.configure(self.db)
        self.group = "Test-A"
        self.fio = "Фамилия Имя Отчество"
        attendance.save_roster(self.group, [{"fullName": self.fio}])
        self.student = attendance.roster(self.group)[0]

    def test_ambiguous_name_clears_stale_binding(self):
        first = {"userId": "a", "fullName": self.fio}
        second = {**first, "userId": "b"}
        self.assertIn("a", attendance.link_users(self.group, [first]))
        self.assertEqual(attendance.link_users(self.group, [second, first]), {})
        self.assertIsNone(attendance.student_of(self.group, "a"))
        self.assertIsNone(attendance.student_of(self.group, "b"))
        self.assertFalse(attendance.in_roster(self.group, "Фамилия Имя Другое"))
        self.assertTrue(attendance.in_roster(self.group, "Фамилия Имя"))

    def test_malformed_period_is_isolated_and_future_period_does_not_count(self):
        now = datetime(2027, 2, 1, 10, 0)
        entries = [{"date": "2027-02-01", "start": start, "end": ""}
                   for start in ["9:00", "24:00", "12:00", "", "неизвестно"]]
        subjects = attendance.sync_subjects(self.group, {("Предмет", "Лекция", ""): entries})
        with patch.object(attendance, "_now_nsk", return_value=now):
            stats = attendance.my_stats(subjects, self.student, now.date(), "n")[0]
            self.assertEqual((stats["held"], stats["percent"]), (1, 100))
            with self.assertRaises(attendance.AttendanceError):
                attendance.set_column(self.group, subjects[0], "2027-02-01", "12:00", "present", "head",
                                      [self.student], now.date())
        classes = attendance.my_classes(subjects, self.student, now, "tap")
        overview = attendance.today_summary(subjects, [self.student], now, "tap")
        for records in [classes, overview]:
            self.assertEqual([r["start"] for r in records], ["9:00", "12:00"])
        with self.assertRaises(attendance.AttendanceError):
            attendance.window(entries[3])

    def test_crash_after_claim_cannot_exceed_limit(self):
        def connect():
            db = sqlite3.connect(self.db)
            db.row_factory = sqlite3.Row
            return db

        with closing(connect()) as db, db:
            notification_outbox.configure(db)
            notification_outbox.enqueue(db, "grades", {}, 0, 10000)
        for n in range(notification_outbox.MAX_ATTEMPTS):
            claimed = notification_outbox._claim(connect, "grades", n * 200, 1)
            self.assertEqual(claimed[0]["attempts"], n + 1)
        self.assertEqual(notification_outbox._claim(connect, "grades", 1200, 1), [])

    def test_expired_run_keeps_sent_and_uncertain_results_without_replaying(self):
        path = Path(self.db)
        with closing(sqlite3.connect(path)) as db, db:
            db.execute("CREATE TABLE attempts(channel TEXT, recipient INTEGER, status TEXT)")
            db.executemany("INSERT INTO attempts VALUES ('telegram',?,?)",
                           [(1, "sent"), (2, "retry"), (3, "uncertain")])
        report = scheduled_broadcast.finalize_expired(path)
        self.assertEqual(report, {"telegram_sent":1, "telegram_expired":1, "telegram_uncertain":1, "pending_retry":0})
        self.assertEqual(scheduled_broadcast.finalize_expired(path), report)


class LeaderChecks(unittest.IsolatedAsyncioTestCase):
    async def test_only_falls_back_when_telegram_returns_false(self):
        card = {"group":"Test", "fullName":"Тест", "number":1, "institution":"sibsutis"}
        leaders = [{"telegramId":10, "vkId":20}, {"telegramId":11, "vkId":21}]
        with patch.object(roles_bot.roles, "card", return_value=card), \
             patch.object(roles_bot.roles, "leaders_of", return_value=leaders), \
             patch.object(roles_bot.roles, "group_members", return_value={"requests":[]}), \
             patch.object(roles_bot, "cabinet_url_vk", return_value="https://example.test"), \
             patch.object(roles_bot.telegram_link, "send_message", AsyncMock(side_effect=[False, True])), \
             patch.object(roles_bot.vk_link, "send", AsyncMock(return_value=True)) as vk:
            await roles_bot.student_requested("student")
        self.assertEqual(vk.await_count, 1)
        self.assertEqual(vk.await_args.args[0], 20)
