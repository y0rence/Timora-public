package com.timora.nativeapp.ui

import androidx.compose.animation.core.Animatable
import androidx.compose.animation.core.FastOutSlowInEasing
import androidx.compose.animation.core.RepeatMode
import androidx.compose.animation.core.animateFloat
import androidx.compose.animation.core.infiniteRepeatable
import androidx.compose.animation.core.rememberInfiniteTransition
import androidx.compose.animation.core.tween
import androidx.compose.foundation.Canvas
import androidx.compose.foundation.background
import androidx.compose.foundation.border
import androidx.compose.foundation.clickable
import androidx.compose.foundation.gestures.detectTapGestures
import androidx.compose.foundation.gestures.detectTransformGestures
import androidx.compose.foundation.horizontalScroll
import androidx.compose.foundation.layout.*
import androidx.compose.foundation.rememberScrollState
import androidx.compose.foundation.shape.CircleShape
import androidx.compose.foundation.shape.RoundedCornerShape
import androidx.compose.material.icons.Icons
import androidx.compose.material.icons.outlined.Add
import androidx.compose.material.icons.outlined.Close
import androidx.compose.material.icons.outlined.CenterFocusStrong
import androidx.compose.material.icons.outlined.Remove
import androidx.compose.runtime.*
import androidx.compose.ui.Alignment
import androidx.compose.ui.Modifier
import androidx.compose.ui.draw.clip
import androidx.compose.ui.geometry.CornerRadius
import androidx.compose.ui.geometry.Offset
import androidx.compose.ui.geometry.Size
import androidx.compose.ui.graphics.Path
import androidx.compose.ui.graphics.drawscope.DrawScope
import androidx.compose.ui.graphics.drawscope.Stroke
import androidx.compose.ui.graphics.drawscope.translate
import androidx.compose.ui.input.pointer.pointerInput
import androidx.compose.ui.layout.onSizeChanged
import androidx.compose.ui.platform.LocalContext
import androidx.compose.ui.platform.LocalHapticFeedback
import androidx.compose.ui.hapticfeedback.HapticFeedbackType
import androidx.compose.ui.text.TextStyle
import androidx.compose.ui.text.drawText
import androidx.compose.ui.text.font.FontWeight
import androidx.compose.ui.text.rememberTextMeasurer
import androidx.compose.ui.unit.IntSize
import androidx.compose.ui.unit.dp
import androidx.compose.ui.unit.sp
import androidx.compose.ui.window.Dialog
import androidx.compose.ui.window.DialogProperties
import com.timora.nativeapp.data.*
import com.timora.nativeapp.i18n.Tr
import kotlinx.coroutines.launch

/** Какой кабинет показать: у пары по подгруппам — свой у каждой подгруппы. */
private data class RoomChoice(val title: String, val room: String, val detail: String)

private fun choicesOf(lesson: Lesson): List<RoomChoice> {
    val parts = lesson.subgroups.filter { it.room.isNotBlank() }
    if (parts.isEmpty()) return listOf(RoomChoice(lesson.name, lesson.room, lesson.teacherText))
    return parts.mapIndexed { index, part -> RoomChoice(part.subgroup.ifBlank { "Подгруппа ${index + 1}" }, part.room, part.teacherText) }
}

/** Есть ли у пары аудитория, которую можно показать на плане (планы этажей есть только у СибГУТИ). */
fun lessonHasPlan(lesson: Lesson, institution: String, plans: CampusPlans): Boolean {
    if (institution != AcademicInstitution.SIBSUTIS) return false
    return choicesOf(lesson).any { it.room.isNotBlank() && plans.hasPlan(it.room) }
}

/**
 * Аудитория пары на плане этажа (как RoomPlanSheet в iOS и floorplan.js в мини-аппе). Если у пары две подгруппы в
 * разных кабинетах, сверху переключатель подгрупп: план перелистывается на нужный корпус и этаж. Перетаскивание, щипок,
 * двойное касание (приблизить к аудитории / вернуть весь этаж) и кнопки масштаба.
 */
