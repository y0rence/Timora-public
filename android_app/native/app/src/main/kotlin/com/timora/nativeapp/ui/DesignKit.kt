package com.timora.nativeapp.ui

import androidx.compose.animation.animateColorAsState
import androidx.compose.animation.core.Animatable
import androidx.compose.animation.core.FastOutSlowInEasing
import androidx.compose.animation.core.LinearEasing
import androidx.compose.animation.core.RepeatMode
import androidx.compose.animation.core.Spring
import androidx.compose.animation.core.animateFloat
import androidx.compose.animation.core.animateFloatAsState
import androidx.compose.animation.core.infiniteRepeatable
import androidx.compose.animation.core.rememberInfiniteTransition
import androidx.compose.animation.core.spring
import androidx.compose.animation.core.tween
import androidx.compose.foundation.BorderStroke
import androidx.compose.foundation.Canvas
import androidx.compose.foundation.background
import androidx.compose.foundation.clickable
import androidx.compose.foundation.layout.*
import androidx.compose.foundation.shape.CircleShape
import androidx.compose.foundation.shape.RoundedCornerShape
import androidx.compose.material.icons.Icons
import androidx.compose.material.icons.filled.Bookmark
import androidx.compose.material.icons.outlined.BookmarkBorder
import androidx.compose.material.icons.outlined.ChevronRight
import androidx.compose.material3.LocalContentColor
import androidx.compose.material3.Surface
import androidx.compose.runtime.*
import androidx.compose.ui.Alignment
import androidx.compose.ui.Modifier
import androidx.compose.ui.draw.clip
import androidx.compose.ui.draw.drawBehind
import androidx.compose.ui.draw.scale
import androidx.compose.ui.geometry.CornerRadius
import androidx.compose.ui.geometry.Offset
import androidx.compose.ui.geometry.Size
import androidx.compose.ui.graphics.Brush
import androidx.compose.ui.graphics.Color
import androidx.compose.ui.graphics.vector.ImageVector
import androidx.compose.ui.hapticfeedback.HapticFeedbackType
import androidx.compose.ui.platform.LocalHapticFeedback
import androidx.compose.ui.semantics.Role
import androidx.compose.ui.text.font.FontWeight
import androidx.compose.ui.unit.Dp
import androidx.compose.ui.unit.dp
import com.timora.nativeapp.data.GradeLevel
import com.timora.nativeapp.data.GradeThresholds
import com.timora.nativeapp.data.LessonKind
import com.timora.nativeapp.data.plural
import java.util.Locale

/** Цвет типа занятия (маркер слева у пары). */
val LessonKind.tint: Color get() = when (this) {
    LessonKind.LECTURE -> TimoraColors.lessonLecture
    LessonKind.PRACTICE -> TimoraColors.lessonPractice
    LessonKind.LAB -> TimoraColors.lessonLab
    LessonKind.EXAM -> TimoraColors.lessonExam
    LessonKind.OTHER -> TimoraColors.lessonOther
}

val GradeLevel.tint: Color get() = when (this) {
    GradeLevel.LOW -> TimoraColors.levelLow
    GradeLevel.MIDDLE -> TimoraColors.levelMiddle
    GradeLevel.HIGH, GradeLevel.EXCELLENT -> TimoraColors.levelHigh
}

/** На тёмной карточке цвета уровня ярче — иначе тонут. */
val GradeLevel.heroTint: Color get() = when (this) {
    GradeLevel.LOW -> TimoraColors.heroLow
    GradeLevel.MIDDLE -> TimoraColors.heroMiddle
    GradeLevel.HIGH, GradeLevel.EXCELLENT -> TimoraColors.heroHigh
}

/**
 * Всегда тёмная карточка со светлым текстом (текущая пара, средний балл), как timoraDarkCard в iOS: днём плотный
 * графит, ночью поверхность чуть светлее фона с тонкой рамкой.
 */
@Composable
fun TimoraDarkCard(
    modifier: Modifier = Modifier,
    radius: Dp = TimoraRadius.hero,
    padding: PaddingValues = PaddingValues(20.dp),
    onTap: (() -> Unit)? = null,
    decoration: (@Composable BoxScope.() -> Unit)? = null,
    content: @Composable ColumnScope.() -> Unit,
) {
    val shape = RoundedCornerShape(radius)
    Surface(modifier, shape = shape, color = TimoraColors.heroFill, contentColor = Color.White,
        border = if (TimoraColors.dark) BorderStroke(1.dp, TimoraColors.heroBorder) else null,
        shadowElevation = if (TimoraColors.dark) 0.dp else 6.dp) {
        CompositionLocalProvider(LocalContentColor provides Color.White) {
            Box {
                Column(Modifier.then(if (onTap != null) Modifier.clickable(role = Role.Button, onClick = onTap) else Modifier)
                    .padding(padding), content = content)
                decoration?.invoke(this)
            }
        }
    }
}

