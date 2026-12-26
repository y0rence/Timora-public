package com.timora.nativeapp.data

import com.timora.nativeapp.state.TimoraUiState
import org.json.JSONObject
import org.junit.Assert.*
import org.junit.Test
import java.time.Instant
import java.time.LocalDate
import java.time.format.DateTimeFormatter

/** 30.09: несданные задания и тесты из курсов ЭИОС в «Ближайших дедлайнах» рядом с сессией. */
class CourseTasksTest {
    private val now = Instant.now()
    private fun inDays(days: Double) = now.epochSecond + (days * 86400).toLong()
    private fun examDate(days: Long) = LocalDate.now().plusDays(days).format(DateTimeFormatter.ofPattern("dd.MM.yyyy"))

    @Test fun serverAnswerIsParsedWithDefaults() {
        val task = CourseTask.from(JSONObject("""{"id":"assign:5","kind":"assign","title":"Реферат","course":"История",
            "due":1790000000,"status":"new","statusText":"Не отправлено","overdue":true,
            "url":"https://eios.sibsutis.ru/mod/assign/view.php?id=1005"}"""))
        assertEquals("История", task.course)
        assertEquals(1790000000L, task.due)
        assertEquals("https://eios.sibsutis.ru/mod/assign/view.php?id=1005", task.link)
        val bare = CourseTask.from(JSONObject("""{"id":"quiz:1","title":"Тест"}"""))
        assertEquals("assign", bare.kind)
        assertNull(bare.dueAt())
        assertEquals(bare, CourseTask.from(bare.toJson()))
    }

    @Test fun onlyEiosLinksAreOpened() {
        assertNull(CourseTask("a", "assign", "x", url = "https://evil.example/mod/assign/view.php?id=1").link)
        assertNull(CourseTask("b", "assign", "x", url = "http://eios.sibsutis.ru/mod/assign/view.php?id=1").link)
    }

    @Test fun dueTextsAndStatus() {
        val overdue = CourseTask("1", "assign", "a", due = inDays(-0.05))
        assertTrue(overdue.isOverdue(now))
        assertEquals("просрочено", overdue.daysRemainingText(now))
        val quiz = CourseTask("2", "quiz", "b", due = inDays(3.0), statusText = "Тест не пройден")
        assertEquals("Тест", quiz.kindTitle)
        assertEquals("Тест не пройден", quiz.statusLine(now))
        assertTrue(quiz.daysRemainingText(now)!!.startsWith("через "))
        val later = CourseTask("3", "assign", "c", opens = inDays(4.0))
        assertTrue(later.statusLine(now).startsWith("Не сдано · откроется "))
    }

    @Test fun deadlinesMergeSessionAndTasksByTime() {
        val state = TimoraUiState(institution = "sibsutis", eiosLinked = true,
            exams = listOf(Exam("Математика", examDate(4), "09:00"), Exam("Физика", examDate(-3), "09:00")),
            courseTasks = listOf(
                CourseTask("assign:1", "assign", "Лабораторная", "ООП", due = inDays(2.0)),
                CourseTask("assign:2", "assign", "Просроченный реферат", due = inDays(-1.0)),
                CourseTask("assign:3", "assign", "Без срока")))
        // Прошедший экзамен и работа без срока сюда не входят; просроченная работа — первой.
        assertEquals(listOf("Просроченный реферат", "Лабораторная", "Математика"), state.deadlines.map { it.title })
        assertEquals("Лабораторная", state.nextDeadline?.title)
        assertTrue(state.nextDeadline!!.detail.startsWith("Задание · до "))
        assertTrue(state.nextDeadline!!.detail.endsWith("· ООП"))
        assertEquals(1, state.upcomingExams.size)          // счётчик сессии не смешивается с работами ЭИОС
        assertEquals("Математика", state.copy(courseTasks = emptyList()).nextDeadline?.title)
        assertTrue(state.courseTasksAvailable)
        assertFalse(state.copy(institution = "nstu").courseTasksAvailable)
    }
}