@Composable
fun RoomPlanDialog(lesson: Lesson, onDismiss: () -> Unit) {
    val context = LocalContext.current
    val plans = remember { CampusPlans.get(context) }
    val choices = remember(lesson) { choicesOf(lesson) }
    var choiceIndex by remember(lesson) { mutableIntStateOf(0) }
    val choice = choices[choiceIndex.coerceIn(0, choices.lastIndex)]
    val location = remember(choice) { plans.locate(choice.room) }
    var floorOverride by remember(choice) { mutableStateOf<Int?>(null) }
    val shown = location?.let { loc -> floorOverride?.let { plans.plan(loc.plan.building, it) } ?: loc.plan }
    val haptic = LocalHapticFeedback.current
    Dialog(onDismissRequest = onDismiss, properties = DialogProperties(usePlatformDefaultWidth = false)) {
        Column(Modifier.fillMaxSize().background(TimoraColors.background).systemBarsPadding().padding(horizontal = 16.dp, vertical = 12.dp),
            verticalArrangement = Arrangement.spacedBy(12.dp)) {
            Row(verticalAlignment = Alignment.CenterVertically) {
                Column(Modifier.weight(1f)) {
                    Text("Карта", style = TimoraText.custom(26, FontWeight.Bold))
                    Text(Tr.subject(lesson.name), style = TimoraText.caption, color = TimoraColors.inkSecondary, maxLines = 1)
                }
                Box(Modifier.size(34.dp).clip(CircleShape).background(TimoraColors.surfaceMuted).clickable(onClick = onDismiss),
                    contentAlignment = Alignment.Center) { Icon(Icons.Outlined.Close, "Закрыть", Modifier.size(18.dp), tint = TimoraColors.ink) }
            }
            if (choices.size > 1) Row(Modifier.fillMaxWidth().clip(RoundedCornerShape(18.dp)).background(TimoraColors.surfaceMuted).padding(4.dp),
                horizontalArrangement = Arrangement.spacedBy(4.dp)) {
                choices.forEachIndexed { index, item ->
                    val selected = index == choiceIndex
                    Column(Modifier.weight(1f).clip(RoundedCornerShape(14.dp)).background(if (selected) TimoraColors.ink else TimoraColors.surfaceMuted)
                        .clickable { haptic.performHapticFeedback(HapticFeedbackType.TextHandleMove); choiceIndex = index }.padding(vertical = 8.dp),
                        horizontalAlignment = Alignment.CenterHorizontally) {
                        Text(item.title, style = TimoraText.custom(13, FontWeight.SemiBold, if (selected) TimoraColors.onInk else TimoraColors.ink), maxLines = 1)
                        Text("ауд. ${item.room}", style = TimoraText.custom(11, color = if (selected) TimoraColors.onInk.copy(alpha = .75f) else TimoraColors.inkSecondary))
                    }
                }
            }
            if (location == null || shown == null) {
                TimoraEmptyState("Плана нет", message = "Аудитории «${choice.room}» нет на планах корпусов — планы есть для корпусов 1, 3 и 5 СибГУТИ.")
                return@Column
            }
            Row(Modifier.horizontalScroll(rememberScrollState()), horizontalArrangement = Arrangement.spacedBy(8.dp), verticalAlignment = Alignment.CenterVertically) {
                Text("К.${shown.building}", style = TimoraText.captionStrong, color = TimoraColors.inkSecondary)
                plans.floors(shown.building).forEach { floor ->
                    val selected = floor.floor == shown.floor
                    Box(Modifier.size(38.dp)) {
                        Box(Modifier.fillMaxSize().clip(CircleShape).background(if (selected) TimoraColors.ink else TimoraColors.surface)
                            .border(if (selected) 0.dp else 1.dp, TimoraColors.border, CircleShape)
                            .clickable { floorOverride = if (floor.floor == location.plan.floor) null else floor.floor },
                            contentAlignment = Alignment.Center) {
                            Text("${floor.floor}", style = TimoraText.custom(14, FontWeight.Bold, if (selected) TimoraColors.onInk else TimoraColors.ink))
                        }
                        if (floor.floor == location.plan.floor) Box(Modifier.align(Alignment.TopEnd).size(9.dp).clip(CircleShape).background(TimoraColors.positive))
                    }
                }
            }
            PlanCanvas(shown, if (shown.id == location.plan.id) location.room else null, Modifier.weight(1f).fillMaxWidth())
            val roomText = location.room?.let { "ауд. ${it.label}" } ?: "ауд. ${choice.room}"
            Text(if (shown.id != location.plan.id) "Корпус ${shown.building}, этаж ${shown.floor}. Аудитория — на этаже ${location.plan.floor}."
                else if (location.room == null) "Корпус ${shown.building}, этаж ${shown.floor}. $roomText на плане не подписана — показан этаж."
                else "Корпус ${shown.building}, этаж ${shown.floor} · $roomText",
                style = TimoraText.callout, color = TimoraColors.inkSecondary)
        }
    }
}

