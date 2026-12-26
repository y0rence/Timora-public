package com.timora.nativeapp.data

import org.json.JSONArray
import org.json.JSONObject
import java.time.LocalDate
import java.time.LocalTime
import java.time.format.DateTimeFormatter
import java.util.Locale

internal fun JSONObject.text(key: String, fallback: String = "") = if (isNull(key)) fallback else optString(key, fallback)
internal fun JSONObject.objects(key: String): List<JSONObject> = optJSONArray(key)?.objects().orEmpty()
internal fun JSONArray.objects(): List<JSONObject> = (0 until length()).mapNotNull { optJSONObject(it) }
internal fun JSONObject.strings(key: String): List<String> = optJSONArray(key)?.let { a -> (0 until a.length()).map { a.optString(it) } }.orEmpty()
fun json(vararg values: Pair<String, Any?>): JSONObject = JSONObject().apply { values.forEach { (k, v) -> put(k, v ?: JSONObject.NULL) } }
fun <T> List<T>.jsonArray(convert: (T) -> Any = { it as Any }): JSONArray = JSONArray(map(convert))

val russian: Locale = Locale.forLanguageTag("ru-RU")
val apiDate: DateTimeFormatter = DateTimeFormatter.ofPattern("dd.MM.yyyy", russian)
private val genitiveMonths = listOf("января", "февраля", "марта", "апреля", "мая", "июня", "июля", "августа", "сентября", "октября", "ноября", "декабря")
/** «d MMMM» по-русски всегда в родительном падеже («17 сентября»). Данные локали в desugared
 *  java.time на части устройств отдают именительный («17 сентябрь»), поэтому месяц подставляем сами. */
/** Готовые форматтеры по языку и шаблону: разбор шаблона в ofPattern заметно дороже самого форматирования,
 *  а `ru()` зовётся из экранов на каждую карточку и день недели при каждой перерисовке. Ключей мало
 *  (шаблоны × 12 месяцев × языки), поэтому кэш без вытеснения. */
private val dateFormatters = java.util.concurrent.ConcurrentHashMap<String, DateTimeFormatter>()

fun LocalDate.ru(pattern: String): String {
    val language = com.timora.nativeapp.i18n.Tr.language
    if (language == com.timora.nativeapp.i18n.AppLanguage.RU) {
        val adapted = pattern.replace("MMMM", "'${genitiveMonths[monthValue - 1]}'")
        return format(dateFormatters.getOrPut("ru|$adapted") { DateTimeFormatter.ofPattern(adapted, russian) })
    }
    // Другие языки интерфейса: названия дней и месяцев берёт сам телефон; по-китайски число идёт перед «日», а не перед месяцем.
    val adapted = if (language != com.timora.nativeapp.i18n.AppLanguage.ZH) pattern
        else pattern.replace("EEEE, d MMMM", "M月d日 EEEE").replace("d MMMM", "M月d日").replace("d MMM", "M月d日")
    return format(dateFormatters.getOrPut("${language.name}|$adapted") { DateTimeFormatter.ofPattern(adapted, language.locale) })
}
fun parseRuDate(raw: String, today: LocalDate = LocalDate.now()): LocalDate? = runCatching {
    val parts = raw.trim().split('.')
    LocalDate.of(parts.getOrNull(2)?.toIntOrNull() ?: today.year, parts[1].toInt(), parts[0].toInt())
}.getOrNull()
fun plural(count: Int, one: String, few: String, many: String): String {
    val n = kotlin.math.abs(count.toLong())
    return when { n % 100 in 11..14 -> many; n % 10 == 1L -> one; n % 10 in 2..4 -> few; else -> many }
}
fun minutes(time: String): Int? = runCatching {
    val parts = time.split(':')
    require(parts.size == 2)
    LocalTime.of(parts[0].toInt(), parts[1].toInt()).let { it.hour * 60 + it.minute }
}.getOrNull()
fun countdown(time: String, now: LocalTime = LocalTime.now()): String? {
    val diff = (minutes(time) ?: return null) - now.hour * 60 - now.minute
    return when { diff <= 0 -> null; diff < 60 -> "через $diff мин"; diff % 60 == 0 -> "через ${diff / 60} ч"; else -> "через ${diff / 60} ч ${diff % 60} мин" }
}

data class Institution(val id: String, val name: String, val short: String, val features: List<String>, val logo: String = "", val city: String = "",
                       /** Часовой пояс вуза с сервера («Asia/Yekaterinburg»); пустой — по городу (TimoraZone). */ val tz: String = "") {
    companion object { fun from(j: JSONObject) = Institution(j.text("id"), j.text("name"), j.text("short"), j.strings("features"), j.text("logo"), j.text("city"), j.text("tz")) }
}
/**
 * Учебное заведение в списке выбора — порт iOS `AcademicInstitution`.
 * Подключённые приходят с сервера (`/api/institutions`); вшитый список нужен для заглушек
 * «Скоро» и для работы без сети.
 */
