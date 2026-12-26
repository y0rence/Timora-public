package com.timora.nativeapp.ui

import androidx.compose.animation.core.RepeatMode
import androidx.compose.animation.core.animateFloat
import androidx.compose.animation.core.infiniteRepeatable
import androidx.compose.animation.core.rememberInfiniteTransition
import androidx.compose.animation.core.tween
import androidx.compose.foundation.BorderStroke
import androidx.compose.foundation.Canvas
import androidx.compose.foundation.background
import androidx.compose.foundation.clickable
import androidx.compose.foundation.layout.*
import androidx.compose.foundation.shape.CircleShape
import androidx.compose.foundation.shape.RoundedCornerShape
import androidx.compose.foundation.text.BasicTextField
import androidx.compose.foundation.text.KeyboardActions
import androidx.compose.foundation.text.KeyboardOptions
import androidx.compose.material.icons.Icons
import androidx.compose.material.icons.automirrored.outlined.ArrowBack
import androidx.compose.material.icons.outlined.*
import androidx.compose.material3.*
import androidx.compose.runtime.*
import androidx.compose.ui.Alignment
import androidx.compose.ui.Modifier
import androidx.compose.ui.draw.alpha
import androidx.compose.ui.draw.clip
import androidx.compose.ui.draw.shadow
import androidx.compose.ui.geometry.CornerRadius
import androidx.compose.ui.geometry.Offset
import androidx.compose.ui.geometry.Size
import androidx.compose.ui.graphics.Color
import androidx.compose.ui.graphics.Path
import androidx.compose.ui.graphics.SolidColor
import androidx.compose.ui.graphics.StrokeCap
import androidx.compose.ui.graphics.StrokeJoin
import androidx.compose.ui.graphics.drawscope.Stroke
import androidx.compose.ui.graphics.vector.ImageVector
import androidx.compose.ui.semantics.Role
import androidx.compose.ui.semantics.contentDescription
import androidx.compose.ui.semantics.semantics
import androidx.compose.ui.text.font.FontWeight
import androidx.compose.ui.text.input.PasswordVisualTransformation
import androidx.compose.ui.text.input.VisualTransformation
import androidx.compose.ui.text.style.TextAlign
import androidx.compose.ui.text.style.TextOverflow
import androidx.compose.ui.unit.Dp
import androidx.compose.ui.unit.dp
import com.timora.nativeapp.data.russian

/** Shared native equivalents of Flutter's existing Timora components. */
@Composable
fun TimoraCard(
    modifier: Modifier = Modifier,
    radius: Dp = TimoraRadius.card,
    shadow: Boolean = false,
    stroke: Boolean = true,
    fill: Color = TimoraColors.surface,
    padding: PaddingValues = PaddingValues(0.dp),
    onTap: (() -> Unit)? = null,
    content: @Composable BoxScope.() -> Unit,
) {
    val shape = RoundedCornerShape(radius)
    Surface(
        modifier = modifier.then(if (shadow) Modifier.shadow(9.dp, shape,
            ambientColor = TimoraColors.shadow, spotColor = TimoraColors.shadow) else Modifier),
        shape = shape, color = fill, contentColor = TimoraColors.ink,
        border = if (stroke) BorderStroke(1.dp, TimoraColors.border) else null,
    ) {
        Box(Modifier.then(if (onTap != null) Modifier.clickable(role = Role.Button, onClick = onTap)
            else Modifier).padding(padding), content = content)
    }
}

@Composable
fun TimoraInkCard(
    modifier: Modifier = Modifier,
    radius: Dp = TimoraRadius.hero,
    padding: PaddingValues = PaddingValues(0.dp),
    onTap: (() -> Unit)? = null,
    content: @Composable BoxScope.() -> Unit,
) = TimoraCard(modifier, radius, true, false, TimoraColors.ink, padding, onTap) {
    CompositionLocalProvider(LocalContentColor provides TimoraColors.onInk) { content() }
}

@Composable
fun TimoraWordmark(modifier: Modifier = Modifier) =
    Text("Timora", modifier, style = TimoraText.cardTitle)

