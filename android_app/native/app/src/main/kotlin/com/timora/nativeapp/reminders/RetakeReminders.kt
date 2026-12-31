package com.timora.nativeapp.reminders

import android.app.AlarmManager
import android.app.Application
import android.app.PendingIntent
import android.content.Context
import android.content.Intent
import android.content.SharedPreferences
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
import org.json.JSONObject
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
    private var selectedGroup = ""
    private var revision = 0L
    private val updating = mutableSetOf<String>()

    fun isOn(retake: Retake) = retake.key.isNotEmpty() && retake.key in keys

    /** Выход из аккаунта: подписки серверные и принадлежат аккаунту, следующему студенту той же группы они не нужны. */
    fun reset() {
        RetakeReminders.clear(app)
        keys = emptySet()
        loadedGroup = ""
        selectedGroup = ""
        revision++
    }

    suspend fun load(group: String) {
        if (group != selectedGroup) {
            selectedGroup = group
            loadedGroup = ""
            keys = emptySet()
            revision++
        }
        if (group.isBlank() || group == loadedGroup) return
        val current = revision
        val response = try {
            api.app("retakes/subscriptions", json("group" to group), readOnly = true)
        } catch (_: ApiException) {
            return
        }
        if (current != revision) return
        val list = response.optJSONArray("keys") ?: JSONArray()
        loadedGroup = group
        keys = (0 until list.length()).map { list.optString(it) }.toSet()
    }

    /** Включить или выключить напоминание. Возвращает текст для подсказки. */
    suspend fun toggle(retake: Retake, group: String): String {
        val key = retake.key.ifEmpty { return "Обновите список пересдач" }
        if (group != loadedGroup) load(group)
        if (group.isBlank() || group != loadedGroup) return "Не удалось загрузить напоминания"
        val current = revision
        if (!updating.add(key)) return "Сохраняем напоминание…"
        val on = key !in keys
        keys = if (on) keys + key else keys - key
        try {
            api.app("retakes/subscribe", json("group" to group, "key" to key, "on" to on))
        } catch (e: ApiException) {
            if (current == revision) keys = if (on) keys - key else keys + key
            return e.message
        } finally {
            updating.remove(key)
        }
        if (!on) {
            RetakeReminders.cancel(app, key)
            return "Напоминание выключено"
        }
        if (current != revision) return "Подписка обновлена"
        val local = RetakeReminders.remember(app, retake)
        return when {
            !LessonReminders.canNotify(app) -> "Подписка сохранена. Уведомления приложения выключены в Android."
            local > 0 -> "Напоминания включены в приложении и в боте"
            else -> "Подписка в боте сохранена"
        }
    }
}

object RetakeReminders {
    private const val BASE_CODE = 8_000
    private const val EVENING_HOUR = 18
    // Источник пересдач СибГУТИ сообщает местное время Новосибирска.
    private val zone: ZoneId = ZoneId.of("Asia/Novosibirsk")
    private fun saved(context: Context): SharedPreferences? =
        context.getSharedPreferences("timora.retake.alarms", Context.MODE_PRIVATE)

    fun remember(context: Context, retake: Retake): Int {
        val snapshot = json("key" to retake.key, "discipline" to retake.discipline, "day" to retake.day,
            "time" to retake.time, "room" to retake.room)
        saved(context)?.edit()?.putString(retake.key, snapshot.toString())?.apply()
        return schedule(context, retake, ZonedDateTime.now(zone))
    }

    fun restore(context: Context) {
        for ((key, raw) in saved(context)?.all.orEmpty()) {
            val entry = runCatching { JSONObject(raw as String) }.getOrNull() ?: continue
            val now = ZonedDateTime.now(zone)
            val retake = Retake.from(entry)
            val day = runCatching { LocalDate.parse(retake.day) }.getOrNull()
            if (day == null || day.isBefore(now.toLocalDate())) cancel(context, key)
            else schedule(context, retake, now)
        }
    }

    fun clear(context: Context) {
        saved(context)?.all.orEmpty().keys.forEach { cancel(context, it) }
    }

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
    internal fun alarmTimes(day: LocalDate, time: String, eventZone: ZoneId = zone): Pair<ZonedDateTime, ZonedDateTime?> {
        val startMinutes = minutes(time)
        val starts = ZonedDateTime.of(day.atStartOfDay(), eventZone).plusMinutes((startMinutes ?: 9 * 60).toLong())
        return ZonedDateTime.of(day.minusDays(1).atTime(EVENING_HOUR, 0), eventZone) to if (startMinutes != null) starts.minusHours(2) else null
    }

    /** Накануне в 18:00 и за 2 часа (если известно время) — по поясу вуза. Возвращает, сколько поставлено. */
    fun schedule(context: Context, retake: Retake, now: ZonedDateTime = ZonedDateTime.now(zone)): Int {
        val day = runCatching { LocalDate.parse(retake.day) }.getOrNull() ?: return 0
        if (!LessonReminders.canNotify(context)) return 0
        LessonReminders.ensureChannel(context)
        val alarms = context.getSystemService(AlarmManager::class.java) ?: return 0
        val exact = Build.VERSION.SDK_INT < 31 || alarms.canScheduleExactAlarms()
        val (eveningAt, soonAt) = alarmTimes(day, retake.time, now.zone)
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
        saved(context)?.edit()?.remove(key)?.apply()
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