data class AcademicInstitution(
    val id: String, val title: String, val subtitle: String, val city: String, val isEnabled: Boolean,
    val features: List<String> = emptyList(), val logo: String = "",
) {
    val searchText get() = "$title $subtitle $city".lowercase(russian)
    private fun has(feature: String, fallback: Set<String>) = if (features.isEmpty()) id in fallback else feature in features
    val supportsEios get() = has("grades", setOf(SIBSUTIS))
    val supportsCertificates get() = has("certificates", setOf(SIBSUTIS))
    val supportsSchedule get() = has("schedule", SCHEDULE_READY)
    val supportsTeachers get() = has("teachers", setOf(SIBSUTIS))
    val comingSoonNote get() = if (supportsEios) "" else "Учёба, оценки и справки будут доступны скоро"

    companion object {
        const val SIBSUTIS = "sibsutis"
        val SCHEDULE_READY = setOf(SIBSUTIS, "nktt", "nstu", "nsuada", "kemsu", "kuzstu", "sgups", "nsuem")

        fun from(remote: Institution) = AcademicInstitution(remote.id, remote.short.ifBlank { remote.name }, remote.name,
            remote.city.ifBlank { all.firstOrNull { it.id == remote.id }?.city.orEmpty() },
            remote.features.isNotEmpty(), remote.features, remote.logo)

        /**
         * Подключённые с сервера — сверху, вшитые «Скоро» — ниже. Без сети — весь вшитый список.
         * (В iOS «Скоро» пропадали, как только приходил ответ сервера.)
         */
        fun merged(remote: List<Institution>): List<AcademicInstitution> {
            if (remote.isEmpty()) return all
            val live = remote.map(::from)
            val ids = live.map { it.id }.toSet()
            return live + all.filter { !it.isEnabled && it.id !in ids }
        }

        val all = listOf(
        AcademicInstitution("sibsutis", "СибГУТИ", "Сибирский государственный университет телекоммуникаций и информатики", "Новосибирск", true),
        AcademicInstitution("nstu", "НГТУ", "Новосибирский государственный технический университет", "Новосибирск", true),
        AcademicInstitution("nsuada", "НГУАДИ", "Новосибирский государственный университет архитектуры, дизайна и искусств", "Новосибирск", true),
        AcademicInstitution("sgups", "СГУПС", "Сибирский государственный университет путей сообщения", "Новосибирск", true),
        AcademicInstitution("nsuem", "НГУЭУ", "Новосибирский государственный университет экономики и управления", "Новосибирск", true),
        AcademicInstitution("ngau", "НГАУ", "Новосибирский государственный аграрный университет", "Новосибирск", false),
        AcademicInstitution("sibstrin", "НГАСУ (Сибстрин)", "Новосибирский государственный архитектурно-строительный университет", "Новосибирск", false),
        AcademicInstitution("ngmu", "НГМУ", "Новосибирский государственный медицинский университет", "Новосибирск", false),
        AcademicInstitution("novosibirsk-medical-college", "Новосибирский медицинский колледж", "Среднее профессиональное образование", "Новосибирск", false),
        AcademicInstitution("ntgt", "НТЖТ", "Новосибирский техникум железнодорожного транспорта", "Новосибирск", false),
        AcademicInstitution("nktt", "НКТТ", "Новосибирский колледж транспортных технологий им. Н.А. Лунина", "Новосибирск", true),
        AcademicInstitution("nkpiit", "НКПиИТ", "Новосибирский колледж печати и информационных технологий", "Новосибирск", false),
        AcademicInstitution("sibsutis-telecom-college", "Колледж телекоммуникаций и информатики СибГУТИ", "Программы СПО", "Новосибирск", false),
        AcademicInstitution("pokryshkin-technical-college", "Новосибирский технический колледж имени Покрышкина", "Техническое образование", "Новосибирск", false),
        AcademicInstitution("kemsu", "КемГУ", "Кемеровский государственный университет", "Кемерово", true),
        AcademicInstitution("kuzstu", "КузГТУ", "Кузбасский государственный технический университет имени Т. Ф. Горбачёва", "Кемерово", true),
        AcademicInstitution("kemgmu", "КемГМУ", "Кемеровский государственный медицинский университет", "Кемерово", false),
        AcademicInstitution("kuzbass-gau", "Кузбасский ГАУ", "Кузбасский государственный аграрный университет", "Кемерово", false),
        AcademicInstitution("kemgik", "КемГИК", "Кемеровский государственный институт культуры", "Кемерово", false),
        AcademicInstitution("kem-medical-college", "Кемеровский областной медицинский колледж", "Среднее профессиональное образование", "Кемерово", false),
        AcademicInstitution("kem-pedagogical-college", "Кемеровский педагогический колледж", "Педагогическое образование", "Кемерово", false),
        AcademicInstitution("kem-mining-technical-college", "Кемеровский горнотехнический техникум", "Горнотехническое образование", "Кемерово", false),
        AcademicInstitution("kem-technical-college", "Кемеровский технический техникум", "Техническое образование", "Кемерово", false),
        AcademicInstitution("kem-professional-technical-college", "Кемеровский профессионально-технический техникум", "Профессиональная подготовка", "Кемерово", false),
        AcademicInstitution("kem-utility-construction-college", "Кемеровский коммунально-строительный техникум", "Строительство и ЖКХ", "Кемерово", false),
        AcademicInstitution("kem-food-service-college", "Кемеровский колледж индустрии питания и сферы услуг", "Питание и сервис", "Кемерово", false),
        AcademicInstitution("kem-culture-arts-college", "Кемеровский областной колледж культуры и искусств", "Культура и искусство", "Кемерово", false),
        AcademicInstitution("kem-agrarian-college", "Кемеровский аграрный техникум", "Аграрное образование", "Кемерово", false),
        AcademicInstitution("kem-cooperative-college", "Кемеровский кооперативный техникум", "Кооперация и экономика", "Кемерово", false),
        AcademicInstitution("kem-building-operation-college", "Кемеровский техникум строительства и эксплуатации зданий и инженерных сооружений", "Строительство и эксплуатация", "Кемерово", false),
        AcademicInstitution("kem-industrial-tech-college", "Кемеровский техникум промышленных технологий", "Промышленные технологии", "Кемерово", false),
        AcademicInstitution("kem-it-college", "Кемеровский колледж технических и информационных технологий", "Техника и ИТ", "Кемерово", false),
        AcademicInstitution("kem-music-college", "Кемеровский музыкальный колледж", "Музыкальное образование", "Кемерово", false),
        AcademicInstitution("kem-art-college", "Кемеровский областной художественный колледж", "Художественное образование", "Кемерово", false),
        AcademicInstitution("kem-rgppu-branch-spo", "Кемеровский филиал РГППУ", "Программы СПО", "Кемерово", false),
        AcademicInstitution("kemgu-college", "Колледж при Кемеровском государственном университете", "Программы СПО", "Кемерово", false),
        AcademicInstitution("kuzgtu-college", "Колледж при Кузбасском государственном техническом университете", "Программы СПО", "Кемерово", false),
        AcademicInstitution("kemgmu-spo", "СПО Кемеровского государственного медицинского университета", "Медицинское СПО", "Кемерово", false),
        )
    }
}

