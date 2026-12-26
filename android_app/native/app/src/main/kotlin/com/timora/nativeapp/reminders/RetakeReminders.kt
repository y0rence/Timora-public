package com.timora.nativeapp.reminders

import android.app.AlarmManager
import android.app.Application
import android.app.PendingIntent
import android.content.Context
import android.content.Intent
import android.os.Build
import androidx.compose.runtime.getValue
import androidx.compose.runtime.mutableStateOf
import androidx.compose.runtime.setValue
import com.timora.nativeapp.data.ApiException
import com.timora.nativeapp.data.Retake
import com.timora.nativeapp.data.TimoraApi
import com.timora.nativeapp.data.json
import com.timora.nativeapp.data.minutes
import org.json.JSONArray
import java.time.LocalDate
import java.time.ZoneId
import java.time.ZonedDateTime

/**
 * Напоминания о пересдачах (28.10.2026) — колокольчик у пересдачи, как в iOS (RetakeReminders.swift).
 *
 * Подписка хранится на сервере (retake_reminders.py) — бот в Telegram и ВК напомнит накануне вечером и за пару
 * часов. На телефоне ставятся те же два напоминания локально: дойдут и без бота, и без сети.
 */
class RetakeBells(private val api: TimoraApi, private val app: Application) {
    var keys by mutableStateOf<Set<String>>(emptySet()); private set
    private var loadedGroup = ""

    fun isOn(retake: Retake) = retake.key.isNotEmpty() && retake.key in keys

    /** Выход из аккаунта: подписки серверные и принадлежат аккаунту, следующему студенту той же группы они не нужны. */
    fun reset() { keys = emptySet(); loadedGroup = "" }

    suspend fun load(group: String) {
        if (group.isBlank() || (group == loadedGroup && keys.isNotEmpty())) return
        val response = runCatching { api.app("retakes/subscriptions", json("group" to group)) }.getOrNull() ?: return
        val list = response.optJSONArray("keys") ?: JSONArray()
        loadedGroup = group
        keys = (0 until list.length()).map { list.optString(it) }.toSet()
    }

    /** Включить или выключить напоминание. Возвращает текст для подсказки. */
    suspend fun toggle(retake: Retake, group: String): String {
        val key = retake.key.ifEmpty { return "Обновите список пересдач" }
        val on = key !in keys
        keys = if (on) keys + key else keys - key
        try {
            api.app("retakes/subscribe", json("group" to group, "key" to key, "on" to on))
        } catch (e: ApiException) {
            keys = if (on) keys - key else keys + key
            return e.message
        }
        if (!on) { RetakeReminders.cancel(app, key); return "Напоминание выключено" }
        val local = RetakeReminders.schedule(app, retake)
        return if (local > 0 || !LessonReminders.canNotify(app)) {
            if (LessonReminders.canNotify(app)) "Напомню накануне вечером и за пару часов — здесь и в боте"
            else "Напомню в боте. Уведомления Timora на телефоне выключены — включите их в настройках Android"
        } else "Напомню в боте накануне вечером и за пару часов"
    }
}

object RetakeReminders {
    private const val BASE_CODE = 8_000
    private const val EVENING_HOUR = 18
    /** Время пересдачи — в поясе выбранного вуза, где процесс и работает (TimoraZone), а не в жёстком Новосибирске. */
    private val zone: ZoneId get() = ZoneId.systemDefault()

    /** Номера будильников по ключу пересдачи: накануне — чётный, за два часа — нечётный. */
    internal fun code(key: String, soon: Boolean) = BASE_CODE + (key.hashCode() and 0x3FFF) * 2 + if (soon) 1 else 0

    /**
     * Чем опознаётся будильник пересдачи: код Intent и его данные — PendingIntent различает запросы по этой паре.
     * В данных сам ключ: код — всего 14 бит хеша, и у двух пересдач с совпавшим кодом будильники всё равно разные
     * (вторая не затирает первую, cancel() одной не снимает чужие).
     */
    internal data class Alarm(val code: Int, val uri: String)

