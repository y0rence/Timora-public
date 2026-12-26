package com.timora.nativeapp.ui

import android.os.PowerManager
import android.provider.Settings
import androidx.compose.animation.core.LinearEasing
import androidx.compose.animation.core.animateFloatAsState
import androidx.compose.animation.core.tween
import androidx.compose.foundation.Canvas
import androidx.compose.foundation.Image
import androidx.compose.foundation.layout.*
import androidx.compose.foundation.shape.RoundedCornerShape
import androidx.compose.runtime.*
import androidx.compose.ui.Alignment
import androidx.compose.ui.Modifier
import androidx.compose.ui.draw.clip
import androidx.compose.ui.geometry.Offset
import androidx.compose.ui.graphics.Color
import androidx.compose.ui.graphics.FilterQuality
import androidx.compose.ui.graphics.ImageBitmap
import androidx.compose.ui.graphics.StrokeCap
import androidx.compose.ui.graphics.drawscope.DrawScope
import androidx.compose.ui.graphics.drawscope.rotate
import androidx.compose.ui.graphics.drawscope.withTransform
import androidx.compose.ui.graphics.TransformOrigin
import androidx.compose.ui.graphics.graphicsLayer
import androidx.compose.ui.layout.ContentScale
import androidx.compose.ui.platform.LocalContext
import androidx.compose.ui.platform.LocalDensity
import androidx.compose.ui.platform.LocalWindowInfo
import androidx.compose.ui.res.imageResource
import androidx.compose.ui.res.painterResource
import androidx.compose.ui.unit.IntOffset
import androidx.compose.ui.unit.IntSize
import androidx.compose.ui.unit.dp
import com.timora.nativeapp.R
import java.time.LocalDate
import kotlin.math.abs
import kotlin.math.atan2
import kotlin.math.hypot
import kotlin.math.sqrt
import kotlin.math.cos
import kotlin.math.roundToInt
import kotlin.math.sin
import kotlinx.coroutines.isActive

internal enum class Holiday(val title: String) {
    NEW_YEAR("Новый год"),
    EASTER("Пасха"),
    HALLOWEEN("Хэллоуин");

    private fun window(year: Int): ClosedRange<LocalDate> {
        if (this == NEW_YEAR) return LocalDate.of(year - 1, 11, 25)..LocalDate.of(year, 1, 12)
        val day = if (this == EASTER) orthodoxEaster(year) else LocalDate.of(year, 10, 31)
        return day.minusDays(7)..day.plusDays(5)
    }

    companion object {
        private fun orthodoxEaster(year: Int): LocalDate {
            val d = (19 * (year % 19) + 15) % 30
            val e = (2 * (year % 4) + 4 * (year % 7) - d + 34) % 7
            val count = d + e + 114
            return LocalDate.of(year, count / 31, count % 31 + 1).plusDays((year / 100 - year / 400 - 2).toLong())
        }

        fun calendar(today: LocalDate): HolidayCalendar {
            var active: Holiday? = null
            var next: LocalDate? = null
            for (holiday in entries) {
                for (year in today.year..today.year + 2) {
                    val dates = holiday.window(year)
                    val boundary = when {
                        today in dates -> {
                            active = holiday
                            dates.endInclusive.plusDays(1)
                        }
                        dates.start > today -> dates.start
                        else -> continue
                    }
                    if (next == null || boundary < next) next = boundary
                }
            }
            return HolidayCalendar(active, next)
        }

        fun current(setting: String, today: LocalDate = LocalDate.now()): Holiday? = calendar(today).select(setting)
    }
}

internal data class HolidayCalendar(val active: Holiday?, val nextTransition: LocalDate?) {
    fun select(setting: String): Holiday? {
        if (setting == "off") return null
        return Holiday.entries.firstOrNull { it.name == setting } ?: active
    }
}

internal data class HolidayAccent(val holiday: Holiday, val tab: Int)
internal val LocalHolidayAccent = staticCompositionLocalOf<HolidayAccent?> { null }

