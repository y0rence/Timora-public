package com.timora.nativeapp.data

import org.json.JSONObject
import java.net.URI
import java.time.Instant
import java.time.LocalDateTime
import java.time.ZoneId
import java.time.format.DateTimeFormatter

/**
 * Несданное задание или тест из курсов ЭИОС (eios.sibsutis.ru, Moodle) — как `CourseTask` в iOS. Сервер
 * обходит все курсы студента (`/api/eios/deadlines`): задание без отправленного ответа и оценки, тест без
 * завершённой попытки. `due` — срок в unix-секундах (у теста — когда закроется), 0 — срока нет.
 */
data class CourseTask(val id: String, val kind: String, val title: String, val course: String = "", val due: Long = 0,
                      val opens: Long = 0, val status: String = "", val statusText: String = "", val url: String = "") {
    val isQuiz get() = kind == "quiz"
    val kindTitle get() = if (isQuiz) "Тест" else "Задание"
    fun dueAt(zone: ZoneId = ZoneId.systemDefault()): LocalDateTime? =
        if (due > 0) LocalDateTime.ofInstant(Instant.ofEpochSecond(due), zone) else null
    fun isOverdue(now: Instant = Instant.now()) = due > 0 && due < now.epochSecond
    val dateText get() = dueAt()?.format(DATE).orEmpty()
    val timeText get() = dueAt()?.format(TIME).orEmpty()

    fun daysRemainingText(now: Instant = Instant.now(), zone: ZoneId = ZoneId.systemDefault()): String? {
        val at = dueAt(zone) ?: return null
        if (isOverdue(now)) return "просрочено"
        val days = (at.toLocalDate().toEpochDay() - now.atZone(zone).toLocalDate().toEpochDay()).toInt()
        return when (days) { 0 -> "сегодня"; 1 -> "завтра"; else -> "через $days ${plural(days, "день", "дня", "дней")}" }
    }

    /** «Не отправлено · откроется 5 октября» — состояние работы в ЭИОС. */
    fun statusLine(now: Instant = Instant.now()): String {
        val parts = mutableListOf(statusText.ifBlank { "Не сдано" })
        if (opens > now.epochSecond) {
            parts += "откроется " + LocalDateTime.ofInstant(Instant.ofEpochSecond(opens), ZoneId.systemDefault()).toLocalDate().ru("d MMMM")
        }
        return parts.joinToString(" · ")
    }

    /** Страница работы на eios.sibsutis.ru; другие адреса не открываем. */
    val link: String? get() = runCatching { URI(url) }.getOrNull()
        ?.takeIf { it.scheme == "https" && it.host == "eios.sibsutis.ru" }?.let { url }

    fun toJson() = json("id" to id, "kind" to kind, "title" to title, "course" to course, "due" to due, "opens" to opens,
        "status" to status, "statusText" to statusText, "url" to url)

    companion object {
        private val DATE = DateTimeFormatter.ofPattern("dd.MM.yyyy")
        private val TIME = DateTimeFormatter.ofPattern("HH:mm")
        fun from(j: JSONObject) = CourseTask(j.text("id"), j.text("kind", "assign"), j.text("title"), j.text("course"),
            j.optLong("due"), j.optLong("opens"), j.text("status"), j.text("statusText"), j.text("url"))
    }
}

/** Строка «Ближайших дедлайнов»: событие сессии или несданная работа из курсов ЭИОС. */
sealed interface DeadlineEntry {
    val key: String
    /** Момент для сортировки: у события сессии — день и время начала, у работы — срок сдачи. */
    val moment: LocalDateTime?
    val title: String
    /** Вторая строка карточки на главной. */
    val detail: String
    val daysText: String?
    val isOverdue: Boolean

    data class Session(val exam: Exam) : DeadlineEntry {
        override val key get() = "exam|${exam.discipline}|${exam.date}|${exam.time}|${exam.kind}"
        override val moment: LocalDateTime? get() {
            val day = exam.parsedDate ?: return null
            val time = Regex("^(\\d{1,2}):(\\d{2})").find(exam.time.trim())?.destructured
            return time?.let { (h, m) -> runCatching { day.atTime(h.toInt(), m.toInt()) }.getOrNull() } ?: day.atStartOfDay()
        }
        override val title get() = exam.discipline
        override val detail get() = "${exam.kindTitle} · ${exam.date}${if (exam.time.isBlank()) "" else " в ${exam.time}"}"
        override val daysText get() = exam.daysRemainingText
        override val isOverdue get() = false
    }

    data class Task(val task: CourseTask) : DeadlineEntry {
        override val key get() = "task|${task.id}"
        override val moment get() = task.dueAt()
        override val title get() = task.title
        override val detail get() = listOfNotNull(task.kindTitle, task.dueAt()?.let { "до ${task.dateText} ${task.timeText}" },
            task.course.takeIf(String::isNotBlank)).joinToString(" · ")
        override val daysText get() = task.daysRemainingText()
        override val isOverdue get() = task.isOverdue()
    }

    companion object {
        /** События сессии впереди и работы из ЭИОС со сроком — по времени; работы без срока — только в списке ЭИОС. */
        fun merge(exams: List<Exam>, tasks: List<CourseTask>): List<DeadlineEntry> =
            (exams.map(::Session) + tasks.filter { it.due > 0 }.map(::Task))
                .sortedWith(compareBy<DeadlineEntry, LocalDateTime?>(nullsLast()) { it.moment }.thenBy { it.title })
    }
}
