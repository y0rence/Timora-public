package com.timora.nativeapp.reminders

import android.Manifest
import android.content.ContentUris
import android.content.ContentValues
import android.content.Context
import android.content.pm.PackageManager
import android.provider.CalendarContract
import androidx.core.content.ContextCompat
import com.timora.nativeapp.data.Lesson
import com.timora.nativeapp.data.minutes
import org.json.JSONArray
import org.json.JSONObject
import java.time.LocalDate
import java.time.ZoneId

/** События календаря — в поясе выбранного вуза, где процесс и работает (TimoraZone), а не в жёстком Новосибирске. */
private val calendarZone: ZoneId get() = ZoneId.systemDefault()

/**
 * «Пары в Календаре», как CalendarSync в iOS: день расписания выгружается в календарь телефона
 * событиями с напоминанием за 15 минут. Чтобы не плодить дубликаты, помним id событий по дню и
 * при повторной выгрузке сначала удаляем прежние. Выключили — убираем всё, что добавила Timora.
 *
 * Календарь — основной календарь телефона (как календарь по умолчанию в iOS); если его нет,
 * Timora заводит свой локальный календарь.
 */
class CalendarSync(private val context: Context, private val load: () -> String?, private val save: (String) -> Unit) {

    fun hasAccess() = listOf(Manifest.permission.READ_CALENDAR, Manifest.permission.WRITE_CALENDAR)
        .all { ContextCompat.checkSelfPermission(context, it) == PackageManager.PERMISSION_GRANTED }

    private fun days(): JSONObject = runCatching { JSONObject(load() ?: "{}") }.getOrDefault(JSONObject())

    /** Выгружает день, заменяя ранее добавленные события этого же дня. Возвращает число событий. */
    fun sync(lessons: List<Lesson>, day: LocalDate, group: String): Int {
        if (!hasAccess()) throw SecurityException("Нет доступа к календарю")
        val key = "$day|$group"
        val stored = days()
        remove(stored.optJSONArray(key))
        stored.remove(key)
        val calendar = calendarId() ?: throw SecurityException("На телефоне нет календаря для записи")
        val created = JSONArray()
        for (lesson in lessons) {
            val (startMs, endMs) = eventWindow(day, lesson) ?: continue
            val values = ContentValues().apply {
                put(CalendarContract.Events.CALENDAR_ID, calendar)
                put(CalendarContract.Events.TITLE, lesson.name)
                put(CalendarContract.Events.DTSTART, startMs)
                put(CalendarContract.Events.DTEND, endMs)
                put(CalendarContract.Events.EVENT_TIMEZONE, calendarZone.id)
                if (lesson.room.isNotBlank()) put(CalendarContract.Events.EVENT_LOCATION, "Ауд. ${lesson.room}")
                val notes = listOf(lesson.type.trim(), lesson.teacherText).filter(String::isNotBlank)
                if (notes.isNotEmpty()) put(CalendarContract.Events.DESCRIPTION, notes.joinToString(" · "))
                put(CalendarContract.Events.HAS_ALARM, 1)
            }
            val uri = context.contentResolver.insert(CalendarContract.Events.CONTENT_URI, values) ?: continue
            val id = ContentUris.parseId(uri)
            context.contentResolver.insert(CalendarContract.Reminders.CONTENT_URI, ContentValues().apply {
                put(CalendarContract.Reminders.EVENT_ID, id)
                put(CalendarContract.Reminders.MINUTES, 15)
                put(CalendarContract.Reminders.METHOD, CalendarContract.Reminders.METHOD_ALERT)
            })
            created.put(id)
        }
        if (created.length() > 0) stored.put(key, created)
        save(stored.toString())
        return created.length()
    }

    /** Убирает из календаря всё, что добавляла Timora. */
    fun removeAll() {
        val stored = days()
        if (hasAccess()) for (key in stored.keys()) remove(stored.optJSONArray(key))
        save("{}")
    }

    private fun remove(ids: JSONArray?) {
        ids ?: return
        for (i in 0 until ids.length()) runCatching {
            context.contentResolver.delete(ContentUris.withAppendedId(CalendarContract.Events.CONTENT_URI, ids.getLong(i)), null, null)
        }
    }

    /** Основной календарь с правом записи; если такого нет — свой локальный «Timora». */
    private fun calendarId(): Long? {
        val projection = arrayOf(CalendarContract.Calendars._ID, CalendarContract.Calendars.IS_PRIMARY)
        val selection = "${CalendarContract.Calendars.VISIBLE} = 1 AND ${CalendarContract.Calendars.CALENDAR_ACCESS_LEVEL} >= " +
            "${CalendarContract.Calendars.CAL_ACCESS_CONTRIBUTOR}"
        context.contentResolver.query(CalendarContract.Calendars.CONTENT_URI, projection, selection, null, null)?.use { cursor ->
            var fallback: Long? = null
            while (cursor.moveToNext()) {
                val id = cursor.getLong(0)
                if (cursor.getInt(1) == 1) return id
                if (fallback == null) fallback = id
            }
            if (fallback != null) return fallback
        }
        return createLocalCalendar()
    }

    private fun createLocalCalendar(): Long? {
        val uri = CalendarContract.Calendars.CONTENT_URI.buildUpon()
            .appendQueryParameter(CalendarContract.CALLER_IS_SYNCADAPTER, "true")
            .appendQueryParameter(CalendarContract.Calendars.ACCOUNT_NAME, "Timora")
            .appendQueryParameter(CalendarContract.Calendars.ACCOUNT_TYPE, CalendarContract.ACCOUNT_TYPE_LOCAL).build()
        val values = ContentValues().apply {
            put(CalendarContract.Calendars.ACCOUNT_NAME, "Timora")
            put(CalendarContract.Calendars.ACCOUNT_TYPE, CalendarContract.ACCOUNT_TYPE_LOCAL)
            put(CalendarContract.Calendars.NAME, "Timora")
            put(CalendarContract.Calendars.CALENDAR_DISPLAY_NAME, "Timora · расписание")
            put(CalendarContract.Calendars.CALENDAR_COLOR, 0xFF141414.toInt())
            put(CalendarContract.Calendars.CALENDAR_ACCESS_LEVEL, CalendarContract.Calendars.CAL_ACCESS_OWNER)
            put(CalendarContract.Calendars.OWNER_ACCOUNT, "Timora")
            put(CalendarContract.Calendars.VISIBLE, 1)
            put(CalendarContract.Calendars.SYNC_EVENTS, 1)
            put(CalendarContract.Calendars.CALENDAR_TIME_ZONE, calendarZone.id)
        }
        return context.contentResolver.insert(uri, values)?.let(ContentUris::parseId)
    }

    companion object {
        /** Начало и конец пары в календаре (эпоха-мс); null — время не разобралось или конец раньше начала. */
        internal fun eventWindow(day: LocalDate, lesson: Lesson): Pair<Long, Long>? {
            val start = minutes(lesson.start) ?: return null
            val end = minutes(lesson.end) ?: return null
            if (end <= start) return null
            val base = day.atStartOfDay(calendarZone)
            return base.plusMinutes(start.toLong()).toInstant().toEpochMilli() to base.plusMinutes(end.toLong()).toInstant().toEpochMilli()
        }
    }
}