data class StudyGroup(val id: String, val name: String, val institute: String = "", val course: Int? = null, val speciality: String = "") {
    val subtitle get() = listOf(institute, course?.let { "$it курс" }.orEmpty(), speciality).filter(String::isNotBlank).joinToString(" · ")
    companion object {
        fun from(j: JSONObject): StudyGroup {
            val name = j.text("name", j.text("id")).trim().uppercase(russian)
            // Курс с сервера главнее: прежде он вычислялся только из номера группы («6 − первая цифра»), а эта
            // формула верна лишь для одного учебного года — с сентября 2026 у всех групп СибГУТИ курс был на 1 меньше.
            val course = j.optInt("course").takeIf { it > 0 } ?: derivedCourse(name)
            return StudyGroup(j.text("id").ifBlank { name }, name, j.text("institute").trim(), course, j.text("speciality").trim())
        }

        /** Курс по номеру группы СибГУТИ: первая цифра — последняя цифра года поступления (ИП-514 — 2025-й). */
        fun derivedCourse(name: String, today: LocalDate = LocalDate.now()): Int? {
            val marker = name.firstOrNull { it.isDigit() }?.digitToInt() ?: return null
            val start = if (today.monthValue >= 9) today.year else today.year - 1   // учебный год начинается в сентябре
            return ((start % 10 - marker + 10) % 10 + 1).takeIf { it in 1..6 }
        }
    }
}
/** Подгруппа пары со своим преподавателем и аудиторией (у СибГУТИ ~500 таких слотов). */
data class LessonSubgroup(val subgroup: String, val teachers: List<String>, val room: String) {
    val teacherText get() = teachers.filter(String::isNotBlank).joinToString(", ")
    fun toJson() = json("subgroup" to subgroup, "teachers" to JSONArray(teachers), "room" to room)
    companion object { fun from(j: JSONObject) = LessonSubgroup(j.text("subgroup"), j.strings("teachers"), j.text("room")) }
}
/** Пара, добавленная старостой (сервер: group_lessons.py): id правила, кто добавил (starosta / deputy) и как часто бывает. */
data class LessonCustom(val id: Int, val by: String, val repeat: String) {
    fun toJson() = json("id" to id, "by" to by, "repeat" to repeat)
    /** Подпись одна и для старосты, и для заместителя. */
    val signed get() = "✏️ Добавил староста"
    companion object { fun from(j: JSONObject?) = j?.takeIf { it.has("id") }?.let { LessonCustom(it.optInt("id"), it.optString("by", "starosta"), it.optString("repeat", "once")) } }
}
data class Lesson(val start: String, val end: String, val name: String, val type: String = "", val teachers: List<String> = emptyList(), val room: String = "",
                  val subgroups: List<LessonSubgroup> = emptyList(), val custom: LessonCustom? = null,
                  /** Режим преподавателя (data/TeacherMode.kt): «teaching» — он ведёт, «studying» — он студент; группы пары. */
                  val origin: String = "", val groups: List<String> = emptyList()) {
    val signature get() = "$start|$end|$name|$room|${teachers.sorted().joinToString(",")}"
    /** Тип без аудитории: у пары с подгруппами аудитории показываются по подгруппам. */
    val typeText get() = if (subgroups.isNotEmpty()) type.trim() else detailText
    val teacherText get() = teachers.filter(String::isNotBlank).joinToString(", ")
    val detailText get() = listOf(type.trim(), room.trim().takeIf(String::isNotBlank)?.let { "ауд. $it" }.orEmpty()).filter(String::isNotBlank).joinToString(" · ")
    fun isNow(now: LocalTime = LocalTime.now()): Boolean { val m = now.hour * 60 + now.minute; return (minutes(start) ?: Int.MAX_VALUE) <= m && m < (minutes(end) ?: -1) }
    fun isFinished(now: LocalTime = LocalTime.now()) = (minutes(end) ?: -1) <= now.hour * 60 + now.minute
    fun minutesLeft(now: LocalTime = LocalTime.now()) = (minutes(end) ?: 0) - (now.hour * 60 + now.minute)
    fun toJson() = json("start" to start, "end" to end, "name" to name, "type" to type, "teachers" to JSONArray(teachers), "room" to room,
        "subgroups" to subgroups.jsonArray(LessonSubgroup::toJson), "custom" to custom?.toJson(),
        "origin" to origin, "groups" to JSONArray(groups))
    companion object { fun from(j: JSONObject) = Lesson(j.text("start"), j.text("end"), j.text("name"), j.text("type"), j.strings("teachers"), j.text("room"),
        j.objects("subgroups").map(LessonSubgroup::from), LessonCustom.from(j.optJSONObject("custom")), j.text("origin"), j.strings("groups")) }
}
data class ScheduleDay(val title: String, val date: String, val lessons: List<Lesson>) {
    companion object { fun from(j: JSONObject) = ScheduleDay(j.text("title"), j.text("date"), j.objects("lessons").map(Lesson::from)) }
}
data class Teacher(val name: String, val subjects: List<String> = emptyList(), val email: String = "") {
    companion object { fun from(j: JSONObject) = Teacher(j.text("name"), j.strings("subjects"), j.text("email")) }
}
data class Exam(val discipline: String, val date: String, val time: String = "", val teacher: String = "", val room: String = "", val status: String = "upcoming", val kind: String = "exam") {
    val kindTitle get() = when (kind.lowercase(russian)) {
        "preexam" -> "Предэкзаменационная консультация"; "credit", "zachet", "зачет", "зачёт" -> "Зачёт"; "lab" -> "Лабораторная"
        "retake", "пересдача" -> "Пересдача"; "consultation", "консультация" -> "Консультация"; else -> "Экзамен"
    }
    val parsedDate get() = parseRuDate(date)
    fun daysRemaining(today: LocalDate = LocalDate.now()) = parseRuDate(date, today)?.toEpochDay()?.minus(today.toEpochDay())?.toInt()
    val daysRemainingText get() = daysRemaining()?.let { when { it < 0 -> null; it == 0 -> "сегодня"; it == 1 -> "завтра"; else -> "через $it ${plural(it, "день", "дня", "дней")}" } }
    fun toJson() = json("discipline" to discipline, "date" to date, "time" to time, "teacher" to teacher, "room" to room, "status" to status, "kind" to kind)
    companion object { fun from(j: JSONObject) = Exam(j.text("discipline"), j.text("date"), j.text("time"), j.text("teacher"), j.text("room"), j.text("status", "upcoming"), j.text("kind", "exam")) }
}
/** Частная таблица успеваемости (Google-таблица преподавателя): ФИО как в таблице и ссылка. */
data class PrivateSheet(val id: String, val fullName: String, val url: String, val title: String = "", val status: String = "loading",
                        val error: String = "", val lastSync: Long = 0, val count: Int = 0) {
    fun toJson() = json("id" to id, "fullName" to fullName, "url" to url, "title" to title, "status" to status, "error" to error,
        "lastSync" to lastSync, "count" to count)
    companion object {
        fun from(j: JSONObject) = PrivateSheet(j.text("id"), j.text("fullName"), j.text("url"), j.text("title"), j.text("status", "loaded"),
            j.text("error"), j.optLong("lastSync"), j.optInt("count"))
        private val sheetId = Regex("docs\\.google\\.com/spreadsheets/d/([A-Za-z0-9_-]{10,})")
        private val gid = Regex("[#?&]gid=(\\d+)")
        /** «id|gid» Google-таблицы или null, если это не ссылка на таблицу. */
        fun key(url: String): String? = sheetId.find(url)?.groupValues?.get(1)?.let { it + "|" + (gid.find(url)?.groupValues?.get(1) ?: "") }
        private val spaces = Regex("\\s+")
        fun normalizedName(name: String) = name.lowercase(russian).replace('ё', 'е').split(spaces).filter(String::isNotBlank).joinToString(" ")
    }
}

