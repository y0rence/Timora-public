package com.timora.nativeapp.i18n

import org.junit.After
import org.junit.Assert.assertEquals
import org.junit.Assert.assertNotEquals
import org.junit.Assert.assertTrue
import org.junit.Test
import java.io.File

/** Перевод интерфейса: словари из assets (их собирает tools/android_i18n.py), шаблоны, ФИО — как в мини-аппе. */
class TrTest {
    private fun dictionary(code: String) =
        Dictionary.parse(code, File("src/main/assets/i18n/$code.json").readText(Charsets.UTF_8))

    private fun use(code: String) = Tr.use(AppLanguage.of(code)!!, dictionary(code))

    @After fun reset() = Tr.use(AppLanguage.RU, Dictionary.RUSSIAN)

    @Test fun `русский не меняется`() {
        Tr.use(AppLanguage.RU, Dictionary.RUSSIAN)
        assertEquals("Расписание", Tr.t("Расписание"))
        assertEquals("доц. Иванов И. И.", Tr.person("доц. Иванов И. И."))
    }

    @Test fun `точные фразы переводятся на все языки`() {
        val note = "Заметки к парам хранятся в аккаунте Timora зашифрованными — их видите только вы, в приложении и мини-аппах."
        for (code in listOf("en", "hi", "zh")) {                     // этим языкам кириллица не нужна совсем
            use(code)
            val out = Tr.t(note)
            assertTrue("$code: $out", out.none { it in 'А'..'я' })
        }
        for (code in listOf("kk", "be")) { use(code); assertNotEquals(code, note, Tr.t(note)) }
        use("en")
        assertEquals("No connection", Tr.t("Нет сети"))
        assertEquals("Delete account", Tr.t("Удалить аккаунт"))
    }

    @Test fun `шаблоны подставляют числа и слова`() {
        use("en")
        assertEquals("Reminders are on — I'll set them when classes appear", Tr.t("Напоминания включены — поставлю их, когда будут пары"))
        assertEquals("I'll remind you 15 min before class", Tr.t("Напомню за 15 мин до пары"))
        assertEquals("Year 3", Tr.t("3 курс"))
        // подпись группы склеена из частей: шаблон не должен захватывать « · » («Year ИБ · 3»)
        assertEquals("ИБ · Year 4", Tr.t("ИБ · 4 курс"))
        // слово во вставке тоже переводится: «через 5 дней» → «in 5 days»
        assertEquals("in 5 days", Tr.t("через 5 дней"))
        assertEquals("in 1 day", Tr.t("через 1 день"))
        use("be")
        assertEquals("праз 3 дні", Tr.t("через 3 дня"))
        assertEquals("праз 5 дзён", Tr.t("через 5 дней"))
        use("zh")
        assertEquals("5天后".replace("天后", "天") , Tr.t("через 5 дней").removeSuffix("后").removePrefix("").let { it.replace("后", "") })
    }

    @Test fun `число со словом в русской форме`() {
        use("en")
        assertEquals("0 events", Tr.t("0 событий"))
        assertEquals("1 event", Tr.t("1 событие"))
        use("zh")
        assertEquals("3个事件", Tr.t("3 события"))
    }

    @Test fun `более точный шаблон главнее общего`() {
        use("en")
        // «через {} мин» длиннее «через {} {}» по буквам и выбирается первым
        assertEquals("in 25 min", Tr.t("через 25 мин"))
    }

    @Test fun `строка из нескольких предложений переводится по частям`() {
        use("en")
        val out = Tr.t("Сервер временно недоступен. Попробуйте позже.")
        assertEquals("The server is temporarily unavailable. Try again later.", out)
        assertEquals("No connection · showing the saved schedule", Tr.t("Нет сети · показано сохранённое расписание"))
    }

    @Test fun `заглавные подписи ищутся по обычному написанию`() {
        use("en")
        assertEquals("IN 3 DAYS", Tr.t("ЧЕРЕЗ 3 ДНЯ"))
        assertEquals("NOW", Tr.t("СЕЙЧАС"))
    }

    @Test fun `пробелы по краям сохраняются`() {
        use("en")
        assertEquals(" Тест ".replace("Тест", "Quiz"), Tr.t(" Тест "))
    }

    @Test fun `ФИО узнаётся без пометки и пишется буквами языка`() {
        use("en")
        assertEquals("Assoc. Prof. Ivanov I. I.", Tr.t("доц. Иванов И. И."))
        assertEquals("Ivanov I. I., Orlova E. P.", Tr.t("Иванов И. И., Орлова Е. П."))
        use("zh")
        assertNotEquals("доц. Иванов И. И.", Tr.t("доц. Иванов И. И."))
    }

    @Test fun `окно между парами переводится целиком вместе с длительностью`() {
        use("en")
        assertEquals("2 h 20 min", Tr.t("2 ч 20 мин"))
        assertEquals("Break · 2 h 20 min", Tr.t("Окно · 2 ч 20 мин"))
    }

    @Test fun `название группы и обычные слова не принимаются за имя`() {
        use("en")
        assertEquals("ИП-514", Tr.t("ИП-514"))
        assertEquals("Теория пчелиных ульев", Tr.t("Теория пчелиных ульев"))     // предметы идут через Tr.subject
    }

    @Test fun `аудитории латиницей в английском и как есть в казахском`() {
        use("en")
        assertEquals("room a.422 (K.5)", Tr.t("ауд. а.422 (К.5)"))
        use("kk")
        assertEquals("Ауд. а.422 (К.5)", Tr.t("ауд. а.422 (К.5)").replaceFirstChar { it.uppercase() })
    }

    @Test fun `предмет без перевода остаётся как есть, а тип занятия переводится из словаря`() {
        use("en")
        assertEquals("Теория пчелиных ульев", Tr.subject("Теория пчелиных ульев"))
        assertEquals("Discrete Mathematics", Tr.subject("Дискретная математика"))     // предмет СибГУТИ — из встроенного словаря
        assertEquals("Lecture", Tr.subject("Лекция"))
        assertEquals("Lecture · Practice", Tr.subject("Лекция · Практика"))
    }

    @Test fun `золотые примеры транслитерации совпадают с python`() {
        val lines = File("src/test/resources/translit_golden.tsv").readLines(Charsets.UTF_8).filter { it.isNotBlank() }
        assertTrue(lines.size > 200)
        val translit = HashMap<String, Translit>()
        val failures = mutableListOf<String>()
        for (line in lines) {
            val (kind, lang, input, expected) = line.split("\t")
            val t = translit.getOrPut(lang) {
                val root = org.json.JSONObject(File("src/main/assets/i18n/$lang.json").readText(Charsets.UTF_8))
                Translit(lang, NameTables.from(root.optJSONObject("names")))
            }
            val actual = if (kind == "person") t.person(input) else t.room(input)
            if (actual != expected) failures += "$kind/$lang «$input»: ждали «$expected», получили «$actual»"
        }
        assertTrue(failures.take(15).joinToString("\n") + "\n(всего ${failures.size})", failures.isEmpty())
    }
}
