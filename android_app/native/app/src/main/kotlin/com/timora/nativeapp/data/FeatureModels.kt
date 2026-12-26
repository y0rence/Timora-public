package com.timora.nativeapp.data

import org.json.JSONObject

/** Поддержка Timora в Telegram (@timora_support) — одна ссылка на всё приложение, как в iOS. */
const val SUPPORT_URL = "https://t.me/timora_support"

// Модели функций, которые пришли из iOS 6.4: реклама, посещаемость, заметки к парам.
// Поля и значения по умолчанию — как в iOS (AttendanceModels.swift, Models.swift):
// сервер один на все платформы, ответы /api/app/* те же, что у мини-аппа.

private fun JSONObject.int(key: String, fallback: Int = 0) = if (isNull(key)) fallback else optInt(key, fallback)
private fun JSONObject.bool(key: String, fallback: Boolean = false) = if (isNull(key)) fallback else optBoolean(key, fallback)

// ── Реклама ─────────────────────────────────────────────────────────────────

/** Баннер: верхняя полоска 1200×200 (place = top) или карточка 1200×600 (place = main). */
/**
 * Реклама: `image` — светлая тема, `imageDark` — тёмная (с 29.09 бот просит обе; у старых баннеров её нет).
 * `institutions` — для каких вузов баннер (с 01.10 бот спрашивает); пусто — для всех.
 */
data class PromoBanner(val id: String, val image: String, val link: String, val place: String, val slot: Int = 0,
                       val imageDark: String = "", val institutions: List<String> = emptyList()) {
    val isTop get() = place == "top"
    /** Картинка под тему: тёмная, если она есть, иначе светлая. */
    fun imageFor(dark: Boolean) = if (dark && imageDark.isNotBlank()) imageDark else image
    /** Показывать ли баннер студенту этого вуза. */
    fun isShownFor(institution: String) = institutions.isEmpty() || institution in institutions
    fun toJson() = json("id" to id, "image" to image, "link" to link, "place" to place, "slot" to slot, "imageDark" to imageDark,
        "institutions" to institutions.jsonArray())
    companion object {
        fun from(j: JSONObject) = PromoBanner(j.text("id"), j.text("image"), j.text("link"), j.text("place", "main"), j.int("slot"),
            j.text("imageDark"), j.optJSONArray("institutions")?.let { a -> (0 until a.length()).map { a.optString(it) } }
                ?.filter(String::isNotBlank).orEmpty())
    }
}
/**
 * Технические работы (`/api/status` → `maintenance`): баннер над экранами. Сервер снимает его сам, как только
 * вуз снова отдаёт данные; скрытый студентом не возвращается, пока текст не изменится.
 */
data class MaintenanceNotice(val title: String, val message: String, val scheduleWorks: Boolean = true) {
    companion object {
        fun from(j: JSONObject?): MaintenanceNotice? = j?.let {
            MaintenanceNotice(it.text("title").ifBlank { "Технические работы" }, it.text("message"), it.optBoolean("scheduleWorks", true))
        }?.takeIf { it.message.isNotBlank() }
    }
}

data class AdsState(val adsOff: Boolean, val banners: List<PromoBanner>, val rotateSeconds: Int = 10) {
    companion object { fun from(j: JSONObject) = AdsState(j.bool("adsOff"), j.objects("banners").map(PromoBanner::from)
        .filter { it.id.isNotBlank() && it.image.isNotBlank() && it.link.startsWith("http") }.take(10), j.int("rotateSeconds", 10).coerceAtLeast(2)) }
}

// ── Посещаемость ────────────────────────────────────────────────────────────

enum class AttendanceBadge { NONE, BLUE, GOLD;
    companion object { fun from(raw: String) = when (raw) { "gold" -> GOLD; "blue" -> BLUE; else -> NONE } }
}