/** Цветная вертикальная черта типа занятия — слева у карточки пары. */
@Composable
fun LessonKindMarker(kind: LessonKind, modifier: Modifier = Modifier, width: Dp = 3.5.dp) =
    Box(modifier.width(width).clip(RoundedCornerShape(50)).background(kind.tint))

/** Подпись «Лекция» с цветной точкой — для подробностей пары. */
@Composable
fun LessonKindChip(kind: LessonKind, text: String? = null) = Row(
    Modifier.clip(RoundedCornerShape(50)).background(kind.tint.copy(alpha = .12f)).padding(horizontal = 11.dp, vertical = 5.dp),
    verticalAlignment = Alignment.CenterVertically) {
    Box(Modifier.size(7.dp).clip(CircleShape).background(kind.tint))
    Spacer(Modifier.width(5.dp))
    Text(text ?: kind.title, style = TimoraText.captionStrong)
}

/**
 * Кнопка-закладка: при добавлении контур превращается в заполненную иконку и на мгновение увеличивается (около
 * 200 мс). Следит за самим состоянием, поэтому так же срабатывает после свайпа.
 */
@Composable
fun BookmarkButton(isOn: Boolean, onToggle: () -> Unit, modifier: Modifier = Modifier, onDark: Boolean = false) {
    val haptic = LocalHapticFeedback.current
    val pop = remember { Animatable(1f) }
    var first by remember { mutableStateOf(true) }
    LaunchedEffect(isOn) {
        if (first) { first = false; return@LaunchedEffect }
        if (isOn) {
            pop.animateTo(1.28f, tween(110, easing = FastOutSlowInEasing))
            pop.animateTo(1f, spring(dampingRatio = .45f, stiffness = Spring.StiffnessMedium))
        }
    }
    val tint by animateColorAsState(if (isOn) TimoraColors.bookmark else if (onDark) Color.White.copy(alpha = .7f) else TimoraColors.inkTertiary,
        label = "bookmark")
    Box(modifier.size(36.dp).clip(CircleShape).clickable(role = Role.Button) {
        haptic.performHapticFeedback(HapticFeedbackType.LongPress); onToggle()
    }, contentAlignment = Alignment.Center) {
        Icon(if (isOn) Icons.Filled.Bookmark else Icons.Outlined.BookmarkBorder,
            if (isOn) "Убрать из избранного" else "В избранное", Modifier.size(20.dp).scale(pop.value), tint = tint)
    }
}

/** Тонкая полоска прогресса на тёмной карточке; ширина подтягивается плавно. */
@Composable
fun HeroProgressBar(progress: Float, modifier: Modifier = Modifier) {
    val value by animateFloatAsState(progress.coerceIn(0f, 1f), tween(900, easing = LinearEasing), label = "lessonProgress")
    Box(modifier.fillMaxWidth().height(4.dp).clip(RoundedCornerShape(50)).background(Color.White.copy(alpha = .16f))) {
        Box(Modifier.fillMaxHeight().fillMaxWidth(value).clip(RoundedCornerShape(50)).background(Color.White))
    }
}

/** Кнопка быстрого действия на тёмной карточке пары («Заметка», «Карта»). */
@Composable
fun HeroActionButton(title: String, icon: ImageVector, onTap: () -> Unit) = Row(
    Modifier.clip(RoundedCornerShape(50)).background(Color.White.copy(alpha = .14f)).clickable(role = Role.Button, onClick = onTap)
        .padding(horizontal = 14.dp, vertical = 9.dp), verticalAlignment = Alignment.CenterVertically) {
    Icon(icon, null, Modifier.size(16.dp), tint = Color.White)
    Spacer(Modifier.width(6.dp))
    Text(title, style = TimoraText.custom(13, FontWeight.SemiBold, Color.White))
}

/** Точка статуса пары: у идущей от точки спокойно расходится кольцо. */
@Composable
fun StatusDot(color: Color, pulsing: Boolean) {
    if (!pulsing) { Box(Modifier.size(8.dp).clip(CircleShape).background(color)); return }
    val transition = rememberInfiniteTransition(label = "statusDot")
    val ring by transition.animateFloat(0f, 1f, infiniteRepeatable(tween(1600, easing = FastOutSlowInEasing)), label = "ring")
    Box(Modifier.size(8.dp).drawBehind {
        drawCircle(color.copy(alpha = (1f - ring) * .5f), radius = size.minDimension / 2 * (1f + ring * 1.6f))
        drawCircle(color)
    })
}

/**
 * «Живой» средний балл, как TimoraLiveAverage в iOS: тёмная карточка, цифры плавно меняются, цвет следует уровню
 * (красный → жёлтый → зелёный), под числом — шкала из трёх зон с маркером.
 */