/** Пересдача из общей таблицы вуза (`/api/retakes`): дату и аудиторию кафедра назначает позже. */
data class Retake(val discipline: String, val teacher: String, val date: String, val room: String, val department: String, val semester: String,
                  val control: String = "", val note: String = "",
                  /** Сессия по листу таблицы вуза («Летняя сессия 2025/2026») и пометка «уже прошла» (запрос с history). */
                  val session: String = "", val past: Boolean = false,
                  /** Ключ для колокольчика (retakes.retake_key), день yyyy-mm-dd и время начала — для напоминаний. */
                  val key: String = "", val day: String = "", val time: String = "") {
    val id get() = listOf(discipline, control, teacher, date, department, semester, session).joinToString("|")
    val isScheduled get() = date.isNotBlank()
    val placeText get() = listOf(room, department).filter(String::isNotBlank).joinToString(" · ")
    companion object { fun from(j: JSONObject) = Retake(j.text("discipline"), j.text("teacher"), j.text("date"), j.text("room"),
        j.text("department"), j.text("semester"), j.text("control"), j.text("note"), j.text("session"), j.optBoolean("past"),
        j.text("key"), j.text("day"), j.text("time")) }
}
enum class GradeMark(val title: String, val shortTitle: String) {
    PASSED("Зачёт", "зач."), FAILED("Незачёт", "незач."), RETAKE("Пересдача", "пересд."), ABSENT("Неявка", "неявка");
    companion object {
        fun detect(raw: String): GradeMark? { val v = raw.trim().lowercase(russian); return when { "незач" in v -> FAILED; "пересд" in v -> RETAKE; "зач" in v -> PASSED; "неявк" in v || "н/я" in v -> ABSENT; else -> null } }
    }
}
enum class GradeScale(val maximum: Int) {
    SIBSUTIS(2), FIVE_POINT(5);
    /** Минимальная проходная оценка: СибГУТИ — 1 («0» — неудовлетворительно), пятибалльная — 3. */
    val passing get() = if (this == SIBSUTIS) 1.0 else 3.0
    companion object { fun detect(grades: List<Grade>) = if (grades.any { (it.rawNumber ?: 0.0) > 2 }) FIVE_POINT else SIBSUTIS }
}
data class Grade(val discipline: String, val controlType: String = "Контроль", val value: String = "", val points: String = "", val date: String = "", val teacher: String = "", val status: String = "posted", val sourceTitle: String = "", val isPrivate: Boolean = false) {
    val mark get() = GradeMark.detect(value)
    /**
     * Промежуточная отметка семестра — «Контрольная точка N», «Контрольный срок N» (КТ, КС), рубежный и текущий контроль.
     * Это не долг: ноль за контрольный срок значит «пока не сдано», а итоговая оценка по предмету его перекрывает.
     */
    val isCheckpoint get() = GradeRules.isCheckpointType(controlType)
    val needsRetake get() = mark == GradeMark.FAILED || mark == GradeMark.RETAKE
    /** Долг по этой записи: незачёт, пересдача, неявка или оценка ниже проходной («0» в СибГУТИ, «2» по пятибалльной). Раньше долгом считались только слова «незачёт» и «пересдача» — числовые нули и неявки пропадали. */
    fun isFailing(scale: GradeScale): Boolean {
        mark?.let { return it == GradeMark.FAILED || it == GradeMark.RETAKE || it == GradeMark.ABSENT }
        rawNumber?.let { return it < scale.passing }
        return value.trim().lowercase(russian).startsWith("неуд")
    }
    fun isPassing(scale: GradeScale) = value.isNotBlank() && !isFailing(scale)
    fun failureTitle(scale: GradeScale): String = mark?.title ?: value.trim().ifBlank { "Долг" }.let { if (rawNumber != null) "$it · неудовлетворительно" else it }
    val rawNumber get() = value.trim().replace(',', '.').toDoubleOrNull()?.takeIf { it in 0.0..5.0 }
    fun numericValue(scale: GradeScale): Double? {
        if (mark != null) return null
        rawNumber?.let { return it.takeIf { n -> n <= scale.maximum } }
        val v = value.trim().lowercase(russian)
        return when { v.startsWith("отл") -> if (scale == GradeScale.SIBSUTIS) 2.0 else 5.0; v.startsWith("хор") -> if (scale == GradeScale.SIBSUTIS) 1.0 else 4.0; v.startsWith("удов") -> if (scale == GradeScale.SIBSUTIS) 1.0 else 3.0; v.startsWith("неуд") -> if (scale == GradeScale.SIBSUTIS) 0.0 else 2.0; else -> null }
    }
    fun toJson() = json("discipline" to discipline, "controlType" to controlType, "value" to value, "points" to points, "date" to date, "teacher" to teacher, "status" to status, "sourceTitle" to sourceTitle, "isPrivate" to isPrivate)
    companion object { fun from(j: JSONObject) = Grade(j.text("discipline"), j.text("controlType", "Контроль"), j.text("value"), j.text("points"), j.text("date"), j.text("teacher"), j.text("status", "posted"), j.text("sourceTitle"), j.optBoolean("isPrivate")) }
}
data class SubjectSummary(val name: String, val grades: List<Grade>, val average: Double?, val debts: List<Grade> = GradeRules.debtsOf(grades, GradeScale.SIBSUTIS)) {
    val count get() = grades.size
    val averageText get() = average?.let { String.format(Locale.US, "%.1f", it) } ?: grades.firstNotNullOfOrNull { it.mark?.shortTitle } ?: "—"
    val hasDebt get() = debts.isNotEmpty()
}
/** Итог по оценкам: шкала, средний балл, долги и предметы. */
data class GradesSummary(val scale: GradeScale, val average: Double?, val subjects: List<SubjectSummary>, val debts: List<Grade>, val count: Int)

