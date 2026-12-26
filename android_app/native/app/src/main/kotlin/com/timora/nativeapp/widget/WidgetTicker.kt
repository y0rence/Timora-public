package com.timora.nativeapp.widget

import android.app.AlarmManager
import android.app.PendingIntent
import android.appwidget.AppWidgetManager
import android.content.BroadcastReceiver
import android.content.ComponentName
import android.content.Context
import android.content.Intent
import com.timora.nativeapp.data.WidgetModel
import java.time.LocalDateTime

/**
 * Свой будильник виджетов: система обновляет их не чаще раза в 30 минут, а «через 25 мин» и «идёт сейчас» должны меняться
 * вовремя. Обновление — на границе пар и раз в 10 минут в течение учебного дня (см. [WidgetModel.nextTick]); без
 * установленных виджетов будильника нет. Неточный (`set`): разрешение на точные будильники не нужно.
 */
internal object WidgetTicker {
    private const val REQUEST = 7_302
    private fun pending(context: Context) = PendingIntent.getBroadcast(context, REQUEST,
        Intent(context, WidgetTickReceiver::class.java), PendingIntent.FLAG_UPDATE_CURRENT or PendingIntent.FLAG_IMMUTABLE)

    private fun installed(context: Context): Boolean {
        val manager = AppWidgetManager.getInstance(context)
        return listOf(ScheduleWidget::class.java, NextLessonWidget::class.java, CertificatesWidget::class.java)
            .any { manager.getAppWidgetIds(ComponentName(context, it)).isNotEmpty() }
    }

    fun schedule(context: Context) {
        val alarms = context.getSystemService(AlarmManager::class.java) ?: return
        if (!installed(context)) { alarms.cancel(pending(context)); return }
        val moment = WidgetModel.nextTick(WidgetData.todayLessons(context), LocalDateTime.now())
        alarms.set(AlarmManager.RTC, moment, pending(context))
    }
}

/** Сработал будильник: перерисовываем виджеты — заодно ставится следующий. */
class WidgetTickReceiver : BroadcastReceiver() {
    override fun onReceive(context: Context, intent: Intent) { ScheduleWidget.updateAll(context) }
}