/** Роль студента и подтверждение (`/roles`). */
data class RolesState(
    val available: Boolean = false, val number: Int = 0, val enabled: Boolean = false, val consent: Boolean = false,
    val badge: AttendanceBadge = AttendanceBadge.NONE, val verified: Boolean = false, val role: String = "student",
    val request: String = "", val note: String = "", val lastName: String = "", val firstName: String = "",
    val middleName: String = "", val group: String = "", val blocked: Boolean = false, val approvers: Int = 0,
    val supportUrl: String = "",
    /** Вуз заявки и роли; у старост вне СибГУТИ (пары в расписании) — их вуз. Пусто — не подавал заявок. */
    val institution: String = "",
) {
    val fullName get() = listOf(lastName, firstName, middleName).filter(String::isNotBlank).joinToString(" ")
    val isLeader get() = verified && !blocked && (role == "starosta" || role == "deputy")
    val isActive get() = enabled && verified && !blocked
    val roleTitle get() = when (role) { "starosta" -> "Староста"; "deputy" -> "Заместитель старосты"; else -> "Студент" }
    /** Текст для поддержки: администратор находит заявку по ID. */
    val supportText get() = "Я староста группы $group, мой ID в Timora $number"
    companion object { fun from(j: JSONObject) = RolesState(j.bool("available"), j.int("number"), j.bool("enabled"), j.bool("consent"),
        AttendanceBadge.from(j.text("badge", "none")), j.bool("verified"), j.text("role", "student"), j.text("request"), j.text("note"),
        j.text("lastName"), j.text("firstName"), j.text("middleName"), j.text("group"), j.bool("blocked"), j.int("approvers"), j.text("supportUrl"),
        j.text("institution")) }
}
data class ApplyResponse(val state: RolesState, val joined: Boolean, val codeNote: String) {
    companion object { fun from(j: JSONObject) = ApplyResponse(RolesState.from(j), j.bool("joined"), j.text("codeNote")) }
}

enum class CheckinMode(val code: String, val title: String, val short: String, val hint: String) {
    TAP("tap", "Просто отметиться", "Кнопкой", "Кнопка «Отметиться» в карточке пары"),
    CODE("code", "Код в аудитории", "Код", "Студент вводит 4 цифры с вашего экрана"),
    GEO("geo", "По геолокации", "Гео", "Кнопка сработает только у корпуса, где идёт пара"),
    GEO_CODE("geo_code", "Геолокация и код", "Гео + код", "У корпуса и с кодом с вашего экрана — строже всего"),
    STAROSTA("starosta", "Отмечает только староста", "Староста", "Студенты не отмечаются, журнал ведёте вы");
    val needsCode get() = this == CODE || this == GEO_CODE
    val needsLocation get() = this == GEO || this == GEO_CODE
    companion object { fun from(code: String) = entries.firstOrNull { it.code == code } ?: TAP }
}

/** Пара студента на сегодня с состоянием отметки (`/att/me`). */
data class MyClass(val subjectId: Int, val name: String, val type: String, val subgroup: String, val date: String, val start: String,
                   val end: String, val mode: String, val room: String, val place: String, val radius: Int?, val opens: String,
                   val closes: String, val status: String, val open: Boolean = false) {
    val id get() = "$subjectId|$date|$start"
    val checkinMode get() = CheckinMode.from(mode)
    /** «2026-09-26T10:05» → «10:05». */
    val opensAt get() = opens.substringAfter('T', opens).take(5)
    val closesAt get() = closes.substringAfter('T', closes).take(5)
    companion object { fun from(j: JSONObject) = MyClass(j.int("subjectId"), j.text("name"), j.text("type"), j.text("subgroup"), j.text("date"),
        j.text("start"), j.text("end"), j.text("mode", "tap"), j.text("room"), j.text("place"), if (j.isNull("radius") || !j.has("radius")) null else j.optInt("radius"),
        j.text("opens"), j.text("closes"), j.text("status"), j.bool("open")) }
}
data class MyClassesResponse(val state: String, val group: String, val classes: List<MyClass>) {
    companion object { fun from(j: JSONObject) = MyClassesResponse(j.text("state", "ok"), j.text("group"), j.objects("classes").map(MyClass::from)) }
}
data class MyMark(val date: String, val start: String, val status: String) {
    companion object { fun from(j: JSONObject) = MyMark(j.text("date"), j.text("start"), j.text("status")) }
}
data class MySubjectStats(val subjectId: Int, val discipline: String, val type: String, val subgroup: String, val held: Int, val total: Int,
                          val present: Int, val absent: Int, val excused: Int, val percent: Int?, val classes: List<MyMark>) {
    val label get() = AttText.subjectLabel(type, subgroup)
    companion object { fun from(j: JSONObject) = MySubjectStats(j.int("subjectId"), j.text("discipline"), j.text("type"), j.text("subgroup"),
        j.int("held"), j.int("total"), j.int("present"), j.int("absent"), j.int("excused"), if (j.isNull("percent") || !j.has("percent")) null else j.optInt("percent"),
        j.objects("classes").map(MyMark::from)) }
}
data class MyStatsResponse(val state: String, val group: String, val scheme: String, val subjects: List<MySubjectStats>) {
    companion object { fun from(j: JSONObject) = MyStatsResponse(j.text("state", "ok"), j.text("group"), j.text("scheme", "plus_minus"), j.objects("subjects").map(MySubjectStats::from)) }
}