/**
 * Правила СибГУТИ, как в iOS: шкала 0–2 (средний не выше 2); если у предмета есть итоговая
 * оценка, контрольные точки в средний не входят, иначе считаются точки. Фильтр — по «Периоду
 * контроля» из зачётки (`sourceTitle`): учебный год или семестр.
 */
object GradeRules {
    private val yearPattern = Regex("20\\d{2}([-/]20\\d{2})?")
    fun scale(institution: String, grades: List<Grade>) = when (institution) {
        AcademicInstitution.SIBSUTIS -> GradeScale.SIBSUTIS
        "ngmu" -> GradeScale.FIVE_POINT
        else -> GradeScale.detect(grades)
    }
    fun summarize(all: List<Grade>, scale: GradeScale): GradesSummary {
        val overall = mutableListOf<Double>()
        val subjects = all.groupBy(Grade::discipline).map { (discipline, grades) ->
            val finals = grades.filterNot(Grade::isCheckpoint)
            val values = (finals.ifEmpty { grades }).mapNotNull { it.numericValue(scale) }
            overall += values
            SubjectSummary(discipline.ifBlank { "Без названия" }, grades.sortedByDescending { it.date },
                values.takeIf { it.isNotEmpty() }?.average(), debtsOf(grades.sortedByDescending { it.date }, scale))
        }.sortedBy { it.name.lowercase(russian) }
        return GradesSummary(scale, overall.takeIf { it.isNotEmpty() }?.average(), subjects, subjects.flatMap { it.debts }, all.size)
    }
    /**
     * Долги по предмету: итоговый контроль (не «контрольная точка») без проходной отметки. Если за тот же период и вид контроля
     * есть зачёт или оценка выше порога — пересдали, долга нет. Контрольные точки с нулём долгом не считаются: сессия ещё впереди.
     */
    // Без \b: в Java он знает только латиницу и на «кс» не срабатывает.
    private val checkpointShort = Regex("^(кт|кс)\\s*\\d*$|(^|\\s)(кт|кс)\\s*\\d+")
    /** Вид контроля — промежуточный (см. [Grade.isCheckpoint]). Та же проверка — в iOS и мини-аппе. */
    fun isCheckpointType(controlType: String): Boolean {
        val text = controlType.lowercase(russian).replace('ё', 'е').trim()
        return ("контрольн" in text && ("точ" in text || "срок" in text)) || "рубежн" in text || "текущ" in text ||
            checkpointShort.containsMatchIn(text)
    }
    fun debtsOf(grades: List<Grade>, scale: GradeScale): List<Grade> =
        grades.filterNot(Grade::isCheckpoint).groupBy { it.sourceTitle.trim() + "|" + it.controlType.trim().lowercase(russian) }.values
            .flatMap { group -> if (group.any { it.isPassing(scale) }) emptyList() else group.filter { it.isFailing(scale) }.take(1) }
    fun academicYear(period: String): String? = yearPattern.find(period)?.value?.replace('-', '/')
    /** Сначала новые учебные годы, внутри года — старший семестр первым. */
    fun periods(grades: List<Grade>): List<String> = grades.map(Grade::sourceTitle).filter { it.isNotBlank() && it != "ЭИОС" }.distinct()
        .sortedWith(compareByDescending<String> { academicYear(it).orEmpty() }.thenByDescending { it })
    fun years(periods: List<String>): List<String> = periods.mapNotNull(::academicYear).distinct().sortedDescending()
    /** Предметы «в этом семестре» — из самого свежего периода контроля зачётки (как в iOS). */
    fun currentSubjects(grades: List<Grade>, scale: GradeScale): List<SubjectSummary> {
        val latest = periods(grades).firstOrNull() ?: return summarize(grades, scale).subjects
        return summarize(grades.filter { it.sourceTitle == latest }, scale).subjects
    }
    fun filter(grades: List<Grade>, period: String?, year: String?): List<Grade> = when {
        period != null -> grades.filter { it.sourceTitle == period }
        year != null -> grades.filter { academicYear(it.sourceTitle) == year }
        else -> grades
    }
}

