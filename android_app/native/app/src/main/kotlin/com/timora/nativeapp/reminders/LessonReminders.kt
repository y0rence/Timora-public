package com.timora.nativeapp.reminders

import com.timora.nativeapp.i18n.Tr
import android.Manifest
import android.app.AlarmManager
import android.app.NotificationChannel
import android.app.NotificationManager
import android.app.PendingIntent
import android.content.BroadcastReceiver
import android.content.Context
import android.content.Intent
import android.content.pm.PackageManager
import android.os.Build
import androidx.core.app.NotificationCompat
import androidx.core.app.NotificationManagerCompat
import androidx.core.content.ContextCompat
import com.timora.nativeapp.MainActivity
import com.timora.nativeapp.R
import com.timora.nativeapp.data.Lesson
import com.timora.nativeapp.data.minutes
import java.time.LocalDate
import java.time.ZoneId
import java.time.ZonedDateTime

/**
 * Напоминания о парах — локальные, как LessonNotifications в iOS: работают без сети и без
 * сервера и планируются ровно по тому расписанию, которое студент видит в приложении.
 * Планируем на сегодня и завтра и перепланируем при каждой загрузке расписания.
 */
object LessonReminders {
    /** За сколько минут предупреждать — те же варианты, что в iOS. */
    val leadOptions = listOf(5, 10, 15, 30)
    private const val CHANNEL = "lessons"
    private const val BASE_CODE = 7_000
    private const val MAX = 40                 // сегодня + завтра, с запасом
    /**
     * Время расписания — в поясе выбранного вуза: процесс уже работает в нём (TimoraZone). Жёсткий Новосибирск давал
     * вузам Екатеринбурга и Красноярска напоминания за два часа до нужного момента.
     */
    private val zone: ZoneId get() = ZoneId.systemDefault()

    fun canNotify(context: Context) = Build.VERSION.SDK_INT < 33 ||
        ContextCompat.checkSelfPermission(context, Manifest.permission.POST_NOTIFICATIONS) == PackageManager.PERMISSION_GRANTED

    /** Снимает старые напоминания и ставит новые. Возвращает, сколько запланировано. */
    fun reschedule(context: Context, today: List<Lesson>, tomorrow: List<Lesson>, leadMinutes: Int, enabled: Boolean,
                   now: ZonedDateTime = ZonedDateTime.now(zone)): Int {
        clear(context)
        if (!enabled || !canNotify(context)) return 0
        ensureChannel(context)
        val alarms = context.getSystemService(AlarmManager::class.java) ?: return 0
        val exact = Build.VERSION.SDK_INT < 31 || alarms.canScheduleExactAlarms()
        var code = 0
        val day = now.toLocalDate()
        for ((offset, lessons) in listOf(0L to today, 1L to tomorrow)) {
            for (lesson in lessons.distinctBy { it.start + it.name }) {
                if (code >= MAX) return code
                val fireAt = fireTime(day.plusDays(offset), lesson, leadMinutes) ?: continue
                if (!fireAt.isAfter(now.plusMinutes(1))) continue
                val intent = Intent(context, ReminderReceiver::class.java)
                    .putExtra(EXTRA_TITLE, lesson.name)
                    .putExtra(EXTRA_BODY, body(lesson, leadMinutes))
                    .putExtra(EXTRA_ID, BASE_CODE + code)
                val pending = PendingIntent.getBroadcast(context, BASE_CODE + code, intent,
                    PendingIntent.FLAG_UPDATE_CURRENT or PendingIntent.FLAG_IMMUTABLE)
                val at = fireAt.toInstant().toEpochMilli()
                // Точное время, если система разрешает; иначе окно в минуту — напоминание всё равно придёт вовремя.
                if (exact) alarms.setExactAndAllowWhileIdle(AlarmManager.RTC_WAKEUP, at, pending)
                else alarms.setWindow(AlarmManager.RTC_WAKEUP, at, 60_000, pending)
                code++
            }
        }
        return code
    }

