package com.timora.nativeapp.ui

import androidx.compose.foundation.Canvas
import androidx.compose.foundation.gestures.detectHorizontalDragGestures
import androidx.compose.foundation.gestures.detectTapGestures
import androidx.compose.foundation.layout.*
import androidx.compose.runtime.*
import androidx.compose.runtime.saveable.rememberSaveable
import androidx.compose.ui.Modifier
import androidx.compose.ui.geometry.Offset
import androidx.compose.ui.graphics.StrokeCap
import androidx.compose.ui.input.pointer.pointerInput
import androidx.compose.ui.semantics.contentDescription
import androidx.compose.ui.semantics.semantics
import androidx.compose.ui.unit.dp
import com.timora.nativeapp.data.Grade
import com.timora.nativeapp.data.GradeRules
import com.timora.nativeapp.data.GradeScale
import kotlin.math.abs
import kotlin.math.roundToInt

private data class SemesterPoint(val period: String, val average: Double)
private val SemanticSemester = Regex("(\\d+)\\s*сем", RegexOption.IGNORE_CASE)

@Composable
internal fun SemesterTrend(grades: List<Grade>, scale: GradeScale) {
    val points = remember(grades, scale) {
        val byPeriod = grades.groupBy(Grade::sourceTitle)
        GradeRules.periods(grades).asReversed().mapNotNull { period ->
            GradeRules.summarize(byPeriod[period].orEmpty(), scale).average?.let { SemesterPoint(period, it) }
        }
    }
    if (points.size < 2) return
    var period by rememberSaveable { mutableStateOf<String?>(null) }
    val current = points.indexOfFirst { it.period == period }.takeUnless { it < 0 } ?: points.lastIndex
    val selected = points[current]
    val delta = points.getOrNull(current - 1)?.let { selected.average - it.average }
    val tint = when {
        selected.average < scale.passing -> TimoraColors.critical
        selected.average >= scale.maximum * .85 -> TimoraColors.positive
        else -> TimoraColors.warning
    }
    val guide = TimoraColors.border
    val ink = TimoraColors.ink
    val surface = TimoraColors.surface
    val labels = remember(selected) { "Средний балл за ${selected.period}: ${selected.average}" }
    fun select(x: Float, width: Float) {
        val index = ((x / width.coerceAtLeast(1f)) * points.lastIndex).roundToInt().coerceIn(0, points.lastIndex)
        period = points[index].period
    }

    TimoraCard(Modifier.fillMaxWidth(), padding = PaddingValues(16.dp)) {
        Column(verticalArrangement = Arrangement.spacedBy(10.dp)) {
            Text("Динамика по семестрам", style = TimoraText.headline, color = ink)
            Row(Modifier.fillMaxWidth(), horizontalArrangement = Arrangement.SpaceBetween) {
                Text(String.format(com.timora.nativeapp.i18n.Tr.locale, "%.2f", selected.average), style = TimoraText.title, color = tint)
                if (delta != null) {
                    Text(if (abs(delta) < .005) "Без изменений" else String.format(com.timora.nativeapp.i18n.Tr.locale, "%+.2f", delta),
                        style = TimoraText.calloutStrong, color = if (delta < -.005) TimoraColors.critical else tint)
                }
            }
            Text(selected.period, style = TimoraText.caption, color = TimoraColors.inkSecondary)
            Canvas(Modifier.fillMaxWidth().height(100.dp).semantics { contentDescription = labels }
                .pointerInput(points) { detectTapGestures { select(it.x, size.width.toFloat()) } }
                .pointerInput(points) { detectHorizontalDragGestures { change, _ -> select(change.position.x, size.width.toFloat()) } }) {
                val padding = 6.dp.toPx()
                val height = size.height - padding * 2
                val width = size.width - padding * 2
                val floor = maxOf(0.0, points.minOf { it.average } - scale.maximum * .18)
                fun position(index: Int): Offset {
                    val value = ((points[index].average - floor) / (scale.maximum - floor)).toFloat()
                    return Offset(padding + width * index / points.lastIndex, padding + height * (1f - value))
                }
                repeat(3) { line ->
                    val y = padding + height * line / 2
                    drawLine(guide, Offset(padding, y), Offset(padding + width, y), 1.dp.toPx())
                }
                val active = position(current)
                drawLine(tint.copy(alpha = .30f), Offset(active.x, padding), Offset(active.x, padding + height), 1.dp.toPx())
                points.indices.drop(1).forEach { index ->
                    drawLine(tint, position(index - 1), position(index), 2.dp.toPx(), cap = StrokeCap.Round)
                }
                drawCircle(surface, 6.dp.toPx(), active)
                drawCircle(tint, 4.dp.toPx(), active)
            }
            Row(Modifier.fillMaxWidth(), horizontalArrangement = Arrangement.SpaceBetween) {
                Text(shortPeriod(points.first().period), style = TimoraText.caption, color = TimoraColors.inkSecondary)
                Text(shortPeriod(points.last().period), style = TimoraText.caption, color = TimoraColors.inkSecondary)
            }
            Row(horizontalArrangement = Arrangement.spacedBy(6.dp)) {
                if (current > 0) TimoraChip("Прошлый семестр", false, { period = points[current - 1].period })
                if (current < points.lastIndex) TimoraChip("Следующий семестр", false, { period = points[current + 1].period })
            }
        }
    }
}

private fun shortPeriod(period: String): String {
    val number = SemanticSemester.find(period)?.groupValues?.get(1)
    val year = GradeRules.academicYear(period)?.split('/')?.joinToString("/") { it.takeLast(2) }
    return listOfNotNull(number?.let { "$it сем" }, year).joinToString(" · ").ifBlank { period.take(16) }
}
