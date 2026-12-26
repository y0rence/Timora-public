package com.timora.nativeapp.widget

import com.timora.nativeapp.i18n.Tr
import android.app.PendingIntent
import android.appwidget.AppWidgetManager
import android.appwidget.AppWidgetProvider
import android.content.ComponentName
import android.content.Context
import android.content.Intent
import android.net.Uri
import android.os.Build
import android.widget.RemoteViews
import android.widget.RemoteViewsService
import com.timora.nativeapp.MainActivity
import com.timora.nativeapp.R
import com.timora.nativeapp.data.KeystoreStore
import com.timora.nativeapp.data.WidgetModel
import com.timora.nativeapp.reminders.ScheduleWatch

/** Нажатие на виджет открывает приложение на нужном экране: `timora://schedule`, `timora://profile` и т. д. */
private fun openApp(context: Context, route: String, requestCode: Int): PendingIntent = PendingIntent.getActivity(context, requestCode,
    Intent(context, MainActivity::class.java).setData(Uri.parse("timora://$route")).addFlags(Intent.FLAG_ACTIVITY_NEW_TASK or Intent.FLAG_ACTIVITY_SINGLE_TOP),
    PendingIntent.FLAG_UPDATE_CURRENT or PendingIntent.FLAG_IMMUTABLE)

/**
 * Виджет «Расписание»: пары выбранного дня списком — что прошло, что идёт и что дальше. Стрелки листают дни, ↻ просит
 * свежие данные, нажатие на пару открывает расписание. Сам в сеть не ходит: читает зашифрованный кэш приложения.
 */
class ScheduleWidget : AppWidgetProvider() {
    override fun onUpdate(context: Context, manager: AppWidgetManager, ids: IntArray) {
        val app = context.applicationContext
        ids.forEach { render(app, manager, it) }
        WidgetTicker.schedule(app)
    }
    override fun onDeleted(context: Context, ids: IntArray) { ids.forEach { WidgetData.clear(context, it) } }
    override fun onEnabled(context: Context) { WidgetTicker.schedule(context.applicationContext) }
    override fun onDisabled(context: Context) { WidgetTicker.schedule(context.applicationContext) }
    override fun onReceive(context: Context, intent: Intent) {
        val id = intent.getIntExtra(AppWidgetManager.EXTRA_APPWIDGET_ID, AppWidgetManager.INVALID_APPWIDGET_ID)
        val app = context.applicationContext
        when (intent.action) {
            ACTION_SHIFT -> if (id != AppWidgetManager.INVALID_APPWIDGET_ID) {
                val delta = intent.getIntExtra(EXTRA_DELTA, 0)
                WidgetData.setOffset(app, id, if (delta == 0) 0 else WidgetData.offset(app, id) + delta)   // 0 — вернуться к сегодняшнему дню
                render(app, AppWidgetManager.getInstance(app), id)
            }
            ACTION_REFRESH -> {
                // ↻: просим фоновую задачу, не чаще раза в 15 секунд, и сразу перерисовываем то, что есть.
                runCatching { ScheduleWatch.requestRefresh(app, KeystoreStore(app), force = true) }
                updateAll(app)
            }
            else -> super.onReceive(context, intent)
        }
    }