/** Google и Яндекс ID — веб-вход через сервер Timora (social_auth.py), как в iOS. */
enum class AuthProvider(val title: String) { EIOS("ЭИОС"), TELEGRAM("Telegram"), VK("ВКонтакте"), GOOGLE("Google"), YANDEX("Яндекс ID"), EMAIL("Почта");
    val isWeb get() = this == GOOGLE || this == YANDEX
    /** Имя провайдера в API сервера: /api/oauth/start {provider}. */
    val apiName get() = name.lowercase(russian)
}
data class Account(val firstName: String = "", val lastName: String = "", val email: String = "", val avatarPath: String = "", val provider: AuthProvider = AuthProvider.EIOS) {
    val fullName get() = listOf(firstName, lastName).filter(String::isNotBlank).joinToString(" ").ifBlank { "Студент" }
    fun toJson() = json("firstName" to firstName, "lastName" to lastName, "email" to email, "avatarPath" to avatarPath, "provider" to provider.name)
    companion object { fun from(j: JSONObject) = Account(j.text("firstName"), j.text("lastName"), j.text("email"), j.text("avatarPath"), AuthProvider.entries.firstOrNull { it.name.equals(j.text("provider"), true) } ?: AuthProvider.EIOS) }
}
data class SocialLink(val code: String, val botUrl: String, val groupUrl: String, val expiresIn: Int) {
    companion object { fun from(j: JSONObject) = SocialLink(j.text("code"), j.text("deepLink", j.text("miniAppUrl", j.text("botUrl"))), j.text("channelUrl", j.text("groupUrl")), j.optInt("expiresIn", 900)) }
}
data class SocialStatus(val state: String, val linked: Boolean, val subscribed: Boolean, val name: String, val groupUrl: String, val detail: String = "") {
    companion object { fun from(j: JSONObject) = SocialStatus(j.text("state"), j.optBoolean("linked"), j.optBoolean("subscribed"), j.text("username", j.text("name")), j.text("channelUrl", j.text("groupUrl")), j.text("detail")) }
}

/** Куда вести привязку: Telegram или ВКонтакте. Подписи — из iOS `SocialNetwork`. */
val AuthProvider.subscriptionTarget get() = if (this == AuthProvider.VK) "сообщество Timora" else "канал Timora"
val AuthProvider.botTitle get() = if (this == AuthProvider.VK) "Написать сообществу" else "Открыть бота"
val AuthProvider.fallbackChannelUrl get() = if (this == AuthProvider.VK) "https://vk.com" else "https://t.me/TimoraTable"

/** Состояние привязки соцсети — как `SocialLinkState` в iOS. */
sealed class SocialState(val title: String) {
    data object NotLinked : SocialState("Не подключён")
    data class AwaitingConfirmation(val code: String, val deepLink: String) : SocialState("Ждёт подтверждения")
    data class AwaitingSubscription(val username: String) : SocialState("Нужна подписка")
    data class Linked(val username: String) : SocialState(if (username.isBlank()) "Подключён" else "@$username")
    data class Unavailable(val reason: String) : SocialState("Недоступно")
    val isLinked get() = this is Linked

