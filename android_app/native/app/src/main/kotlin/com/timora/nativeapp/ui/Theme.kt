package com.timora.nativeapp.ui

import androidx.compose.foundation.text.selection.LocalTextSelectionColors
import androidx.compose.foundation.text.selection.TextSelectionColors
import androidx.compose.material3.MaterialTheme
import androidx.compose.material3.Typography
import androidx.compose.material3.darkColorScheme
import androidx.compose.material3.lightColorScheme
import androidx.compose.runtime.Composable
import androidx.compose.runtime.CompositionLocalProvider
import androidx.compose.ui.graphics.Color
import androidx.compose.ui.text.TextStyle
import androidx.compose.ui.text.font.FontFamily
import androidx.compose.ui.text.font.FontWeight
import androidx.compose.ui.unit.dp
import androidx.compose.ui.unit.sp

/**
 * Палитра — точная копия iOS `Timora.Color`: светлая и тёмная.
 *
 * Тема берётся из системной настройки при создании Activity (`MainActivity`). Android
 * сам пересоздаёт Activity при смене темы, поэтому цвета читаются обычными свойствами —
 * и работают в том числе там, где рисуем вне Compose-контекста (Canvas, виджет).
 */
object TimoraColors {
    @Volatile var dark: Boolean = false

    private fun pick(light: Long, night: Long) = Color(if (dark) night else light)

    /** Фон приложения: почти белый днём, почти чёрный ночью. */
    val background get() = pick(0xFFF6F6F7, 0xFF101012)
    /** Фон экранов онбординга и входа — на тон отличается от основного. */
    val elevatedBackground get() = pick(0xFFFBFBFB, 0xFF141418)
    val surface get() = pick(0xFFFFFFFF, 0xFF17171A)
    val surfaceMuted get() = pick(0xFFF2F2F3, 0xFF212127)
    /** Основная типографика. В тёмной теме светлая — акцентные плашки на ней берут onInk. */
    val ink get() = pick(0xFF141414, 0xFFF2F2F4)
    val inkSecondary get() = pick(0xFF808080, 0xFF9A9AA2)
    val inkTertiary get() = pick(0xFFA0A0A4, 0xFF6E6E78)
    val border get() = pick(0xFFE2E2E4, 0xFF2B2B32)
    /** Контрастный текст на акцентных карточках (инверсия ink). */
    val onInk get() = pick(0xFFFFFFFF, 0xFF101012)
    val positive get() = pick(0xFF2E7D5B, 0xFF4FB088)
    val warning get() = pick(0xFFB07B26, 0xFFD9A441)
    val critical get() = pick(0xFFB3261E, 0xFFE5645C)
    val vk = Color(0xFF0077FF)
    /** Цвета типов занятий (маркер слева у пары), как в iOS 6.6: приглушённые, чтобы расписание не пестрело. */
    val lessonLecture get() = pick(0xFF3B6EDC, 0xFF6F9AF0)
    val lessonPractice get() = pick(0xFF2E7D5B, 0xFF4FB088)
    val lessonLab get() = pick(0xFF7A56D1, 0xFFA68CF2)
    val lessonExam get() = pick(0xFFB3261E, 0xFFE5645C)
    val lessonOther get() = pick(0xFFA0A0A4, 0xFF6E6E78)
    /** «Окно» между парами: тёплая подложка, заметная, но тихая. */
    val windowTint get() = pick(0xFFB07B26, 0xFFD9A441)
    /** Уровень среднего балла: красный — плохо, жёлтый — средне, зелёный — хорошо. */
    val levelLow get() = pick(0xFFC62F25, 0xFFF0665D)
    val levelMiddle get() = pick(0xFFC99A12, 0xFFEDB92C)
    val levelHigh get() = pick(0xFF2E7D5B, 0xFF4FB088)
    /** Те же уровни на тёмной «геройской» карточке — ярче, иначе тонут. */
    val heroLow = Color(0xFFFF6B60)
    val heroMiddle = Color(0xFFF4C430)
    val heroHigh = Color(0xFF5FC79A)
    /** Тёмная карточка текущей пары и среднего балла: графит днём, чуть светлее фона ночью (с тонкой рамкой). */
    val heroFill get() = pick(0xFF141414, 0xFF202024)
    val heroBorder = Color(0xFF35353D)
    /** Закладка (избранное): тёплый жёлтый. */
    val bookmark get() = pick(0xFFE0A400, 0xFFF4C430)
    /** Тень карточки. На тёмном фоне мягкая тень не видна — делаем её плотнее, как в iOS. */
    val shadow get() = Color.Black.copy(alpha = if (dark) .5f else .085f)
}

