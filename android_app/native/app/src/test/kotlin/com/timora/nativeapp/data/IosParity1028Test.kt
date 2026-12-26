package com.timora.nativeapp.data

import org.json.JSONObject
import org.junit.Assert.*
import org.junit.Test
import java.time.LocalDate
import java.time.LocalTime

/** 28.10.2026 — функции iOS в Android: друзья, расписание преподавателя, колокольчик пересдач. */
class IosParity1028Test {
    private fun lesson(start: String, end: String, name: String, teacher: String = "", groups: List<String> = emptyList()) =
        Lesson(start, end, name, "Лекция", listOfNotNull(teacher.takeIf(String::isNotBlank)), "1", groups = groups)

    @Test fun friendStatusFollowsTheDay() {
        val day = listOf(lesson("10:15", "11:50", "Физика"), lesson("08:30", "10:05", "Матанализ"))
        assertEquals(FriendStatus.Next(day[1]), FriendStatus.of(day, LocalTime.of(7, 50)))
        assertEquals(FriendStatus.InLesson(day[1]), FriendStatus.of(day, LocalTime.of(9, 0)))
        assertEquals(FriendStatus.Next(day[0]), FriendStatus.of(day, LocalTime.of(10, 10)))
        assertEquals(FriendStatus.Finished, FriendStatus.of(day, LocalTime.of(12, 0)))
        assertEquals(FriendStatus.Resting, FriendStatus.of(emptyList(), LocalTime.of(12, 0)))
        assertTrue(FriendStatus.of(day, LocalTime.of(11, 0)).isBusy)
        assertEquals("Сегодня пар нет — отдыхает", FriendStatus.Resting.text)
    }

    @Test fun friendNameInitialsAndStorageRoundTrip() {
        val friend = Friend("man:1", null, "Аня", "Петрова", "sibsutis", "ИП-514")
        assertEquals("Аня Петрова", friend.name)
        assertEquals("АП", friend.initials)
        assertTrue(friend.isManual)
        assertEquals(friend, Friend.from(friend.toJson()))
        val byId = Friend("acc:7", 7, "Иван", "", "nstu", "ПМ-51", 2)
        assertEquals(byId, Friend.from(byId.toJson()))
    }

    @Test fun teacherNameToleratesAbbreviationsAndTitles() {
        assertTrue(TeacherName.matches("Иванов И.И.", "Иванов Иван Иванович"))
        assertTrue(TeacherName.matches("доц. Иванов И. И.", "Иванов Иван"))
        assertTrue(TeacherName.matches("ИВАНОВ ИВАН ИВАНОВИЧ", "иванов и."))
        assertFalse(TeacherName.matches("Иванов П.И.", "Иванов Иван Иванович"))
        assertFalse(TeacherName.matches("Петров И.И.", "Иванов Иван Иванович"))
        val teachers = listOf(Teacher("Иванов Иван Иванович"), Teacher("Иванова Анна Петровна"), Teacher("Петров Пётр"))
        assertEquals("Иванов Иван Иванович", TeacherName.search("Иванов И. И.", teachers).first().name)
        assertEquals(2, TeacherName.search("иванов", teachers).size)
        assertTrue(TeacherName.search("и", teachers).isEmpty())
    }

    @Test fun mergedDayMarksStudentLessonsAndDoesNotDuplicateOwnTeaching() {
        val teaching = listOf(lesson("10:15", "11:50", "Сети", groups = listOf("ИП-415")))
        val studying = listOf(lesson("08:30", "10:05", "Матанализ", "Сидоров С.С."),
            lesson("10:15", "11:50", "Сети", "Иванов И.И."), lesson("12:00", "13:35", "ООП", "Иванов И.И."))
        val day = TeacherSchedule.merge(teaching, studying, "Иванов Иван Иванович", "ИП-514")
        assertEquals(listOf("Матанализ", "Сети", "ООП"), day.map(Lesson::name))
        assertEquals(listOf(TeacherSchedule.STUDYING, TeacherSchedule.TEACHING, TeacherSchedule.TEACHING), day.map(Lesson::origin))
        assertEquals(listOf("ИП-514"), day[0].groups)
        assertFalse(TeacherSchedule.overlapsTeaching(day[0], day))
        val week = listOf(ScheduleDay("Среда", "28.10", teaching))
        assertEquals(teaching, TeacherSchedule.lessons(week, LocalDate.of(2026, 10, 28)))
    }

    @Test fun teacherModeSourceKeyRoundTripsAndLessonKeepsOrigin() {
        val mode = TeacherMode(true, "Иванов Иван Иванович", "ИП-514")
        assertTrue(mode.isActive)
        assertEquals("Иванов Иван Иванович" to "ИП-514", TeacherMode.parse(mode.sourceKey))
        assertNull(TeacherMode.parse("ИП-514"))
        assertFalse(TeacherMode(true, " ").isActive)
        assertEquals(mode, TeacherMode.from(mode.toJson().toString()))
        val marked = lesson("08:30", "10:05", "Матанализ").copy(origin = TeacherSchedule.STUDYING, groups = listOf("ИП-514"))
        assertEquals(marked, Lesson.from(marked.toJson()))
    }

    @Test fun retakeCarriesKeyDayAndTimeForTheBell() {
        val retake = Retake.from(JSONObject("""{"discipline":"Физика","teacher":"","date":"29.10.2026","room":"1-648","department":"",
            "semester":"","key":"abc123","day":"2026-10-29","time":"17:25","session":"Летняя сессия 2025/2026"}"""))
        assertEquals("abc123", retake.key)
        assertEquals("2026-10-29", retake.day)
        assertEquals("17:25", retake.time)
    }
}
