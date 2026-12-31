package com.timora.nativeapp.reminders

import com.timora.nativeapp.i18n.Tr
import android.app.NotificationChannel
import android.app.NotificationManager
import android.app.PendingIntent
import android.app.job.JobInfo
import android.app.job.JobParameters
import android.app.job.JobScheduler
import android.app.job.JobService
import android.content.BroadcastReceiver
import android.content.ComponentName
import android.content.Context
import android.content.Intent
import androidx.core.app.NotificationCompat
import androidx.core.app.NotificationManagerCompat
import android.os.Build
import com.timora.nativeapp.BuildConfig
import com.timora.nativeapp.MainActivity
import com.timora.nativeapp.R
import com.timora.nativeapp.data.*
import kotlinx.coroutines.*
import org.json.JSONArray
import org.json.JSONObject
import java.time.Instant
import java.time.LocalDate
import java.time.ZoneId

/**
 * Фоновое обновление расписания и «Изменения в расписании». В iOS это push с сервера (APNs); у Android его нет,
 * поэтому телефон сам раз в ~3 часа (даже если приложение не открывали) тихо обновляет две недели группы в кэше,
 * виджет и напоминания — чтобы при открытии было уже свежее. Если включены «Изменения в расписании», проверка
 * заодно сверяет дни с прошлой и сообщает, если пару перенесли, заменили или добавили. Первая проверка только
 * запоминает расписание — уведомлений о нём нет.
 */
object ScheduleWatch {
    private const val JOB_ID = 7_300
    private const val CHANNEL = "schedule-changes"
    private const val DAYS = 14L

    /**
     * День, с которого фоновая проверка освежает расписание: «сегодня» в поясе выбранного вуза, где процесс и работает
     * (TimoraZone). По жёсткому Новосибирску с 22:00 до полуночи в Екатеринбурге проверка начиналась с завтрашнего дня.
     */
    internal fun watchDay(at: Instant = Instant.now()): LocalDate = at.atZone(ZoneId.systemDefault()).toLocalDate()

    /**
     * После загрузки телефона (AND-2-03): AlarmManager пуст, напоминания о парах и тикер виджета возвращаем по кэшу
     * сегодняшнего и завтрашнего дня — без сети, как их переписывает фоновая проверка. Будильники пересдач не
     * возвращаем: их подписки хранятся на сервере, локально ставятся при включении колокольчика.
     */
    suspend fun restoreAfterBoot(store: SecretStore, schedule: ScheduleRepository, today: LocalDate = watchDay(),
                                 reschedule: (List<Lesson>, List<Lesson>, Int, Boolean) -> Int, widgets: () -> Unit): Int {
        val group = store.get("group").orEmpty()
        if (group.isBlank()) return 0
        val key = ScheduleKey(store.get("institution") ?: "sibsutis", group, today)
        val settings = UiSettings.from(JSONObject(store.get("settings") ?: "{}"))
        val day = schedule.cached(key).orEmpty()
        val next = schedule.cached(key.copy(date = today.plusDays(1))).orEmpty()
        widgets()
        return reschedule(day, next, settings.reminderMinutes, settings.reminders)
    }

    /** [enabled] — выбрана группа: тогда фоновое обновление нужно всем, а не только включившим уведомления. */
    fun schedule(context: Context, enabled: Boolean) {
        val scheduler = context.getSystemService(JobScheduler::class.java) ?: return
        if (!enabled) { scheduler.cancel(JOB_ID); return }
        // getPendingJob и периодичность с «окном» — Android 7+; на 6 — список задач и периодичность без окна.
        val pending = if (Build.VERSION.SDK_INT >= Build.VERSION_CODES.N) scheduler.getPendingJob(JOB_ID) != null
            else scheduler.allPendingJobs.any { it.id == JOB_ID }
        if (pending) return
        val builder = JobInfo.Builder(JOB_ID, ComponentName(context, ScheduleWatchJob::class.java))
            .setRequiredNetworkType(JobInfo.NETWORK_TYPE_ANY)
            .setPersisted(true)
        if (Build.VERSION.SDK_INT >= Build.VERSION_CODES.N) builder.setPeriodic(3 * 60 * 60 * 1000L, 30 * 60 * 1000L)
        else builder.setPeriodic(3 * 60 * 60 * 1000L)
        scheduler.schedule(builder.build())
    }

