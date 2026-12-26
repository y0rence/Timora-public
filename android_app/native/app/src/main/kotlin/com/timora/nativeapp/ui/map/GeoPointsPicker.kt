package com.timora.nativeapp.ui.map

import android.Manifest
import android.graphics.Paint
import android.graphics.Typeface
import android.location.Location
import androidx.activity.compose.rememberLauncherForActivityResult
import androidx.activity.result.contract.ActivityResultContracts
import androidx.compose.foundation.BorderStroke
import androidx.compose.foundation.Canvas
import androidx.compose.foundation.background
import androidx.compose.foundation.border
import androidx.compose.foundation.clickable
import androidx.compose.foundation.gestures.detectTapGestures
import androidx.compose.foundation.gestures.detectTransformGestures
import androidx.compose.foundation.layout.*
import androidx.compose.foundation.lazy.LazyColumn
import androidx.compose.foundation.lazy.itemsIndexed
import androidx.compose.foundation.shape.CircleShape
import androidx.compose.foundation.shape.RoundedCornerShape
import androidx.compose.material.icons.Icons
import androidx.compose.material.icons.outlined.Close
import androidx.compose.material.icons.outlined.MyLocation
import androidx.compose.material3.*
import com.timora.nativeapp.ui.Icon
import com.timora.nativeapp.ui.Text
import androidx.compose.runtime.*
import androidx.compose.ui.Alignment
import androidx.compose.ui.Modifier
import androidx.compose.ui.draw.clip
import androidx.compose.ui.geometry.Offset
import androidx.compose.ui.graphics.Color
import androidx.compose.ui.graphics.drawscope.Stroke
import androidx.compose.ui.graphics.nativeCanvas
import androidx.compose.ui.graphics.toArgb
import androidx.compose.ui.hapticfeedback.HapticFeedbackType
import androidx.compose.ui.input.pointer.pointerInput
import androidx.compose.ui.layout.onSizeChanged
import androidx.compose.ui.platform.LocalContext
import androidx.compose.ui.platform.LocalDensity
import androidx.compose.ui.platform.LocalHapticFeedback
import androidx.compose.ui.platform.testTag
import androidx.compose.ui.semantics.contentDescription
import androidx.compose.ui.semantics.semantics
import androidx.compose.ui.text.style.TextAlign
import androidx.compose.ui.unit.IntSize
import androidx.compose.ui.unit.dp
import androidx.compose.ui.window.Dialog
import androidx.compose.ui.window.DialogProperties
import com.timora.nativeapp.data.*
import com.timora.nativeapp.ui.*
import kotlinx.coroutines.CancellationException
import kotlinx.coroutines.suspendCancellableCoroutine
import kotlin.coroutines.resume
import kotlin.math.min
import kotlin.math.roundToInt

/** Кампус Кирова, 86 — туда смотрит карта, пока мест нет. */
private val campusCenter = LatLon(55.0136, 82.9495)

/**
 * Староста отмечает на карте до [maxPoints] мест, у которых группа отмечается по геолокации, как
 * GeoPointsPicker в iOS. Нажатие на карту добавляет точку, нажатие на её номер — убирает; кружок —
 * радиус отметки. Проще всего — «Где я сейчас», стоя в аудитории: точка встаёт ровно туда, где идут пары.
 */
