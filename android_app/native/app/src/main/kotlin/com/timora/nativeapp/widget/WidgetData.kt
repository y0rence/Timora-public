package com.timora.nativeapp.widget

import android.content.Context
import com.timora.nativeapp.data.KeystoreStore
import com.timora.nativeapp.data.Lesson
import com.timora.nativeapp.data.ScheduleKey
import com.timora.nativeapp.data.TeacherMode
import com.timora.nativeapp.data.WidgetModel
import com.timora.nativeapp.data.objects
import com.timora.nativeapp.i18n.Tr
import org.json.JSONArray
import org.json.JSONObject
import java.time.LocalDate
import java.time.LocalTime

/**
 * Всё, что виджеты читают с телефона: зашифрованный кэш приложения (сами в сеть они не ходят — обновляет фоновая задача)
 * и выбранный в виджете день. Выбор дня — не секрет, он лежит в обычных настройках и привязан к номеру виджета.
 */
internal object WidgetData {
    private const val PREFS = "timora.widget"
    private const val MAX_SHIFT = 30

    fun offset(context: Context, widgetId: Int): Int = context.getSharedPreferences(PREFS, Context.MODE_PRIVATE).getInt("day.$widgetId", 0)
    fun setOffset(context: Context, widgetId: Int, value: Int) {
        context.getSharedPreferences(PREFS, Context.MODE_PRIVATE).edit().putInt("day.$widgetId", value.coerceIn(-MAX_SHIFT, MAX_SHIFT)).apply()
    }
    fun clear(context: Context, widgetId: Int) { context.getSharedPreferences(PREFS, Context.MODE_PRIVATE).edit().remove("day.$widgetId").apply() }

    private fun nowMinutes() = LocalTime.now().let { it.hour * 60 + it.minute }

    private class Snapshot(val store: KeystoreStore) {
        val settings = runCatching { JSONObject(store.get("settings") ?: "{}") }.getOrDefault(JSONObject())
        val enabled get() = settings.optBoolean("widget")
        // Режим преподавателя: виджет показывает то же объединённое расписание, что и приложение (data/TeacherMode.kt).
        val group = store.get(TeacherMode.SOURCE_KEY)?.takeIf(String::isNotBlank) ?: store.get("group").orEmpty()
        val institution = store.get("institution") ?: "sibsutis"
        fun key(date: LocalDate) = ScheduleKey(institution, group, date)
        fun lessons(date: LocalDate): List<Lesson>? =
            if (group.isBlank()) null else store.get(key(date).storageKey)?.let { JSONArray(it).objects().map(Lesson::from) }
        fun fetchedAt(date: LocalDate): Long? = if (group.isBlank()) null else store.get(key(date).storageKey + "@t")?.toLongOrNull()
    }

    /** Содержимое списка дня [widgetId] с учётом выбранного там дня. Любая ошибка чтения — понятное сообщение, а не пустота. */
    fun day(context: Context, widgetId: Int, today: LocalDate = LocalDate.now()): WidgetModel.DayContent {
        Tr.init(context)
        val date = today.plusDays(offset(context, widgetId).toLong())
        val dateText = WidgetModel.dateText(date, today)
        return try {
            val snapshot = Snapshot(KeystoreStore(context))
            WidgetModel.day(snapshot.enabled, snapshot.group, snapshot.lessons(date), snapshot.fetchedAt(date), date, today, nowMinutes(),
                dateText = dateText)
        } catch (_: Exception) {
            WidgetModel.DayContent("Timora", dateText, emptyList(), "Не удалось прочитать расписание. Откройте Timora.", "", false)
        }
    }

    fun next(context: Context, today: LocalDate = LocalDate.now()): WidgetModel.NextContent = try {
        val snapshot = Snapshot(KeystoreStore(context))
        WidgetModel.next(snapshot.enabled, snapshot.group, snapshot.lessons(today), snapshot.fetchedAt(today), nowMinutes(),
            tomorrow = snapshot.lessons(today.plusDays(1)))
    } catch (_: Exception) {
        WidgetModel.NextContent("Timora", "Ошибка", "Не удалось прочитать расписание", "", "", "", "Откройте Timora", false)
    }

    /** Лежит ли в кэше сегодняшний день: нужно будильнику обновлений. */
    fun todayLessons(context: Context, today: LocalDate = LocalDate.now()): List<Lesson>? =
        runCatching { Snapshot(KeystoreStore(context)).lessons(today) }.getOrNull()

    fun certificates(context: Context): WidgetModel.CertContent = try {
        val store = KeystoreStore(context)
        val settings = Snapshot(store)
        val items = store.get("certificates.cache")?.let { raw -> JSONArray(raw).objects().map { it.optString("text") to it.optString("stage", "submitted") } }
        WidgetModel.certificates(settings.enabled, store.get("account") != null,
            store.get("eios.login").orEmpty().isNotBlank() && store.get("eios.password").orEmpty().isNotBlank(), items)
    } catch (_: Exception) {
        WidgetModel.CertContent("Справки", "Не удалось прочитать", emptyList(), "Откройте Timora")
    }

    /** Есть ли что просить у фоновой задачи: виджет включён и выбрана группа. */
    fun wantsRefresh(context: Context): Boolean = runCatching { Snapshot(KeystoreStore(context)).let { it.enabled && it.group.isNotBlank() } }.getOrDefault(false)
}
