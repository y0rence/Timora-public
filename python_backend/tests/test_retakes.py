"""Пересдачи из общей таблицы вуза (13.10.2026): несколько листов, два формата столбцов, склеенная шапка."""
import asyncio
import sys
import unittest
from datetime import date
from pathlib import Path

sys.path.insert(0, str(Path(__file__).resolve().parents[1]))

import retakes

NEW = '''"","Группы ","Контроль ","Преподаватель ","Дата (ДД.ММ.ГГГГ) 1 курс","Время  (ЧЧ:МинМин) ","ауд/ссылка на платформу ","Доп. информация ","Кафедра ","Семестр "
"!! Математика","ИП-512, ИП-514,
ИВ-523","Зачет с оценкой","Трофимов Виктор Куприянович","30.09.2026","15:30","1-648","С КОМИССИЕЙ","ВМ","2"
"! Математика","ИС-542, ИС-541","Зачет с оценкой","Сибиряков Борис Петрович","28.09.2026","13.45 для ИС-541,15.20 для ИС-542","452 нк для ИС-541, 615 гк для ИС-542","","ВМ","2"
"! Математика","ИБ-561, ИБ-562","Зачет","Сибиряков Борис Петрович","28.09.2026","13.45 для ИБ-561, остальным 15.20","","","ВМ","2"
"Философия","ИС342","Зачет","Щекотин Евгений Викторович","","","","","Ф и И","5"
"Право","ИП-514","Зачет","Литвиненко Ольга Викторовна","24/10/26","17.00","451-5","","Право","1"
'''
GLUED = '''"  Математика","Группы ИП-515,
ИП-516","Контроль Зачет","Преподаватель Трофимов Виктор Куприянович","Дата (ДД.ММ.ГГГГ) 1 курс ","Время  (ЧЧ:МинМин) ","ауд/ссылка на платформу ","Доп. информация ","Кафедра ВМ","Семестр 1"
"Алгебра","ИП-515","Экзамен","Шмидт Надежда Михайловна","01.10.2026","11:40","615 к.1","","ВМ","1"
'''
OLD = '''"Дисциплина","Группы","Дата, время","Аудитория/ссылка на платформу","Кафедра","Семестр"
"Физика (зачет)","ИП-011 -- ИП-017
 Машанов","12.10.2026 14:00","402","Физика","2 семестр"
'''


class ParseTests(unittest.TestCase):
    def test_new_format_columns(self):
        rows = retakes.parse(NEW)
        first = rows[0]
        self.assertEqual(first["discipline"], "Математика")              # «!!» убраны
        self.assertEqual(first["control"], "Зачет с оценкой")
        self.assertEqual(first["teacher"], "Трофимов Виктор Куприянович")
        self.assertEqual(first["note"], "С КОМИССИЕЙ")
        self.assertEqual(first["semester"], "2 семестр")
        self.assertEqual(first["groups"], ["ИП-512", "ИП-514", "ИВ-523"])
        self.assertEqual(rows[3]["groups"], ["ИС-342"])                  # без дефиса

    def test_glued_header_row_is_a_record(self):
        rows = retakes.parse(GLUED)
        self.assertEqual([row["discipline"] for row in rows], ["Математика", "Алгебра"])
        self.assertEqual(rows[0]["groups"], ["ИП-515", "ИП-516"])
        self.assertEqual(rows[0]["control"], "Зачет")
        self.assertEqual(rows[0]["department"], "ВМ")

    def test_old_format_still_parses(self):
        rows = retakes.parse(OLD)
        self.assertEqual(len(rows), 1)
        self.assertEqual(rows[0]["teacher"], "Машанов")
        self.assertEqual(rows[0]["groups"][0], "ИП-011")
        self.assertEqual(retakes._finish(rows[0])["date"], "12.10.2026, 14:00")

    def test_value_per_group(self):
        self.assertEqual(retakes.pick_for_group("13.45 для ИС-541,15.20 для ИС-542", "ИС-542"), "15.20")
        self.assertEqual(retakes.pick_for_group("13.45 для ИБ-561, ИБ-562, остальным 15.20", "ИИ-551"), "15.20")
        self.assertEqual(retakes.pick_for_group("13.45 для ИБ-561, ИБ-562, остальным 15.20", "ИБ-562"), "13.45")
        self.assertEqual(retakes.pick_for_group("15:30", "ИП-514"), "15:30")

    def test_sheet_ids_come_from_the_page(self):
        html = ('items.push({name: "пересдача зимней", pageUrl: "x?gid\\x3d1", gid: "78101039",initialSheet: (true)});'
                'items.push({name: "летней", pageUrl: "y", gid: "942061179",initialSheet: (false)});')
        self.assertEqual(retakes._gids_from(html), ["78101039", "942061179"])


class GroupTests(unittest.TestCase):
    def setUp(self):
        retakes._CACHE.update({"rows": retakes.parse(NEW) + retakes.parse(GLUED), "expires": 9e12})
        self._today = retakes._today
        retakes._today = lambda: date(2026, 10, 13)
        self.addCleanup(setattr, retakes, "_today", self._today)
        self.addCleanup(retakes._CACHE.update, {"rows": [], "expires": 0.0})

    def run_for(self, group):
        return asyncio.run(retakes.for_group(group))

    def test_past_dates_are_dropped_and_sorted(self):
        items = self.run_for("ИП-514")
        self.assertEqual([item["discipline"] for item in items], ["Право"])            # 30.09 уже прошло
        self.assertEqual(items[0]["date"], "24.10.2026, 17:00")
        self.assertEqual(items[0]["day"], "2026-10-24")

    def test_unscheduled_rows_stay_and_go_last(self):
        items = self.run_for("ИС-342")
        self.assertEqual(items[0]["discipline"], "Философия")
        self.assertEqual(items[0]["date"], "")

    def test_time_and_room_for_this_group(self):
        self.assertEqual(self.run_for("ИБ-562"), [])                                   # 28.09 прошло
        retakes._today = lambda: date(2026, 9, 20)
        item = self.run_for("ИС-541")[0]
        self.assertEqual(item["time"], "13:45")
        self.assertEqual(item["room"], "452 нк")
        self.assertEqual(self.run_for("ИС-542")[0]["room"], "615 гк")


if __name__ == "__main__":
    unittest.main()