@OptIn(ExperimentalMaterial3Api::class)
@Composable
fun GeoPointsPicker(api: TimoraApi, initial: List<GeoPoint>, maxPoints: Int, radius: Int, saving: Boolean,
                    onSave: (List<GeoPoint>) -> Unit, onDismiss: () -> Unit) {
    val context = LocalContext.current
    val density = LocalDensity.current.density
    val haptic = LocalHapticFeedback.current
    val points = remember { initial.toMutableStateList() }
    var city by remember { mutableStateOf<CityMap?>(null) }
    var mapError by remember { mutableStateOf<String?>(null) }
    var message by remember { mutableStateOf<String?>(null) }
    var locating by remember { mutableStateOf(false) }
    var locateRequest by remember { mutableIntStateOf(0) }
    var userLocation by remember { mutableStateOf<LatLon?>(null) }
    var viewport by remember { mutableStateOf(IntSize.Zero) }
    var zoom by remember { mutableFloatStateOf(1f) }
    var translation by remember { mutableStateOf(Offset.Zero) }
    var fitted by remember { mutableStateOf(false) }

    LaunchedEffect(api) {
        try { city = CityMapCache.load({ api.cityMap() }) }
        catch (cancelled: CancellationException) { throw cancelled }
        catch (_: Exception) { mapError = "Карта не загрузилась — проверьте подключение" }
    }

    fun focus(point: LatLon, meters: Double) {
        val map = city ?: return
        if (viewport.width == 0) return
        zoom = map.scaleToShow(point, meters, viewport.width.toFloat())
        translation = Offset(viewport.width / 2f, viewport.height / 2f) - map.pixelFor(point) * zoom
    }
    // Первый показ: все выбранные места целиком или кампус, если мест ещё нет.
    LaunchedEffect(city, viewport) {
        val map = city ?: return@LaunchedEffect
        if (fitted || viewport.width == 0) return@LaunchedEffect
        fitted = true
        if (points.size <= 1) { focus(points.firstOrNull()?.let { LatLon(it.lat, it.lon) } ?: campusCenter, if (points.isEmpty()) 900.0 else 600.0); return@LaunchedEffect }
        val pixels = points.map { map.pixelFor(LatLon(it.lat, it.lon)) }
        val left = pixels.minOf { it.x }; val right = pixels.maxOf { it.x }
        val top = pixels.minOf { it.y }; val bottom = pixels.maxOf { it.y }
        val pad = 60 * density
        zoom = min((viewport.width - 2 * pad) / (right - left).coerceAtLeast(1f), (viewport.height - 2 * pad) / (bottom - top).coerceAtLeast(1f))
            .coerceIn(map.scaleFor(12.0, density), map.scaleFor(17.5, density))
        translation = Offset(viewport.width / 2f, viewport.height / 2f) - Offset((left + right) / 2, (top + bottom) / 2) * zoom
    }

    fun add(point: LatLon): Boolean {
        if (points.size >= maxPoints) {
            message = "Не больше $maxPoints мест — уберите одно, нажав на его номер."
            return false
        }
        message = null
        haptic.performHapticFeedback(HapticFeedbackType.TextHandleMove)
        points += GeoPoint(point.lat, point.lon, "")
        return true
    }
    fun remove(index: Int) {
        if (index !in points.indices) return
        haptic.performHapticFeedback(HapticFeedbackType.TextHandleMove)
        points.removeAt(index)
        message = null
    }

    val permission = rememberLauncherForActivityResult(ActivityResultContracts.RequestMultiplePermissions()) { result ->
        if (result.values.any { it }) locateRequest++ else message = "Без доступа к геолокации отметьте место нажатием на карту."
    }
    LaunchedEffect(locateRequest) {
        if (locateRequest == 0) return@LaunchedEffect
        locating = true
        val location = suspendCancellableCoroutine<Location?> { continuation ->
            currentLocation(context) { if (continuation.isActive) continuation.resume(it) }
        }
        locating = false
        if (location == null) { message = "Не удалось определить местоположение — включите геолокацию или отметьте место на карте."; return@LaunchedEffect }
        val here = LatLon(location.latitude, location.longitude)
        userLocation = here
        if (add(here) && location.hasAccuracy() && location.accuracy > 100)
            message = "Геолокация неточная (±${location.accuracy.roundToInt()} м) — проверьте точку на карте."
        focus(here, 500.0)
    }

    Dialog(onDismissRequest = onDismiss, properties = DialogProperties(usePlatformDefaultWidth = false)) {
        Surface(Modifier.fillMaxSize(), color = TimoraColors.background) {
            Column(Modifier.fillMaxSize()) {
                TopAppBar(
                    title = { Text("Где можно отметиться", style = TimoraText.headline) },
                    navigationIcon = { TextButton(onClick = onDismiss) { Text("Отмена", color = TimoraColors.ink) } },
                    colors = TopAppBarDefaults.topAppBarColors(containerColor = TimoraColors.background),
                )
                LazyColumn(Modifier.weight(1f).fillMaxWidth().imePadding(), contentPadding = PaddingValues(horizontal = TimoraSpacing.screen, vertical = TimoraSpacing.l),
                    verticalArrangement = Arrangement.spacedBy(TimoraSpacing.m)) {
                    item {
                        Text("Нажмите на карту — появится точка (до $maxPoints). Нажмите на номер точки, чтобы убрать её. Кружок — радиус отметки $radius м.",
                            style = TimoraText.caption, color = TimoraColors.inkSecondary)
                    }
                    item {
                        val shape = RoundedCornerShape(TimoraRadius.card)
                        Box(Modifier.fillMaxWidth().height(320.dp).clip(shape).border(1.dp, TimoraColors.border, shape)) {
                            val map = city
                            if (map == null) Box(Modifier.fillMaxSize().background(TimoraColors.surfaceMuted), contentAlignment = Alignment.Center) {
                                if (mapError == null) CircularProgressIndicator(color = TimoraColors.ink)
                                else Text(mapError.orEmpty(), style = TimoraText.caption, color = TimoraColors.inkSecondary, textAlign = TextAlign.Center,
                                    modifier = Modifier.padding(TimoraSpacing.l))
                            } else {
                                val minZoom = map.scaleFor(11.0, density)
                                val maxZoom = map.scaleFor(19.0, density)
                                PointsMap(map, points, radius, userLocation, zoom, translation, Modifier.fillMaxSize().onSizeChanged { viewport = it }
                                    .testTag("points-map")
                                    .semantics { contentDescription = com.timora.nativeapp.i18n.Tr.t("Карта: нажмите, чтобы поставить место отметки") }
                                    .pointerInput(map) {
                                        detectTransformGestures { centroid, pan, factor, _ ->
                                            val next = (zoom * factor).coerceIn(minZoom, maxZoom)
                                            translation = centroid - (centroid - translation) * (next / zoom) + pan
                                            zoom = next
                                        }
                                    }
                                    .pointerInput(map) {
                                        detectTapGestures { tap ->
                                            // Нажатие на номер убирает точку, по пустому месту — добавляет новую.
                                            val hit = points.indices.minByOrNull { (map.pixelFor(LatLon(points[it].lat, points[it].lon)) * zoom + translation - tap).getDistance() }
                                                ?.takeIf { (map.pixelFor(LatLon(points[it].lat, points[it].lon)) * zoom + translation - tap).getDistance() <= 20 * density }
                                            if (hit != null) remove(hit) else add(map.locationFor((tap - translation) / zoom))
                                        }
                                    })
                            }
                            Surface(Modifier.align(Alignment.BottomStart).padding(TimoraSpacing.m).clip(CircleShape).clickable(enabled = !locating) {
                                if (hasLocationPermission(context)) locateRequest++
                                else permission.launch(arrayOf(Manifest.permission.ACCESS_FINE_LOCATION, Manifest.permission.ACCESS_COARSE_LOCATION))
                            }, shape = CircleShape, color = TimoraColors.surface.copy(alpha = .94f), border = BorderStroke(1.dp, TimoraColors.border)) {
                                Row(Modifier.height(34.dp).padding(horizontal = TimoraSpacing.m), verticalAlignment = Alignment.CenterVertically,
                                    horizontalArrangement = Arrangement.spacedBy(TimoraSpacing.xs)) {
                                    if (locating) CircularProgressIndicator(Modifier.size(14.dp), color = TimoraColors.ink, strokeWidth = 1.5.dp)
                                    else Icon(Icons.Outlined.MyLocation, null, Modifier.size(15.dp), tint = TimoraColors.ink)
                                    Text("Где я сейчас", style = TimoraText.captionStrong)
                                }
                            }
                        }
                    }
                    message?.let { text -> item { Text(text, style = TimoraText.caption, color = TimoraColors.warning) } }
                    if (points.isEmpty()) item {
                        Text("Точек нет — студенты отмечаются у корпусов вуза, как раньше.", style = TimoraText.caption,
                            color = TimoraColors.inkSecondary, textAlign = TextAlign.Center, modifier = Modifier.fillMaxWidth())
                    }
                    itemsIndexed(points, key = { index, point -> "${point.lat},${point.lon},$index" }) { index, point ->
                        Row(verticalAlignment = Alignment.CenterVertically, horizontalArrangement = Arrangement.spacedBy(TimoraSpacing.m)) {
                            PointNumber(index + 1, 27)
                            TimoraTextField(point.title, { value -> if (index in points.indices) points[index] = points[index].copy(title = value.take(40)) },
                                "Название, например «Корпус 1»", Modifier.weight(1f))
                            Box(Modifier.size(38.dp).clip(CircleShape).background(TimoraColors.surfaceMuted).clickable { remove(index) },
                                contentAlignment = Alignment.Center) {
                                Icon(Icons.Outlined.Close, "Убрать точку ${index + 1}", Modifier.size(15.dp), tint = TimoraColors.inkSecondary)
                            }
                        }
                    }
                    item {
                        TimoraPrimaryButton("Сохранить", { if (!saving) onSave(points.map { it.copy(title = it.title.trim()) }) }, isLoading = saving)
                    }
                    item {
                        TimoraSecondaryButton("Отмечаться у корпусов вуза", { if (!saving) onSave(emptyList()) })
                    }
                }
            }
        }
    }
}