data class GroupPerson(val userId: String, val number: Int, val fullName: String, val role: String, val badge: AttendanceBadge,
                       val request: String, val duplicate: Boolean, val isSelf: Boolean, val inRoster: Boolean?, val method: String) {
    val roleTitle get() = when (role) { "starosta" -> "Староста"; "deputy" -> "Заместитель"; else -> "Студент" }
    companion object { fun from(j: JSONObject) = GroupPerson(j.text("userId"), j.int("number"), j.text("fullName"), j.text("role", "student"),
        AttendanceBadge.from(j.text("badge", "none")), j.text("request"), j.bool("duplicate"), j.bool("self"),
        if (j.has("inRoster") && !j.isNull("inRoster")) j.optBoolean("inRoster") else null, j.text("method")) }
}
/** Код группы и ссылки-приглашения: одногруппник с кодом подтверждается сразу. */
data class GroupInvite(val code: String, val group: String, val telegramLink: String, val vkLink: String) {
    val pretty get() = if (code.length == 6) "${code.take(3)} ${code.takeLast(3)}" else code
    val shareText get() = buildString {
        append("Присоединяйся к группе $group в Timora. Код группы: $pretty.")
        if (telegramLink.isNotBlank()) append("\nTelegram: $telegramLink")
        if (vkLink.isNotBlank()) append("\nВКонтакте: $vkLink")
    }
    companion object { fun from(j: JSONObject) = GroupInvite(j.text("code"), j.text("group"), j.text("telegramLink"), j.text("vkLink")) }
}
data class GroupRequests(val group: String, val role: String, val requests: List<GroupPerson>, val members: List<GroupPerson>,
                         val invite: GroupInvite?, val approved: Int) {
    /** Заявки, которые можно подтвердить разом: ФИО есть в списке группы и не занято. */
    val rosterMatches get() = requests.count { it.inRoster == true && !it.duplicate && !it.isSelf }
    companion object { fun from(j: JSONObject) = GroupRequests(j.text("group"), j.text("role"), j.objects("requests").map(GroupPerson::from),
        j.objects("members").map(GroupPerson::from), j.optJSONObject("invite")?.let(GroupInvite::from), j.int("approved")) }
}

