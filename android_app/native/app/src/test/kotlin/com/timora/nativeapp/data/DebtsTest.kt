package com.timora.nativeapp.data

import org.junit.Assert.*
import org.junit.Test

/** Долги в «Учёбе»: не только «незачёт»/«пересдача», но и нули, неявки и «неудовлетворительно» (13.10.2026). */
class DebtsTest {
    private fun grade(discipline: String, value: String, control: String = "Экзамен", period: String = "Семестр 1") =
        Grade(discipline, control, value, sourceTitle = period)

    @Test fun `zero grade, absence and word marks are debts`() {
        val all = listOf(grade("Физкультура", "незачёт", "Зачёт"), grade("Математика", "0"), grade("Физика", "неявка"),
            grade("Химия", "Неудовлетворительно"), grade("История", "2"), grade("Право", "1"), grade("Английский", "зачёт", "Зачёт"))
        val debts = GradeRules.summarize(all, GradeScale.SIBSUTIS).debts.map { it.discipline }.toSet()
        assertEquals(setOf("Физкультура", "Математика", "Физика", "Химия"), debts)
    }

    @Test fun `five point scale counts a two as a debt`() {
        val all = listOf(grade("Математика", "2"), grade("Физика", "3"), grade("Химия", "5"))
        assertEquals(listOf("Математика"), GradeRules.summarize(all, GradeScale.FIVE_POINT).debts.map { it.discipline })
    }

    @Test fun `a passed retake clears the debt of the same control in the same period`() {
        val all = listOf(grade("Математика", "0"), grade("Математика", "1"), grade("Физика", "0", period = "Семестр 1"),
            grade("Физика", "2", period = "Семестр 2"))
        val debts = GradeRules.summarize(all, GradeScale.SIBSUTIS).debts
        assertEquals(listOf("Физика"), debts.map { it.discipline })            // другой семестр — прежний долг остаётся
    }

    @Test fun `checkpoint zeros are not debts`() {
        val all = listOf(grade("Математика", "0", "Контрольная точка 1"), grade("Математика", "", "Экзамен"))
        assertTrue(GradeRules.summarize(all, GradeScale.SIBSUTIS).debts.isEmpty())
    }

    @Test fun `zeros for control deadlines are not debts in any semester`() {
        // 14.10: «Контрольный срок 1/2» не считался промежуточным — его нули висели долгами за все прошлые семестры.
        val all = listOf(grade("Физика", "0", "Контрольный срок 1", "Семестр 1"), grade("Физика", "0", "Контрольный срок 2", "Семестр 2"),
            grade("Химия", "0", "КС 1"), grade("История", "0", "кт2"), grade("Право", "0", "Рубежный контроль"),
            grade("Английский", "0", "Текущий контроль"), grade("Математика", "0", "Экзамен"))
        assertEquals(listOf("Математика"), GradeRules.summarize(all, GradeScale.SIBSUTIS).debts.map { it.discipline })
    }

    @Test fun `final controls are never mistaken for checkpoints`() {
        listOf("Экзамен", "Зачёт", "Дифференцированный зачёт", "Курсовая работа", "Промежуточная аттестация", "Кс-практика")
            .forEach { assertFalse(it, GradeRules.isCheckpointType(it)) }
        listOf("Контрольная точка", "контрольный срок 2", "КС1", "КТ 3", "Рубежный контроль").forEach { assertTrue(it, GradeRules.isCheckpointType(it)) }
    }

    @Test fun `subject carries its own debt flag`() {
        val summary = GradeRules.summarize(listOf(grade("Математика", "0"), grade("Физика", "2")), GradeScale.SIBSUTIS)
        assertTrue(summary.subjects.first { it.name == "Математика" }.hasDebt)
        assertFalse(summary.subjects.first { it.name == "Физика" }.hasDebt)
    }

    @Test fun `retake rows keep the type of control and stay unique`() {
        val a = Retake.from(org.json.JSONObject("""{"discipline":"Физика","teacher":"Орлов","date":"16.10.2026, 17:25","room":"320","department":"Физика","semester":"1 семестр","control":"Зачет","note":""}"""))
        val b = Retake.from(org.json.JSONObject("""{"discipline":"Физика","teacher":"Орлов","date":"16.10.2026, 17:25","room":"320","department":"Физика","semester":"2 семестр","control":"Экзамен","note":"С КОМИССИЕЙ"}"""))
        assertNotEquals(a.id, b.id)
        assertEquals("Зачет", a.control)
        assertEquals("С КОМИССИЕЙ", b.note)
    }
}