@Composable
fun LiveAverageCard(average: Double?, maximum: Double, institution: String, grades: Int, subjects: Int,
                    modifier: Modifier = Modifier, onTap: (() -> Unit)? = null) {
    val level = average?.let { GradeLevel.of(it, maximum, institution) }
    val shown by animateFloatAsState((average ?: 0.0).toFloat(), tween(700, easing = FastOutSlowInEasing), label = "average")
    val color by animateColorAsState(level?.heroTint ?: Color.White, tween(500), label = "averageColor")
    val holiday = LocalHolidayAccent.current?.takeIf { it.tab == 2 }?.holiday
    TimoraDarkCard(modifier.fillMaxWidth(), onTap = onTap, decoration = {
        if (holiday != null && holiday != Holiday.EASTER) HolidayGradeFrame(holiday, Modifier.matchParentSize())
    }) {
        Row(verticalAlignment = Alignment.CenterVertically) {
            Text("СРЕДНИЙ БАЛЛ", Modifier.weight(1f), style = TimoraText.custom(11, FontWeight.Bold, Color.White.copy(alpha = .72f)))
            if (onTap != null) Icon(Icons.Outlined.ChevronRight, null, Modifier.size(18.dp), tint = Color.White.copy(alpha = .7f))
        }
        Spacer(Modifier.height(10.dp))
        Row(verticalAlignment = Alignment.Bottom) {
            Text(if (average == null) "—" else String.format(Locale.US, "%.2f", shown), style = TimoraText.custom(40, FontWeight.Bold, color))
            Spacer(Modifier.width(10.dp))
            Column(Modifier.padding(bottom = 6.dp)) {
                if (level != null) Text(level.title, style = TimoraText.custom(14, FontWeight.SemiBold, color))
                Text(if (average == null) "нет данных" else "из ${formatMaximum(maximum)}", style = TimoraText.custom(12, color = Color.White.copy(alpha = .66f)))
            }
        }
        if (average != null) {
            Spacer(Modifier.height(14.dp))
            AverageScale(shown.toDouble(), maximum, institution, color)
        }
        Spacer(Modifier.height(14.dp))
        Row(horizontalArrangement = Arrangement.spacedBy(8.dp)) {
            HeroChip("$grades ${plural(grades, "оценка", "оценки", "оценок")}")
            HeroChip("$subjects ${plural(subjects, "предмет", "предмета", "предметов")}")
        }
    }
}

private fun formatMaximum(maximum: Double) = if (maximum % 1.0 == 0.0) maximum.toInt().toString() else String.format(Locale.US, "%.1f", maximum)

@Composable
private fun HeroChip(text: String) = Text(text, Modifier.clip(RoundedCornerShape(50)).background(Color.White.copy(alpha = .12f))
    .padding(horizontal = 10.dp, vertical = 5.dp), style = TimoraText.custom(12, FontWeight.SemiBold, Color.White.copy(alpha = .9f)))

/** Три зоны (красная, жёлтая, зелёная) и маркер на текущем значении. */
@Composable
private fun AverageScale(value: Double, maximum: Double, institution: String, markerColor: Color) {
    val limits = GradeThresholds.of(institution)
    val ratio = (value / maximum.coerceAtLeast(0.01)).toFloat().coerceIn(0f, 1f)
    val low = TimoraColors.heroLow; val mid = TimoraColors.heroMiddle; val high = TimoraColors.heroHigh
    Canvas(Modifier.fillMaxWidth().height(14.dp)) {
        val bar = 6.dp.toPx(); val top = (size.height - bar) / 2; val gap = 3.dp.toPx()
        val a = size.width * limits.lowBelow.toFloat(); val b = size.width * limits.goodFrom.toFloat()
        val r = CornerRadius(bar / 2)
        drawRoundRect(low.copy(alpha = .55f), Offset(0f, top), Size(a - gap / 2, bar), r)
        drawRoundRect(mid.copy(alpha = .55f), Offset(a + gap / 2, top), Size(b - a - gap, bar), r)
        drawRoundRect(high.copy(alpha = .55f), Offset(b + gap / 2, top), Size(size.width - b - gap / 2, bar), r)
        val x = (size.width * ratio).coerceIn(size.height / 2, size.width - size.height / 2)
        drawCircle(Color.White, size.height / 2, Offset(x, size.height / 2))
        drawCircle(markerColor, size.height / 2 - 2.5.dp.toPx(), Offset(x, size.height / 2))
    }
}

/** Бегущий блик по заглушке: все блоки берут фазу из общих часов, поэтому блик идёт по списку одной волной. */
@Composable
fun rememberShimmerBrush(): Brush {
    val transition = rememberInfiniteTransition(label = "shimmer")
    val phase by transition.animateFloat(-1f, 2f, infiniteRepeatable(tween(1300, easing = LinearEasing), RepeatMode.Restart), label = "phase")
    val base = TimoraColors.surfaceMuted
    val light = if (TimoraColors.dark) Color(0xFF2C2C33) else Color(0xFFFAFAFB)
    return Brush.linearGradient(listOf(base, light, base), start = Offset(phase * 600f, 0f), end = Offset(phase * 600f + 400f, 120f))
}