    companion object {
        /** Разбор ответа `/status`. «pending» без выданного кода — ещё не начатая привязка. */
        fun from(status: SocialStatus, provider: AuthProvider, lastLink: SocialLink?): SocialState = when (status.state) {
            "linked" -> Linked(status.name)
            "awaitingSubscription" -> AwaitingSubscription(status.name)
            "pending" -> lastLink?.let { AwaitingConfirmation(it.code, it.botUrl) } ?: NotLinked
            "unverifiable" -> Unavailable(status.detail.ifBlank { "Не удалось проверить подписку на ${provider.subscriptionTarget}" })
            "unavailable" -> Unavailable("Привязка ${provider.title} ещё не включена на сервере")
            else -> if (status.linked) Linked(status.name) else NotLinked
        }
    }
}
data class CertificateType(val id: String, val title: String) { companion object { fun from(j: JSONObject) = CertificateType(j.text("id"), j.text("title")) } }
/** Этап заявки считает сервер (`certificate_stage`) по тексту статуса ЭИОС. */
/** Статусы, как просил владелец (29.09): подана → принята в обработку → готова; выданная — все три шага. */
enum class CertificateStage(val code: String, val title: String, val step: Int) {
    SUBMITTED("submitted", "Подана", 1), PROCESSING("processing", "Принята в обработку", 2),
    READY("ready", "Готова", 3), ISSUED("issued", "Выдана", 3), REJECTED("rejected", "Отклонена", 0);
    val badge get() = title.uppercase(russian)
    /** Что происходит на этапе — как в iOS. */
    val detail get() = when (this) {
        SUBMITTED -> "Заявка ушла в ЭИОС — скоро её примут в обработку"; PROCESSING -> "Справку оформляют и подписывают"
        READY -> "Справка готова — можно забирать, возьмите студенческий"; ISSUED -> "Справку уже забрали"
        REJECTED -> "Причину уточните в дирекции института или закажите заново"
    }
    companion object {
        fun from(code: String) = entries.firstOrNull { it.code == code } ?: SUBMITTED
        val steps = listOf(SUBMITTED, PROCESSING, READY)
        /** Этапы на экране справки: выданная проходит те же три шага, отклонённая — два. */
        fun timeline(stage: CertificateStage) = when (stage) {
            REJECTED -> listOf(SUBMITTED, REJECTED); ISSUED -> listOf(SUBMITTED, PROCESSING, ISSUED); else -> steps
        }
        /** Если сервер не прислал этап — угадываем по тексту статуса ЭИОС, как iOS. */
        fun guess(status: String): CertificateStage {
            val v = status.lowercase(russian).replace('ё', 'е')
            return when {
                listOf("отклон", "отказ", "отмен").any(v::contains) -> REJECTED
                listOf("выдан", "получен", "вручен").any(v::contains) -> ISSUED
                ("готов" in v && "подготов" !in v) || "подписан" in v -> READY
                listOf("обработ", "работе", "рассмотр", "подготов", "подпис").any(v::contains) -> PROCESSING
                else -> SUBMITTED
            }
        }
    }
}
/** Пояснение к виду справки — чтобы было понятно, какую выбрать. */
object CertificateHints {
    fun hint(title: String): String {
        val t = title.lowercase(russian)
        return when {
            "требован" in t -> "Что вы студент — для работы, общежития, военкомата"
            "сесси" in t -> "Оценки за сессию"
            "пенсион" in t -> "Для пенсии по потере кормильца"
            "соцзащит" in t -> "Для пособий и льгот"
            "приказ" in t -> "Зачисление, переводы, отчисление"
            else -> "Электронная заявка в ЭИОС"
        }
    }
}
data class CertificateRequest(val id: String, val text: String, val status: String, val created: String, val amount: String = "", val updated: String = "", val stageCode: String = "submitted") {
    val stage get() = CertificateStage.entries.firstOrNull { it.code == stageCode } ?: CertificateStage.guess(status)
    companion object { fun from(j: JSONObject) = CertificateRequest(j.text("id").ifBlank { j.opt("id")?.toString().orEmpty() }, j.text("text"), j.text("status"), j.text("created"),
        j.opt("amount")?.takeIf { it != JSONObject.NULL }?.toString().orEmpty(), j.text("updated"), j.text("stage", "submitted")) }
}

enum class PreloadRange(val title: String, val subtitle: String, val days: Int) {
    DAY("На день", "Минимум трафика, дни догружаются при листании", 0), WEEK("На неделю", "Текущая, прошлая и следующая неделя", 7), MONTH("2 месяца", "Два месяца назад и вперёд", 62)
}
/**
 * Настройки как в iOS. Пароль ЭИОС на сервере по умолчанию выключен: политика обещает хранить
 * его там только с явного согласия (переключатель в настройках).
 */