    companion object {
        const val ACTION_SHIFT = "com.timora.nativeapp.widget.SHIFT"
        const val ACTION_REFRESH = "com.timora.nativeapp.widget.REFRESH"
        const val EXTRA_DELTA = "delta"

        internal fun broadcast(context: Context, id: Int, action: String, delta: Int = 0) = PendingIntent.getBroadcast(context,
            id * 10 + (delta + 1) + if (action == ACTION_REFRESH) 5 else 0,
            Intent(context, ScheduleWidget::class.java).setAction(action).putExtra(AppWidgetManager.EXTRA_APPWIDGET_ID, id).putExtra(EXTRA_DELTA, delta),
            PendingIntent.FLAG_UPDATE_CURRENT or PendingIntent.FLAG_IMMUTABLE)

        fun render(context: Context, manager: AppWidgetManager, id: Int) {
            val content = WidgetData.day(context, id)
            manager.updateAppWidget(id, WidgetViews.schedule(context, id, content, WidgetData.offset(context, id) != 0))
            manager.notifyAppWidgetViewDataChanged(id, R.id.widget_list)
            // Данных на сегодня нет или им больше получаса — просим фоновую задачу (не чаще раза в 15 минут).
            if (content.needsRefresh && WidgetData.wantsRefresh(context)) runCatching { ScheduleWatch.requestRefresh(context, KeystoreStore(context)) }
        }

        /** Обновляет все три виджета и ставит следующий будильник; вызывают приложение, фоновая задача и сам будильник. */
        fun updateAll(context: Context) {
            val app = context.applicationContext
            val manager = AppWidgetManager.getInstance(app)
            manager.getAppWidgetIds(ComponentName(app, ScheduleWidget::class.java)).forEach { render(app, manager, it) }
            NextLessonWidget.renderAll(app, manager)
            CertificatesWidget.renderAll(app, manager)
            WidgetTicker.schedule(app)
        }
        fun requestPin(context: Context): Boolean {
            if (Build.VERSION.SDK_INT < 26) return false
            val manager = AppWidgetManager.getInstance(context)
            if (!manager.isRequestPinAppWidgetSupported) return false
            return manager.requestPinAppWidget(ComponentName(context, ScheduleWidget::class.java), null, null)
        }
    }
}

/** Виджет «Следующая пара»: крупно, что идёт или что дальше, и обратный отсчёт. */
class NextLessonWidget : AppWidgetProvider() {
    override fun onUpdate(context: Context, manager: AppWidgetManager, ids: IntArray) {
        val app = context.applicationContext
        render(app, manager, ids)
        WidgetTicker.schedule(app)
    }
    override fun onEnabled(context: Context) { WidgetTicker.schedule(context.applicationContext) }
    override fun onDisabled(context: Context) { WidgetTicker.schedule(context.applicationContext) }
    override fun onAppWidgetOptionsChanged(context: Context, manager: AppWidgetManager, id: Int, options: android.os.Bundle) {
        render(context.applicationContext, manager, intArrayOf(id))
    }
    companion object {
        fun renderAll(context: Context, manager: AppWidgetManager) {
            val ids = manager.getAppWidgetIds(ComponentName(context, NextLessonWidget::class.java))
            if (ids.isNotEmpty()) render(context, manager, ids)
        }
        private fun render(context: Context, manager: AppWidgetManager, ids: IntArray) {
            val content = WidgetData.next(context)
            ids.forEach { id ->
                val wide = manager.getAppWidgetOptions(id).getInt(AppWidgetManager.OPTION_APPWIDGET_MIN_WIDTH) >= 200
                manager.updateAppWidget(id, WidgetViews.next(context, content, showFollowing = wide))
            }
            if (content.needsRefresh && WidgetData.wantsRefresh(context)) runCatching { ScheduleWatch.requestRefresh(context, KeystoreStore(context)) }
        }
    }
}

/** Виджет «Справки»: последние заявки из ЭИОС и этап каждой — как виджет справок в iOS. */
class CertificatesWidget : AppWidgetProvider() {
    override fun onUpdate(context: Context, manager: AppWidgetManager, ids: IntArray) {
        render(context.applicationContext, manager, ids)
    }
    companion object {
        fun renderAll(context: Context, manager: AppWidgetManager) {
            val ids = manager.getAppWidgetIds(ComponentName(context, CertificatesWidget::class.java))
            if (ids.isNotEmpty()) render(context, manager, ids)
        }
        private fun render(context: Context, manager: AppWidgetManager, ids: IntArray) {
            val views = WidgetViews.certificates(context, WidgetData.certificates(context))
            ids.forEach { manager.updateAppWidget(it, views) }
        }
    }
}