/** Стили — свойства-геттеры: цвет текста перечитывается под текущую тему. */
object TimoraText {
    fun custom(size: Int, weight: FontWeight = FontWeight.Normal, color: Color = TimoraColors.ink) =
        TextStyle(fontFamily = FontFamily.Default, fontSize = size.sp, fontWeight = weight, color = color)
    val display get() = custom(30, FontWeight.Bold).copy(lineHeight = 33.sp)
    val title get() = custom(24, FontWeight.Bold)
    val section get() = custom(21, FontWeight.Bold)
    val cardTitle get() = custom(18, FontWeight.Bold)
    val headline get() = custom(16, FontWeight.SemiBold)
    val body get() = custom(15)
    val callout get() = custom(14)
    val calloutStrong get() = custom(14, FontWeight.SemiBold)
    val caption get() = custom(12)
    val captionStrong get() = custom(12, FontWeight.SemiBold)
    val overline get() = custom(11, FontWeight.Bold, TimoraColors.inkSecondary).copy(letterSpacing = 0.6.sp)
    val metric get() = custom(37, FontWeight.Bold)
    val metricLarge get() = custom(44, FontWeight.Bold)
}

object TimoraSpacing {
    val xs = 4.dp; val s = 8.dp; val m = 12.dp; val l = 16.dp
    val xl = 20.dp; val xxl = 24.dp; val xxxl = 32.dp
    val screen = 20.dp; val screenWide = 24.dp
}

object TimoraRadius {
    val small = 12.dp; val medium = 18.dp; val large = 22.dp
    val card = 24.dp; val hero = 28.dp; val control = 17.dp
}

object TimoraSize {
    val control = 58.dp; val field = 58.dp; val search = 54.dp
    val row = 64.dp; val icon = 38.dp
}

@Composable
fun TimoraTheme(content: @Composable () -> Unit) {
    val colors = if (TimoraColors.dark) darkColorScheme(
        primary = TimoraColors.ink, onPrimary = TimoraColors.onInk,
        secondary = TimoraColors.inkSecondary, onSecondary = TimoraColors.onInk,
        background = TimoraColors.background, onBackground = TimoraColors.ink,
        surface = TimoraColors.surface, onSurface = TimoraColors.ink,
        surfaceVariant = TimoraColors.surfaceMuted, onSurfaceVariant = TimoraColors.inkSecondary,
        outline = TimoraColors.border, error = TimoraColors.critical,
    ) else lightColorScheme(
        primary = TimoraColors.ink, onPrimary = TimoraColors.onInk,
        secondary = TimoraColors.inkSecondary, onSecondary = TimoraColors.onInk,
        background = TimoraColors.background, onBackground = TimoraColors.ink,
        surface = TimoraColors.surface, onSurface = TimoraColors.ink,
        surfaceVariant = TimoraColors.surfaceMuted, onSurfaceVariant = TimoraColors.inkSecondary,
        outline = TimoraColors.border, error = TimoraColors.critical,
    )
    CompositionLocalProvider(LocalTextSelectionColors provides TextSelectionColors(
        handleColor = TimoraColors.ink, backgroundColor = TimoraColors.ink.copy(alpha = .2f),
    )) {
        MaterialTheme(
            colorScheme = colors,
            typography = Typography(
                displaySmall = TimoraText.display, headlineMedium = TimoraText.title,
                titleLarge = TimoraText.section, titleMedium = TimoraText.headline,
                bodyLarge = TimoraText.body, bodyMedium = TimoraText.callout,
                bodySmall = TimoraText.caption, labelLarge = TimoraText.calloutStrong,
                labelSmall = TimoraText.captionStrong,
            ), content = content,
        )
    }
}