@Composable
fun TimoraScreenTitle(title: String, modifier: Modifier = Modifier, subtitle: String? = null) {
    Column(modifier) {
        Text(title, style = TimoraText.display)
        if (!subtitle.isNullOrEmpty()) {
            Spacer(Modifier.height(3.dp))
            Text(subtitle, style = TimoraText.body, color = TimoraColors.inkSecondary)
        }
    }
}

@Composable
fun TimoraSectionTitle(title: String, modifier: Modifier = Modifier, trailing: String? = null) {
    Row(modifier, verticalAlignment = Alignment.Top) {
        Text(title, Modifier.weight(1f), style = TimoraText.section)
        if (!trailing.isNullOrEmpty()) Text(trailing,
            style = TimoraText.caption, color = TimoraColors.inkSecondary)
    }
}

@Composable
fun TimoraSectionLabel(title: String, modifier: Modifier = Modifier) =
    Text(title, modifier, style = TimoraText.headline, color = TimoraColors.inkSecondary)

@Composable
fun TimoraOverline(text: String, modifier: Modifier = Modifier) =
    Text(text.uppercase(russian), modifier, style = TimoraText.overline)

@Composable
fun TimoraPrimaryButton(
    title: String,
    onTap: () -> Unit,
    modifier: Modifier = Modifier,
    icon: ImageVector? = null,
    isLoading: Boolean = false,
    isDisabled: Boolean = false,
) {
    Surface(modifier.fillMaxWidth().heightIn(min = TimoraSize.control),
        shape = RoundedCornerShape(TimoraRadius.control),
        color = if (isDisabled) TimoraColors.inkTertiary else TimoraColors.ink,
        contentColor = TimoraColors.onInk) {
        Row(Modifier.clickable(enabled = !isDisabled && !isLoading, role = Role.Button,
            onClick = onTap).padding(horizontal = 16.dp, vertical = 16.dp),
            horizontalArrangement = Arrangement.Center, verticalAlignment = Alignment.CenterVertically) {
            if (isLoading) {
                CircularProgressIndicator(Modifier.size(18.dp).semantics {
                    contentDescription = com.timora.nativeapp.i18n.Tr.t("Загрузка: $title")
                }, color = TimoraColors.onInk, strokeWidth = 2.dp)
            } else {
                if (icon != null) {
                    Icon(icon, null, Modifier.size(16.dp))
                    Spacer(Modifier.width(TimoraSpacing.s))
                }
                Text(title, style = TimoraText.custom(16, FontWeight.Bold, TimoraColors.onInk),
                    textAlign = TextAlign.Center)
            }
        }
    }
}

@Composable
fun TimoraSecondaryButton(
    title: String,
    onTap: () -> Unit,
    modifier: Modifier = Modifier,
    icon: ImageVector? = null,
    tint: Color = TimoraColors.ink,
) = TimoraCard(modifier.fillMaxWidth(), radius = TimoraRadius.control, onTap = onTap) {
    Row(Modifier.fillMaxWidth().heightIn(min = TimoraSize.control)
        .padding(horizontal = 16.dp, vertical = 14.dp), horizontalArrangement = Arrangement.Center,
        verticalAlignment = Alignment.CenterVertically) {
        if (icon != null) {
            Icon(icon, null, Modifier.size(15.dp), tint = tint)
            Spacer(Modifier.width(TimoraSpacing.s))
        }
        Text(title, style = TimoraText.headline, color = tint, textAlign = TextAlign.Center)
    }
}

@Composable
fun TimoraIconButton(icon: ImageVector, tooltip: String, onTap: () -> Unit,
                     modifier: Modifier = Modifier, enabled: Boolean = true) {
    // Keep the 38 dp visible circle; the enclosing 48 dp target is accessible on Android.
    IconButton(onClick = onTap, modifier = modifier.size(48.dp), enabled = enabled) {
        Surface(Modifier.size(TimoraSize.icon), shape = CircleShape,
            color = TimoraColors.surface, border = BorderStroke(1.dp, TimoraColors.border)) {
            Box(contentAlignment = Alignment.Center) {
                Icon(icon, tooltip, Modifier.size(16.dp), tint = TimoraColors.ink)
            }
        }
    }
}

