package com.timora.nativeapp.data

import java.time.LocalDate
import java.time.ZoneId

/** Что показывает виджет и нужно ли ему срочно свежее расписание. */
data class WidgetContent(val title: String, val name: String, val detail: String, val footer: String, val needsRefresh: Boolean)

/**
 * Содержимое виджетов «Расписание» и «Следующая пара». Виджет сам в сеть не ходит (это делает фоновая задача), поэтому
 * честно пишет, когда данные получены, и просит обновление, если на сегодня пусто или кэшу больше получаса.
 */
object WidgetModel {
    const val REFRESH_AFTER_MS = 30 * 60_000L

    fun build(enabled: Boolean, group: String, lessons: List<Lesson>?, fetchedAt: Long?, today: LocalDate, nowMinutes: Int,
              nowMs: Long = System.currentTimeMillis(), zone: ZoneId = ZoneId.systemDefault(), dateText: String = today.toString()): WidgetContent {
        if (!enabled) return WidgetContent("Timora", "Виджет выключен", "Включите его в настройках Timora", dateText, false)
        if (group.isBlank()) return WidgetContent("Timora", "Откройте Timora", "Выберите группу, чтобы увидеть расписание", dateText, false)
        if (lessons == null) return WidgetContent("Timora · $group", "Расписание обновляется…", "Откроется, как только загрузится", dateText, true)
        val next = lessons.sortedBy { minutes(it.start) ?: Int.MAX_VALUE }.firstOrNull { (minutes(it.end) ?: Int.MAX_VALUE) > nowMinutes }
        val name = next?.name ?: if (lessons.isEmpty()) "Сегодня нет занятий" else "Занятия завершены"
        val detail = next?.let {
            listOf("${it.start}–${it.end}", it.room.takeIf(String::isNotBlank)?.let { room -> "ауд. $room" }.orEmpty()).filter(String::isNotBlank).joinToString(" · ")
        }.orEmpty()
        val age = fetchedAt?.let { nowMs - it }
        val freshness = FreshnessLabel.text(fetchedAt ?: 0L, stale = false, now = nowMs, zone = zone) ?: "сохранённые данные"
        return WidgetContent("Timora · $group", name, detail, "$dateText · $freshness", needsRefresh = age == null || age < 0 || age > REFRESH_AFTER_MS)
    }

    /** «Сегодня, 13 октября», «Завтра, 14 октября», «Вчера…», дальше — «Пятница, 16 октября». */
    fun dateText(date: LocalDate, today: LocalDate): String {
        val label = when (java.time.temporal.ChronoUnit.DAYS.between(today, date)) {
            0L -> "Сегодня"; 1L -> "Завтра"; -1L -> "Вчера"
            else -> date.ru("EEEE").replaceFirstChar { it.uppercase() }
        }
        return "${com.timora.nativeapp.i18n.Tr.t(label)}, ${date.ru("d MMMM")}"
    }

    // ── Список дня (виджет «Расписание») ─────────────────────────────────────────

    /** Где пара относительно «сейчас»: прошла, идёт, следующая, позже. У не сегодняшнего дня все пары — LATER. */
    enum class RowState { PAST, NOW, NEXT, LATER }
    data class Row(val start: String, val end: String, val title: String, val detail: String, val state: RowState)
    /** [message] — вместо списка: нет данных, нет занятий, виджет выключен. */
    data class DayContent(val title: String, val date: String, val rows: List<Row>, val message: String?, val footer: String, val needsRefresh: Boolean,
                          /** С какой строки показывать в тесной рамке: первая идущая или следующая пара (прошедшие уезжают вверх). */
                          val focus: Int = 0)