@Composable
private fun holidayMotion(duration: Double? = null, staticTime: Double = 0.0, enabled: Boolean = true,
                          framesPerSecond: Int = 24): DoubleState {
    val context = LocalContext.current
    val focused = LocalWindowInfo.current.isWindowFocused
    val motion = remember(context, focused) {
        Settings.Global.getFloat(context.contentResolver, Settings.Global.ANIMATOR_DURATION_SCALE, 1f) > 0f
    }
    val powerSave = remember(context, focused) { context.getSystemService(PowerManager::class.java)?.isPowerSaveMode == true }
    val time = remember { mutableDoubleStateOf(if (motion && enabled) 0.0 else staticTime) }
    val interval = 1_000_000_000L / if (powerSave) minOf(24, framesPerSecond) else framesPerSecond
    LaunchedEffect(focused, motion, enabled, interval) {
        if (!motion || !enabled) {
            time.doubleValue = staticTime
            return@LaunchedEffect
        }
        if (!focused || (duration != null && time.doubleValue >= duration)) return@LaunchedEffect
        val previous = time.doubleValue
        val start = withFrameNanos { it }
        var nextFrame = start
        while (isActive) {
            val frame = withFrameNanos { it }
            if (frame < nextFrame) continue
            val elapsed = previous + (frame - start) / 1_000_000_000.0
            time.doubleValue = if (duration == null) elapsed else elapsed.coerceAtMost(duration)
            if (duration != null && elapsed >= duration) break
            nextFrame = maxOf(nextFrame + interval, frame)
        }
    }
    return time
}

@Composable
private fun HolidayImage(art: Int, width: Int, height: Int, modifier: Modifier = Modifier) {
    Image(painterResource(art), contentDescription = null, modifier.size(width.dp, height.dp))
}

@Composable
internal fun HolidayHeader() {
    val (holiday, tab) = LocalHolidayAccent.current ?: return
    val density = LocalDensity.current
    if (density.fontScale >= 1.6f) return
    val wide = with(density) { LocalWindowInfo.current.containerSize.width.toDp() >= 650.dp }
    Row(verticalAlignment = Alignment.Bottom, horizontalArrangement = Arrangement.spacedBy((-3).dp)) {
        when {
            tab == 0 && holiday == Holiday.EASTER -> {
                HolidayImage(R.drawable.holiday_egg_blue, 22, 29, Modifier.graphicsLayer { rotationZ = -14f })
                HolidayImage(R.drawable.holiday_egg_red, 24, 32, Modifier.graphicsLayer { rotationZ = 6f })
                HolidayImage(R.drawable.holiday_egg_gold, 22, 29, Modifier.graphicsLayer { rotationZ = 13f })
                if (wide) {
                    HolidayImage(R.drawable.holiday_egg_blue, 24, 33)
                    HolidayImage(R.drawable.holiday_egg_red, 22, 29)
                }
            }
            tab == 1 && holiday == Holiday.NEW_YEAR -> {
                HolidayImage(R.drawable.holiday_elf_green, if (wide) 29 else 18, if (wide) 42 else 29)
                HolidayImage(R.drawable.holiday_deer, if (wide) 47 else 31, if (wide) 44 else 32)
                HolidayImage(R.drawable.holiday_gift_wagon, if (wide) 47 else 31, if (wide) 34 else 26)
                HolidayImage(R.drawable.holiday_elf_red, if (wide) 29 else 17, if (wide) 41 else 25)
                if (wide) HolidayImage(R.drawable.holiday_snowflake, 20, 30)
            }
            tab == 1 && holiday == Holiday.HALLOWEEN -> HolidayMummy(wide)
            tab == 2 && holiday == Holiday.NEW_YEAR -> {
                if (wide) HolidayImage(R.drawable.holiday_snowflake, 25, 35)
                HolidayImage(R.drawable.holiday_snowman, if (wide) 54 else 41, if (wide) 60 else 46)
                if (wide) HolidayImage(R.drawable.holiday_gift_wagon, 43, 29)
            }
            tab == 2 && holiday == Holiday.HALLOWEEN -> {
                if (wide) HolidayImage(R.drawable.holiday_pumpkin, 31, 27)
                HolidaySkeletonDance(Modifier.size(if (wide) 74.dp else 57.dp, if (wide) 66.dp else 53.dp))
                if (wide) HolidayImage(R.drawable.holiday_pumpkin, 24, 22)
            }
        }
    }
}

