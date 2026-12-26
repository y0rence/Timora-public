package com.timora.nativeapp

import android.content.Context
import android.content.res.Configuration
import android.graphics.Bitmap
import android.graphics.Canvas
import android.view.ContextThemeWrapper
import android.view.View
import android.view.ViewGroup
import android.widget.BaseAdapter
import android.widget.FrameLayout
import android.widget.ListView
import android.widget.RemoteViews
import androidx.test.platform.app.InstrumentationRegistry
import androidx.test.ext.junit.runners.AndroidJUnit4
import com.timora.nativeapp.data.Lesson
import com.timora.nativeapp.data.WidgetModel
import com.timora.nativeapp.i18n.AppLanguage
import com.timora.nativeapp.i18n.Dictionary
import com.timora.nativeapp.i18n.Tr
import com.timora.nativeapp.widget.WidgetData
import com.timora.nativeapp.widget.WidgetViews
import org.junit.Assert.assertEquals
import org.junit.Assert.assertTrue
import org.junit.Test
import org.junit.runner.RunWith
import java.io.File
import java.time.LocalDate
import java.time.LocalDateTime
import java.time.ZoneId

/** Снимки виджетов в светлой и тёмной теме: проверяем разметку, цвета и размеры глазами (qa/widgets в файлах приложения). */
@RunWith(AndroidJUnit4::class)
class WidgetRenderTest {
    private val target: Context get() = InstrumentationRegistry.getInstrumentation().targetContext
    private val zone = ZoneId.of("Asia/Novosibirsk")
    private val today = LocalDate.of(2026, 10, 13)
    private fun ms(h: Int, m: Int) = LocalDateTime.of(2026, 10, 13, h, m).atZone(zone).toInstant().toEpochMilli()
    private val lessons = listOf(
        Lesson("08:00", "09:35", "Физика", type = "Лекция", room = "100"),
        Lesson("09:50", "11:25", "Математический анализ", type = "Практика", room = "422"),
        Lesson("11:40", "13:15", "Программирование на языке Java", room = "419", type = "Лабораторная"),
        Lesson("13:45", "15:20", "ООП"),
    )

    private fun themed(dark: Boolean): Context {
        val config = Configuration(target.resources.configuration).apply {
            uiMode = (uiMode and Configuration.UI_MODE_NIGHT_MASK.inv()) or (if (dark) Configuration.UI_MODE_NIGHT_YES else Configuration.UI_MODE_NIGHT_NO)
        }
        return ContextThemeWrapper(target.createConfigurationContext(config), android.R.style.Theme_Material_Light)
    }

    private fun shoot(name: String, dark: Boolean, widthDp: Int, heightDp: Int, build: (Context) -> RemoteViews, fill: (Context, View) -> Unit = { _, _ -> }) {
        val context = themed(dark)
        val density = context.resources.displayMetrics.density
        val width = (widthDp * density).toInt(); val height = (heightDp * density).toInt()
        var bitmap: Bitmap? = null
        InstrumentationRegistry.getInstrumentation().runOnMainSync {
            val parent = FrameLayout(context)
            val view = build(context).apply(context, parent)
            fill(context, view)
            parent.setBackgroundColor(if (dark) 0xFF0E0E10.toInt() else 0xFFE9EDF2.toInt())          // подложка «обоев»
            parent.addView(view, FrameLayout.LayoutParams(width, height))
            val full = FrameLayout.LayoutParams(width + 24, height + 24)
            parent.measure(View.MeasureSpec.makeMeasureSpec(width + 24, View.MeasureSpec.EXACTLY), View.MeasureSpec.makeMeasureSpec(height + 24, View.MeasureSpec.EXACTLY))
            parent.layout(0, 0, width + 24, height + 24)
            bitmap = Bitmap.createBitmap(width + 24, height + 24, Bitmap.Config.ARGB_8888).also { parent.draw(Canvas(it)) }
            full.hashCode()
        }
        val dir = File(target.filesDir, "qa/widgets").apply { mkdirs() }
        File(dir, "$name-${if (dark) "dark" else "light"}.png").outputStream().use { bitmap!!.compress(Bitmap.CompressFormat.PNG, 100, it) }
    }

    private fun schedule(now: Int, date: LocalDate = today, list: List<Lesson>? = lessons, message: Boolean = false): (Context) -> RemoteViews = { context ->
        Tr.init(context)
        val content = WidgetModel.day(true, "ИП-514", list, ms(9, 55), date, today, now, ms(10, 0), zone, WidgetModel.dateText(date, today))
        WidgetViews.schedule(context, 1, content, date != today)
    }
    private fun listFill(now: Int, date: LocalDate = today, list: List<Lesson>? = lessons): (Context, View) -> Unit = { context, view ->
        val content = WidgetModel.day(true, "ИП-514", list, ms(9, 55), date, today, now, ms(10, 0), zone, WidgetModel.dateText(date, today))
        val listView = view.findViewById<ListView>(R.id.widget_list)
        listView.adapter = object : BaseAdapter() {
            override fun getCount() = content.rows.size
            override fun getItem(position: Int) = content.rows[position]
            override fun getItemId(position: Int) = position.toLong()
            override fun getView(position: Int, convertView: View?, parent: ViewGroup): View = WidgetViews.row(context, content.rows[position]).apply(context, parent)
        }
        view.findViewById<View>(R.id.widget_empty).visibility = if (content.rows.isEmpty()) View.VISIBLE else View.GONE
    }

    @Test fun coldScheduleLoadsSavedLanguageBeforeFormattingDate() {
        val saved = Tr.savedChoice(target)
        try {
            Tr.choose(target, "en")
            Tr.use(AppLanguage.RU, Dictionary.RUSSIAN)
            assertEquals("Today, 13 October", WidgetData.day(target, 1, today).date)
        } finally {
            Tr.choose(target, saved)
        }
    }

    @Test fun rendersAllWidgetsInBothThemes() {
        for (dark in listOf(false, true)) {
            shoot("schedule", dark, 300, 230, schedule(600), listFill(600))
            shoot("schedule-small", dark, 300, 130, schedule(600), listFill(600))
            shoot("schedule-tomorrow", dark, 300, 230, schedule(600, today.plusDays(1)), listFill(600, today.plusDays(1)))
            shoot("schedule-empty", dark, 300, 160, schedule(600, list = emptyList()), listFill(600, list = emptyList()))
            shoot("next-now", dark, 150, 150, { WidgetViews.next(it, WidgetModel.next(true, "ИП-514", lessons, ms(9, 55), 600, ms(10, 0), zone)) })
            shoot("next-soon", dark, 150, 150, { WidgetViews.next(it, WidgetModel.next(true, "ИП-514", lessons, ms(9, 55), 690, ms(11, 30), zone)) })
            shoot("next-done", dark, 150, 150, { WidgetViews.next(it, WidgetModel.next(true, "ИП-514", lessons, ms(9, 55), 960, ms(16, 0), zone)) })
            shoot("certs", dark, 220, 150, { WidgetViews.certificates(it, WidgetModel.certificates(true, true, true,
                listOf("Справка по месту требования" to "ready", "Справка в военкомат" to "processing", "Справка о стипендии" to "rejected"))) })
            shoot("certs-signin", dark, 220, 110, { WidgetViews.certificates(it, WidgetModel.certificates(true, false, false, null)) })
        }
        val dir = File(target.filesDir, "qa/widgets")
        assertTrue(dir.listFiles().orEmpty().size >= 18)
    }
}