    private const val JOB_NOW = 7_301
    /** Не чаще раза в 15 минут: виджет перерисовывается часто, а сеть — не бесплатная. */
    const val REFRESH_THROTTLE_MS = 15 * 60_000L
    /** Нажатие ↻ в виджете — человек ждёт ответа, поэтому для него порог 15 секунд, а не 15 минут. */
    const val FORCED_THROTTLE_MS = 15_000L
    fun refreshAllowed(last: Long, now: Long, throttle: Long = REFRESH_THROTTLE_MS) = last <= 0L || now - last !in 0 until throttle
    /** Внеочередное обновление в фоне (его просит виджет, когда на сегодня нет данных или им больше получаса). */
    fun requestRefresh(context: Context, store: SecretStore, now: Long = System.currentTimeMillis(), force: Boolean = false) {
        if (!refreshAllowed(store.get("widget.refresh.at")?.toLongOrNull() ?: 0L, now, if (force) FORCED_THROTTLE_MS else REFRESH_THROTTLE_MS)) return
        val scheduler = context.getSystemService(JobScheduler::class.java) ?: return
        store.put("widget.refresh.at", now.toString())
        scheduler.schedule(JobInfo.Builder(JOB_NOW, ComponentName(context, ScheduleWatchJob::class.java))
            .setRequiredNetworkType(JobInfo.NETWORK_TYPE_ANY).setOverrideDeadline(2 * 60_000L).build())
    }

    /** Сравнение дня с прошлым снимком: что появилось и что пропало. Пустой список — без изменений. */
    fun describe(old: List<Lesson>, new: List<Lesson>): List<String> {
        val before = old.associateBy { it.signature }; val after = new.associateBy { it.signature }
        val added = new.filter { it.signature !in before }
        val removed = old.filter { it.signature !in after }
        val lines = mutableListOf<String>()
        for (lesson in added) {
            val moved = removed.firstOrNull { it.name == lesson.name }
            lines += if (moved != null) "«${lesson.name}»: ${moved.start} → ${lesson.start}" +
                (if (lesson.room.isNotBlank() && lesson.room != moved.room) ", ауд. ${lesson.room}" else "")
            else "добавлена «${lesson.name}» в ${lesson.start}"
        }
        for (lesson in removed) if (added.none { it.name == lesson.name }) lines += "убрана «${lesson.name}» (${lesson.start})"
        return lines
    }

    private fun snapshot(days: Map<LocalDate, List<Lesson>>) = JSONObject().apply {
        days.forEach { (day, lessons) -> put(day.toString(), JSONArray(lessons.map(Lesson::toJson))) }
    }

    /**
     * Одна проверка. [afterFetch] получает свежие дни (кэш, виджет и напоминания обновляются там). Возвращает тексты
     * изменений, уже показанные уведомлением; без включённой настройки изменения не ищем, но расписание всё равно обновляем.
     */
    suspend fun check(context: Context, store: SecretStore, fetch: suspend (String, String, LocalDate, LocalDate) -> Map<LocalDate, List<Lesson>>,
                      today: LocalDate = watchDay(),
                      afterFetch: suspend (Map<LocalDate, List<Lesson>>) -> Unit = {}): List<String> {
        val settings = UiSettings.from(JSONObject(store.get("settings") ?: "{}"))
        val group = store.get("group").orEmpty()
        val institution = store.get("institution") ?: "sibsutis"
        if (group.isBlank()) return emptyList()
        val fresh = fetch(institution, group, today, today.plusDays(DAYS - 1))
        // Выход из аккаунта или смена группы, пока проверка была в сети: прежние дни не применяем — ни виджет
        // с напоминаниями (afterFetch), ни снимок для сравнения, ни уведомление «Изменения в расписании» (AND-1-07).
        currentCoroutineContext().ensureActive()
        if (store.get("group").orEmpty() != group || (store.get("institution") ?: "sibsutis") != institution) return emptyList()
        afterFetch(fresh)
        if (!settings.scheduleChanges) return emptyList()
        val key = "$institution|$group"
        val previous = if (store.get("watch.key") == key) runCatching { JSONObject(store.get("watch.snapshot") ?: "{}") }.getOrNull() else null
        val changes = mutableListOf<String>()
        if (previous != null) for ((day, lessons) in fresh.toSortedMap()) {
            val old = previous.optJSONArray(day.toString()) ?: continue   // день раньше не видели — не с чем сравнивать
            val lines = describe((0 until old.length()).mapNotNull { old.optJSONObject(it)?.let(Lesson::from) }, lessons)
            if (lines.isNotEmpty()) changes += "${day.ru("EE, d MMMM").replaceFirstChar { it.uppercase() }}: " + lines.joinToString("; ")
        }
        currentCoroutineContext().ensureActive()
        store.put("watch.key", key)
        store.put("watch.snapshot", snapshot(fresh).toString())
        if (changes.isNotEmpty()) notify(context, group, changes)
        return changes
    }