data class GeoPoint(val lat: Double, val lon: Double, val title: String = "") {
    fun toJson() = json("lat" to lat, "lon" to lon, "title" to title)
    companion object { fun from(j: JSONObject) = GeoPoint(j.optDouble("lat"), j.optDouble("lon"), j.text("title")) }
}
data class AttSubject(val id: Int, val discipline: String, val type: String, val subgroup: String, val tracked: Boolean, val mode: String, val held: Int, val total: Int) {
    val label get() = AttText.subjectLabel(type, subgroup)
    companion object { fun from(j: JSONObject) = AttSubject(j.int("id"), j.text("discipline"), j.text("type"), j.text("subgroup"), j.bool("tracked", true),
        j.text("mode"), j.int("held"), j.int("total")) }
}
data class RosterPerson(val id: Int, val fullName: String, val subgroup: String, val linked: Boolean, val badge: AttendanceBadge) {
    companion object { fun from(j: JSONObject) = RosterPerson(j.int("id"), j.text("fullName"), j.text("subgroup"), j.bool("linked"), AttendanceBadge.from(j.text("badge", "none"))) }
}
/** Пара старосты на сегодня: код, открыта ли отметка, сколько отметилось. */
data class TodayClass(val subjectId: Int, val discipline: String, val type: String, val subgroup: String, val date: String, val start: String,
                      val end: String, val mode: String, val open: Boolean, val opens: String, val closes: String, val present: Int, val total: Int) {
    val id get() = "$subjectId|$date|$start"
    val checkinMode get() = CheckinMode.from(mode)
    companion object { fun from(j: JSONObject) = TodayClass(j.int("subjectId"), j.text("discipline"), j.text("type"), j.text("subgroup"), j.text("date"),
        j.text("start"), j.text("end"), j.text("mode", "tap"), j.bool("open"), j.text("opens"), j.text("closes"), j.int("present"), j.int("total")) }
}
data class AttOverview(val group: String, val role: String, val isStarosta: Boolean, val scheme: String, val schemes: Map<String, String>,
                       val mode: String, val modes: Map<String, String>, val radius: Int, val radii: List<Int>, val points: List<GeoPoint>,
                       val maxPoints: Int, val today: List<TodayClass>, val subjects: List<AttSubject>, val roster: List<RosterPerson>,
                       val members: List<GroupPerson>, val subgroups: List<String>, val counts: Map<String, Int>) {
    val checkinMode get() = CheckinMode.from(mode)
    val journalScheme get() = JournalScheme.from(scheme)
    companion object {
        private fun JSONObject.stringMap(key: String) = optJSONObject(key)?.let { m -> m.keys().asSequence().associateWith { m.text(it) } }.orEmpty()
        fun from(j: JSONObject) = AttOverview(j.text("group"), j.text("role"), j.bool("isStarosta"), j.text("scheme", "plus_minus"), j.stringMap("schemes"),
            j.text("mode", "tap"), j.stringMap("modes"), j.int("radius", 75), j.optJSONArray("radii")?.let { a -> (0 until a.length()).map { a.optInt(it) } }.orEmpty(),
            j.objects("points").map(GeoPoint::from), j.int("maxPoints", 3), j.objects("today").map(TodayClass::from), j.objects("subjects").map(AttSubject::from),
            j.objects("roster").map(RosterPerson::from), j.objects("members").map(GroupPerson::from), j.strings("subgroups"),
            j.optJSONObject("counts")?.let { m -> m.keys().asSequence().associateWith { m.optInt(it) } }.orEmpty())
    }
}
enum class JournalScheme(val code: String, val cycle: List<String>, val sample: String) {
    PLUS_MINUS("plus_minus", listOf("", "present", "absent", "excused"), "+ − у"),
    N("n", listOf("", "absent", "excused"), "н у"),
    CHECK("check", listOf("", "present", "excused"), "✓ у");
    fun symbol(status: String) = when {
        status == "excused" -> "у"
        this == PLUS_MINUS && status == "present" -> "+"
        this == PLUS_MINUS && status == "absent" -> "−"
        this == N && status == "absent" -> "н"
        this == CHECK && status == "present" -> "✓"
        else -> ""
    }
    fun next(status: String) = cycle[(cycle.indexOf(status).coerceAtLeast(0) + 1) % cycle.size]
    companion object { fun from(code: String) = entries.firstOrNull { it.code == code } ?: PLUS_MINUS }
}
data class JournalColumn(val date: String, val start: String) {
    companion object { fun from(j: JSONObject) = JournalColumn(j.text("date"), j.text("start")) }
}
data class JournalRow(val id: Int, val fullName: String, val subgroup: String, val marks: List<String>, val via: List<String>, val percent: Int?) {
    companion object { fun from(j: JSONObject) = JournalRow(j.int("id"), j.text("fullName"), j.text("subgroup"), j.strings("marks"), j.strings("via"),
        if (j.isNull("percent") || !j.has("percent")) null else j.optInt("percent")) }
}
data class Journal(val subject: AttSubject, val scheme: String, val columns: List<JournalColumn>, val students: List<JournalRow>, val upcoming: Int) {
    val journalScheme get() = JournalScheme.from(scheme)
    companion object { fun from(j: JSONObject) = Journal(AttSubject.from(j.optJSONObject("subject") ?: JSONObject()), j.text("scheme", "plus_minus"),
        j.objects("columns").map(JournalColumn::from), j.objects("students").map(JournalRow::from), j.int("upcoming")) }
}
data class CodeScreen(val code: String, val secondsLeft: Int, val period: Int, val present: Int, val total: Int, val open: Boolean, val closes: String) {
    companion object { fun from(j: JSONObject) = CodeScreen(j.text("code"), j.int("secondsLeft", 30), j.int("period", 30), j.int("present"), j.int("total"),
        j.bool("open"), j.text("closes")) }
}

/** Строка черновика списка группы: ФИО и (если есть) подгруппа. */
data class RosterDraftRow(val fullName: String, val subgroup: String) {
    val key get() = "$fullName|$subgroup"
    companion object { fun from(j: JSONObject) = RosterDraftRow(j.text("fullName"), j.text("subgroup")) }
}
/** Разбор списка группы до сохранения: кого нашли, что пропустили, сколько в подгруппах. */
data class RosterPreview(val rows: List<RosterDraftRow>, val skipped: List<String>, val subgroups: Map<String, Int>) {
    companion object { fun from(j: JSONObject) = RosterPreview(j.objects("rows").map(RosterDraftRow::from), j.strings("skipped"),
        j.optJSONObject("subgroups")?.let { m -> m.keys().asSequence().associateWith { m.optInt(it) } }.orEmpty()) }
}
/** Выгрузка журнала: одноразовая ссылка на .xlsx. */
data class ExportResult(val url: String, val fileName: String) {
    companion object { fun from(j: JSONObject) = ExportResult(j.text("url"), j.text("fileName")) }
}

