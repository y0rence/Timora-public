package com.timora.nativeapp.data

import com.timora.nativeapp.reminders.LessonReminders
import com.timora.nativeapp.ui.FaqContent
import kotlinx.coroutines.runBlocking
import okhttp3.mockwebserver.MockResponse
import okhttp3.mockwebserver.MockWebServer
import okio.Buffer
import org.json.JSONObject
import org.junit.Assert.*
import org.junit.Test
import java.time.LocalDate
import java.time.ZoneId
import java.util.TimeZone

/** Новые функции Android из iOS: кабинет старосты, напоминания о парах и «Вопросы и ответы». */
class CabinetAndRemindersTest {
    private val lesson = Lesson("09:50", "11:25", "Математика", "Лекция", room = "а.210")

    @Test fun reminderFiresLeadMinutesBeforeStartInNovosibirskTime() {
        val previousZone = TimeZone.getDefault()
        val campusZone = ZoneId.of("Asia/Novosibirsk")
        val date = LocalDate.of(2026, 9, 28)
        try {
            TimeZone.setDefault(TimeZone.getTimeZone(campusZone.id))
            val at = LessonReminders.fireTime(date, lesson, 15)!!
            assertEquals(campusZone, at.zone)
            assertEquals(9, at.hour)
            assertEquals(35, at.minute)
            assertEquals(date, at.toLocalDate())
            assertNull(LessonReminders.fireTime(date, lesson.copy(start = "—"), 15))
        } finally {
            TimeZone.setDefault(previousZone)
        }
    }

    @Test fun reminderTextUsesRussianPluralsAndRoom() {
        assertEquals("Через 15 минут · 09:50 — 11:25 · ауд. а.210", LessonReminders.body(lesson, 15))
        assertEquals("Через 5 минут · 09:50 — 11:25", LessonReminders.body(lesson.copy(room = ""), 5))
        assertTrue(LessonReminders.body(lesson, 1).startsWith("Через 1 минуту"))
        assertTrue(LessonReminders.body(lesson, 3).startsWith("Через 3 минуты"))
        assertEquals(listOf(5, 10, 15, 30), LessonReminders.leadOptions)
    }

    @Test fun reminderSettingsSurviveStorageAndRejectUnknownLead() {
        val saved = UiSettings(reminders = true, reminderMinutes = 30).toJson()
        assertEquals(UiSettings(reminders = true, reminderMinutes = 30), UiSettings.from(saved))
        assertEquals(15, UiSettings.from(JSONObject().put("reminders", true).put("reminderMinutes", 7)).reminderMinutes)
        assertFalse(UiSettings.from(JSONObject()).reminders)
    }

    @Test fun journalCellCyclesLikeMiniApp() {
        val plus = JournalScheme.PLUS_MINUS
        assertEquals(listOf("present", "absent", "excused", ""), listOf("", "present", "absent", "excused").map(plus::next))
        assertEquals("absent", JournalScheme.N.next(""))
        assertEquals("", JournalScheme.CHECK.next("excused"))
        assertEquals("н", JournalScheme.N.symbol("absent"))
        assertEquals("у", JournalScheme.CHECK.symbol("excused"))
    }

    @Test fun rosterPreviewAndExportParse() {
        val preview = RosterPreview.from(JSONObject("""{"rows":[{"fullName":"Иванов Иван","subgroup":"1"},{"fullName":"Петрова Анна","subgroup":""}],
            "skipped":["???"],"subgroups":{"1":1}}"""))
        assertEquals(2, preview.rows.size)
        assertEquals("1", preview.rows[0].subgroup)
        assertEquals(listOf("???"), preview.skipped)
        assertEquals(mapOf("1" to 1), preview.subgroups)
        assertEquals(ExportResult("/api/mini/att/file/abc", "Посещаемость.xlsx"),
            ExportResult.from(JSONObject("""{"url":"/api/mini/att/file/abc","fileName":"Посещаемость.xlsx","sent":false}""")))
    }

    @Test fun attendanceTextHelpers() {
        assertEquals("10:05", AttText.time("2026-09-23T10:05"))
        assertEquals("23.09", AttText.shortDate("2026-09-23"))
        assertEquals("По геолокации · 42 м от корпуса", AttText.via("geo:42"))
        assertEquals("Отметился по коду", AttText.via("code"))
        assertEquals("", AttText.via(""))
    }

    @Test fun overviewKeepsTodayCodeClassesAndCounts() {
        val overview = AttOverview.from(JSONObject("""{"group":"ИП-514","isStarosta":true,"mode":"geo_code","radius":100,"radii":[50,75,100],
            "today":[{"subjectId":7,"discipline":"ООП","date":"2026-09-28","start":"09:50","mode":"code","open":true,"present":3,"total":20}],
            "counts":{"added":2,"updated":1,"removed":0}}"""))
        assertTrue(overview.isStarosta)
        assertTrue(overview.checkinMode.needsLocation && overview.checkinMode.needsCode)
        assertEquals(listOf(50, 75, 100), overview.radii)
        assertTrue(overview.today.single().checkinMode.needsCode)
        assertEquals(2, overview.counts["added"])
    }

    @Test fun exportFileDownloadsAsBytes() = runBlocking {
        val server = MockWebServer()
        try {
            val bytes = byteArrayOf(0x50, 0x4B, 0x03, 0x04, 0x00, 0xFF.toByte())
            server.enqueue(MockResponse().setBody(Buffer().write(bytes)))
            val transport = HttpTransport(server.url("/").toString())
            assertArrayEquals(bytes, transport.download("/api/mini/att/file/token"))
            assertEquals("/api/mini/att/file/token", server.takeRequest().path)
        } finally { server.shutdown() }
    }

    @Test fun faqSearchFindsByTagsAndWords() {
        assertEquals(FaqContent.items.size, FaqContent.search("  ").size)
        assertEquals("starosta", FaqContent.search("журнал").first().id)
        assertTrue(FaqContent.search("напоминания").any { it.id == "reminders" })
        assertTrue(FaqContent.search("такого слова нет").isEmpty())
    }
}