/** Данные для списка пар: у каждого виджета свой список (адаптер привязан к номеру виджета в адресе намерения). */
class LessonListService : RemoteViewsService() {
    override fun onGetViewFactory(intent: Intent): RemoteViewsFactory =
        Factory(applicationContext, intent.getIntExtra(AppWidgetManager.EXTRA_APPWIDGET_ID, AppWidgetManager.INVALID_APPWIDGET_ID))

    private class Factory(private val context: Context, private val widgetId: Int) : RemoteViewsFactory {
        private var rows: List<WidgetModel.Row> = emptyList()
        override fun onCreate() {}
        override fun onDataSetChanged() { rows = WidgetData.day(context, widgetId).rows }
        override fun onDestroy() { rows = emptyList() }
        override fun getCount() = rows.size
        override fun getViewAt(position: Int): RemoteViews =
            rows.getOrNull(position)?.let { WidgetViews.row(context, it) } ?: RemoteViews(context.packageName, R.layout.widget_lesson_row)
        override fun getLoadingView(): RemoteViews? = null
        override fun getViewTypeCount() = 1
        override fun getItemId(position: Int) = position.toLong()
        override fun hasStableIds() = false
    }
}

/** Построение разметки виджетов отдельно от провайдеров: его же вызывает проверка внешнего вида в инструментальном тесте. */
internal object WidgetViews {
    fun schedule(context: Context, id: Int, content: WidgetModel.DayContent, shifted: Boolean) = RemoteViews(context.packageName, R.layout.schedule_widget).apply {
        Tr.init(context)
        setTextViewText(R.id.widget_title, Tr.t(content.title))
        setTextViewText(R.id.widget_date, Tr.t(content.date))
        setTextViewText(R.id.widget_footer, Tr.t(content.footer))
        setTextViewText(R.id.widget_empty, Tr.t(content.message.orEmpty()))
        setRemoteAdapter(R.id.widget_list, Intent(context, LessonListService::class.java)
            .putExtra(AppWidgetManager.EXTRA_APPWIDGET_ID, id).apply { data = Uri.parse(toUri(Intent.URI_INTENT_SCHEME)) })
        setEmptyView(R.id.widget_list, R.id.widget_empty)
        setScrollPosition(R.id.widget_list, content.focus)       // в тесной рамке — с текущей пары, а не с первой прошедшей
        // Нажатие на пару — расписание; шаблон должен быть изменяемым, чтобы подставлять заготовку из строки списка.
        setPendingIntentTemplate(R.id.widget_list, PendingIntent.getActivity(context, 7_310,
            Intent(context, MainActivity::class.java).setData(Uri.parse("timora://schedule")).addFlags(Intent.FLAG_ACTIVITY_NEW_TASK or Intent.FLAG_ACTIVITY_SINGLE_TOP),
            PendingIntent.FLAG_UPDATE_CURRENT or if (Build.VERSION.SDK_INT >= 31) PendingIntent.FLAG_MUTABLE else 0))
        // Не сегодняшний день: нажатие на дату возвращает к сегодняшнему, иначе открывает приложение.
        setOnClickPendingIntent(R.id.widget_open, if (shifted) ScheduleWidget.broadcast(context, id, ScheduleWidget.ACTION_SHIFT, 0) else openApp(context, "schedule", 7_311))
        setOnClickPendingIntent(R.id.widget_prev, ScheduleWidget.broadcast(context, id, ScheduleWidget.ACTION_SHIFT, -1))
        setOnClickPendingIntent(R.id.widget_next, ScheduleWidget.broadcast(context, id, ScheduleWidget.ACTION_SHIFT, 1))
        setOnClickPendingIntent(R.id.widget_refresh, ScheduleWidget.broadcast(context, id, ScheduleWidget.ACTION_REFRESH))
    }

