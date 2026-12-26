package com.timora.nativeapp.ui

import androidx.compose.animation.core.Animatable
import androidx.compose.animation.core.tween
import androidx.compose.foundation.background
import androidx.compose.foundation.clickable
import androidx.compose.foundation.gestures.Orientation
import androidx.compose.foundation.gestures.draggable
import androidx.compose.foundation.gestures.rememberDraggableState
import androidx.compose.foundation.layout.*
import androidx.compose.foundation.shape.RoundedCornerShape
import androidx.compose.material.icons.Icons
import androidx.compose.material.icons.filled.Bookmark
import androidx.compose.material.icons.outlined.*
import androidx.compose.material3.ExperimentalMaterial3Api
import androidx.compose.material3.ModalBottomSheet
import androidx.compose.runtime.*
import androidx.compose.ui.Alignment
import androidx.compose.ui.Modifier
import androidx.compose.ui.draw.clip
import androidx.compose.ui.graphics.Color
import androidx.compose.ui.graphics.vector.ImageVector
import androidx.compose.ui.hapticfeedback.HapticFeedbackType
import androidx.compose.ui.layout.onSizeChanged
import androidx.compose.ui.platform.LocalDensity
import androidx.compose.ui.platform.LocalHapticFeedback
import androidx.compose.ui.text.font.FontWeight
import androidx.compose.ui.unit.IntOffset
import androidx.compose.ui.unit.dp
import com.timora.nativeapp.data.*
import com.timora.nativeapp.i18n.Tr
import com.timora.nativeapp.state.TimoraUiState
import kotlinx.coroutines.launch
import java.time.LocalDate
import kotlin.math.roundToInt

/**
 * Подробности пары: открываются по нажатию на карточку в расписании. В списке — только главное (время, предмет, тип,
 * аудитория); здесь — всё остальное и действия: заметки, аудитория на плане, избранное. Как LessonDetailSheet в iOS.
 */
@OptIn(ExperimentalMaterial3Api::class)
@Composable
fun LessonDetailSheet(state: TimoraUiState, lesson: Lesson, date: LocalDate, hasPlan: Boolean,
                      onBookmark: () -> Unit, onNotes: (() -> Unit)?, onMap: () -> Unit, onDismiss: () -> Unit, practice: @Composable () -> Unit) {
    val notes = state.notesFor(lesson, date, state.lessons)
    val favorite = state.isFavorite(lesson)
    ModalBottomSheet(onDismissRequest = onDismiss, containerColor = TimoraColors.elevatedBackground) {
        Column(Modifier.padding(horizontal = TimoraSpacing.screen).padding(bottom = 28.dp), verticalArrangement = Arrangement.spacedBy(12.dp)) {
            LessonKindChip(lesson.kind, lesson.type.trim().ifBlank { null })
            Text(Tr.subject(lesson.name), style = TimoraText.title)
            val length = (minutes(lesson.end) ?: 0) - (minutes(lesson.start) ?: 0)
            DetailLine(Icons.Outlined.Schedule, "${date.ru("EEEE, d MMMM").replaceFirstChar { it.titlecase(russian) }} · ${lesson.start} — ${lesson.end}" +
                (if (length > 0) " · ${durationText(length)}" else ""))
            if (lesson.subgroups.isEmpty()) {
                if (lesson.room.isNotBlank()) DetailLine(Icons.Outlined.LocationOn, "ауд. ${lesson.room}")
                if (lesson.teacherText.isNotBlank()) DetailLine(Icons.Outlined.Person, Tr.person(lesson.teacherText))
            } else Column(verticalArrangement = Arrangement.spacedBy(8.dp)) {
                lesson.subgroups.forEach { part ->
                    TimoraCard(Modifier.fillMaxWidth(), radius = TimoraRadius.medium, padding = PaddingValues(12.dp)) {
                        Column(verticalArrangement = Arrangement.spacedBy(3.dp)) {
                            Text(part.subgroup.ifBlank { "Подгруппа" }, style = TimoraText.calloutStrong)
                            if (part.room.isNotBlank()) Text("ауд. ${part.room}", style = TimoraText.caption, color = TimoraColors.inkSecondary)
                            if (part.teacherText.isNotBlank()) Text(Tr.person(part.teacherText), style = TimoraText.caption, color = TimoraColors.inkTertiary)
                        }
                    }
                }
            }
            lesson.custom?.let { DetailLine(Icons.Outlined.Edit, it.signed) }
            LessonOriginNote(lesson)
            if (notes.isNotEmpty()) Text(notes.joinToString("\n") { (if (it.shared) "Староста: " else "") + it.text },
                style = TimoraText.callout, color = TimoraColors.ink)
            practice()
            Spacer(Modifier.height(4.dp))
            Row(horizontalArrangement = Arrangement.spacedBy(8.dp)) {
                if (onNotes != null) DetailAction(if (notes.isEmpty()) "Заметка" else "Заметки · ${notes.size}", Icons.Outlined.StickyNote2, Modifier.weight(1f), onNotes)
                if (hasPlan) DetailAction("Карта", Icons.Outlined.Map, Modifier.weight(1f), onMap)
                DetailAction(if (favorite) "В избранном" else "В избранное", if (favorite) Icons.Filled.Bookmark else Icons.Outlined.BookmarkBorder,
                    Modifier.weight(1f), onBookmark, tint = if (favorite) TimoraColors.bookmark else TimoraColors.ink)
            }
        }
    }
}

