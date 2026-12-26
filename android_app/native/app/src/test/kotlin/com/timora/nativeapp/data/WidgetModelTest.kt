package com.timora.nativeapp.data

import com.timora.nativeapp.reminders.ScheduleWatch
import org.junit.Assert.*
import org.junit.Test
import java.time.LocalDate
import java.time.LocalDateTime
import java.time.ZoneId

class WidgetModelTest {
    private val zone = ZoneId.of("Asia/Novosibirsk")
    private val today = LocalDate.of(2026, 10, 12)
    private fun ms(hour: Int, minute: Int) = LocalDateTime.of(2026, 10, 12, hour, minute).atZone(zone).toInstant().toEpochMilli()
    private val lessons = listOf(
        Lesson("09:50", "11:25", "Математика", room = "422"),
        Lesson("11:40", "13:15", "Физика", room = "419"),
    )
    private fun build(enabled: Boolean = true, group: String = "ИП-514", list: List<Lesson>? = lessons, fetched: Long? = ms(8, 0),
                      nowMinutes: Int = 10 * 60, nowMs: Long = ms(10, 0)) =
        WidgetModel.build(enabled, group, list, fetched, today, nowMinutes, nowMs, zone, "12 октября, понедельник")

    @Test fun disabledAndNoGroupDoNotAskForRefresh() {
        build(enabled = false).let { assertEquals("Виджет выключен", it.name); assertFalse(it.needsRefresh) }
        build(group = "").let { assertEquals("Откройте Timora", it.name); assertFalse(it.needsRefresh) }
    }
    @Test fun missingDayAsksForARefreshInsteadOfSayingNothing() {
        val content = build(list = null, fetched = null)
        assertTrue(content.needsRefresh)
        assertEquals("Расписание обновляется…", content.name)
    }
    @Test fun showsTheCurrentLessonUntilItEnds() {
        val content = build(nowMinutes = 10 * 60)
        assertEquals("Математика", content.name)
        assertEquals("09:50–11:25 · ауд. 422", content.detail)
    }
    @Test fun movesToTheNextLessonAfterTheFirstEnds() {
        assertEquals("Физика", build(nowMinutes = 11 * 60 + 30).name)
    }
    @Test fun saysTheDayIsOverAndEmptyDays() {
        assertEquals("Занятия завершены", build(nowMinutes = 14 * 60).name)
        assertEquals("Сегодня нет занятий", build(list = emptyList()).name)
    }
    @Test fun footerSaysWhenTheDataWasReceived() {
        assertTrue(build(fetched = ms(9, 55), nowMs = ms(10, 0)).footer.endsWith("Обновлено 5 мин назад"))
        assertTrue(build(fetched = ms(8, 0), nowMs = ms(10, 0)).footer.endsWith("Обновлено в 08:00"))
        assertTrue(build(fetched = null).footer.endsWith("сохранённые данные"))
    }
    @Test fun dataOlderThanHalfAnHourIsRefreshedFresherIsLeftAlone() {
        assertFalse(build(fetched = ms(9, 45), nowMs = ms(10, 0)).needsRefresh)
        assertTrue(build(fetched = ms(9, 20), nowMs = ms(10, 0)).needsRefresh)
        assertTrue(build(fetched = null).needsRefresh)
        assertTrue(build(fetched = ms(11, 0), nowMs = ms(10, 0)).needsRefresh)   // часы ушли назад — не верим метке
    }
    @Test fun backgroundRefreshRequestsAreThrottled() {
        val now = ms(10, 0)
        assertTrue(ScheduleWatch.refreshAllowed(0L, now))
        assertFalse(ScheduleWatch.refreshAllowed(now - 5 * 60_000L, now))
        assertTrue(ScheduleWatch.refreshAllowed(now - 16 * 60_000L, now))
        assertTrue(ScheduleWatch.refreshAllowed(now + 60_000L, now))            // метка из будущего — не блокируем навсегда
    }
}