/** Номер места — зелёный кружок, как на карте и в кабинете старосты. */
@Composable
fun PointNumber(number: Int, size: Int = 25) {
    Box(Modifier.size(size.dp).clip(CircleShape).background(TimoraColors.positive).border(2.dp, Color.White, CircleShape),
        contentAlignment = Alignment.Center) {
        Text("$number", style = TimoraText.captionStrong, color = Color.White)
    }
}

@Composable
private fun PointsMap(city: CityMap, points: List<GeoPoint>, radius: Int, userLocation: LatLon?, zoom: Float, translation: Offset, modifier: Modifier) {
    val density = LocalDensity.current.density
    val positive = TimoraColors.positive
    val ink = TimoraColors.ink; val surface = TimoraColors.surface
    val muted = TimoraColors.surfaceMuted; val border = TimoraColors.border; val tertiary = TimoraColors.inkTertiary
    val numberPaint = remember(density) { Paint(Paint.ANTI_ALIAS_FLAG).apply {
        color = android.graphics.Color.WHITE; textSize = 12 * density; textAlign = Paint.Align.CENTER
        typeface = Typeface.create(Typeface.DEFAULT, Typeface.BOLD) } }
    Canvas(modifier.background(TimoraColors.background)) {
        drawCityBase(city, zoom, translation, muted, border, tertiary)
        points.forEachIndexed { index, point ->
            val location = LatLon(point.lat, point.lon)
            val p = city.pixelFor(location) * zoom + translation
            val area = city.metersToPixels(location, radius.toDouble()) * zoom
            drawCircle(positive.copy(alpha = .14f), area, p)
            drawCircle(positive.copy(alpha = .6f), area, p, style = Stroke(1.5f * density))
            drawCircle(positive, 13.5f * density, p)
            drawCircle(Color.White, 13.5f * density, p, style = Stroke(2 * density))
            drawContext.canvas.nativeCanvas.drawText("${index + 1}", p.x, p.y - (numberPaint.ascent() + numberPaint.descent()) / 2, numberPaint)
        }
        userLocation?.let { location ->
            val p = city.pixelFor(location) * zoom + translation
            drawCircle(ink.copy(alpha = .15f), 11 * density, p)
            drawCircle(ink, 6 * density, p)
            drawCircle(surface, 6 * density, p, style = Stroke(2 * density))
        }
    }
}

