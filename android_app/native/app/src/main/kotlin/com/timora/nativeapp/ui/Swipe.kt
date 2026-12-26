package com.timora.nativeapp.ui

import androidx.compose.animation.core.Animatable
import androidx.compose.animation.core.FastOutSlowInEasing
import androidx.compose.animation.core.tween
import androidx.compose.foundation.gestures.Orientation
import androidx.compose.foundation.gestures.draggable
import androidx.compose.foundation.gestures.rememberDraggableState
import androidx.compose.runtime.Composable
import androidx.compose.runtime.Stable
import androidx.compose.runtime.getValue
import androidx.compose.runtime.mutableFloatStateOf
import androidx.compose.runtime.remember
import androidx.compose.runtime.rememberCoroutineScope
import androidx.compose.runtime.rememberUpdatedState
import androidx.compose.runtime.setValue
import androidx.compose.ui.Modifier
import androidx.compose.ui.draw.clipToBounds
import androidx.compose.ui.graphics.graphicsLayer
import androidx.compose.ui.hapticfeedback.HapticFeedback
import androidx.compose.ui.hapticfeedback.HapticFeedbackType
import androidx.compose.ui.layout.onSizeChanged
import androidx.compose.ui.platform.LocalHapticFeedback
import kotlinx.coroutines.CoroutineScope
import kotlinx.coroutines.CoroutineStart
import kotlinx.coroutines.launch
import kotlin.math.abs

/**
 * Листание свайпом: справа налево — следующий день, слева направо — предыдущий. Движение нарочно сдержанное и быстрое:
 * содержимое чуть смещается за пальцем (не более ~12% ширины) и слегка гаснет, день меняется за доли секунды, без «карусели».
 * Решает расстояние (больше ~пятой части ширины) или скорость броска: быстрый короткий взмах тоже листает.
 * Горизонтальный жест не мешает вертикальной прокрутке списка: каждый уходит в ту ось, в которую палец сдвинулся раньше.
 */
@Stable
class SwipePaging internal constructor(
    private val scope: CoroutineScope,
    private val haptic: HapticFeedback,
    private val onPrev: () -> Unit,
    private val onNext: () -> Unit,
    private val enabled: () -> Boolean = { true },
) {
    internal val offset = Animatable(0f)
    internal var width by mutableFloatStateOf(1f)

    /** Жест — вешается на весь экран (в том числе на пустые места). */
    fun gesture(modifier: Modifier = Modifier): Modifier = if (!enabled()) modifier else modifier
        .clipToBounds()
        .onSizeChanged { width = it.width.toFloat().coerceAtLeast(1f) }
        .draggable(state, Orientation.Horizontal, onDragStarted = { scope.launch { offset.stop() } },
            onDragStopped = { velocity -> settle(velocity) })

    /** Сдвиг и прозрачность для того, что листается (карточки пар); шапку и неделю не трогаем. */
    fun content(modifier: Modifier = Modifier): Modifier = modifier.graphicsLayer {
        translationX = offset.value
        alpha = 1f - (abs(offset.value) / (width * MAX_SHIFT)).coerceIn(0f, 1f) * 0.25f
    }

    private val state = androidx.compose.foundation.gestures.DraggableState { delta ->
        // Содержимое отстаёт от пальца: смещение небольшое, с упругим сопротивлением к краю.
        scope.launch(start = CoroutineStart.UNDISPATCHED) {
            val room = 1f - abs(offset.value) / (width * MAX_SHIFT)
            offset.snapTo((offset.value + delta * 0.35f * room.coerceIn(0.2f, 1f)).coerceIn(-width * MAX_SHIFT, width * MAX_SHIFT))
        }
    }

    private suspend fun settle(velocity: Float) {
        val dx = offset.value
        val fast = abs(velocity) > FLING
        val far = abs(dx) > width * MAX_SHIFT * 0.55f          // палец прошёл ~пятую часть ширины
        val direction = when {
            far -> if (dx < 0) -1 else 1
            fast && (dx == 0f || (dx < 0) == (velocity < 0)) -> if (velocity < 0) -1 else 1
            else -> 0
        }
        if (direction == 0) {
            offset.animateTo(0f, tween(durationMillis = 100, easing = FastOutSlowInEasing))
            return
        }
        haptic.performHapticFeedback(HapticFeedbackType.TextHandleMove)
        if (direction < 0) onNext() else onPrev()                       // справа налево — вперёд; день меняется сразу
        offset.snapTo(-direction * width * 0.05f)                       // новый день чуть въезжает с другой стороны
        offset.animateTo(0f, tween(durationMillis = 110, easing = FastOutSlowInEasing))
    }

    private companion object {
        const val MAX_SHIFT = 0.12f
        const val FLING = 500f
    }
}

@Composable
fun rememberSwipePaging(enabled: Boolean = true, onPrev: () -> Unit, onNext: () -> Unit): SwipePaging {
    val scope = rememberCoroutineScope()
    val haptic = LocalHapticFeedback.current
    val prev by rememberUpdatedState(onPrev)
    val next by rememberUpdatedState(onNext)
    val on by rememberUpdatedState(enabled)
    return remember(scope, haptic) { SwipePaging(scope, haptic, { prev() }, { next() }, { on }) }
}
