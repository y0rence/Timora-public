package com.timora.nativeapp.data

import com.timora.nativeapp.data.WidgetModel.RowState
import org.junit.Assert.*
import org.junit.Test
import java.time.LocalDate
import java.time.LocalDateTime
import java.time.ZoneId

class WidgetContentTest {
    private val zone = ZoneId.of("Asia/Novosibirsk")
    private val today = LocalDate.of(2026, 10, 13)
    private fun ms(h: Int, m: Int) = LocalDateTime.of(2026, 10, 13, h, m).atZone(zone).toInstant().toEpochMilli()
    private fun min(h: Int, m: Int) = h * 60 + m
    private val day = listOf(
        Lesson("08:00", "09:35", "Физика", type = "Лекция", room = "100"),
        Lesson("09:50", "11:25", "Математика", type = "Практика", room = "422"),
        Lesson("11:40", "13:15", "Программирование", room = ""),
        Lesson("13:45", "15:20", "ООП"),
    )
    private fun rows(nowMinutes: Int, date: LocalDate = today) =
        WidgetModel.day(true, "ИП-514", day, ms(8, 0), date, today, nowMinutes, ms(10, 0), zone, "вт, 13 октября").rows.map { it.title to it.state }

    @Test fun rowsAreMarkedPastNowNextAndLater() {
        assertEquals(listOf("Физика" to RowState.PAST, "Математика" to RowState.NOW,
            "Программирование" to RowState.NEXT, "ООП" to RowState.LATER), rows(min(10, 0)))
    }
    @Test fun inAWindowTheNextLessonIsHighlightedAndNothingIsNow() {
        assertEquals(listOf(RowState.PAST, RowState.PAST, RowState.NEXT, RowState.LATER), rows(min(11, 30)).map { it.second })
    }
    @Test fun beforeTheFirstLessonTheFirstIsNext() {
        assertEquals(listOf(RowState.NEXT, RowState.LATER, RowState.LATER, RowState.LATER), rows(min(6, 0)).map { it.second })
    }
    @Test fun afterTheLastLessonEverythingIsPast() {
        assertTrue(rows(min(16, 0)).all { it.second == RowState.PAST })
    }
    @Test fun otherDaysHaveNoPastOrNowStates() {
        assertTrue(rows(min(10, 0), date = today.plusDays(1)).all { it.second == RowState.LATER })
    }
    @Test fun rowDetailHasEndRoomAndType() {
        val content = WidgetModel.day(true, "ИП-514", day, ms(9, 55), today, today, min(10, 0), ms(10, 0), zone, "вт")
        assertEquals("до 09:35 · ауд. 100 · Лекция", content.rows[0].detail)
        assertEquals("до 13:15", content.rows[2].detail)                               // без аудитории и типа — только окончание
    }
    @Test fun messagesReplaceTheListWhenThereIsNothingToShow() {
        assertEquals("Виджет выключен. Включите его в настройках Timora.", WidgetModel.day(false, "ИП-514", day, 0L, today, today, 0).message)
        assertEquals("Откройте Timora и выберите группу.", WidgetModel.day(true, "", day, 0L, today, today, 0).message)
        WidgetModel.day(true, "ИП-514", null, null, today, today, 0).let { assertTrue(it.needsRefresh); assertTrue(it.message!!.contains("обновляется")) }
        WidgetModel.day(true, "ИП-514", emptyList(), ms(9, 55), today, today, 0, ms(10, 0), zone).let {
            assertEquals("На этот день занятий нет", it.message); assertTrue(it.rows.isEmpty())
        }
    }
    @Test fun onlyTodayAsksForRefreshAndOnlyWhenStale() {
        fun refresh(date: LocalDate, fetched: Long?) = WidgetModel.day(true, "ИП-514", day, fetched, date, today, 600, ms(10, 0), zone).needsRefresh
        assertFalse(refresh(today, ms(9, 45))); assertTrue(refresh(today, ms(9, 0))); assertTrue(refresh(today, null))
        assertFalse(refresh(today.plusDays(1), ms(1, 0)))                               // чужой день из кэша не дёргаем часто
    }
    @Test fun footerSaysHowFreshTheDataIs() {
        assertEquals("Обновлено 5 мин назад", WidgetModel.day(true, "ИП-514", day, ms(9, 55), today, today, 600, ms(10, 0), zone).footer)
    }

    // ── «Следующая пара» ─────────────────────────────────────────────────────────
    private fun next(nowMinutes: Int, lessons: List<Lesson>? = day) = WidgetModel.next(true, "ИП-514", lessons, ms(9, 55), nowMinutes, ms(10, 0), zone)

