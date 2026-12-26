"""ИРНИТУ: разбор HTML подразделений и страницы группы (фрагменты разметки istu.edu/raspisanie, снятые 18.10.2026)."""
from __future__ import annotations

import sys
import unittest
from datetime import date
from pathlib import Path

sys.path.insert(0, str(Path(__file__).resolve().parents[1]))
import providers_istu as istu  # noqa: E402

DIVISION = """
<a href="/raspisanie/grup/477932/" class="x">аАУП-26-1</a>
<a href='/raspisanie/grup/477934/'>аБЗТ-26-1</a>
<a href="/raspisanie/podrazdelenie/664">Институт</a>
<a href="/raspisanie/podrazdelenie/685">Институт 2</a>
"""

GROUP = """
<div class="sch-list-week sch-list-week-even">
<div class="sch-list-day" data-params="{'date':'15.10.2026'}"><h2 class="sch-list-day-header" id="date-15.10.2026">Четверг, 15 октября</h2>
<div class="sch-list-item" data-params="{'time':'17:10'}" >
<div class="sch-list-item-time"><div class="sch-list-item-time-s"><div class="sch-list-item-time-inner">17:10</div></div></div>
<div class="sch-list-item-classes"><div class="sch-list-item-week week-even">
<div class="schcls-item schcls-card" id="sh1" title="1">
<div class="schcls-item-info"><div class="schcls-item-name">Структура и логика научного исследования (лекция)</div>
<div class="schcls-item-distype type-1">лекция</div>
<div class="schcls-item-prepod"><a href="/raspisanie/prepodavatel/2023/">Струк Е.Н.</a></div>
<div class="schcls-item-group"><a href="/raspisanie/grup/477937/">аБТХ-26-1</a></div>
<div class="schcls-item-aud">Онлайн</div></div></div>
<div class="schcls-item schcls-card" id="sh2" title="2">
<div class="schcls-item-info"><div class="schcls-item-name">Электроника (практика)</div>
<div class="schcls-item-distype type-2">практика</div>
<div class="schcls-item-prepod"><a>Петров П.П.</a></div>
<div class="schcls-item-aud">а. 312</div></div></div>
</div></div></div>
</div>
<div class="sch-list-week sch-list-week-even">
<div class="sch-list-day" data-params="{'date':'16.10.2026'}"><h2 class="sch-list-day-header">Пятница, 16 октября</h2>
<div class="sch-list-item" data-params="{'time':'09:00'}" >
<div class="sch-list-item-time"><div class="sch-list-item-time-s"><div class="sch-list-item-time-inner">9:00</div></div></div>
<div class="sch-list-item-classes"><div class="sch-list-item-week week-even">
<div class="schcls-item schcls-card" id="sh3" title="3">
<div class="schcls-item-info"><div class="schcls-item-name">Математика (лабораторная)</div>
<div class="schcls-item-distype type-3">лабораторная</div>
<div class="schcls-item-prepod"><a>Иванов И.И.</a></div>
<div class="schcls-item-aud">Т-101</div></div></div>
</div></div></div>
</div>
"""


class IstuTests(unittest.TestCase):
    def test_explicit_empty_group_only_confirms_the_current_week(self):
        page = ('<div class="info-block-header">Группа ИИм-26-1</div>'
                '<p>Не обнаружено занятий с заданными характеристиками</p>')
        days = istu.confirmed_group_days(page, "ИИм-26-1", date(2026, 12, 26))
        self.assertEqual(list(days), [f"2026-12-{day}" for day in range(21, 28)])
        self.assertTrue(all(not lessons for lessons in days.values()))
        with self.assertRaises(istu.ProviderUnavailable):
            istu.confirmed_group_days(page, "Другая группа", date(2026, 12, 26))
        with self.assertRaises(istu.ProviderUnavailable):
            istu.confirmed_group_days("<p>Ошибка загрузки</p>", "ИИм-26-1", date(2026, 12, 26))

    def test_divisions_and_groups_are_read_from_links(self):
        self.assertEqual(istu.divisions(DIVISION), ["/raspisanie/podrazdelenie/664", "/raspisanie/podrazdelenie/685"])
        self.assertEqual(istu.groups_of_division(DIVISION), {"аАУП-26-1": "477932", "аБЗТ-26-1": "477934"})

    def test_lessons_are_grouped_by_their_dates_with_time_room_and_teacher(self):
        days = istu.parse_group_page(GROUP)
        self.assertEqual(sorted(days), ["2026-10-15", "2026-10-16"])
        first = days["2026-10-15"][0]
        self.assertEqual((first["start"], first["name"], first["type"]),
                         ("17:10", "Структура и логика научного исследования (лекция)", "Лекция"))
        self.assertEqual((first["teachers"], first["room"]), (["Струк Е.Н."], "Онлайн"))

    def test_two_cards_in_one_slot_are_two_lessons(self):
        days = istu.parse_group_page(GROUP)
        second = days["2026-10-15"][1]
        self.assertEqual((second["start"], second["name"], second["type"], second["room"]), ("17:10", "Электроника (практика)", "Практика", "а. 312"))

    def test_single_digit_hour_is_padded_and_lab_type_kept(self):
        days = istu.parse_group_page(GROUP)
        lab = days["2026-10-16"][0]
        self.assertEqual((lab["start"], lab["type"], lab["room"]), ("09:00", "Лабораторная", "Т-101"))


if __name__ == "__main__":
    unittest.main()