    fun row(context: Context, row: WidgetModel.Row): RemoteViews {
        val ink = context.getColor(R.color.widget_ink); val muted = context.getColor(R.color.widget_ink2)
        val past = row.state == WidgetModel.RowState.PAST
        Tr.init(context)
        return RemoteViews(context.packageName, R.layout.widget_lesson_row).apply {
            setTextViewText(R.id.row_time, row.start)
            setTextViewText(R.id.row_title, Tr.subject(row.title))
            setTextViewText(R.id.row_detail, Tr.t(row.detail))
            setTextColor(R.id.row_time, if (past) muted else ink)
            setTextColor(R.id.row_title, if (past) muted else ink)
            setTextViewText(R.id.row_badge, Tr.t(when (row.state) { WidgetModel.RowState.NOW -> "СЕЙЧАС"; WidgetModel.RowState.NEXT -> "ДАЛЕЕ"; else -> "" }))
            setInt(R.id.row_root, "setBackgroundResource", if (row.state == WidgetModel.RowState.NOW) R.drawable.widget_row_now else R.drawable.widget_row_plain)
            setOnClickFillInIntent(R.id.row_root, Intent())
        }
    }

    fun next(context: Context, content: WidgetModel.NextContent, showFollowing: Boolean = false) = RemoteViews(context.packageName, R.layout.next_lesson_widget).apply {
        Tr.init(context)
        setTextViewText(R.id.widget_title, Tr.t(content.title))
        setTextViewText(R.id.widget_label, Tr.t(content.label))
        setTextViewText(R.id.widget_name, Tr.subject(content.name))
        setTextViewText(R.id.widget_countdown, Tr.t(content.countdown))
        setTextViewText(R.id.widget_detail, Tr.t(listOf(content.time, content.place).filter(String::isNotBlank).joinToString(" · ")))
        setTextViewText(R.id.widget_following, Tr.t(content.following))
        setViewVisibility(R.id.widget_following,
            if (showFollowing && content.following.isNotBlank()) android.view.View.VISIBLE else android.view.View.GONE)
        setOnClickPendingIntent(R.id.widget_root, openApp(context, "schedule", 7_312))
    }

    fun certificates(context: Context, content: WidgetModel.CertContent): RemoteViews {
        val ok = context.getColor(R.color.widget_ok); val warn = context.getColor(R.color.widget_warn)
        val bad = context.getColor(R.color.widget_bad); val muted = context.getColor(R.color.widget_ink2)
        Tr.init(context)
        return RemoteViews(context.packageName, R.layout.certificates_widget).apply {
            setTextViewText(R.id.widget_title, Tr.t(content.title))
            setTextViewText(R.id.widget_headline, Tr.t(content.headline))
            setTextViewText(R.id.widget_footer, Tr.t(content.footer))
            listOf(R.id.cert_1, R.id.cert_2, R.id.cert_3).forEachIndexed { index, viewId ->
                val row = content.rows.getOrNull(index)
                setViewVisibility(viewId, if (row == null) android.view.View.GONE else android.view.View.VISIBLE)
                if (row != null) {
                    // Название обычным цветом, этап — цветом и полужирным: в одну строку, без переносов на тесном виджете.
                    val stage = when (row.stage) { "ready" -> ok; "rejected" -> bad; "issued" -> muted; else -> warn }
                    // Этап первым: если строка не помещается, сокращается название справки, а не «Готова» или «Отклонена».
                    val text = android.text.SpannableStringBuilder(Tr.t(row.status))
                    text.setSpan(android.text.style.ForegroundColorSpan(stage), 0, text.length, android.text.Spanned.SPAN_EXCLUSIVE_EXCLUSIVE)
                    text.setSpan(android.text.style.StyleSpan(android.graphics.Typeface.BOLD), 0, text.length, android.text.Spanned.SPAN_EXCLUSIVE_EXCLUSIVE)
                    text.append("  ").append(Tr.subject(row.title))
                    setTextViewText(viewId, text)
                }
            }
            setOnClickPendingIntent(R.id.widget_root, openApp(context, "profile", 7_313))
        }
    }
}