@Composable
private fun HolidayMummy(wide: Boolean) {
    val time = holidayMotion(duration = 2.1, staticTime = 2.1)
    Box(Modifier.size(if (wide) 124.dp else 92.dp, if (wide) 56.dp else 44.dp)) {
        HolidayImage(R.drawable.holiday_sarcophagus, if (wide) 45 else 34, if (wide) 52 else 40,
            Modifier.align(Alignment.BottomStart).offset(x = 12.dp))
        HolidayImage(R.drawable.holiday_mummy, if (wide) 39 else 29, if (wide) 50 else 37,
            Modifier.align(Alignment.BottomStart).graphicsLayer {
                val fraction = time.doubleValue / 2.1
                val p = (fraction * 1.5).coerceAtMost(1.0)
                val remainder = 1 - p
                val rise = 1 - remainder * remainder * remainder
                val step = ((fraction - .55) / .45).coerceAtLeast(0.0)
                translationX = 14.dp.toPx() + 27.dp.toPx() * step.toFloat()
                translationY = 18.dp.toPx() * (1 - rise).toFloat() - 5.dp.toPx() * (rise - step).toFloat()
                alpha = rise.toFloat()
            })
        HolidayImage(R.drawable.holiday_pumpkin, 18, 17, Modifier.align(Alignment.BottomStart))
        Row(Modifier.align(Alignment.BottomEnd), verticalAlignment = Alignment.Bottom) {
            HolidayImage(R.drawable.holiday_pumpkin, 21, 19)
            if (wide) HolidayImage(R.drawable.holiday_pumpkin, 18, 16)
        }
    }
}

@Composable
internal fun HolidaySnowfall(modifier: Modifier = Modifier) {
    val time = holidayMotion()
    val snow = if (TimoraColors.dark) Color(0xFFD2EFFF) else Color(0xFF5C97C6)
    Canvas(modifier) {
        if (size.width <= 0 || size.height <= 0) return@Canvas
        val t = time.doubleValue
        val wide = size.width >= 600.dp.toPx()
        repeat(if (wide) 30 else 16) { index ->
            val y = ((index * 47.dp.toPx() + t * (10 + index % 7).dp.toPx()) % size.height).toFloat()
            val x = (index * 61.dp.toPx()) % size.width + (sin(t * .48 + index) * 6.dp.toPx()).toFloat()
            val alpha = sin(Math.PI * y / size.height).toFloat() * .42f
            drawCircle(snow.copy(alpha = alpha), (1.2f + index % 3 * .65f).dp.toPx(), Offset(x, y))
        }
    }
}

@Composable
internal fun HolidayBaubles(modifier: Modifier = Modifier) {
    val density = LocalDensity.current
    val wide = with(density) { LocalWindowInfo.current.containerSize.width.toDp() >= 650.dp }
    Row(modifier, horizontalArrangement = Arrangement.spacedBy(3.dp)) {
        HolidayImage(R.drawable.holiday_wreath, if (wide) 122 else 92, if (wide) 25 else 21)
        if (wide) {
            HolidayImage(R.drawable.holiday_bauble_gold, 16, 20, Modifier.offset(y = 3.dp))
            HolidayImage(R.drawable.holiday_bauble_blue, 16, 19)
        }
    }
}