    fun day(enabled: Boolean, group: String, lessons: List<Lesson>?, fetchedAt: Long?, date: LocalDate, today: LocalDate, nowMinutes: Int,
            nowMs: Long = System.currentTimeMillis(), zone: ZoneId = ZoneId.systemDefault(), dateText: String = date.toString()): DayContent {
        if (!enabled) return DayContent("Timora", dateText, emptyList(), "Виджет выключен. Включите его в настройках Timora.", "", false)
        if (group.isBlank()) return DayContent("Timora", dateText, emptyList(), "Откройте Timora и выберите группу.", "", false)
        val title = "Timora · $group"
        if (lessons == null) return DayContent(title, dateText, emptyList(), "Расписание на этот день обновляется…", "", true)
        val sorted = lessons.sortedBy { minutes(it.start) ?: Int.MAX_VALUE }
        val isToday = date == today
        var nextTaken = false
        val rows = sorted.map { lesson ->
            val start = minutes(lesson.start) ?: Int.MAX_VALUE; val end = minutes(lesson.end) ?: Int.MIN_VALUE
            val state = when {
                !isToday -> RowState.LATER
                end <= nowMinutes -> RowState.PAST
                start <= nowMinutes -> RowState.NOW
                !nextTaken -> RowState.NEXT.also { nextTaken = true }
                else -> RowState.LATER
            }
            val detail = listOf("до ${lesson.end}", lesson.room.trim().takeIf(String::isNotBlank)?.let { "ауд. $it" }.orEmpty(),
                lesson.type.trim(), lesson.teacherText.trim()).filter(String::isNotBlank).joinToString(" · ")
            Row(lesson.start, lesson.end, lesson.name, detail, state)
        }
        val age = fetchedAt?.let { nowMs - it }
        val freshness = FreshnessLabel.text(fetchedAt ?: 0L, stale = false, now = nowMs, zone = zone) ?: "сохранённые данные"
        return DayContent(title, dateText, rows, if (rows.isEmpty()) "На этот день занятий нет" else null, freshness,
            needsRefresh = isToday && (age == null || age < 0 || age > REFRESH_AFTER_MS),
            focus = rows.indexOfFirst { it.state == RowState.NOW || it.state == RowState.NEXT }.coerceAtLeast(0))
    }

    // ── «Следующая пара» ─────────────────────────────────────────────────────────

    data class NextContent(val title: String, val label: String, val name: String, val time: String, val place: String,
                           val countdown: String, val footer: String, val needsRefresh: Boolean,
                           val following: String = "")

    /** «25 мин», «1 ч 20 мин», «2 ч». */
    fun span(minutes: Int): String {
        val m = minutes.coerceAtLeast(0)
        return when { m < 60 -> "$m мин"; m % 60 == 0 -> "${m / 60} ч"; else -> "${m / 60} ч ${m % 60} мин" }
    }

    fun next(enabled: Boolean, group: String, lessons: List<Lesson>?, fetchedAt: Long?, nowMinutes: Int,
             nowMs: Long = System.currentTimeMillis(), zone: ZoneId = ZoneId.systemDefault(),
             tomorrow: List<Lesson>? = null): NextContent {
        if (!enabled) return NextContent("Timora", "Виджет выключен", "Включите его в настройках", "", "", "", "", false)
        if (group.isBlank()) return NextContent("Timora", "Откройте Timora", "Выберите группу", "", "", "", "", false)
        val title = "Timora · $group"
        if (lessons == null) return NextContent(title, "Обновляется", "Расписание загружается…", "", "", "", "", true)
        val sorted = lessons.sortedBy { minutes(it.start) ?: Int.MAX_VALUE }
        val age = fetchedAt?.let { nowMs - it }
        val refresh = age == null || age < 0 || age > REFRESH_AFTER_MS
        val freshness = FreshnessLabel.text(fetchedAt ?: 0L, stale = false, now = nowMs, zone = zone) ?: ""
        val current = sorted.firstOrNull { (minutes(it.start) ?: Int.MAX_VALUE) <= nowMinutes && nowMinutes < (minutes(it.end) ?: Int.MIN_VALUE) }
        val upcoming = sorted.firstOrNull { (minutes(it.start) ?: Int.MIN_VALUE) > nowMinutes }
        fun place(lesson: Lesson) = lesson.room.trim().takeIf(String::isNotBlank)?.let { "ауд. $it" }.orEmpty()
        fun following(lesson: Lesson?) = lesson?.let {
            listOf("Далее: ${it.start} ${it.name}", place(it)).filter(String::isNotBlank).joinToString(" · ")
        }.orEmpty()
        val nextDay = tomorrow?.minByOrNull { minutes(it.start) ?: Int.MAX_VALUE }
        return when {
            current != null -> NextContent(title, "Идёт сейчас", current.name, "${current.start}–${current.end}", place(current),
                "ещё ${span((minutes(current.end) ?: nowMinutes) - nowMinutes)}", freshness, refresh, following(upcoming))
            upcoming != null -> NextContent(title, "Следующая пара", upcoming.name, "${upcoming.start}–${upcoming.end}", place(upcoming),
                "через ${span((minutes(upcoming.start) ?: nowMinutes) - nowMinutes)}", freshness, refresh,
                following(sorted.dropWhile { it != upcoming }.drop(1).firstOrNull()))
            nextDay != null -> NextContent(title, "Завтра", nextDay.name, "${nextDay.start}–${nextDay.end}",
                place(nextDay), "", freshness, refresh)
            sorted.isEmpty() -> NextContent(title, "Сегодня", "Пар нет", "", "", "", freshness, refresh)
            else -> NextContent(title, "Сегодня", "Занятия завершены", "", "", "", freshness, refresh)
        }
    }