object AttText {
    /** «2026-09-23T10:05» → «10:05». */
    fun time(stamp: String) = if (stamp.length >= 16) stamp.takeLast(5) else stamp
    /** «2026-09-23» → «23.09». */
    fun shortDate(iso: String) = iso.split("-").takeIf { it.size == 3 }?.let { "${it[2]}.${it[1]}" } ?: iso
    /** Как студент отметился сам — подсказка у клетки журнала. */
    fun via(via: String): String {
        val parts = via.split(":")
        val meters = if (parts.size > 1) " · ${parts[1]} м от корпуса" else ""
        return when (parts.firstOrNull()) {
            "self" -> "Отметился сам"; "code" -> "Отметился по коду"
            "geo" -> "По геолокации$meters"; "geo_code" -> "Геолокация и код$meters"; else -> ""
        }
    }
    fun shortType(type: String): String {
        val lower = type.lowercase(russian)
        return when { lower.startsWith("лек") -> "Лекция"; lower.startsWith("лаб") -> "Лабораторная"; lower.startsWith("практ") -> "Практика"; else -> type }
    }
    fun subjectLabel(type: String, subgroup: String) = listOf(shortType(type), subgroup).filter(String::isNotBlank).joinToString(" · ")
    fun statusWord(status: String) = when (status) { "present" -> "был"; "absent" -> "не был"; "excused" -> "уважительная причина"; else -> "—" }
    /** «2026-09-30» → «ср, 30.09». */
    fun dayLabel(iso: String) = runCatching { java.time.LocalDate.parse(iso).ru("EE, dd.MM") }.getOrDefault(iso)
}

// ── Заметки к парам ─────────────────────────────────────────────────────────

data class LessonNote(val id: Int, val date: String, val start: String, val name: String, val type: String, val text: String,
                      val shared: Boolean = false, val author: String = "") {
    /** Личная и групповая заметки могут иметь одинаковый id. */
    val key get() = if (shared) "g$id" else "p$id"
    companion object { fun from(j: JSONObject) = LessonNote(j.int("id"), j.text("date"), j.text("start"), j.text("name"), j.text("type"), j.text("text"),
        j.bool("shared"), j.text("author")) }
}
/** Куда сохранить заметку: дата, начало, предмет и тип пары. */
data class NoteTarget(val date: String, val start: String, val name: String, val type: String) {
    /** «пн, 29.09 · 09:50». */
    val label get() = "${AttText.dayLabel(date)} · $start"
}
data class NotesResponse(val notes: List<LessonNote>, val groupNotes: List<LessonNote>, val canShare: Boolean, val groupMember: Boolean) {
    companion object { fun from(j: JSONObject) = NotesResponse(j.objects("notes").map(LessonNote::from), j.objects("groupNotes").map(LessonNote::from),
        j.bool("canShare"), j.bool("groupMember")) }
}

/** Правило пары, добавленной старостой (список в редакторе). [repeat]: once / weekly / biweekly; [date] — первая дата, [next] — ближайшая. */
data class GroupLessonEntry(val id: Int, val name: String, val type: String, val teacher: String, val room: String, val start: String,
                            val end: String, val repeat: String, val date: String, val until: String, val next: String, val by: String) {
    val recurring get() = repeat != "once"
    companion object {
        fun from(j: JSONObject) = GroupLessonEntry(j.optInt("id"), j.text("name"), j.text("type"), j.text("teacher"), j.text("room"), j.text("start"),
            j.text("end"), j.text("repeat", "once"), j.text("date"), j.text("until"), j.text("next"), j.text("by", "starosta"))
    }
}

/** Поля формы «Добавить пару». Даты — ГГГГ-ММ-ДД, время — ЧЧ:ММ, как ждёт сервер. */
data class GroupLessonDraft(val id: Int = 0, val name: String = "", val type: String = "", val teacher: String = "", val room: String = "",
                            val start: String = "", val end: String = "", val repeat: String = "once", val date: String = "", val until: String = "") {
    fun toJson() = json("id" to id, "name" to name.trim(), "type" to type.trim(), "teacher" to teacher.trim(), "room" to room.trim(),
        "start" to start, "end" to end, "repeat" to repeat, "date" to date, "until" to if (repeat == "once") "" else until)
    companion object {
        fun of(entry: GroupLessonEntry) = GroupLessonDraft(entry.id, entry.name, entry.type, entry.teacher, entry.room, entry.start, entry.end,
            entry.repeat, entry.date, entry.until)
    }
}
