import sys
import unittest
from datetime import date
from pathlib import Path
from unittest.mock import AsyncMock, Mock, patch

sys.path.insert(0, str(Path(__file__).resolve().parents[1]))

import attendance
import providers_kuzstu as kuzstu
import providers_nsuem as nsuem
import providers_sibsiu as sibsiu
from provider_support import ProviderUnavailable


class SemesterImportTests(unittest.IsolatedAsyncioTestCase):
    def test_nsuem_dates_require_a_known_semester(self):
        parsed = {"template": {(1, 0): [{}]}, "current_week": 1, "semester": None}
        self.assertEqual(nsuem.expand(parsed, date(2026, 12, 31)), {})

    def test_nsuem_can_read_percent_encoded_group_names(self):
        self.assertEqual(nsuem._index_names('<a href="/group/%D0%98%D0%9F">ИП</a>'), ["ИП"])
        self.assertEqual(nsuem._split_name("ИП.12"), ("ИП", 12))

    def test_nsuem_plain_text_keeps_teacher_room_and_week_range(self):
        html = ('<div class="mainScheduleInfo">Математика<br/>А-101 8–14 нед.'
                '<div class="small text-muted">лекция</div>'
                '<div class="Teacher">Иванова Анна Петровна</div></div>')
        [item] = nsuem._lessons_in_cell(html)
        self.assertEqual(item, {"name": "Математика", "type": "лекция", "room": "А-101",
                                "weeks": list(range(8, 15)), "teacher": "Иванова Анна Петровна"})
        self.assertEqual(nsuem.split_weeks("3-102 с 8 по 14 нед."), ("3-102", list(range(8, 15))))

    async def test_catalog_uses_other_groups_when_first_group_has_no_today(self):
        dates = {"groups": {"A.1": {"dates": {}}, "B.2": {"dates": {"2027-02-01": []}}}}
        with patch.object(nsuem._SNAPSHOT, "load", new=AsyncMock(return_value=dates)), \
             patch.object(nsuem, "_today", return_value=date(2027, 2, 1)), \
             patch.object(nsuem._SOURCE, "cached", new=AsyncMock()) as upstream:
            self.assertEqual(await nsuem.groups(), ["A.1", "B.2"])
            upstream.assert_not_awaited()

    def test_kuzstu_encoded_file_names_keep_original_escapes(self):
        plain = kuzstu._page_url("Группа 12.htm")
        self.assertEqual(kuzstu._page_url("%D0%93руппа%2012.htm"), plain)
        self.assertTrue(kuzstu._page_url("50%.htm").endswith("50%25.htm"))

    async def test_missing_subgroup_does_not_discard_another_subgroup(self):
        client = Mock()
        client.pages = 4
        client.request = AsyncMock(side_effect=[
            '<a href="/group/G">G</a>',
            '<a href="/group/G/2">G.2</a><a href="/group/G/12">G.12</a>',
            ProviderUnavailable("Временно недоступно"),
            "second",
        ])
        context = AsyncMock()
        context.__aenter__.return_value = client
        dates = {"2027-02-01": [{"name": "Математика"}]}
        with patch.object(nsuem, "CrawlClient", return_value=context), \
             patch.object(nsuem, "expand", return_value=dates):
            result = await nsuem.crawl(log=lambda _: None)
        self.assertEqual(result["groups"], {"G.12": dates})
        self.assertIn("G.2", result["failed"])
        self.assertTrue(client.request.await_args_list[2].args[1].endswith("/G/2"))

    def test_sibsiu_uses_explicit_start_and_rejects_a_teacher_only_cell(self):
        first, last = date(2027, 2, 1), date(2027, 5, 31)
        teacher = "Иванова Анна Петровна"
        self.assertFalse(sibsiu.parse_entry(teacher, first, last))
        [entry] = sibsiu.parse_entry(f"с 16.30 Математика {teacher} 301Г", first, last)
        records = [dict(entry, group="Г-261", first=first, last=last, weekday=0, date=first,
                        parity=None, start="15:30", end="17:00")]
        schedule, _ = sibsiu.expand(records, first)
        [lesson] = schedule["Г-261"][first.isoformat()]
        self.assertEqual((lesson["name"], lesson["start"], lesson["end"]), ("Математика", "16:30", ""))
        self.assertEqual(lesson["teachers"], [teacher])

    def test_cancelled_classes_are_excluded_from_the_attendance_journal(self):
        lesson = {"name": "Физика", "type": "Лекция", "start": "09:40", "status": "canceled"}
        self.assertEqual(attendance.occurrences({"01.02.2027": [lesson]}), {})