    /**
     * Когда виджетам нужно перерисоваться (мс): на границе пар (начало или конец — меняется «идёт сейчас» и «следующая»),
     * в течение учебного дня — каждые 10 минут (иначе «через 25 мин» застыло бы), вне его — к началу первой пары за час и
     * к полуночи (новый день). Система сама обновляет виджеты не чаще раза в 30 минут, поэтому ставим свой будильник.
     */
    fun nextTick(lessons: List<Lesson>?, now: java.time.LocalDateTime, zone: ZoneId = ZoneId.systemDefault()): Long {
        val nowMinutes = now.hour * 60 + now.minute
        val boundaries = lessons.orEmpty().flatMap { listOfNotNull(minutes(it.start), minutes(it.end)) }.filter { it > nowMinutes }.sorted()
        val first = lessons.orEmpty().mapNotNull { minutes(it.start) }.minOrNull()
        val last = lessons.orEmpty().mapNotNull { minutes(it.end) }.maxOrNull()
        val midnight = now.toLocalDate().plusDays(1).atStartOfDay().plusMinutes(5)
        fun at(minute: Int) = now.toLocalDate().atStartOfDay().plusMinutes(minute.toLong()).plusSeconds(5)
        val target = when {
            first == null || last == null -> midnight                                   // занятий нет — до полуночи
            nowMinutes < first - 60 -> at(first - 60)                                  // до начала дня: за час до первой пары
            nowMinutes >= last -> midnight                                              // день закончился
            else -> minOf(now.plusMinutes(10), boundaries.firstOrNull()?.let(::at) ?: midnight)
        }
        return target.atZone(zone).toInstant().toEpochMilli()
    }

    // ── «Справки» ────────────────────────────────────────────────────────────────

    data class CertRow(val title: String, val status: String, val stage: String)
    data class CertContent(val title: String, val headline: String, val rows: List<CertRow>, val footer: String)

    /** Последние заявки: что подано и на каком этапе. [items] — как приложение их хранит: (текст, код этапа). */
    fun certificates(enabled: Boolean, signedIn: Boolean, eiosLinked: Boolean, items: List<Pair<String, String>>?): CertContent {
        if (!enabled) return CertContent("Справки", "Виджет выключен", emptyList(), "Включите его в настройках Timora")
        if (!signedIn || !eiosLinked) return CertContent("Справки", "Подключите ЭИОС", emptyList(), "Профиль → Подключения → ЭИОС")
        if (items == null) return CertContent("Справки", "Загрузка…", emptyList(), "Откройте раздел «Справки» в Timora")
        if (items.isEmpty()) return CertContent("Справки", "Заявок нет", emptyList(), "Заказать можно в Профиле → Справки")
        val rows = items.take(3).map { (text, stage) ->
            val title = CertificateStage.from(stage)
            CertRow(text.ifBlank { "Справка" }, title.title, stage)
        }
        val ready = items.count { CertificateStage.from(it.second) == CertificateStage.READY }
        val headline = when { ready > 0 -> "Готово: $ready"; else -> "В работе: ${items.count { CertificateStage.from(it.second) in listOf(CertificateStage.SUBMITTED, CertificateStage.PROCESSING) }}" }
        return CertContent("Справки", headline, rows, "")
    }
}
