import unittest

import providers_usue as usue


class UsueTests(unittest.TestCase):
    def test_only_dated_empty_slots_count_as_no_lessons(self):
        response = [
            {"date": "21.12.2026", "pairs": [{"schedulePairs": []}]},
            {"date": "22.12.2026", "pairs": [{"schedulePairs": [{"subject": "Не разобрано"}]}]},
            {"date": "23.12.2026", "pairs": []},
        ]
        self.assertEqual(usue.confirmed_group_days(response, "ЭБ-25-1"), {
            "2026-12-21": [], "2026-12-23": [],
        })

    def test_unknown_format_is_unavailable(self):
        for response in ({"error": "unavailable"}, [], [{"date": "некорректная дата", "pairs": []}]):
            with self.assertRaises(usue.ProviderUnavailable):
                usue.confirmed_group_days(response, "ЭБ-25-1")