data class UiSettings(
    val glass: Boolean = false, val preload: PreloadRange = PreloadRange.WEEK, val widgetEnabled: Boolean = false,
    val windows: Boolean = true, val windowsOnHome: Boolean = true, val countdown: Boolean = true,
    val lessonNotes: Boolean = true, val groupNotes: Boolean = true, val passwordOnServer: Boolean = false,
    /** Напоминания о парах: включены ли и за сколько минут (5, 10, 15, 30 — как в iOS). */
    val reminders: Boolean = false, val reminderMinutes: Int = 15,
    /** «Подсветка замен»: пары, изменившиеся с прошлой загрузки, помечаются «ЗАМЕНА» (как в iOS). */
    val highlightChanges: Boolean = true,
    /** Оформление: system — как в телефоне, light / dark — всегда светлая или тёмная. */
    val theme: String = "system",
    /** «Изменения в расписании»: фоновая проверка и уведомление, если пару перенесли или заменили. */
    val scheduleChanges: Boolean = false,
    /** «Пары в Календаре»: расписание копируется в отдельный календарь Timora на телефоне. */
    val calendarSync: Boolean = false,
    /** Блокировка приложения: после минуты в фоне и при запуске нужен код, шаблон или отпечаток телефона. */
    val appLock: Boolean = false,
    /** Защита экрана: для вошедших в аккаунт скриншоты и превью в списке приложений скрыты (оценки, справки, журнал). */
    val screenProtection: Boolean = true,
    /** Бот в Telegram и ВК пишет, когда справка из ЭИОС готова (общая настройка аккаунта certNotify; включена по умолчанию). */
    val certNotify: Boolean = true,
    /** Свайп по расписанию: справа налево — следующий день, слева направо — предыдущий (на этом устройстве, не синхронизируется). */
    val swipeDays: Boolean = true,
    val holiday: String = "auto",
    val mindEnabled: Boolean = false,
    val mindTutor: Boolean = false,
) {
    fun toJson() = json("glass" to glass, "preload" to preload.name, "widget" to widgetEnabled, "windows" to windows,
        "windowsOnHome" to windowsOnHome, "countdown" to countdown, "lessonNotes" to lessonNotes, "groupNotes" to groupNotes,
        "passwordOnServer" to passwordOnServer, "reminders" to reminders, "reminderMinutes" to reminderMinutes,
        "highlightChanges" to highlightChanges, "theme" to theme, "scheduleChanges" to scheduleChanges, "calendarSync" to calendarSync,
        "appLock" to appLock, "screenProtection" to screenProtection, "certNotify" to certNotify, "swipeDays" to swipeDays, "holiday" to holiday,
        "mindEnabled" to mindEnabled, "mindTutor" to mindTutor)
    companion object {
        fun from(j: JSONObject) = UiSettings(j.optBoolean("glass"), PreloadRange.entries.firstOrNull { it.name == j.optString("preload") } ?: PreloadRange.WEEK,
            j.optBoolean("widget"), j.optBoolean("windows", true), j.optBoolean("windowsOnHome", true), j.optBoolean("countdown", true),
            j.optBoolean("lessonNotes", true), j.optBoolean("groupNotes", true), j.optBoolean("passwordOnServer", false),
            j.optBoolean("reminders", false), j.optInt("reminderMinutes", 15).takeIf { it in listOf(5, 10, 15, 30) } ?: 15,
            j.optBoolean("highlightChanges", true), j.optString("theme", "system").takeIf { it in listOf("system", "light", "dark") } ?: "system",
            j.optBoolean("scheduleChanges", false), j.optBoolean("calendarSync", false),
            j.optBoolean("appLock", false), j.optBoolean("screenProtection", true), j.optBoolean("certNotify", true),
            j.optBoolean("swipeDays", true), j.optString("holiday", "auto"),
            j.optBoolean("mindEnabled"), j.optBoolean("mindTutor"))
        /** Общие с iOS и мини-аппами настройки: ключ аккаунта → значение здесь. */
        val syncedKeys = listOf("windows", "lessonCountdown", "notes", "groupNotes", "highlightChanges", "certNotify")
    }
    fun synced(key: String): Boolean = when (key) {
        "windows" -> windows; "lessonCountdown" -> countdown; "notes" -> lessonNotes; "groupNotes" -> groupNotes
        "certNotify" -> certNotify
        else -> highlightChanges
    }
    fun withSynced(key: String, value: Boolean): UiSettings = when (key) {
        "windows" -> copy(windows = value, windowsOnHome = value && windowsOnHome); "lessonCountdown" -> copy(countdown = value)
        "notes" -> copy(lessonNotes = value); "groupNotes" -> copy(groupNotes = value); "highlightChanges" -> copy(highlightChanges = value)
        "certNotify" -> copy(certNotify = value)
        else -> this
    }
}

/** Окно — перерыв больше 50 минут между парами (как в iOS и мини-аппе); до 50 — просто длинная перемена. */
const val WINDOW_MIN_MINUTES = 50
data class ScheduleWindow(val start: String, val end: String, val minutes: Int) {
    val title get() = "Окно · ${durationText(minutes)}"
    companion object {
        fun after(lesson: Lesson, day: List<Lesson>): ScheduleWindow? {
            val index = day.indexOf(lesson).takeIf { it >= 0 && it < day.lastIndex } ?: return null
            val next = day[index + 1]
            val from = minutes(lesson.end) ?: return null
            val to = minutes(next.start) ?: return null
            return (to - from).takeIf { it > WINDOW_MIN_MINUTES }?.let { ScheduleWindow(lesson.end, next.start, it) }
        }
    }
}
fun durationText(total: Int): String {
    val h = total / 60; val m = total % 60
    return listOfNotNull(h.takeIf { it > 0 }?.let { "$it ч" }, m.takeIf { it > 0 }?.let { "$it мин" }).joinToString(" ").ifBlank { "0 мин" }
}
enum class PlaceType(val title: String, val marker: String) {
    building("Учебный корпус", "К"), dormitory("Общежитие", "О"), socialService("Социальная служба", "С"), militaryOffice("Военкомат", "В"), medicalCenter("Медпункт", "М"), deanOffice("Деканат", "Д"), library("Библиотека", "Б"), food("Где поесть", "Е"), pharmacy("Аптека", "А"), transport("Транспорт", "Т"), other("Другое", "•")
}
data class LatLon(val lat: Double, val lon: Double)
data class CampusPlace(val id: String, val name: String, val shortName: String, val type: PlaceType, val address: String, val location: LatLon?, val note: String,
                       val workingHours: String = "", val phone: String = "", val isDemo: Boolean = false) {
    val label get() = shortName.ifBlank { name }
    companion object { fun from(j: JSONObject) = CampusPlace(j.text("id"), j.text("name"), j.text("shortName"), PlaceType.entries.firstOrNull { it.name == j.text("type") } ?: PlaceType.other, j.text("address"), if (j.has("lat") && !j.isNull("lat") && j.has("lon") && !j.isNull("lon")) LatLon(j.getDouble("lat"), j.getDouble("lon")) else null, j.text("note"),
        j.text("workingHours"), j.text("phone"), j.optBoolean("isDemo")) }
}
data class PlacesResult(val items: List<CampusPlace>, val center: LatLon?)
data class RoutePlan(val geometry: List<LatLon>, val distanceMeters: Double, val durationSeconds: Double, val links: Map<String, String>, val engine: String = "osrm", val note: String = "") {
    companion object { fun from(j: JSONObject): RoutePlan {
        val geometry = j.optJSONArray("geometry")?.let { a -> (0 until a.length()).mapNotNull { a.optJSONArray(it)?.takeIf { c -> c.length() >= 2 }?.let { c -> LatLon(c.getDouble(0), c.getDouble(1)) } } }.orEmpty()
        val links = j.optJSONObject("links")?.let { l -> l.keys().asSequence().associateWith { l.text(it) } }.orEmpty()
        return RoutePlan(geometry, j.optDouble("distance", 0.0), j.optDouble("duration", 0.0), links, j.text("engine", "osrm"), j.text("note"))
    } }
}