@Composable
internal fun HolidayLessonMarker(progress: Float, holiday: Holiday, finished: Boolean, modifier: Modifier) {
    val fraction by animateFloatAsState(progress.coerceIn(0f, 1f), tween(950, easing = LinearEasing), label = "holidayLessonMarker")
    val winter = holiday == Holiday.NEW_YEAR
    val time = holidayMotion(enabled = !finished, framesPerSecond = 45)
    BoxWithConstraints(modifier) {
        val width = maxWidth
        if (winter) {
            Box(Modifier.wrapContentSize(Alignment.TopStart, unbounded = true)
                .offset { IntOffset((width * fraction - 32.dp).roundToPx(), (-13).dp.roundToPx()) }
                .size(64.dp, 28.dp), contentAlignment = Alignment.Center) {
                Canvas(Modifier.matchParentSize()) {
                    val t = time.doubleValue
                    if (t > 0.0 && fraction > 0f) {
                        repeat(5) { i ->
                            val age = ((t * 1.24 + i / 5.0) % 1).toFloat()
                            val dust = Offset(size.width / 2 - (15 + age * 15).dp.toPx(),
                                size.height / 2 + (6 - age * (3 + i * .55f)).dp.toPx())
                            drawCircle(Color(0xFFE3F5FF).copy(alpha = (1 - age) * .64f), (.45f + age * .72f).dp.toPx(), dust)
                        }
                    }
                }
                HolidayImage(R.drawable.holiday_santa_sleigh, 46, 26, Modifier.graphicsLayer {
                    val phase = time.doubleValue * 2.45
                    transformOrigin = TransformOrigin(.5f, 1f)
                    rotationZ = (sin(phase) * 3.6).toFloat()
                    translationY = (-.9 * sin(phase + .4) - .42 * sin(phase * 2)).toFloat().dp.toPx()
                })
            }
        } else {
            repeat(3) { index ->
                HolidayImage(R.drawable.holiday_bat, 11 - index, 9,
                    Modifier.wrapContentSize(Alignment.TopStart, unbounded = true)
                        .offset {
                            val position = (width * fraction).toPx()
                            val spacing = ((position + 13.dp.toPx()) / 33.dp.toPx()).coerceIn(.38f, 1f)
                            IntOffset((position - (20 + index * 6).dp.toPx() * spacing).toInt(), (-8 - index * 3).dp.roundToPx())
                        }
                        .graphicsLayer {
                            val t = time.doubleValue
                            scaleY = .72f + abs(sin(t * 11 + index * 2.1)).toFloat() * .28f
                            translationY = 2.dp.toPx() * sin(t * 6 + index).toFloat()
                        })
            }
            HolidayVampireWalk(time, Modifier.wrapContentSize(Alignment.TopStart, unbounded = true)
                .offset { IntOffset((width * fraction - 15.5.dp).roundToPx(), (-16).dp.roundToPx()) }
                .size(31.dp, 32.dp))
        }
    }
}

@Composable
internal fun HolidayGradeFrame(holiday: Holiday, modifier: Modifier = Modifier) {
    val winter = holiday == Holiday.NEW_YEAR
    val time = if (winter) holidayMotion(duration = 2.3, staticTime = 2.3) else holidayMotion()
    BoxWithConstraints(modifier.clip(RoundedCornerShape(TimoraRadius.hero))) {
        val wide = maxWidth >= 410.dp
        fun growth(delay: Double): Float {
            val rest = (1.0 - (time.doubleValue - delay) / 1.82).coerceIn(0.0, 1.0)
            return (1 - rest * rest * rest).toFloat()
        }
        if (winter) {
            EdgeTexture(R.drawable.holiday_frost_top, Modifier.align(Alignment.TopEnd)
                .offset(x = -maxWidth * .155f, y = (-3).dp)
                .size(minOf(maxWidth * .30f, if (wide) 128.dp else 96.dp), if (wide) 16.dp else 13.dp)
                .graphicsLayer {
                    val amount = growth(0.0)
                    transformOrigin = TransformOrigin(1f, 0f)
                    scaleX = .4f + amount * .6f
                    scaleY = .2f + amount * .8f
                    alpha = amount * .71f
                })
            EdgeTexture(R.drawable.holiday_frost_side, Modifier.align(Alignment.CenterStart)
                .offset(x = (-3).dp, y = -maxHeight * .105f)
                .size(if (wide) 12.dp else 9.dp, maxHeight * .28f)
                .graphicsLayer {
                    val amount = growth(.23)
                    transformOrigin = TransformOrigin(0f, .5f)
                    scaleX = .28f + amount * .52f
                    alpha = amount * .52f
                })
            EdgeTexture(R.drawable.holiday_frost_bottom, Modifier.align(Alignment.BottomEnd)
                .offset(x = (-15).dp, y = 3.dp)
                .size(minOf(maxWidth * .36f, if (wide) 148.dp else 110.dp), if (wide) 19.dp else 15.dp)
                .graphicsLayer {
                    val amount = growth(.48)
                    transformOrigin = TransformOrigin(1f, 1f)
                    scaleX = .35f + amount * .65f
                    scaleY = .23f + amount * .77f
                    alpha = amount * .62f
                })
        } else {
            EdgeTexture(R.drawable.holiday_web_upper, Modifier.align(Alignment.TopStart)
                .size(if (wide) 145.dp else 112.dp, if (wide) 58.dp else 43.dp).graphicsLayer {
                    val tension = sin(time.doubleValue * 1.8).toFloat()
                    transformOrigin = TransformOrigin(0f, 0f)
                    scaleX = 1 + tension * .012f
                    scaleY = 1 + tension * .073f
                    alpha = .91f
                })
            EdgeTexture(R.drawable.holiday_web_lower, Modifier.align(Alignment.BottomEnd)
                .size(if (wide) 151.dp else 122.dp, if (wide) 63.dp else 49.dp).graphicsLayer {
                    val tension = sin(time.doubleValue * 1.8).toFloat()
                    transformOrigin = TransformOrigin(1f, 1f)
                    scaleX = 1 - tension * .021f
                    scaleY = 1 - tension * .051f
                    alpha = .91f
                })
            if (wide) EdgeTexture(R.drawable.holiday_web_upper, Modifier.align(Alignment.TopEnd).size(66.dp, 28.dp)
                .graphicsLayer { scaleX = -1f; alpha = .5f })
        }
    }
}

