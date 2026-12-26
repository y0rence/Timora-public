package com.timora.nativeapp.data

import org.json.JSONObject
import java.time.LocalDate
import java.time.format.DateTimeFormatter

/**
 * Режим «Расписание преподавателя» (Настройки → Расписание), 28.10.2026 — как в iOS (TeacherSchedule.swift).
 *
 * Включил — выбирает себя из преподавателей вуза, и главная, «Расписание», неделя, виджет и напоминания показывают
 * его пары (с группами, у которых они идут). Если он ещё и учится, добавляет свою группу: оба расписания
 * объединяются только для него, пары, где он студент, обведены красным, а пары его группы, которые он ведёт сам,
 * отмечены как его и не повторяются дважды.
 *
 * Остальное приложение работает как раньше: оценки, сессия, посещаемость и заметки старосты идут по учебной группе.
 * Объединённое расписание кэшируется под своим «источником» ([sourceKey]) — включение режима не смешивает его с
 * расписанием группы.
 */
data class TeacherMode(val enabled: Boolean = false, val name: String = "", val studentGroup: String = "") {
    /** Режим работает: включён и выбран преподаватель. */
    val isActive get() = enabled && name.isNotBlank()
    /** Ключ источника расписания вместо группы: «teacher:<ФИО>|<своя группа>». */
    val sourceKey get() = "$PREFIX${name.trim()}|${studentGroup.trim()}"

    fun toJson(): JSONObject = json("enabled" to enabled, "name" to name, "studentGroup" to studentGroup)

    companion object {
        const val PREFIX = "teacher:"
        const val STORE_KEY = "teacher.mode"
        /** Источник для виджета: он читает кэш расписания вне приложения. */
        const val SOURCE_KEY = "schedule.source"

        fun from(raw: String?): TeacherMode = runCatching {
            val j = JSONObject(raw ?: return TeacherMode())
            TeacherMode(j.optBoolean("enabled"), j.optString("name"), j.optString("studentGroup"))
        }.getOrDefault(TeacherMode())

        /** Обратно из ключа источника: (ФИО, своя группа) или null, если это обычная группа. */
        fun parse(source: String): Pair<String, String>? {
            if (!source.startsWith(PREFIX)) return null
            val body = source.removePrefix(PREFIX)
            val cut = body.lastIndexOf('|')
            return if (cut < 0) body to "" else body.substring(0, cut) to body.substring(cut + 1)
        }
    }
}

/** ФИО преподавателя в разных записях: «Иванов Иван Иванович», «Иванов И. И.», «ИВАНОВ И.И.», «доц. Иванов И.И.». */
object TeacherName {
    data class Parts(val surname: String, val initials: List<Char>)

    private fun words(raw: String) = raw.lowercase(russian).replace('ё', 'е').replace('.', ' ')
        .split(' ', ',', ' ', '\t').filter(String::isNotBlank)

    /** Фамилия и инициалы из записи, где фамилия первая. */
    fun parts(raw: String): Parts? {
        val list = words(raw)
        val surname = list.firstOrNull()?.takeIf { it.length >= 2 } ?: return null
        return Parts(surname, list.drop(1).take(2).mapNotNull { it.firstOrNull() })
    }

    /** Совпадает ли запись из расписания (может начинаться с должности) с ФИО преподавателя. */
    fun matches(scheduleName: String, teacher: String): Boolean {
        val wanted = parts(teacher) ?: return false
        val list = words(scheduleName)
        list.forEachIndexed { index, word ->
            if (word == wanted.surname) {
                val initials = list.drop(index + 1).take(2).mapNotNull { it.firstOrNull() }
                if (initials.zip(wanted.initials).all { (a, b) -> a == b }) return true
            }
        }
        return false
    }

    /** Ведёт ли этот преподаватель пару (с учётом подгрупп — у каждой может быть свой преподаватель). */
    fun teaches(lesson: Lesson, teacher: String) = lesson.teachers.any { matches(it, teacher) } ||
        lesson.subgroups.any { part -> part.teachers.any { matches(it, teacher) } }

    /** Поиск в списке преподавателей по введённому ФИО — полному, сокращённому или части фамилии. */
    fun search(query: String, teachers: List<Teacher>, limit: Int = 30): List<Teacher> {
        val text = query.trim().lowercase(russian).replace('ё', 'е')
        if (text.length < 2) return emptyList()
        val exact = teachers.filter { matches(it.name, query) || matches(query, it.name) }
        val partial = teachers.filter { it !in exact && it.name.lowercase(russian).replace('ё', 'е').contains(text) }
        return (exact + partial).take(limit)
    }
}

object TeacherSchedule {
    const val TEACHING = "teaching"
    const val STUDYING = "studying"
    private val dayKey = DateTimeFormatter.ofPattern("dd.MM")

    /** День из недели преподавателя (`/api/teacher-schedule` отдаёт дни с датой «дд.ММ»). */
    fun lessons(week: List<ScheduleDay>, date: LocalDate): List<Lesson> = week.firstOrNull { it.date == date.format(dayKey) }?.lessons.orEmpty()

    /**
     * Объединённый день: пары, которые он ведёт, и пары его группы. Пара группы, которую ведёт он сам, — его пара
     * (и не повторяется, если уже есть в расписании преподавателя); остальные пары группы — «как студент».
     */
    fun merge(teaching: List<Lesson>, studying: List<Lesson>, teacher: String, studentGroup: String = ""): List<Lesson> {
        val own = listOf(studentGroup).filter(String::isNotBlank)
        val result = teaching.map { it.copy(origin = TEACHING) }.toMutableList()
        for (lesson in studying) {
            val groups = lesson.groups.ifEmpty { own }
            if (TeacherName.teaches(lesson, teacher)) {
                val duplicate = result.any { it.start == lesson.start && it.name.equals(lesson.name, ignoreCase = true) }
                if (!duplicate) result += lesson.copy(origin = TEACHING, groups = groups)
            } else result += lesson.copy(origin = STUDYING, groups = groups)
        }
        return result.sortedWith(compareBy<Lesson> { minutes(it.start) ?: 0 }.thenBy { if (it.origin == TEACHING) 0 else 1 })
    }

    /** Пара «как студент» идёт одновременно с парой, которую он ведёт, — подсказка в карточке. */
    fun overlapsTeaching(lesson: Lesson, day: List<Lesson>): Boolean {
        if (lesson.origin != STUDYING) return false
        val start = minutes(lesson.start) ?: return false
        val end = minutes(lesson.end) ?: return false
        return day.any { other ->
            other.origin == TEACHING && (minutes(other.start) ?: return@any false) < end && start < (minutes(other.end) ?: return@any false)
        }
    }
}