@Composable
private fun PlanCanvas(plan: FloorPlan, highlight: PlanRoom?, modifier: Modifier) {
    var size by remember { mutableStateOf(IntSize.Zero) }
    val zoom = remember(plan.id) { Animatable(1f) }
    val panX = remember(plan.id) { Animatable(0f) }
    val panY = remember(plan.id) { Animatable(0f) }
    val scope = rememberCoroutineScope()
    val measurer = rememberTextMeasurer()
    val pulse by rememberInfiniteTransition(label = "roomPulse").animateFloat(0f, 1f,
        infiniteRepeatable(tween(1500, easing = FastOutSlowInEasing), RepeatMode.Restart), label = "pulse")
    val line = TimoraColors.border; val roomFill = TimoraColors.background; val softFill = TimoraColors.surfaceMuted
    val ink = TimoraColors.ink; val onInk = TimoraColors.onInk; val secondary = TimoraColors.inkSecondary
    fun fit() = if (size.width == 0) 1f else minOf(size.width / plan.width, size.height / plan.height) * 0.92f
    fun limit() {
        val scale = fit() * zoom.value
        val lx = ((plan.width * scale + size.width) / 2 - size.width * .25f).coerceAtLeast(0f)
        val ly = ((plan.height * scale + size.height) / 2 - size.height * .25f).coerceAtLeast(0f)
        scope.launch { panX.snapTo(panX.value.coerceIn(-lx, lx)); panY.snapTo(panY.value.coerceIn(-ly, ly)) }
    }
    fun focus(target: Float) = scope.launch {
        val room = highlight
        val scale = fit() * target
        val dx = if (room == null || target <= 1.01f) 0f else (plan.width / 2 - (room.x + room.w / 2)) * scale
        val dy = if (room == null || target <= 1.01f) 0f else (plan.height / 2 - (room.y + room.h / 2)) * scale
        launch { zoom.animateTo(target, tween(380)) }; launch { panX.animateTo(dx, tween(380)) }; launch { panY.animateTo(dy, tween(380)) }
    }
    // Центрирует аудиторию и приближает так, чтобы рядом были видны соседние кабинеты.
    LaunchedEffect(plan.id, highlight?.id, size) { if (size.width > 0 && highlight != null) focus(2.2f) }
    Box(modifier.clip(RoundedCornerShape(26.dp)).background(TimoraColors.surface).border(1.dp, TimoraColors.border, RoundedCornerShape(26.dp))
        .onSizeChanged { size = it }) {
        Canvas(Modifier.fillMaxSize()
            .pointerInput(plan.id) {
                detectTransformGestures { _, pan, gestureZoom, _ ->
                    scope.launch {
                        zoom.snapTo((zoom.value * gestureZoom).coerceIn(0.8f, 6f))
                        panX.snapTo(panX.value + pan.x); panY.snapTo(panY.value + pan.y)
                    }
                    limit()
                }
            }
            .pointerInput(plan.id, highlight?.id) { detectTapGestures(onDoubleTap = { focus(if (zoom.value > 1.3f) 1f else 2.6f) }) }) {
            val scale = fit() * zoom.value
            val ox = (this.size.width - plan.width * scale) / 2 + panX.value
            val oy = (this.size.height - plan.height * scale) / 2 + panY.value
            translate(ox, oy) {
                plan.corridors.forEach { points ->
                    val path = Path().apply {
                        moveTo(points[0].first * scale, points[0].second * scale)
                        points.drop(1).forEach { lineTo(it.first * scale, it.second * scale) }
                        close()
                    }
                    drawPath(path, softFill.copy(alpha = .55f))
                }
                plan.rooms.forEach { room ->
                    val topLeft = Offset(room.x * scale, room.y * scale); val roomSize = Size(room.w * scale, room.h * scale)
                    val corner = CornerRadius(2f * scale.coerceAtMost(2f))
                    if (room.id == highlight?.id) {
                        drawRoundRect(ink, topLeft, roomSize, corner)
                        val grow = 6.dp.toPx() * pulse
                        drawRoundRect(ink.copy(alpha = (1f - pulse) * .45f), Offset(topLeft.x - grow, topLeft.y - grow),
                            Size(roomSize.width + grow * 2, roomSize.height + grow * 2), corner, style = Stroke(2.dp.toPx()))
                    } else {
                        drawRoundRect(if (room.isClassroom) roomFill else softFill, topLeft, roomSize, corner)
                        drawRoundRect(line, topLeft, roomSize, corner, style = Stroke(0.8.dp.toPx()))
                    }
                    if (room.isStairs) drawStairs(topLeft, roomSize, if (room.id == highlight?.id) onInk else secondary)
                    else if (room.isClassroom && roomSize.width > 22.dp.toPx() && roomSize.height > 12.dp.toPx()) {
                        val style = TextStyle(fontSize = if (room.id == highlight?.id) 12.sp else 10.sp,
                            fontWeight = if (room.id == highlight?.id) FontWeight.Bold else FontWeight.Medium,
                            color = if (room.id == highlight?.id) onInk else secondary)
                        val layout = measurer.measure(room.label, style)
                        if (layout.size.width < roomSize.width - 2) drawText(layout, topLeft = Offset(
                            topLeft.x + (roomSize.width - layout.size.width) / 2, topLeft.y + (roomSize.height - layout.size.height) / 2))
                    }
                }
                plan.stairs.forEach { (x, y) ->
                    val s = 9.dp.toPx(); drawStairs(Offset(x * scale - s / 2, y * scale - s / 2), Size(s, s), secondary)
                }
            }
        }
        Column(Modifier.align(Alignment.BottomEnd).padding(12.dp), verticalArrangement = Arrangement.spacedBy(8.dp)) {
            listOf(Icons.Outlined.Add to { scope.launch { zoom.animateTo((zoom.value * 1.4f).coerceAtMost(6f), tween(200)) }; Unit },
                Icons.Outlined.Remove to { scope.launch { zoom.animateTo((zoom.value / 1.4f).coerceAtLeast(0.8f), tween(200)) }; Unit },
                Icons.Outlined.CenterFocusStrong to { focus(if (highlight != null) 2.2f else 1f); Unit }).forEach { (icon, action) ->
                Box(Modifier.size(38.dp).clip(CircleShape).background(TimoraColors.surface).border(1.dp, TimoraColors.border, CircleShape)
                    .clickable(onClick = action), contentAlignment = Alignment.Center) { Icon(icon, null, Modifier.size(18.dp), tint = TimoraColors.ink) }
            }
        }
    }
}

/** Эмблема лестницы: три ступени контуром. */
private fun DrawScope.drawStairs(topLeft: Offset, area: Size, color: androidx.compose.ui.graphics.Color) {
    val s = minOf(area.width, area.height) * .7f
    if (s < 4f) return
    val x = topLeft.x + (area.width - s) / 2; val y = topLeft.y + (area.height - s) / 2
    val step = s / 3
    val path = Path().apply {
        moveTo(x, y + s); lineTo(x, y + s - step); lineTo(x + step, y + s - step); lineTo(x + step, y + s - step * 2)
        lineTo(x + step * 2, y + s - step * 2); lineTo(x + step * 2, y); lineTo(x + s, y)
    }
    drawPath(path, color, style = Stroke(width = (s / 9).coerceAtLeast(1.2f)))
}