@Composable
private fun EdgeTexture(art: Int, modifier: Modifier) {
    Image(painterResource(art), contentDescription = null, modifier, contentScale = ContentScale.FillBounds)
}

private enum class SkeletonDance(val tempo: Float) { SIDE_STEPS(3.2f), HEEL_TAPS(4.8f) }

private const val SKELETON_ENTRANCE = 2.45

private fun holidayEase(progress: Double): Float {
    val x = progress.coerceIn(0.0, 1.0).toFloat()
    return x * x * (3 - 2 * x)
}

private class SkeletonDancePose(time: Double, private val dance: SkeletonDance, private val energy: Float) {
    data class Limb(val root: Offset, val hinge: Offset, val end: Offset, val tip: Offset)

    val phase = time.toFloat() * dance.tempo
    val sway = sin(phase) * energy
    private val taps = dance == SkeletonDance.HEEL_TAPS
    private val bounce = if (taps) sin(phase * 2) * 1.6f * energy else -abs(sway) * 3
    val hips = Offset(56 + sway * (if (taps) 3.4f else 7f), 56 + bounce)
    val shoulders = Offset(hips.x - sway * (if (taps) 2.2f else 8f), hips.y - 25 - abs(cos(phase)) * 2 * energy)
    val head = Offset(shoulders.x + cos(phase * 2) * 1.8f * energy, shoulders.y - 15)

    fun arm(side: Int): Limb {
        val beat = (1 + sin(phase - side * 1.35f)) / 2 * energy
        val swing = if (taps) (.5f + .5f * cos(phase * 2)) * energy else beat
        val shoulder = Offset(shoulders.x + side * 10, shoulders.y + side * sway * 1.6f)
        val elbow = point(shoulder, 16f, side * (21 + beat * (if (taps) 24 else 67)))
        val wrist = point(elbow, 14f, side * (36 + swing * (if (taps) 134 else 103)))
        return Limb(shoulder, elbow, wrist, point(wrist, 5f, side * (48 + swing * 103)))
    }

    fun leg(side: Int): Limb {
        val lift = (sway * side).coerceAtLeast(0f)
        val bend = sin(lift * Math.PI).toFloat() * (if (taps) 58 else 30)
        val hip = Offset(hips.x + side * 5.5f, hips.y + 3)
        val knee = point(hip, 18f, side * (8 + (if (taps) 25 else 43) * lift))
        val ankle = point(knee, 17f, side * (3 + (if (taps) 17 else 55) * lift - bend))
        return Limb(hip, knee, ankle, point(ankle, 7f, side * (76 + (if (taps) 36 else 16) * lift)))
    }