    internal fun alarm(key: String, soon: Boolean) = Alarm(code(key, soon), "timora://retake/$key/${if (soon) 1 else 0}")

    /** Intent будильника пересдачи — тот же при постановке и при снятии. */
    private fun alarmIntent(context: Context, alarm: Alarm): Intent = Intent(context, ReminderReceiver::class.java).apply {
        data = android.net.Uri.parse(alarm.uri)
    }

    /** Накануне в 18:00 и за 2 часа до начала (null — время пересдачи ещё не назначено). */
    internal fun alarmTimes(day: LocalDate, time: String): Pair<ZonedDateTime, ZonedDateTime?> {
        val startMinutes = minutes(time)
        val starts = ZonedDateTime.of(day.atStartOfDay(), zone).plusMinutes((startMinutes ?: 9 * 60).toLong())
        return ZonedDateTime.of(day.minusDays(1).atTime(EVENING_HOUR, 0), zone) to if (startMinutes != null) starts.minusHours(2) else null
    }

    /** Накануне в 18:00 и за 2 часа (если известно время) — по поясу вуза. Возвращает, сколько поставлено. */
    fun schedule(context: Context, retake: Retake, now: ZonedDateTime = ZonedDateTime.now(zone)): Int {
        val day = runCatching { LocalDate.parse(retake.day) }.getOrNull() ?: return 0
        if (!LessonReminders.canNotify(context)) return 0
        LessonReminders.ensureChannel(context)
        val alarms = context.getSystemService(AlarmManager::class.java) ?: return 0
        val exact = Build.VERSION.SDK_INT < 31 || alarms.canScheduleExactAlarms()
        val (eveningAt, soonAt) = alarmTimes(day, retake.time)
        val place = listOfNotNull(retake.time.takeIf(String::isNotBlank), retake.room.takeIf(String::isNotBlank)?.let { "ауд. $it" })
            .joinToString(" · ").ifEmpty { "Время уточните на кафедре" }
        val plans = buildList {
            add(Triple(false, eveningAt, "Завтра пересдача: ${retake.discipline}"))
            if (soonAt != null) add(Triple(true, soonAt, "Через 2 часа пересдача: ${retake.discipline}"))
        }
        var count = 0
        for ((soon, at, title) in plans) {
            if (!at.isAfter(now)) continue
            val id = alarm(retake.key, soon)
            val pending = PendingIntent.getBroadcast(context, id.code, alarmIntent(context, id)
                .putExtra(LessonReminders.EXTRA_TITLE, title)
                .putExtra(LessonReminders.EXTRA_BODY, place)
                .putExtra(LessonReminders.EXTRA_ID, id.code), PendingIntent.FLAG_UPDATE_CURRENT or PendingIntent.FLAG_IMMUTABLE)
            val millis = at.toInstant().toEpochMilli()
            if (exact) alarms.setExactAndAllowWhileIdle(AlarmManager.RTC_WAKEUP, millis, pending)
            else alarms.setWindow(AlarmManager.RTC_WAKEUP, millis, 60_000, pending)
            count++
        }
        return count
    }

    fun cancel(context: Context, key: String) {
        val alarms = context.getSystemService(AlarmManager::class.java) ?: return
        for (soon in listOf(false, true)) {
            val id = alarm(key, soon)
            val pending = PendingIntent.getBroadcast(context, id.code, alarmIntent(context, id),
                PendingIntent.FLAG_NO_CREATE or PendingIntent.FLAG_IMMUTABLE)
            // Будильники прежних версий — Intent без данных: снимаем и их, иначе напоминание пришло бы о выключенном колокольчике.
            val legacy = PendingIntent.getBroadcast(context, id.code, Intent(context, ReminderReceiver::class.java),
                PendingIntent.FLAG_NO_CREATE or PendingIntent.FLAG_IMMUTABLE)
            for (set in listOfNotNull(pending, legacy)) { alarms.cancel(set); set.cancel() }
        }
    }
}