    fun fireTime(date: LocalDate, lesson: Lesson, leadMinutes: Int): ZonedDateTime? {
        val start = minutes(lesson.start) ?: return null
        return ZonedDateTime.of(date.atStartOfDay(), zone).plusMinutes((start - leadMinutes).toLong())
    }

    /** «Через 15 минут · 09:50 — 11:25 · ауд. 210» — всё, что нужно на бегу. */
    fun body(lesson: Lesson, leadMinutes: Int): String {
        val parts = mutableListOf("Через $leadMinutes ${plural(leadMinutes)}", "${lesson.start} — ${lesson.end}")
        if (lesson.room.isNotBlank()) parts += "ауд. ${lesson.room}"
        return parts.joinToString(" · ")
    }

    private fun plural(n: Int): String {
        val mod100 = n % 100; val mod10 = n % 10
        return when { mod100 in 11..14 -> "минут"; mod10 == 1 -> "минуту"; mod10 in 2..4 -> "минуты"; else -> "минут" }
    }

    /** Снимает все запланированные напоминания (выключили, вышли из аккаунта, сменили группу). */
    fun clear(context: Context) {
        val alarms = context.getSystemService(AlarmManager::class.java) ?: return
        for (i in 0 until MAX) {
            val pending = PendingIntent.getBroadcast(context, BASE_CODE + i, Intent(context, ReminderReceiver::class.java),
                PendingIntent.FLAG_NO_CREATE or PendingIntent.FLAG_IMMUTABLE) ?: continue
            alarms.cancel(pending)
            pending.cancel()
        }
    }

    internal fun ensureChannel(context: Context) {
        // Каналы уведомлений появились в Android 8; на 6–7 уведомление показывается без канала.
        if (Build.VERSION.SDK_INT < Build.VERSION_CODES.O) return
        val manager = context.getSystemService(NotificationManager::class.java) ?: return
        manager.createNotificationChannel(NotificationChannel(CHANNEL, Tr.t("Напоминания о парах"), NotificationManager.IMPORTANCE_HIGH)
            .apply { description = Tr.t("Уведомление за несколько минут до начала занятия") })
    }

    internal fun show(context: Context, id: Int, rawTitle: String, rawBody: String) {
        if (!canNotify(context)) return
        Tr.init(context)
        val title = Tr.subject(rawTitle)
        val body = Tr.t(rawBody)
        ensureChannel(context)
        val open = PendingIntent.getActivity(context, id, Intent(context, MainActivity::class.java)
            .addFlags(Intent.FLAG_ACTIVITY_NEW_TASK or Intent.FLAG_ACTIVITY_SINGLE_TOP), PendingIntent.FLAG_IMMUTABLE)
        val notification = NotificationCompat.Builder(context, CHANNEL)
            .setSmallIcon(R.drawable.ic_stat_timora)
            .setContentTitle(title)
            .setContentText(body)
            .setCategory(NotificationCompat.CATEGORY_REMINDER)
            .setPriority(NotificationCompat.PRIORITY_HIGH)
            .setGroup("timora.schedule")
            .setAutoCancel(true)
            .setContentIntent(open)
            .build()
        try { NotificationManagerCompat.from(context).notify(id, notification) } catch (_: SecurityException) { }
    }

    const val EXTRA_TITLE = "title"
    const val EXTRA_BODY = "body"
    const val EXTRA_ID = "id"
}

/** Срабатывание будильника — показываем уведомление о паре. */
class ReminderReceiver : BroadcastReceiver() {
    override fun onReceive(context: Context, intent: Intent) {
        LessonReminders.show(context, intent.getIntExtra(LessonReminders.EXTRA_ID, 7_000),
            intent.getStringExtra(LessonReminders.EXTRA_TITLE).orEmpty().ifBlank { "Скоро пара" },
            intent.getStringExtra(LessonReminders.EXTRA_BODY).orEmpty())
    }
}