    private fun point(origin: Offset, length: Float, degrees: Float): Offset {
        val angle = degrees * (Math.PI / 180).toFloat()
        return origin + Offset(sin(angle), cos(angle)) * length
    }
}

@Composable
private fun HolidaySkeletonDance(modifier: Modifier) {
    val dance = remember { SkeletonDance.entries.random() }
    val time = holidayMotion(staticTime = SKELETON_ENTRANCE, framesPerSecond = 45)
    val skull = ImageBitmap.imageResource(R.drawable.holiday_skeleton_head)
    val ribcage = ImageBitmap.imageResource(R.drawable.holiday_skeleton_ribs)
    val pelvis = ImageBitmap.imageResource(R.drawable.holiday_skeleton_hips)
    val coffin = ImageBitmap.imageResource(R.drawable.holiday_coffin_open)
    val lid = ImageBitmap.imageResource(R.drawable.holiday_coffin_lid)

    Canvas(modifier) {
        val t = time.doubleValue
        val opening = holidayEase((t - .13) / .52)
        val emerging = holidayEase((t - .52) / 1.22)
        val leaving = holidayEase((t - 1.48) / .86)
        val danceTime = (t - SKELETON_ENTRANCE).coerceAtLeast(0.0)
        val energy = maxOf(holidayEase(danceTime / .55), sin(emerging * Math.PI).toFloat() * .26f)
        val zoom = minOf(size.width / 112, size.height / 104)
        withTransform({
            translate((size.width - 112 * zoom) / 2, (size.height - 104 * zoom) / 2)
            scale(zoom, zoom, Offset.Zero)
        }) {
            val coffinX = 45 - leaving * 10
            if (leaving < 1f) drawDancePiece(coffin, Offset(coffinX, 57 + leaving * 7), 36, 83, -leaving * 8, 1 - leaving)
            if (opening > 0f) {
                val kneel = .70f + .30f * emerging
                withTransform({
                    translate(-11.5f * (1 - emerging) + 6 * emerging * (1 - leaving),
                        (-3 * sin(Math.PI * emerging)).toFloat())
                    scale(kneel, kneel, Offset(56f, 100f))
                }) {
                    drawSkeleton(SkeletonDancePose(danceTime, dance, energy), skull, ribcage, pelvis)
                }
            }
            if (leaving < 1f) drawDancePiece(lid, Offset(coffinX - opening * 26, 57 + opening * 9 + leaving * 7),
                (36 * (1 - opening * .45f)).roundToInt(), 83, -opening * 25, 1 - leaving)
        }
    }
}

private fun DrawScope.drawSkeleton(pose: SkeletonDancePose, skull: ImageBitmap, ribcage: ImageBitmap, pelvis: ImageBitmap) {
    for (side in -1..1 step 2) {
        val leg = pose.leg(side)
        drawDanceBone(leg.root, leg.hinge, 3.8f)
        drawDanceBone(leg.hinge, leg.end, 2.8f)
        drawDanceBone(leg.end, leg.tip, 4.2f)
        drawCircle(Color(0xFFF0D2A0), 1.8f, leg.hinge)

        val arm = pose.arm(side)
        drawDanceBone(arm.root, arm.hinge, 3.3f)
        drawDanceBone(arm.hinge, arm.end, 2.6f)
        drawDanceBone(arm.end, arm.tip, 3.5f)
        drawCircle(Color(0xFFF0D2A0), 1.55f, arm.hinge)
        for (index in -1..1) {
            drawDanceBone(arm.tip, arm.tip + Offset(side * 2.9f, index * 2.1f), 1.05f)
        }
    }
    val chest = Offset((pose.shoulders.x + pose.hips.x) / 2, pose.shoulders.y + 11)
    drawDancePiece(ribcage, chest, 21, 27, pose.sway * 10)
    drawDancePiece(pelvis, pose.hips, 17, 12, pose.sway * -9)
    drawDancePiece(skull, pose.head, 19, 23, pose.sway * -14)
}