    @Test fun currentLessonShowsTimeLeft() {
        val content = next(min(10, 0))
        assertEquals("Идёт сейчас", content.label); assertEquals("Математика", content.name)
        assertEquals("09:50–11:25", content.time); assertEquals("ауд. 422", content.place); assertEquals("ещё 1 ч 25 мин", content.countdown)
    }
    @Test fun nextLessonShowsTimeUntilStart() {
        val content = next(min(11, 30))
        assertEquals("Следующая пара", content.label); assertEquals("Программирование", content.name)
        assertEquals("через 10 мин", content.countdown); assertEquals("", content.place)
    }
    @Test fun spanFormatsMinutesAndHours() {
        assertEquals("0 мин", WidgetModel.span(-5)); assertEquals("5 мин", WidgetModel.span(5)); assertEquals("59 мин", WidgetModel.span(59))
        assertEquals("1 ч", WidgetModel.span(60)); assertEquals("2 ч", WidgetModel.span(120)); assertEquals("1 ч 20 мин", WidgetModel.span(80))
    }
    @Test fun finishedAndEmptyDays() {
        assertEquals("Занятия завершены", next(min(16, 0)).name)
        assertEquals("Пар нет", next(min(10, 0), emptyList()).name)
        assertEquals("", next(min(16, 0)).countdown)
    }
    @Test fun nextWidgetHandlesDisabledNoGroupAndLoading() {
        assertEquals("Виджет выключен", WidgetModel.next(false, "ИП-514", day, 0L, 0).label)
        assertEquals("Откройте Timora", WidgetModel.next(true, "", day, 0L, 0).label)
        WidgetModel.next(true, "ИП-514", null, null, 0).let { assertEquals("Обновляется", it.label); assertTrue(it.needsRefresh) }
    }

    // ── Когда перерисовывать ─────────────────────────────────────────────────────
    private fun tick(h: Int, m: Int, lessons: List<Lesson>? = day) = Instant(WidgetModel.nextTick(lessons, LocalDateTime.of(2026, 10, 13, h, m), zone))
    private fun Instant(ms: Long) = java.time.Instant.ofEpochMilli(ms).atZone(zone).toLocalDateTime()

    @Test fun duringTheDayItTicksEveryTenMinutesOrAtTheNextBoundary() {
        assertEquals(LocalDateTime.of(2026, 10, 13, 10, 10), tick(10, 0))              // каждые 10 минут
        assertEquals(LocalDateTime.of(2026, 10, 13, 11, 25, 5), tick(11, 20))          // граница пары раньше, чем через 10 минут
    }
    @Test fun beforeTheDayItWaitsForAnHourBeforeTheFirstLesson() {
        assertEquals(LocalDateTime.of(2026, 10, 13, 7, 0, 5), tick(5, 0))
    }
    @Test fun afterTheDayOrWithoutLessonsItWaitsForMidnight() {
        assertEquals(LocalDateTime.of(2026, 10, 14, 0, 5), tick(16, 0))
        assertEquals(LocalDateTime.of(2026, 10, 14, 0, 5), tick(10, 0, emptyList()))
        assertEquals(LocalDateTime.of(2026, 10, 14, 0, 5), tick(10, 0, null))
    }
    @Test fun tickIsAlwaysInTheFuture() {
        for (h in 0..23) for (m in listOf(0, 7, 30, 59)) {
            val now = LocalDateTime.of(2026, 10, 13, h, m)
            assertTrue("$now", Instant(WidgetModel.nextTick(day, now, zone)).isAfter(now))
        }
    }

    // ── «Справки» ────────────────────────────────────────────────────────────────
    @Test fun certificatesSummaryCountsReadyAndInProgress() {
        val ready = WidgetModel.certificates(true, true, true, listOf("По месту требования" to "ready", "В военкомат" to "processing"))
        assertEquals("Готово: 1", ready.headline); assertEquals(listOf("Готова", "Принята в обработку"), ready.rows.map { it.status })
        val working = WidgetModel.certificates(true, true, true, listOf("А" to "submitted", "Б" to "processing", "В" to "issued"))
        assertEquals("В работе: 2", working.headline)
    }
    @Test fun certificatesShowAtMostThreeNewestRequests() {
        val content = WidgetModel.certificates(true, true, true, (1..6).map { "Справка $it" to "submitted" })
        assertEquals(listOf("Справка 1", "Справка 2", "Справка 3"), content.rows.map { it.title })
    }
    @Test fun certificatesExplainEveryEmptyState() {
        assertEquals("Виджет выключен", WidgetModel.certificates(false, true, true, emptyList()).headline)
        assertEquals("Подключите ЭИОС", WidgetModel.certificates(true, false, true, emptyList()).headline)
        assertEquals("Подключите ЭИОС", WidgetModel.certificates(true, true, false, emptyList()).headline)
        assertEquals("Загрузка…", WidgetModel.certificates(true, true, true, null).headline)
        assertEquals("Заявок нет", WidgetModel.certificates(true, true, true, emptyList()).headline)
    }
    @Test fun blankCertificateTitleFallsBack() {
        assertEquals("Справка", WidgetModel.certificates(true, true, true, listOf("" to "ready")).rows.single().title)
    }
}
