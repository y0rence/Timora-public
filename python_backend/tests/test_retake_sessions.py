"""Пересдачи: сессия из названия листа, недавно прошедшие по запросу, подписка и напоминания бота."""
import asyncio
import os
import sys
import tempfile
import unittest
import json
from datetime import date, datetime
from pathlib import Path
from unittest.mock import patch
from unittest.mock import AsyncMock

import httpx

sys.path.insert(0, os.path.dirname(os.path.dirname(os.path.abspath(__file__))))

import retake_reminders  # noqa: E402
import retakes  # noqa: E402

HTML = ('items.push({name: "пересдача зимней сессии 2025\\/2026", pageUrl: "x", gid: "78101039"});'
        'items.push({name: "пересдача летней сессии 2025\\/2026", pageUrl: "y", gid: "942061179"});')


def row(discipline, day, time_="15:30", session="Летняя сессия 2025/2026"):
    return {"discipline": discipline, "groups": ["ИП-515"], "teacher": "Иванов И.И.", "control": "Экзамен",
            "when": day, "time": time_, "room": "1-648", "note": "", "department": "ФиЗ", "semester": "2 семестр",
            "session": session}


class RetakeSessionTests(unittest.TestCase):
    def test_specific_group_value_is_not_copied_to_other_group(self):
        self.assertEqual(retakes.pick_for_group("14:00 для ИП-514", "ИП-515"), "")
        self.assertEqual(retakes.pick_for_group("14:00 для ИП-514, остальным 15:00", "ИП-515"), "15:00")
        self.assertEqual(retakes.pick_for_group("14:00 для ИП-514, 15:00 для ИП-515", "ИП-515"), "15:00")

    def test_invalid_range_keeps_explicit_endpoints(self):
        self.assertEqual(retakes.expand_groups("ИП-514 -- ИС-515"), ["ИП-514", "ИС-515"])

    def test_sheet_names_become_sessions(self):
        sheets = retakes._sheets_from(HTML)
        self.assertEqual([gid for gid, _ in sheets], ["78101039", "942061179"])
        self.assertEqual([retakes.session_title(name) for _, name in sheets],
                         ["Зимняя сессия 2025/2026", "Летняя сессия 2025/2026"])
        self.assertEqual(retakes.session_kind("Летняя сессия 2025/2026"), "summer")

    def test_short_dates_use_academic_year_and_keep_time(self):
        winter = "Зимняя сессия 2026/2027"
        first = retakes._finish(row("Физика", "28.01 17.25", "", winter))
        second = retakes._finish(row("Физика", "28.12", "10:30", winter))
        self.assertEqual((first["day"], first["time"]), ("2027-01-28", "17:25"))
        self.assertEqual((second["day"], second["time"]), ("2026-12-28", "10:30"))
        self.assertEqual(retakes._finish(row("Физика", "31.02", "", winter))["day"], "")
        self.assertEqual(retakes._finish(row("Физика", "28.01", "", "Зимняя сессия"))["day"], "")

    def test_blank_new_tab_does_not_block_import_and_old_keys_survive_title_change(self):
        old_name = "Зимняя сессия 2026–2027"
        new_name = "Зимняя сессия 2026/2027"
        listing = [("1", new_name), ("2", "Пустой лист")]
        csv = "Дисциплина,Группы,Дата,Время\nАлгебра,ИП-515,28.01,11:10"
        current = httpx.Response(200, text=csv, request=httpx.Request("GET", retakes.URL))
        blank = httpx.Response(200, text='"",""\n', request=httpx.Request("GET", retakes.URL))
        with patch.object(retakes, "_sheets", new=AsyncMock(return_value=listing)), \
                patch.object(httpx.AsyncClient, "get", new=AsyncMock(side_effect=[current, blank, current, blank])):
            data = asyncio.run(retakes._fetch({"sheets": [("1", old_name)]}))
            reloaded = asyncio.run(retakes._fetch(data))
        self.assertEqual(data["sheets"], [("1", new_name)])
        old_row = dict(data["rows"][0], session="Зимняя сессия")
        old_row.pop("key_session")
        self.assertEqual(retakes.retake_key(reloaded["rows"][0], "ИП-515"), retakes.retake_key(old_row, "ИП-515"))
        self.assertEqual(retakes._finish(reloaded["rows"][0])["day"], "2027-01-28")

    def test_blank_known_tab_still_protects_previous_snapshot(self):
        previous = {"sheets": [("1", "Зимняя сессия"), ("2", "Летняя сессия")]}
        current = httpx.Response(200, text="Дисциплина,Группы\nАлгебра,ИП-515", request=httpx.Request("GET", retakes.URL))
        blank = httpx.Response(200, text="", request=httpx.Request("GET", retakes.URL))
        with patch.object(retakes, "_sheets", new=AsyncMock(return_value=previous["sheets"])), \
                patch.object(httpx.AsyncClient, "get", new=AsyncMock(side_effect=[current, blank])):
            with self.assertRaisesRegex(ValueError, "Лист 2"):
                asyncio.run(retakes._fetch(previous))

    def test_history_keeps_recent_past_marked(self):
        rows = [row("Физика", "16.10.2026"), row("Математика", "30.10.2026"),
                row("Химия", "01.06.2026"), row("История", "", session="Зимняя сессия 2025/2026")]
        with patch.object(retakes, "_load", return_value=rows), \
             patch.object(retakes, "_today", return_value=date(2026, 10, 27)):
            plain = asyncio.run(retakes.for_group("ИП-515"))
        self.assertEqual([item["discipline"] for item in plain], ["Математика", "История"])
        with patch.object(retakes, "_load", return_value=rows), \
             patch.object(retakes, "_today", return_value=date(2026, 10, 27)):
            full = asyncio.run(retakes.for_group("ИП-515", history=True))
        self.assertEqual([item["discipline"] for item in full], ["Математика", "История", "Физика"])
        self.assertTrue(full[-1]["past"])                  # прошла 16.10 — видна с пометкой, июньская — нет
        self.assertEqual(full[0]["session"], "Летняя сессия 2025/2026")
        sessions = retakes.sessions_of(full)
        self.assertEqual([entry["kind"] for entry in sessions], ["summer", "winter"])

    def test_old_undated_rows_are_not_listed_as_future_in_new_calendar_year(self):
        item = retakes._finish(row("Физика", "", session="Зимняя сессия 2025/2026"))
        self.assertFalse(retakes._active(item, date(2027, 1, 3)))
        self.assertTrue(retakes._active(dict(item, session="Зимняя сессия 2026/2027"), date(2027, 1, 3)))

    def test_partial_source_failure_preserves_previous_snapshot(self):
        with tempfile.TemporaryDirectory() as folder:
            path = Path(folder) / "retakes.json"
            original = {"rows": [row("Физика", "01.02.2027")], "saved_at": 123}
            path.write_text(json.dumps(original))
            with patch.object(retakes, "_fetch", new=AsyncMock(side_effect=httpx.ReadTimeout("тест"))):
                with self.assertRaises(httpx.ReadTimeout):
                    retakes.refresh_snapshot(path)
            self.assertEqual(json.loads(path.read_text()), original)

    def test_reads_published_snapshot_without_requesting_upstream(self):
        with tempfile.TemporaryDirectory() as folder:
            path = Path(folder) / "retakes.json"
            data = {"rows": [row("Физика", "01.02.2027")], "saved_at": 123}
            path.write_text(json.dumps(data))
            with patch.object(retakes, "_SNAPSHOT", path), patch.dict(retakes._CACHE, {"expires": 0, "rows": []}), \
                    patch.object(retakes, "_fetch", new=AsyncMock()) as fetch:
                self.assertEqual(asyncio.run(retakes.all_rows()), data["rows"])
                fetch.assert_not_awaited()