@Composable
fun TimoraTextField(
    value: String,
    onValueChange: (String) -> Unit,
    placeholder: String,
    modifier: Modifier = Modifier,
    label: String? = null,
    icon: ImageVector? = null,
    isSecure: Boolean = false,
    enabled: Boolean = true,
    keyboardOptions: KeyboardOptions = KeyboardOptions.Default,
    keyboardActions: KeyboardActions = KeyboardActions.Default,
) {
    Column(modifier) {
        if (label != null) {
            Text(label, style = TimoraText.captionStrong, color = TimoraColors.inkSecondary)
            Spacer(Modifier.height(7.dp))
        }
        TimoraCard(Modifier.fillMaxWidth(), radius = TimoraRadius.medium, shadow = true,
            padding = PaddingValues(horizontal = TimoraSpacing.xl)) {
            Row(Modifier.heightIn(min = TimoraSize.field).padding(vertical = 14.dp),
                verticalAlignment = Alignment.CenterVertically) {
                if (icon != null) {
                    Icon(icon, null, Modifier.size(15.dp), tint = TimoraColors.inkSecondary)
                    Spacer(Modifier.width(TimoraSpacing.m))
                }
                BasicTextField(value = value, onValueChange = onValueChange,
                    modifier = Modifier.weight(1f).semantics { contentDescription = label ?: placeholder },
                    enabled = enabled, singleLine = true, textStyle = TimoraText.custom(16),
                    visualTransformation = if (isSecure) PasswordVisualTransformation() else VisualTransformation.None,
                    keyboardOptions = if (isSecure) keyboardOptions.copy(autoCorrectEnabled = false,
                        keyboardType = androidx.compose.ui.text.input.KeyboardType.Password) else keyboardOptions,
                    keyboardActions = keyboardActions, cursorBrush = SolidColor(TimoraColors.ink),
                    decorationBox = { inner -> Box {
                        if (value.isEmpty()) Text(placeholder,
                            style = TimoraText.custom(16, color = TimoraColors.inkTertiary))
                        inner()
                    } })
            }
        }
    }
}

@Composable
fun TimoraSearchField(value: String, onValueChange: (String) -> Unit,
                      placeholder: String, modifier: Modifier = Modifier) =
    TimoraCard(modifier.fillMaxWidth(), radius = TimoraRadius.control,
        padding = PaddingValues(horizontal = 18.dp)) {
        Row(Modifier.heightIn(min = TimoraSize.search), verticalAlignment = Alignment.CenterVertically) {
            Icon(Icons.Outlined.Search, null, Modifier.size(18.dp), tint = TimoraColors.inkSecondary)
            Spacer(Modifier.width(TimoraSpacing.m))
            BasicTextField(value, onValueChange, modifier = Modifier.weight(1f)
                .semantics { contentDescription = placeholder }, singleLine = true,
                textStyle = TimoraText.custom(16), cursorBrush = SolidColor(TimoraColors.ink),
                keyboardOptions = KeyboardOptions(autoCorrectEnabled = false),
                decorationBox = { inner -> Box {
                    if (value.isEmpty()) Text(placeholder,
                        style = TimoraText.custom(16, color = TimoraColors.inkTertiary))
                    inner()
                } })
            if (value.isNotEmpty()) IconButton(onClick = { onValueChange("") }) {
                Icon(Icons.Outlined.Cancel, "Очистить поиск", Modifier.size(16.dp),
                    tint = TimoraColors.inkTertiary)
            }
        }
    }