private fun DrawScope.drawDanceBone(start: Offset, end: Offset, width: Float) {
    drawLine(Color(0xFF997044), start, end, width + 1.3f, StrokeCap.Round)
    drawLine(Color(0xFFEBCD96), start, end, width, StrokeCap.Round)
    if (width >= 2.6f) {
        val light = Offset(-.55f, -.35f)
        drawLine(Color(0xFFF9E9BC), start + light, end + light, .9f, StrokeCap.Round)
    }
}

private fun DrawScope.drawDancePiece(art: ImageBitmap, center: Offset, width: Int, height: Int, angle: Float,
                                     alpha: Float = 1f) {
    rotate(angle, center) {
        drawImage(art, dstOffset = IntOffset((center.x - width / 2f).roundToInt(), (center.y - height / 2f).roundToInt()),
            dstSize = IntSize(width, height), alpha = alpha, filterQuality = FilterQuality.Medium)
    }
}

@Composable
private fun HolidayVampireWalk(time: DoubleState, modifier: Modifier) {
    val torso = ImageBitmap.imageResource(R.drawable.holiday_vampire_torso)
    val cape = ImageBitmap.imageResource(R.drawable.holiday_vampire_cape)
    val trouser = ImageBitmap.imageResource(R.drawable.holiday_vampire_trouser)
    val shoe = ImageBitmap.imageResource(R.drawable.holiday_vampire_shoe)

    Canvas(modifier) {
        val t = time.doubleValue
        val moving = t > 0
        val cycle = t * 1.36 * 2 * Math.PI
        val zoom = size.height / 102
        withTransform({
            translate((size.width - 70 * zoom) / 2)
            scale(zoom, zoom, Offset.Zero)
        }) {
            val bob = if (moving) (cos(cycle * 2) * 1.15).toFloat() else 0f
            val hip = Offset(35f, 63 + bob)
            val clasp = Offset(34f, 31 + bob)
            rotate(if (moving) (sin(cycle - 1.2) * 7).toFloat() else 0f, clasp) {
                drawDancePiece(cape, clasp + Offset(-14f, 22f), 36, 48, 0f)
            }
            for (rear in listOf(true, false)) {
                val phase = (t * 1.36 + (if (rear) .5 else 0.0)) % 1
                val swing = ((phase - .58) / .42).coerceIn(0.0, 1.0)
                val step = if (phase < .58) (1 - phase / .58).toFloat() else holidayEase(swing)
                val lift = sin(Math.PI * swing).toFloat()
                val ankle = if (moving) Offset(23 + 23 * step, 92 - lift * 11) else Offset(if (rear) 31f else 38f, 92f)
                val delta = ankle - hip
                val distance = hypot(delta.x, delta.y).coerceAtLeast(1f)
                val bend = sqrt((16 * 16 - distance * distance / 4).coerceAtLeast(0f))
                val knee = (hip + ankle) / 2f + Offset(delta.y, -delta.x) * (bend / distance)
                val alpha = if (rear) .73f else 1f

                drawVampireLeg(trouser, hip, knee, if (rear) 8 else 9, alpha)
                drawVampireLeg(trouser, knee, ankle, if (rear) 7 else 8, alpha)
                rotate(if (moving) lift * (18 - 37 * swing).toFloat() else 0f, ankle) {
                    drawDancePiece(shoe, ankle + Offset(4.5f, 2f), 17, 8, 0f, alpha)
                }
            }
            rotate(if (moving) 3 + (sin(cycle) * 2.6).toFloat() else 3f, hip) {
                drawDancePiece(torso, Offset(36.5f, 36.5f + bob), 35, 59, 0f)
            }
        }
    }
}

private fun DrawScope.drawVampireLeg(art: ImageBitmap, start: Offset, end: Offset, width: Int, alpha: Float) {
    val delta = end - start
    val rotation = (atan2(-delta.x, delta.y) * 180 / Math.PI).toFloat()
    rotate(rotation, start) {
        val length = hypot(delta.x, delta.y).roundToInt() + 3
        drawDancePiece(art, start + Offset(0f, length / 2f - 1), width, length, 0f, alpha)
    }
}