class RetakeReminderTests(unittest.TestCase):
    def setUp(self):
        self.directory = tempfile.TemporaryDirectory()
        self.addCleanup(self.directory.cleanup)
        retake_reminders.configure(str(Path(self.directory.name) / "subs.sqlite3"))
        self.item = retakes._finish(row("Физика", "29.10.2026", "17:25"), "ИП-515")

    def test_subscribe_and_remind_evening_and_soon(self):
        sent = []

        async def send(user_id, text):
            sent.append((user_id, text))
            return True

        with patch.object(retakes, "for_group", return_value=[self.item]):
            asyncio.run(retake_reminders.subscribe("user-1", "ИП-515", self.item["key"], True))
            self.assertEqual(retake_reminders.keys_for("user-1", "ИП 515"), [self.item["key"]])
            nsk = retakes._NSK
            self.assertEqual(asyncio.run(retake_reminders.run_once(send, datetime(2026, 10, 28, 12, 0, tzinfo=nsk))), 0)
            self.assertEqual(asyncio.run(retake_reminders.run_once(send, datetime(2026, 10, 28, 19, 0, tzinfo=nsk))), 1)
            self.assertEqual(asyncio.run(retake_reminders.run_once(send, datetime(2026, 10, 28, 20, 0, tzinfo=nsk))), 0)
            self.assertEqual(asyncio.run(retake_reminders.run_once(send, datetime(2026, 10, 29, 15, 40, tzinfo=nsk))), 1)
        self.assertIn("Завтра пересдача: Физика", sent[0][1])
        self.assertIn("Скоро пересдача", sent[1][1])

    def test_invalid_time_does_not_create_a_soon_reminder(self):
        sent = AsyncMock(return_value=True)
        unusual = dict(self.item, time="24:30")
        with patch.object(retakes, "for_group", return_value=[unusual]):
            asyncio.run(retake_reminders.subscribe("user-1", "ИП-515", unusual["key"], True))
            nsk = retakes._NSK
            self.assertEqual(asyncio.run(retake_reminders.run_once(sent, datetime(2026, 10, 28, 19, tzinfo=nsk))), 1)
            self.assertEqual(asyncio.run(retake_reminders.run_once(sent, datetime(2026, 10, 29, 8, tzinfo=nsk))), 0)
        self.assertEqual(sent.await_count, 1)

    def test_concurrent_workers_and_changed_start_time(self):
        async def check():
            now = datetime(2026, 10, 29, 16, 20, tzinfo=retakes._NSK)
            sent = []
            async def send(user, text):
                sent.append(text)
                await asyncio.sleep(0.02)
                return True

            with patch.object(retakes, "for_group", return_value=[self.item]):
                await retake_reminders.subscribe("u", "ИП-515", self.item["key"], True)
                first = await asyncio.gather(*(retake_reminders.run_once(send, now) for _ in range(2)))
                self.assertEqual(sum(first), 1)
                self.assertEqual(len(sent), 1)
                self.item.update(time="17:50", date="29.10.2026, 17:50")
                self.assertEqual(await retake_reminders.run_once(send, now), 1)
                self.assertIn("17:50", sent[-1])
                self.assertEqual(await retake_reminders.run_once(send, now), 0)
        asyncio.run(check())

    def test_failed_delivery_releases_reservation(self):
        sender = AsyncMock(side_effect=[False, True])
        with patch.object(retakes, "for_group", return_value=[self.item]):
            asyncio.run(retake_reminders.subscribe("u", "ИП-515", self.item["key"], True))
            now = datetime(2026, 10, 28, 19, tzinfo=retakes._NSK)
            self.assertEqual(asyncio.run(retake_reminders.run_once(sender, now)), 0)
            self.assertEqual(asyncio.run(retake_reminders.run_once(sender, now)), 1)

    def test_source_failure_without_cache_returns_unavailable_until_retry(self):
        import native_api
        with patch.object(retakes, "_read_snapshot", return_value=None), \
             patch.dict(retakes._CACHE, {"rows": [], "expires": 0}), \
             patch.object(retakes, "_fetch", AsyncMock(side_effect=httpx.ReadTimeout("test"))) as fetch:
            for _ in range(2):
                with self.assertRaises(native_api.HTTPException) as caught:
                    asyncio.run(native_api.retakes(native_api.RetakesPayload(group="ИП-515")))
                self.assertEqual(caught.exception.status_code, 503)
            fetch.assert_awaited_once()

    def test_unknown_key_is_refused(self):
        with patch.object(retakes, "for_group", return_value=[self.item]):
            with self.assertRaises(retake_reminders.ReminderError):
                asyncio.run(retake_reminders.subscribe("user-1", "ИП-515", "deadbeef", True))


if __name__ == "__main__":
    unittest.main()