@Composable
fun TimoraRow(
    title: String,
    modifier: Modifier = Modifier,
    subtitle: String = "",
    icon: ImageVector? = null,
    leading: (@Composable () -> Unit)? = null,
    trailingText: String? = null,
    trailingTint: Color = TimoraColors.ink,
    showsChevron: Boolean = false,
    onTap: (() -> Unit)? = null,
) = TimoraCard(modifier.fillMaxWidth(), radius = TimoraRadius.medium, onTap = onTap,
    padding = PaddingValues(horizontal = 14.dp, vertical = TimoraSpacing.m)) {
    Row(Modifier.heightIn(min = 40.dp), verticalAlignment = Alignment.CenterVertically) {
        // Обрезка по скруглению обязательна: иначе цветная плашка (VK) торчала квадратом.
        Box(Modifier.size(TimoraSize.icon).clip(RoundedCornerShape(TimoraRadius.small))
            .background(TimoraColors.surfaceMuted), contentAlignment = Alignment.Center) {
            if (leading != null) leading() else if (icon != null)
                Icon(icon, null, Modifier.size(16.dp), tint = TimoraColors.ink)
        }
        Spacer(Modifier.width(14.dp))
        Column(Modifier.weight(1f)) {
            Text(title, style = TimoraText.headline)
            if (subtitle.isNotEmpty()) {
                Spacer(Modifier.height(3.dp))
                Text(subtitle, style = TimoraText.caption, color = TimoraColors.inkSecondary,
                    maxLines = 2, overflow = TextOverflow.Ellipsis)
            }
        }
        if (trailingText != null) {
            Spacer(Modifier.width(TimoraSpacing.s))
            Text(trailingText, style = TimoraText.captionStrong, color = trailingTint)
        }
        if (showsChevron) {
            Spacer(Modifier.width(TimoraSpacing.s))
            Icon(Icons.Outlined.ChevronRight, null, Modifier.size(18.dp), tint = TimoraColors.inkTertiary)
        }
    }
}

@Composable
fun TimoraChip(title: String, isSelected: Boolean, onTap: () -> Unit, modifier: Modifier = Modifier) =
    TimoraCard(modifier, radius = 20.dp, stroke = !isSelected,
        fill = if (isSelected) TimoraColors.ink else TimoraColors.surface, onTap = onTap,
        padding = PaddingValues(horizontal = TimoraSpacing.l, vertical = 9.dp)) {
        Text(title, style = TimoraText.captionStrong,
            color = if (isSelected) TimoraColors.onInk else TimoraColors.ink)
    }

enum class TimoraBadgeStyle { Neutral, Ink, Positive, Warning, Critical }

@Composable
fun TimoraBadge(text: String, modifier: Modifier = Modifier, style: TimoraBadgeStyle = TimoraBadgeStyle.Neutral) {
    val foreground = when (style) {
        TimoraBadgeStyle.Neutral -> TimoraColors.inkSecondary
        TimoraBadgeStyle.Ink -> TimoraColors.onInk
        TimoraBadgeStyle.Positive -> TimoraColors.positive
        TimoraBadgeStyle.Warning -> TimoraColors.warning
        TimoraBadgeStyle.Critical -> TimoraColors.critical
    }
    val background = when (style) {
        TimoraBadgeStyle.Neutral -> TimoraColors.surface
        TimoraBadgeStyle.Ink -> TimoraColors.ink
        TimoraBadgeStyle.Positive -> foreground.copy(alpha = .12f)
        TimoraBadgeStyle.Warning -> foreground.copy(alpha = .14f)
        TimoraBadgeStyle.Critical -> foreground.copy(alpha = .1f)
    }
    TimoraCard(modifier, radius = 12.dp, fill = background,
        stroke = style == TimoraBadgeStyle.Neutral,
        padding = PaddingValues(horizontal = TimoraSpacing.m, vertical = 5.dp)) {
        Text(text, style = TimoraText.custom(10, FontWeight.Bold, foreground))
    }
}

@Composable
fun TimoraDividerLabel(title: String, modifier: Modifier = Modifier) {
    Row(modifier, verticalAlignment = Alignment.CenterVertically) {
        HorizontalDivider(Modifier.weight(1f), color = TimoraColors.border)
        Text(title, Modifier.padding(horizontal = TimoraSpacing.m), style = TimoraText.captionStrong,
            color = TimoraColors.inkSecondary)
        HorizontalDivider(Modifier.weight(1f), color = TimoraColors.border)
    }
}