    private fun notify(context: Context, group: String, changes: List<String>) {
        if (!LessonReminders.canNotify(context)) return
        val manager = context.getSystemService(NotificationManager::class.java) ?: return
        Tr.init(context)
        if (Build.VERSION.SDK_INT >= Build.VERSION_CODES.O) {    // каналы — Android 8+
            manager.createNotificationChannel(
                NotificationChannel(CHANNEL, Tr.t("Изменения в расписании"), NotificationManager.IMPORTANCE_DEFAULT)
                    .apply { description = Tr.t("Когда пару перенесли или заменили") })
        }
        val open = PendingIntent.getActivity(context, JOB_ID, Intent(context, MainActivity::class.java)
            .setData(android.net.Uri.parse("timora://schedule")).addFlags(Intent.FLAG_ACTIVITY_NEW_TASK or Intent.FLAG_ACTIVITY_SINGLE_TOP),
            PendingIntent.FLAG_IMMUTABLE)
        val shown = changes.map { Tr.subject(Tr.t(it)) }
        val text = shown.joinToString("\n")
        val notification = NotificationCompat.Builder(context, CHANNEL)
            .setSmallIcon(R.drawable.ic_stat_timora)
            .setContentTitle(Tr.t("Изменения в расписании · $group"))
            .setContentText(shown.first())
            .setStyle(NotificationCompat.BigTextStyle().bigText(text))
            .setAutoCancel(true)
            .setContentIntent(open)
            .build()
        try { NotificationManagerCompat.from(context).notify(JOB_ID, notification) } catch (_: SecurityException) { }
    }
}

/** Фоновое обновление по расписанию JobScheduler: только при сети, завершается само. */
class ScheduleWatchJob : JobService() {
    private var job: Job? = null
    override fun onStartJob(params: JobParameters): Boolean {
        job = CoroutineScope(Dispatchers.IO).launch {
            val ok = runCatching {
                val context = applicationContext
                val store = KeystoreStore(context)
                val transport = HttpTransport(BuildConfig.API_BASE, BuildConfig.API_FALLBACK, extras = listOf(BuildConfig.API_NSK, BuildConfig.API_NL_ALIAS, BuildConfig.API_EDGE),
                    backgroundActivity = true).apply { persistIn(store) }
                val api = TimoraApi(DeviceSession(store, transport), transport)
                // Тот же кэш, что у приложения: открыв его, человек сразу видит свежие дни без ожидания сети.
                val repository = ScheduleRepository(this, store,
                    fetch = { api.lessons(it.institution, it.group, it.date) },
                    fetchRange = { api.lessonsRange(it.institution, it.group, it.from, it.to) })
                val today = ScheduleWatch.watchDay()
                ScheduleWatch.check(context, store, { institution, group, from, to ->
                    repository.refreshRange(institution, group, from, to) ?: api.lessonsRange(institution, group, from, to)
                }, today) { fresh ->
                    runCatching { com.timora.nativeapp.widget.ScheduleWidget.updateAll(context) }
                    val settings = UiSettings.from(JSONObject(store.get("settings") ?: "{}"))
                    LessonReminders.reschedule(context, fresh[today].orEmpty(), fresh[today.plusDays(1)].orEmpty(),
                        settings.reminderMinutes, settings.reminders)
                }
            }.isSuccess
            jobFinished(params, !ok)
        }
        return true
    }
    override fun onStopJob(params: JobParameters): Boolean { job?.cancel(); return true }
}

/**
 * Телефон перезагрузили: AlarmManager пуст, напоминания о парах и тикер виджета молчали бы, пока не откроют
 * приложение или не сработает фоновая задача (до трёх часов). Возвращаем их по кэшу, без сети.
 */
class BootReceiver : BroadcastReceiver() {
    override fun onReceive(context: Context, intent: Intent) {
        if (intent.action != Intent.ACTION_BOOT_COMPLETED) return
        // Кэш читается через Keystore и диск — не на главном потоке; goAsync даёт приёмнику досчитать после onReceive.
        val pending = goAsync()
        CoroutineScope(Dispatchers.IO).launch {
            try {
                val store = KeystoreStore(context)
                ScheduleWatch.restoreAfterBoot(store, ScheduleRepository(this, store, fetch = { emptyList() }),
                    reschedule = { today, tomorrow, lead, enabled -> LessonReminders.reschedule(context, today, tomorrow, lead, enabled) },
                    widgets = { com.timora.nativeapp.widget.WidgetTicker.schedule(context) })
                RetakeReminders.restore(context)
            } finally { pending.finish() }
        }
    }
}