@Composable
private fun DetailLine(icon: ImageVector, text: String) = Row(verticalAlignment = Alignment.Top) {
    Icon(icon, null, Modifier.size(17.dp).padding(top = 1.dp), tint = TimoraColors.inkSecondary)
    Spacer(Modifier.width(10.dp))
    Text(text, style = TimoraText.body)
}

@Composable
private fun DetailAction(title: String, icon: ImageVector, modifier: Modifier, onTap: () -> Unit, tint: Color = TimoraColors.ink) =
    TimoraCard(modifier, radius = TimoraRadius.medium, padding = PaddingValues(vertical = 12.dp), onTap = onTap) {
        Column(Modifier.fillMaxWidth(), horizontalAlignment = Alignment.CenterHorizontally) {
            Icon(icon, null, Modifier.size(20.dp), tint = tint)
            Spacer(Modifier.height(4.dp))
            Text(title, style = TimoraText.captionStrong, maxLines = 1)
        }
    }

/** Действие, которое открывается свайпом карточки влево. Только безопасные: ничего, что стирает данные. */
data class SwipeAction(val title: String, val icon: ImageVector, val destructive: Boolean = false, val onTap: () -> Unit)

/**
 * Карточка, которая едет за пальцем (как TimoraSwipeCard в iOS). Вправо — быстрое действие (закладка): дотянул за
 * порог, отпустил — выполнено, карточка вернулась. Влево — открываются дополнительные кнопки; повторный свайп вправо
 * или нажатие закрывает их. Одновременно открыта только одна карточка ([openKey]). Выключено (просто content), когда
 * в расписании включён свайп по дням — горизонталь занята им.
 */
@Composable
fun SwipeActionsBox(key: String, enabled: Boolean, openKey: String?, onOpen: (String?) -> Unit, onRight: (() -> Unit)?,
                    actions: List<SwipeAction>, modifier: Modifier = Modifier, content: @Composable () -> Unit) {
    if (!enabled) { Box(modifier) { content() }; return }
    val scope = rememberCoroutineScope()
    val haptic = LocalHapticFeedback.current
    val density = LocalDensity.current
    val offset = remember(key) { Animatable(0f) }
    var width by remember { mutableIntStateOf(1) }
    val actionWidth = with(density) { 78.dp.toPx() }
    val open = actionWidth * actions.size
    val rightThreshold = width * .28f
    LaunchedEffect(openKey) { if (openKey != key && offset.value != 0f) offset.animateTo(0f, tween(200)) }
    var armed by remember(key) { mutableStateOf(false) }
    val drag = rememberDraggableState { delta ->
        scope.launch {
            val next = offset.value + delta
            // За краями возможных действий карточка упирается, как резинка.
            val limited = when {
                next > rightThreshold -> rightThreshold + (next - rightThreshold) * .35f
                next < -open -> -open + (next + open) * .35f
                else -> next
            }
            offset.snapTo(limited.coerceIn(-open - actionWidth, width * .5f))
            val nowArmed = onRight != null && offset.value > rightThreshold
            if (nowArmed != armed) { armed = nowArmed; if (nowArmed) haptic.performHapticFeedback(HapticFeedbackType.TextHandleMove) }
        }
    }
    Box(modifier.onSizeChanged { width = it.width }.clip(RoundedCornerShape(TimoraRadius.large))) {
        // Подложка: слева — закладка (свайп вправо), справа — кнопки (свайп влево).
        Row(Modifier.matchParentSize(), verticalAlignment = Alignment.CenterVertically) {
            Box(Modifier.weight(1f).fillMaxHeight().background(TimoraColors.bookmark.copy(alpha = if (onRight != null && offset.value > 0) .18f else 0f)),
                contentAlignment = Alignment.CenterStart) {
                if (onRight != null && offset.value > 0) Icon(Icons.Filled.Bookmark, null, Modifier.padding(start = 22.dp).size(22.dp), tint = TimoraColors.bookmark)
            }
            if (offset.value < 0) actions.forEach { action ->
                val background = if (action.destructive) TimoraColors.critical else TimoraColors.surfaceMuted
                val foreground = if (action.destructive) androidx.compose.ui.graphics.Color.White else TimoraColors.ink
                Column(Modifier.width(78.dp).fillMaxHeight().background(background).clickable {
                    scope.launch { offset.animateTo(0f, tween(200)) }; onOpen(null); action.onTap()
                }, horizontalAlignment = Alignment.CenterHorizontally, verticalArrangement = Arrangement.Center) {
                    Icon(action.icon, null, Modifier.size(20.dp), tint = foreground)
                    Spacer(Modifier.height(4.dp))
                    Text(action.title, style = TimoraText.custom(11, FontWeight.SemiBold, foreground))
                }
            }
        }
        Box(Modifier.offset { IntOffset(offset.value.roundToInt(), 0) }
            .draggable(drag, Orientation.Horizontal, onDragStopped = {
                when {
                    onRight != null && offset.value > rightThreshold -> { onRight(); offset.animateTo(0f, tween(220)); armed = false }
                    offset.value < -open / 2 && actions.isNotEmpty() -> { offset.animateTo(-open, tween(200)); onOpen(key) }
                    else -> { offset.animateTo(0f, tween(200)); if (openKey == key) onOpen(null) }
                }
            })) { content() }
    }
}