@Composable
fun TimoraStateCard(icon: ImageVector, title: String, modifier: Modifier = Modifier,
                    message: String = "", actionTitle: String? = null, onAction: (() -> Unit)? = null) =
    TimoraCard(modifier.fillMaxWidth(), radius = TimoraRadius.large, padding = PaddingValues(28.dp)) {
        Column(Modifier.fillMaxWidth(), horizontalAlignment = Alignment.CenterHorizontally) {
            Icon(icon, null, Modifier.size(26.dp), tint = TimoraColors.ink)
            Spacer(Modifier.height(TimoraSpacing.m))
            Text(title, textAlign = TextAlign.Center, style = TimoraText.cardTitle)
            if (message.isNotEmpty()) {
                Spacer(Modifier.height(TimoraSpacing.m))
                Text(message, textAlign = TextAlign.Center, style = TimoraText.callout,
                    color = TimoraColors.inkSecondary)
            }
            if (actionTitle != null && onAction != null) TextButton(onClick = onAction) {
                Text(actionTitle, style = TimoraText.calloutStrong)
            }
        }
    }

@Composable
fun TimoraEmptyState(title: String, modifier: Modifier = Modifier, message: String = "",
                     icon: ImageVector = Icons.Outlined.Inbox, actionTitle: String? = null,
                     onAction: (() -> Unit)? = null) =
    TimoraStateCard(icon, title, modifier, message, actionTitle, onAction)

@Composable
fun TimoraErrorState(message: String, onRetry: () -> Unit, modifier: Modifier = Modifier) =
    TimoraStateCard(Icons.Outlined.WarningAmber, "Не удалось загрузить", modifier, message, "Повторить", onRetry)

@Composable
fun TimoraOfflineNotice(modifier: Modifier = Modifier,
    message: String = "Нет сети — показаны сохранённые данные", onRetry: (() -> Unit)? = null) =
    TimoraCard(modifier.fillMaxWidth(), radius = TimoraRadius.medium,
        fill = TimoraColors.warning.copy(alpha = .08f),
        padding = PaddingValues(horizontal = TimoraSpacing.l, vertical = TimoraSpacing.m)) {
        Row(verticalAlignment = Alignment.CenterVertically) {
            Icon(Icons.Outlined.WifiOff, null, Modifier.size(15.dp), tint = TimoraColors.warning)
            Spacer(Modifier.width(TimoraSpacing.s))
            Text(message, Modifier.weight(1f), style = TimoraText.caption, color = TimoraColors.inkSecondary)
            if (onRetry != null) TextButton(onClick = onRetry) {
                Text("Обновить", style = TimoraText.captionStrong)
            }
        }
    }

@Composable
fun TimoraSkeletonBlock(modifier: Modifier = Modifier, height: Dp = 16.dp,
                        width: Dp? = null, radius: Dp = 8.dp) {
    // Бегущий блик вместо мигания (как скелетоны iOS 6.6): видно, что идёт загрузка, и не рябит.
    Box(modifier.height(height).then(if (width != null) Modifier.width(width) else Modifier.fillMaxWidth())
        .background(rememberShimmerBrush(), RoundedCornerShape(radius)))
}

@Composable
fun TimoraSkeletonRow(modifier: Modifier = Modifier) = TimoraCard(modifier.fillMaxWidth(),
    radius = TimoraRadius.medium, padding = PaddingValues(TimoraSpacing.l)) {
    Row(Modifier.heightIn(min = 52.dp)) {
        TimoraSkeletonBlock(height = 14.dp, width = 44.dp)
        Spacer(Modifier.width(TimoraSpacing.l))
        Column(Modifier.weight(1f)) {
            TimoraSkeletonBlock(Modifier.fillMaxWidth(.85f), height = 15.dp)
            Spacer(Modifier.height(TimoraSpacing.s))
            TimoraSkeletonBlock(Modifier.fillMaxWidth(.55f), height = 12.dp)
        }
    }
}

@Composable
fun TimoraSkeletonList(modifier: Modifier = Modifier, count: Int = 3) {
    Column(modifier, verticalArrangement = Arrangement.spacedBy(TimoraSpacing.m)) {
        repeat(count.coerceAtLeast(0)) { TimoraSkeletonRow() }
    }
}

@Composable
fun TimoraToast(text: String, modifier: Modifier = Modifier) = TimoraInkCard(modifier,
    radius = 24.dp, padding = PaddingValues(horizontal = TimoraSpacing.xl, vertical = TimoraSpacing.m)) {
    Text(text, style = TimoraText.calloutStrong, color = TimoraColors.onInk, textAlign = TextAlign.Center)
}

