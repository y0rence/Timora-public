package com.timora.nativeapp.data

import com.timora.nativeapp.ui.Holiday
import org.junit.Assert.assertEquals
import org.junit.Assert.assertNotNull
import org.junit.Assert.assertNull
import org.junit.Assert.assertTrue
import org.junit.Test
import java.io.File

/** Перенос iOS 6.6 на Android: тип занятия, уровень балла, избранное, планы этажей и праздничные сцены. */
class Redesign66Test {
    @Test fun `lesson kind follows the university wording`() {
        assertEquals(LessonKind.LECTURE, LessonKind.of("Лекционные занятия"))
        assertEquals(LessonKind.PRACTICE, LessonKind.of("Практические занятия"))
        assertEquals(LessonKind.LAB, LessonKind.of("Лабораторная работа"))
        assertEquals(LessonKind.EXAM, LessonKind.of("Зачёт"))
        assertEquals(LessonKind.EXAM, LessonKind.of("Консультация"))
        assertEquals(LessonKind.PRACTICE, LessonKind.of("пр"))
        assertEquals(LessonKind.OTHER, LessonKind.of(""))
    }

    @Test fun `sibsutis average levels use its own 0-2 thresholds`() {
        assertEquals(GradeLevel.LOW, GradeLevel.of(1.0, 2.0, AcademicInstitution.SIBSUTIS))
        assertEquals(GradeLevel.MIDDLE, GradeLevel.of(1.5, 2.0, AcademicInstitution.SIBSUTIS))
        assertEquals(GradeLevel.HIGH, GradeLevel.of(1.8, 2.0, AcademicInstitution.SIBSUTIS))
        assertEquals(GradeLevel.EXCELLENT, GradeLevel.of(2.0, 2.0, AcademicInstitution.SIBSUTIS))
        // Пятибалльная шкала других вузов: тройка — средний, четвёрка — хороший.
        assertEquals(GradeLevel.MIDDLE, GradeLevel.of(3.5, 5.0, "nstu"))
        assertEquals(GradeLevel.HIGH, GradeLevel.of(4.2, 5.0, "nstu"))
    }

    @Test fun `favorite lesson key is the recurring class, not the date`() {
        val monday = Lesson("09:50", "11:25", "Математика", type = "Лекция", room = "а.422 (К.5)")
        val nextWeek = Lesson("13:45", "15:20", "математика ", type = "лекция", room = "а.218 (К.1)")
        assertEquals(FavoriteLessons.key(monday), FavoriteLessons.key(nextWeek))
    }

    private val plans = CampusPlans.parse(File("src/main/assets/campus_plans.txt").readText())

    @Test fun `floor plans load all thirteen floors of buildings 1, 3 and 5`() {
        assertEquals(13, plans.all.size)
        assertEquals(listOf(1, 3, 5), plans.all.map { it.building }.distinct().sorted())
        assertTrue(plans.all.none { plan -> plan.rooms.any { it.label == "Лифты" } })
    }

    @Test fun `room text is parsed into number and building`() {
        assertEquals("422" to 5, CampusPlans.parseRoom("а.422 (К.5)"))
        assertEquals("218" to 1, CampusPlans.parseRoom("ауд. 218 (к.1)"))
        assertNull(CampusPlans.parseRoom("спортзал"))
        assertEquals(1, CampusPlans.guessedFloor("218", 1))
        assertEquals(4, CampusPlans.guessedFloor("422", 5))
    }

    @Test fun `a room is found on the right building and floor`() {
        val location = plans.locate("а.422 (К.5)")
        assertNotNull(location)
        assertEquals(5, location!!.plan.building)
        assertEquals(4, location.plan.floor)
        assertEquals("422", location.room?.label)
    }

    @Test fun `only the three holidays appear within their inclusive calendar windows`() {
        fun active(year: Int, month: Int, day: Int) =
            Holiday.current(UiSettings().holiday, java.time.LocalDate.of(year, month, day))
        assertEquals(3, Holiday.entries.size)
        assertEquals("auto", UiSettings().holiday)
        assertNull(active(2026, 11, 24))
        val before = Holiday.calendar(java.time.LocalDate.of(2026, 11, 24))
        assertEquals(java.time.LocalDate.of(2026, 11, 25), before.nextTransition)
        val first = Holiday.calendar(java.time.LocalDate.of(2026, 11, 25))
        assertEquals(Holiday.NEW_YEAR, first.active)
        assertEquals(java.time.LocalDate.of(2027, 1, 13), first.nextTransition)
        assertEquals(Holiday.NEW_YEAR, active(2026, 12, 1))
        assertEquals(Holiday.NEW_YEAR, active(2027, 1, 12))
        assertNull(active(2027, 1, 13))
        assertNull(active(2026, 10, 23))
        assertEquals(Holiday.HALLOWEEN, active(2026, 10, 24))
        assertEquals(Holiday.HALLOWEEN, active(2026, 11, 5))
        assertNull(active(2026, 11, 6))
        assertNull(active(2027, 4, 24))
        assertEquals(Holiday.EASTER, active(2027, 4, 25))
        assertEquals(Holiday.EASTER, active(2027, 5, 7))
        assertNull(active(2027, 5, 8))
        assertNull(Holiday.current("off", java.time.LocalDate.of(2026, 12, 1)))
        assertEquals(Holiday.NEW_YEAR, Holiday.current("UNITY", java.time.LocalDate.of(2026, 12, 1)))
    }
}