@Composable
fun TimoraBrandMark(modifier: Modifier = Modifier, size: Dp = 52.dp) {
    Canvas(modifier.size(size)) {
        val w = this.size.width; val h = this.size.height
        drawRoundRect(TimoraColors.ink, Offset(w * .07f, h * .22f), Size(w * .86f, h * .72f),
            CornerRadius(w * .24f), style = Stroke((w * .08f).coerceAtLeast(2.5f), cap = StrokeCap.Round))
        val legW = w * .085f; val legH = h * .24f
        listOf(-w * .17f, w * .17f).forEach { dx ->
            drawRoundRect(TimoraColors.ink, Offset(w / 2 + dx - legW / 2, h * .05f),
                Size(legW, legH), CornerRadius(legW / 2))
        }
        val cy = h * .6f
        drawPath(Path().apply {
            moveTo(w * .38f, cy); lineTo(w * .47f, cy + h * .09f); lineTo(w * .63f, cy - h * .09f)
        }, TimoraColors.ink, style = Stroke(w * .08f, cap = StrokeCap.Round, join = StrokeJoin.Round))
    }
}

/** Знак ВКонтакте — тот же векторный контур, что `VKLogo.swift` в iOS (ширина × 0.62 высоты). */
@Composable
fun VKLogo(modifier: Modifier = Modifier, size: Dp = 20.dp, color: Color = Color.White) {
    Canvas(modifier.size(width = size, height = size * 0.62f)) {
        val w = this.size.width; val h = this.size.height
        val body = Path().apply {
            moveTo(.02f * w, .22f * h); lineTo(.24f * w, .22f * h)
            cubicTo(.30f * w, .42f * h, .38f * w, .58f * h, .46f * w, .62f * h)
            cubicTo(.53f * w, .62f * h, .51f * w, .40f * h, .50f * w, .24f * h)
            lineTo(.48f * w, .20f * h)
            cubicTo(.58f * w, .17f * h, .66f * w, .18f * h, .70f * w, .22f * h)
            cubicTo(.72f * w, .32f * h, .68f * w, .44f * h, .68f * w, .52f * h)
            cubicTo(.72f * w, .52f * h, .76f * w, .47f * h, .80f * w, .40f * h)
            cubicTo(.88f * w, .33f * h, .95f * w, .26f * h, .98f * w, .22f * h)
            lineTo(.78f * w, .22f * h)
            cubicTo(.74f * w, .32f * h, .68f * w, .41f * h, .62f * w, .46f * h)
            lineTo(.62f * w, .22f * h); lineTo(.02f * w, .22f * h); close()
        }
        val tail = Path().apply {
            moveTo(.60f * w, .56f * h)
            cubicTo(.66f * w, .55f * h, .70f * w, .57f * h, .74f * w, .62f * h)
            cubicTo(.79f * w, .67f * h, .82f * w, .73f * h, .86f * w, .78f * h)
            lineTo(.99f * w, .78f * h)
            cubicTo(.94f * w, .66f * h, .84f * w, .53f * h, .72f * w, .50f * h)
            close()
        }
        drawPath(body, color); drawPath(tail, color)
    }
}

/**
 * Панель вложенного экрана — как `navigationTitle(... , displayMode: .inline)` в iOS:
 * «назад» слева, короткий заголовок по центру.
 */
@Composable
fun TimoraTopBar(title: String, onBack: (() -> Unit)?, modifier: Modifier = Modifier) {
    Box(modifier.fillMaxWidth().height(52.dp).padding(horizontal = 6.dp)) {
        if (onBack != null) IconButton(onClick = onBack, modifier = Modifier.align(Alignment.CenterStart)) {
            Icon(Icons.AutoMirrored.Outlined.ArrowBack, "Назад", tint = TimoraColors.ink)
        }
        if (title.isNotEmpty()) Text(title, Modifier.align(Alignment.Center), style = TimoraText.headline,
            maxLines = 1, overflow = TextOverflow.Ellipsis)
    }
}
