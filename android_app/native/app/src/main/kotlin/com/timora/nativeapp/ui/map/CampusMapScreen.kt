package com.timora.nativeapp.ui.map

import android.Manifest
import android.content.Intent
import android.graphics.Paint
import android.graphics.RectF
import android.graphics.Typeface
import android.location.Location
import android.net.Uri
import androidx.activity.compose.rememberLauncherForActivityResult
import androidx.activity.result.contract.ActivityResultContracts
import androidx.compose.animation.core.animate
import androidx.compose.animation.core.tween
import androidx.compose.foundation.BorderStroke
import androidx.compose.foundation.Canvas
import androidx.compose.foundation.background
import androidx.compose.foundation.border
import androidx.compose.foundation.clickable
import androidx.compose.foundation.gestures.detectTapGestures
import androidx.compose.foundation.gestures.detectTransformGestures
import androidx.compose.foundation.horizontalScroll
import androidx.compose.foundation.layout.*
import androidx.compose.foundation.lazy.LazyColumn
import androidx.compose.foundation.lazy.items
import androidx.compose.foundation.rememberScrollState
import androidx.compose.foundation.shape.CircleShape
import androidx.compose.foundation.shape.RoundedCornerShape
import androidx.compose.material.icons.Icons
import androidx.compose.material.icons.automirrored.filled.ArrowBack
import androidx.compose.material.icons.outlined.*
import androidx.compose.material3.*
import com.timora.nativeapp.ui.Icon
import com.timora.nativeapp.ui.Text
import androidx.compose.runtime.*
import androidx.compose.runtime.saveable.rememberSaveable
import androidx.compose.ui.Alignment
import androidx.compose.ui.Modifier
import androidx.compose.ui.draw.clip
import androidx.compose.ui.geometry.Offset
import androidx.compose.ui.geometry.Rect
import androidx.compose.ui.graphics.Path
import androidx.compose.ui.graphics.PathEffect
import androidx.compose.ui.graphics.StrokeCap
import androidx.compose.ui.graphics.StrokeJoin
import androidx.compose.ui.graphics.Color
import androidx.compose.ui.graphics.drawscope.DrawScope
import androidx.compose.ui.graphics.drawscope.Stroke
import androidx.compose.ui.graphics.drawscope.withTransform
import androidx.compose.ui.graphics.nativeCanvas
import androidx.compose.ui.graphics.toArgb
import androidx.compose.ui.graphics.vector.ImageVector
import androidx.compose.ui.input.pointer.pointerInput
import androidx.compose.ui.layout.onSizeChanged
import androidx.compose.ui.platform.LocalContext
import androidx.compose.ui.platform.LocalDensity
import androidx.compose.ui.platform.LocalUriHandler
import androidx.compose.ui.platform.testTag
import androidx.compose.ui.semantics.contentDescription
import androidx.compose.ui.semantics.semantics
import androidx.compose.ui.text.font.FontWeight
import androidx.compose.ui.text.style.TextOverflow
import androidx.compose.ui.unit.IntSize
import androidx.compose.ui.unit.dp
import com.timora.nativeapp.data.*
import com.timora.nativeapp.ui.*
import kotlinx.coroutines.CancellationException
import kotlinx.coroutines.Dispatchers
import kotlinx.coroutines.async
import kotlinx.coroutines.coroutineScope
import kotlinx.coroutines.launch
import kotlinx.coroutines.suspendCancellableCoroutine
import kotlinx.coroutines.withContext
import kotlin.coroutines.resume
import kotlin.math.max
import kotlin.math.min

/**
 * «Карта студента», как CampusMapView в iOS: карта нарисована нами по данным OpenStreetMap в стиле Timora.
 * Полный экран — карта с масштабом и «Моё местоположение», маршрут «Откуда → Куда» пешком, транспортом
 * или на машине со ссылками в 2ГИС, Яндекс.Карты и Google Maps, поиск и фильтры мест. [preview] — фрагмент
 * для раздела FAQ, который разворачивается на весь экран.
 */
@OptIn(ExperimentalMaterial3Api::class)
@Composable
fun CampusMapScreen(
    api: TimoraApi,
    modifier: Modifier = Modifier,
    preview: Boolean = false,
    onBack: (() -> Unit)? = null,
    onExpand: (() -> Unit)? = null,
) {
    val context = LocalContext.current
    val density = LocalDensity.current.density
    val scope = rememberCoroutineScope()
    val uri = LocalUriHandler.current
    var city by remember(api) { mutableStateOf<CityMap?>(null) }
    var places by remember(api) { mutableStateOf<List<CampusPlace>>(emptyList()) }
    var loading by remember(api) { mutableStateOf(true) }
    var error by remember(api) { mutableStateOf<String?>(null) }
    var mapError by remember(api) { mutableStateOf<String?>(null) }
    var reload by remember { mutableIntStateOf(0) }
    var query by rememberSaveable { mutableStateOf("") }
    var typeFilter by remember { mutableStateOf<PlaceType?>(null) }
    var origin by remember { mutableStateOf<CampusPlace?>(null) }
    var destination by remember { mutableStateOf<CampusPlace?>(null) }
    var selected by remember { mutableStateOf<CampusPlace?>(null) }
    var mode by remember { mutableStateOf(RouteMode.Foot) }
    var route by remember { mutableStateOf<RoutePlan?>(null) }
    var routing by remember { mutableStateOf(false) }
    var routeTicket by remember { mutableIntStateOf(0) }
    var routeError by remember { mutableStateOf<String?>(null) }
    var userLocation by remember { mutableStateOf<LatLon?>(null) }
    var locating by remember { mutableStateOf(false) }
    var locateRequest by remember { mutableIntStateOf(0) }
    var afterLocation by remember { mutableStateOf<(() -> Unit)?>(null) }
    var viewport by remember { mutableStateOf(IntSize.Zero) }
    var zoom by remember { mutableFloatStateOf(1f) }
    var translation by remember { mutableStateOf(Offset.Zero) }
    var fitPoints by remember { mutableStateOf<List<LatLon>>(emptyList()) }
    var fitRequest by remember { mutableIntStateOf(0) }

    LaunchedEffect(api, reload) {
        loading = true
        error = null
        mapError = null
        try {
            coroutineScope {
                val geometry = async { runCatching { CityMapCache.load({ api.cityMap() }, force = reload > 0) } }
                val data = api.places()
                places = data.items.filter { it.location != null }
                // Геометрия города тяжёлая и может не прийти — список мест и маршруты работают и без неё.
                geometry.await().onSuccess { city = it }
                    .onFailure { if (it is CancellationException) throw it; mapError = "Карта не загрузилась" }
            }
            route = null; selected = null
            fitPoints = campusCluster(places).mapNotNull { it.location }
            fitRequest++
        } catch (cancelled: CancellationException) {
            throw cancelled
        } catch (e: Exception) {
            error = (e as? ApiException)?.message ?: "Не удалось загрузить места. Проверьте подключение и повторите."
        } finally {
            loading = false
        }
    }

    // Подгонка масштаба: при загрузке — под основной кампус, после маршрута — под маршрут.
    LaunchedEffect(city, viewport, fitRequest) {
        val map = city ?: return@LaunchedEffect
        if (viewport.width == 0 || viewport.height == 0) return@LaunchedEffect
        val w = viewport.width.toFloat(); val h = viewport.height.toFloat()
        val pixels = fitPoints.map(map::pixelFor)
        if (pixels.size <= 1) {
            val point = fitPoints.firstOrNull()
            zoom = if (point != null) map.scaleToShow(point, 900.0, w) else map.scaleFor(14.5, density)
            val focus = pixels.firstOrNull() ?: map.center
            translation = Offset(w / 2, h / 2) - focus * zoom
            return@LaunchedEffect
        }
        val pad = 36 * density
        val left = pixels.minOf { it.x }; val right = pixels.maxOf { it.x }
        val top = pixels.minOf { it.y }; val bottom = pixels.maxOf { it.y }
        zoom = min((w - 2 * pad) / (right - left).coerceAtLeast(1f), (h - 2 * pad) / (bottom - top).coerceAtLeast(1f))
            .coerceIn(map.scaleFor(11.0, density), map.scaleFor(17.0, density))
        translation = Offset(w / 2, h / 2) - Offset((left + right) / 2, (top + bottom) / 2) * zoom
    }

    fun focus(point: LatLon?, meters: Double = 700.0) {
        val map = city ?: return
        point ?: return
        if (viewport.width == 0) return
        zoom = max(zoom, map.scaleToShow(point, meters, viewport.width.toFloat()))
        translation = Offset(viewport.width / 2f, viewport.height / 2f) - map.pixelFor(point) * zoom
    }

    // Местоположение — только по запросу, без фонового слежения (как MapLocator в iOS).
    val permission = rememberLauncherForActivityResult(ActivityResultContracts.RequestMultiplePermissions()) { result ->
        if (result.values.any { it }) locateRequest++
        else { afterLocation = null; routeError = "Нет доступа к геолокации — выберите точку «Откуда»." }
    }
    fun locate(then: (() -> Unit)? = null) {
        afterLocation = then
        if (hasLocationPermission(context)) locateRequest++
        else permission.launch(arrayOf(Manifest.permission.ACCESS_FINE_LOCATION, Manifest.permission.ACCESS_COARSE_LOCATION))
    }
    LaunchedEffect(locateRequest) {
        if (locateRequest == 0) return@LaunchedEffect
        locating = true
        val location = suspendCancellableCoroutine<Location?> { continuation ->
            currentLocation(context) { if (continuation.isActive) continuation.resume(it) }
        }
        locating = false
        val next = afterLocation
        afterLocation = null
        if (location == null) {
            routeError = "Не удалось определить местоположение — выберите точку «Откуда»."
            return@LaunchedEffect
        }
        userLocation = LatLon(location.latitude, location.longitude)
        if (next != null) next() else focus(userLocation, 500.0)
    }

    fun buildRoute() {
        val to = destination?.location ?: return
        val from = origin?.location ?: userLocation
        if (from == null) { locate { buildRoute() }; return }
        val ticket = ++routeTicket
        val chosen = mode
        routing = true
        routeError = null
        scope.launch {
            try {
                val built = api.route(from, to, chosen.key)
                if (ticket != routeTicket) return@launch
                route = built
                fitPoints = built.geometry.ifEmpty { listOf(from, to) }
                fitRequest++
            } catch (cancelled: CancellationException) {
                throw cancelled
            } catch (e: Exception) {
                if (ticket == routeTicket) { route = null; routeError = (e as? ApiException)?.message ?: "Маршрут не построен. Попробуйте ещё раз." }
            } finally {
                if (ticket == routeTicket) routing = false
            }
        }
    }

    /** Нажатие на точку карты: первое задаёт «Куда», следующее — «Откуда» (если оно ещё «моё местоположение»). */
    fun handleTap(place: CampusPlace) {
        selected = place
        if (origin == null && destination != null) origin = place else destination = place
        buildRoute()
    }

    fun zoomBy(factor: Float) {
        val map = city ?: return
        val center = Offset(viewport.width / 2f, viewport.height / 2f)
        val target = (zoom * factor).coerceIn(map.scaleFor(11.0, density), map.scaleFor(18.5, density))
        scope.launch {
            // Масштаб меняется плавно — резкий скачок сбивает ориентацию.
            animate(zoom, target, animationSpec = tween(220)) { value, _ ->
                translation = center - (center - translation) * (value / zoom)
                zoom = value
            }
        }
    }

    if (preview) {
        Column(modifier, verticalArrangement = Arrangement.spacedBy(TimoraSpacing.s)) {
            val shape = RoundedCornerShape(TimoraRadius.card)
            Box(Modifier.fillMaxWidth().height(170.dp).clip(shape).border(1.dp, TimoraColors.border, shape)
                .clickable(enabled = onExpand != null) { onExpand?.invoke() }.onSizeChanged { viewport = it }
                .testTag("map-preview")) {
                val map = city
                if (map != null) VectorMap(map, places, null, null, null, null, null, zoom, translation, Modifier.fillMaxSize()
                    .semantics { contentDescription = com.timora.nativeapp.i18n.Tr.t("Карта СибГУТИ") })
                else Box(Modifier.fillMaxSize().background(TimoraColors.surfaceMuted), contentAlignment = Alignment.Center) {
                    if (loading) CircularProgressIndicator(Modifier.size(22.dp), color = TimoraColors.ink, strokeWidth = 2.dp)
                    else Text(mapError ?: error ?: "Карта недоступна", style = TimoraText.caption, color = TimoraColors.inkSecondary)
                }
                if (onExpand != null) Surface(Modifier.align(Alignment.TopEnd).padding(TimoraSpacing.m), shape = RoundedCornerShape(TimoraRadius.small),
                    color = TimoraColors.surface.copy(alpha = .94f), border = BorderStroke(1.dp, TimoraColors.border)) {
                    Text("Развернуть", style = TimoraText.captionStrong, modifier = Modifier.padding(horizontal = TimoraSpacing.m, vertical = 7.dp))
                }
            }
            Text("Корпуса, общежития, военкомат и соцподдержка. Разверните карту, чтобы построить маршрут.",
                style = TimoraText.caption, color = TimoraColors.inkSecondary)
        }
        return
    }

    val filtered = remember(places, query, typeFilter) {
        val needle = query.trim().lowercase(russian)
        places.filter { (typeFilter == null || it.type == typeFilter) && (needle.isEmpty() || it.searchText.contains(needle)) }
    }
    val availableTypes = remember(places) { places.map { it.type }.distinct() }

    Column(modifier.background(TimoraColors.background)) {
        TopAppBar(
            title = { Text("Карта студента", style = TimoraText.headline) },
            navigationIcon = { if (onBack != null) IconButton(onClick = onBack) { Icon(Icons.AutoMirrored.Filled.ArrowBack, "Назад") } },
            actions = { IconButton(onClick = { reload++ }, enabled = !loading) { Icon(Icons.Outlined.Refresh, "Обновить карту") } },
            colors = TopAppBarDefaults.topAppBarColors(containerColor = TimoraColors.background),
        )
        LazyColumn(Modifier.weight(1f).fillMaxWidth(), contentPadding = PaddingValues(start = TimoraSpacing.screen,
            end = TimoraSpacing.screen, top = TimoraSpacing.s, bottom = TimoraSpacing.xxl)) {
            item(key = "map") {
                val shape = RoundedCornerShape(TimoraRadius.card)
                Box(Modifier.fillMaxWidth().height(340.dp).clip(shape).border(1.dp, TimoraColors.border, shape)) {
                    val map = city
                    if (map == null) {
                        Column(Modifier.fillMaxSize().background(TimoraColors.surfaceMuted), verticalArrangement = Arrangement.Center,
                            horizontalAlignment = Alignment.CenterHorizontally) {
                            if (loading) CircularProgressIndicator(color = TimoraColors.ink)
                            else {
                                Text(mapError ?: error ?: "Карта недоступна", style = TimoraText.callout)
                                Spacer(Modifier.height(TimoraSpacing.m))
                                TextButton(onClick = { reload++ }) { Text("Повторить", color = TimoraColors.ink) }
                            }
                        }
                    } else {
                        val minZoom = map.scaleFor(11.0, density)
                        val maxZoom = map.scaleFor(18.5, density)
                        VectorMap(map, places, selected?.id, origin?.id, destination?.id, route, userLocation, zoom, translation,
                            Modifier.fillMaxSize().onSizeChanged { viewport = it }
                                .semantics { contentDescription = com.timora.nativeapp.i18n.Tr.t("Карта СибГУТИ. Места и маршруты также доступны списком ниже.") }
                                .pointerInput(map) {
                                    detectTransformGestures { centroid, pan, factor, _ ->
                                        val next = (zoom * factor).coerceIn(minZoom, maxZoom)
                                        translation = centroid - (centroid - translation) * (next / zoom) + pan
                                        zoom = next
                                    }
                                }
                                .pointerInput(map, places) {
                                    detectTapGestures(
                                        onDoubleTap = { point ->
                                            val next = (zoom * 1.8f).coerceAtMost(maxZoom)
                                            translation = point - (point - translation) * (next / zoom)
                                            zoom = next
                                        },
                                        onTap = { point ->
                                            places.minByOrNull { (map.pixelFor(it.location!!) * zoom + translation - point).getDistance() }
                                                ?.takeIf { (map.pixelFor(it.location!!) * zoom + translation - point).getDistance() <= 28 * density }
                                                ?.let(::handleTap)
                                        },
                                    )
                                })
                        Column(Modifier.align(Alignment.BottomEnd).padding(TimoraSpacing.m), verticalArrangement = Arrangement.spacedBy(TimoraSpacing.s)) {
                            MapButton(Icons.Outlined.Add, "Приблизить") { zoomBy(1.6f) }
                            MapButton(Icons.Outlined.Remove, "Отдалить") { zoomBy(1 / 1.6f) }
                            MapButton(Icons.Outlined.MyLocation, "Моё местоположение", busy = locating && afterLocation == null) {
                                if (userLocation != null) focus(userLocation, 500.0)
                                locate()
                            }
                        }
                    }
                    if (loading && city != null) CircularProgressIndicator(Modifier.align(Alignment.TopStart).padding(TimoraSpacing.m).size(18.dp),
                        color = TimoraColors.ink, strokeWidth = 2.dp)
                    Text("© OpenStreetMap", style = TimoraText.custom(10, color = TimoraColors.inkTertiary),
                        modifier = Modifier.align(Alignment.BottomStart).padding(TimoraSpacing.m).clip(CircleShape)
                            .background(TimoraColors.surface.copy(alpha = .8f))
                            .clickable { runCatching { uri.openUri("https://www.openstreetmap.org/copyright") } }
                            .padding(horizontal = TimoraSpacing.s, vertical = 3.dp))
                }
            }
            item(key = "route") {
                RoutePanel(places, origin, destination, mode, route, routing || (locating && afterLocation != null), routeError,
                    Modifier.padding(top = TimoraSpacing.l),
                    onOrigin = { place -> origin = place; if (place == null && userLocation == null) locate(); if (destination != null) buildRoute() },
                    onDestination = { place -> destination = place; selected = place; focus(place.location, 900.0); buildRoute() },
                    onMode = { value -> mode = value; if (destination != null) buildRoute() },
                    onBuild = ::buildRoute,
                    onLink = { link -> runCatching { uri.openUri(link) } })
            }
            item(key = "search") {
                TimoraSearchField(query, { query = it.take(60) }, "Найти корпус, общежитие или службу", Modifier.padding(top = TimoraSpacing.xl))
            }
            item(key = "filters") {
                Row(Modifier.fillMaxWidth().padding(top = TimoraSpacing.m).horizontalScroll(rememberScrollState()),
                    horizontalArrangement = Arrangement.spacedBy(TimoraSpacing.s)) {
                    TimoraChip("Все", typeFilter == null, { typeFilter = null })
                    availableTypes.forEach { type -> TimoraChip(type.title, typeFilter == type, { typeFilter = if (typeFilter == type) null else type }) }
                }
            }
            when {
                loading && places.isEmpty() -> item(key = "skeleton") { TimoraSkeletonList(Modifier.padding(top = TimoraSpacing.l), count = 3) }
                error != null && places.isEmpty() -> item(key = "error") {
                    TimoraErrorState(error.orEmpty(), { reload++ }, Modifier.padding(top = TimoraSpacing.l))
                }
                filtered.isEmpty() -> item(key = "empty") {
                    TimoraEmptyState("Мест не найдено", Modifier.padding(top = TimoraSpacing.l), message = "Измените запрос или снимите фильтр.",
                        icon = Icons.Outlined.LocationOff)
                }
                else -> {
                    item(key = "gap") { Spacer(Modifier.height(TimoraSpacing.l - TimoraSpacing.m)) }
                    items(filtered, key = { it.id }) { place ->
                        TimoraRow(place.name, Modifier.padding(top = TimoraSpacing.m),
                            subtitle = listOf(place.type.title, place.address).filter(String::isNotBlank).joinToString(" · "),
                            icon = place.type.icon, trailingText = "Маршрут", showsChevron = true, onTap = {
                                destination = place; selected = place
                                focus(place.location, 900.0)
                                buildRoute()
                            })
                    }
                }
            }
        }
    }
}

@Composable
private fun MapButton(icon: ImageVector, description: String, busy: Boolean = false, onTap: () -> Unit) {
    Surface(Modifier.size(34.dp).clickable(onClick = onTap), shape = RoundedCornerShape(TimoraRadius.small),
        color = TimoraColors.surface, border = BorderStroke(1.dp, TimoraColors.border)) {
        Box(contentAlignment = Alignment.Center) {
            if (busy) CircularProgressIndicator(Modifier.size(14.dp), color = TimoraColors.ink, strokeWidth = 1.5.dp)
            else Icon(icon, description, Modifier.size(17.dp), tint = TimoraColors.ink)
        }
    }
}

/** «Откуда / Куда», способ передвижения, «Построить маршрут» и итог со ссылками во внешние карты. */
@Composable
private fun RoutePanel(
    places: List<CampusPlace>, origin: CampusPlace?, destination: CampusPlace?, mode: RouteMode, route: RoutePlan?,
    routing: Boolean, routeError: String?, modifier: Modifier,
    onOrigin: (CampusPlace?) -> Unit, onDestination: (CampusPlace) -> Unit, onMode: (RouteMode) -> Unit,
    onBuild: () -> Unit, onLink: (String) -> Unit,
) {
    TimoraCard(modifier.fillMaxWidth(), radius = TimoraRadius.card, padding = PaddingValues(TimoraSpacing.l)) {
        Column(verticalArrangement = Arrangement.spacedBy(TimoraSpacing.m)) {
            Row(horizontalArrangement = Arrangement.spacedBy(TimoraSpacing.m)) {
                EndpointPicker("Откуда", origin, places, allowsCurrentLocation = true, Modifier.weight(1f)) { onOrigin(it) }
                EndpointPicker("Куда", destination, places, allowsCurrentLocation = false, Modifier.weight(1f)) { it?.let(onDestination) }
            }
            Row(horizontalArrangement = Arrangement.spacedBy(TimoraSpacing.s)) {
                RouteMode.entries.forEach { value -> TimoraChip(value.title, mode == value, { onMode(value) }) }
            }
            TimoraPrimaryButton("Построить маршрут", onBuild, icon = Icons.Outlined.Directions, isLoading = routing, isDisabled = destination == null)
            if (route != null) Column(verticalArrangement = Arrangement.spacedBy(TimoraSpacing.s)) {
                Row(verticalAlignment = Alignment.Bottom, horizontalArrangement = Arrangement.spacedBy(TimoraSpacing.m)) {
                    Text(MapText.duration(route.durationSeconds), style = TimoraText.custom(22, FontWeight.Bold))
                    Text("${MapText.distance(route.distanceMeters)} · ${mode.title.lowercase(russian)}", style = TimoraText.caption,
                        color = TimoraColors.inkSecondary, modifier = Modifier.padding(bottom = 3.dp))
                }
                if (route.engine == "straight") Text("Маршрутизатор недоступен — показано прямое направление.",
                    style = TimoraText.caption, color = TimoraColors.warning)
                val links = listOf("twogis" to "2ГИС", "yandex" to "Яндекс.Карты", "google" to "Google Maps")
                    .mapNotNull { (key, title) -> route.links[key]?.takeIf { it.startsWith("https://") || it.startsWith("http://") }?.let { title to it } }
                links.chunked(2).forEach { row ->
                    Row(horizontalArrangement = Arrangement.spacedBy(TimoraSpacing.s)) {
                        row.forEach { (title, link) ->
                            TimoraCard(Modifier.weight(1f), radius = TimoraRadius.small, onTap = { onLink(link) }) {
                                Text(title, style = TimoraText.captionStrong, modifier = Modifier.fillMaxWidth().padding(vertical = 12.dp),
                                    textAlign = androidx.compose.ui.text.style.TextAlign.Center)
                            }
                        }
                        if (row.size == 1) Spacer(Modifier.weight(1f))
                    }
                }
            }
            if (routeError != null) Text(routeError, style = TimoraText.caption, color = TimoraColors.critical)
        }
    }
}

@Composable
private fun EndpointPicker(title: String, value: CampusPlace?, places: List<CampusPlace>, allowsCurrentLocation: Boolean,
                           modifier: Modifier, onPick: (CampusPlace?) -> Unit) {
    var open by remember { mutableStateOf(false) }
    Column(modifier, verticalArrangement = Arrangement.spacedBy(5.dp)) {
        Text(title, style = TimoraText.captionStrong, color = TimoraColors.inkSecondary)
        Box {
            TimoraCard(Modifier.fillMaxWidth(), radius = TimoraRadius.small, onTap = { open = true }) {
                Row(Modifier.height(41.dp).padding(horizontal = TimoraSpacing.m), verticalAlignment = Alignment.CenterVertically) {
                    Text(value?.name ?: if (allowsCurrentLocation) "Моё местоположение" else "Выберите точку", style = TimoraText.callout,
                        color = if (value == null && !allowsCurrentLocation) TimoraColors.inkTertiary else TimoraColors.ink,
                        maxLines = 1, overflow = TextOverflow.Ellipsis, modifier = Modifier.weight(1f))
                    Icon(Icons.Outlined.KeyboardArrowDown, "$title: выбрать", Modifier.size(16.dp), tint = TimoraColors.inkTertiary)
                }
            }
            DropdownMenu(open, { open = false }, Modifier.background(TimoraColors.surface)) {
                if (allowsCurrentLocation) DropdownMenuItem(text = { Text("Моё местоположение") },
                    leadingIcon = { Icon(Icons.Outlined.MyLocation, null, Modifier.size(18.dp)) }, onClick = { open = false; onPick(null) })
                places.forEach { place ->
                    DropdownMenuItem(text = { Text(place.name, maxLines = 1, overflow = TextOverflow.Ellipsis) },
                        leadingIcon = { Icon(place.type.icon, null, Modifier.size(18.dp)) }, onClick = { open = false; onPick(place) })
                }
            }
        }
    }
}

/** Значок вида места — те же смыслы, что systemImage в iOS. */
internal val PlaceType.icon: ImageVector get() = when (this) {
    PlaceType.building -> Icons.Outlined.AccountBalance
    PlaceType.dormitory -> Icons.Outlined.Home
    PlaceType.socialService -> Icons.Outlined.People
    PlaceType.militaryOffice -> Icons.Outlined.Shield
    PlaceType.medicalCenter -> Icons.Outlined.MedicalServices
    PlaceType.deanOffice -> Icons.Outlined.MenuBook
    PlaceType.library -> Icons.Outlined.LocalLibrary
    PlaceType.food -> Icons.Outlined.Restaurant
    PlaceType.pharmacy -> Icons.Outlined.LocalPharmacy
    PlaceType.transport -> Icons.Outlined.Tram
    PlaceType.other -> Icons.Outlined.Place
}

/**
 * Отрисовка как TimoraMapCanvas в iOS: улицы и здания, маршрут (пунктир — если это прямое направление),
 * точка «я здесь», булавки мест. Корпуса и общежития видны всегда, остальное — на крупном масштабе;
 * подписи не наезжают друг на друга.
 */
@Composable
private fun VectorMap(city: CityMap, places: List<CampusPlace>, selectedId: String?, originId: String?, destinationId: String?,
                      route: RoutePlan?, userLocation: LatLon?, zoom: Float, translation: Offset, modifier: Modifier) {
    val density = LocalDensity.current.density
    val ink = TimoraColors.ink; val onInk = TimoraColors.onInk; val surface = TimoraColors.surface
    val border = TimoraColors.border; val muted = TimoraColors.surfaceMuted; val tertiary = TimoraColors.inkTertiary
    val labelPaint = remember(density, ink) { Paint(Paint.ANTI_ALIAS_FLAG).apply {
        color = ink.toArgb(); typeface = Typeface.create(Typeface.DEFAULT, Typeface.BOLD); textAlign = Paint.Align.CENTER } }
    val markerPaint = remember(density) { Paint(Paint.ANTI_ALIAS_FLAG).apply {
        typeface = Typeface.create(Typeface.DEFAULT, Typeface.BOLD); textAlign = Paint.Align.CENTER } }
    val boxFill = remember(surface) { Paint(Paint.ANTI_ALIAS_FLAG).apply { color = surface.copy(alpha = .95f).toArgb() } }
    val boxStroke = remember(border, density) { Paint(Paint.ANTI_ALIAS_FLAG).apply { color = border.toArgb(); style = Paint.Style.STROKE; strokeWidth = density } }
    val routePath = remember(city, route) {
        route?.geometry?.takeIf { it.size >= 2 }?.let { geometry ->
            Path().apply { geometry.forEachIndexed { i, c -> val p = city.pixelFor(c); if (i == 0) moveTo(p.x, p.y) else lineTo(p.x, p.y) } }
        }
    }
    Canvas(modifier.background(TimoraColors.background)) {
        drawCityBase(city, zoom, translation, muted, border, tertiary)
        withTransform({ translate(translation.x, translation.y); scale(zoom, zoom, Offset.Zero) }) {
            if (routePath != null) {
                val unit = density / zoom
                drawPath(routePath, surface.copy(alpha = .9f), style = Stroke(7 * unit, cap = StrokeCap.Round, join = StrokeJoin.Round))
                drawPath(routePath, ink, style = Stroke(4 * unit, cap = StrokeCap.Round, join = StrokeJoin.Round,
                    pathEffect = if (route?.engine == "straight") PathEffect.dashPathEffect(floatArrayOf(8 * unit, 6 * unit)) else null))
            }
        }
        userLocation?.let { location ->
            val p = city.pixelFor(location) * zoom + translation
            drawCircle(ink.copy(alpha = .15f), 11 * density, p)
            drawCircle(ink, 6 * density, p)
            drawCircle(surface, 6 * density, p, style = Stroke(2 * density))
        }
        val web = city.webZoom(zoom, density)
        class Pin(val place: CampusPlace, val at: Offset, val radius: Float, val endpoint: Boolean, val highlighted: Boolean)
        val pins = places.mapNotNull { place ->
            val location = place.location ?: return@mapNotNull null
            val endpoint = place.id == originId || place.id == destinationId
            if (web < 14.5 && !endpoint && !place.type.isCore) return@mapNotNull null
            val p = city.pixelFor(location) * zoom + translation
            if (p.x < -40 * density || p.y < -40 * density || p.x > size.width + 40 * density || p.y > size.height + 40 * density) return@mapNotNull null
            val highlighted = endpoint || place.id == selectedId
            Pin(place, p, (if (endpoint) 15f else if (place.id == selectedId) 14f else 11f) * density, endpoint, highlighted)
        }.sortedBy { it.highlighted }            // выделенные рисуем последними — поверх остальных
        pins.forEach { pin ->
            drawCircle(if (pin.highlighted) ink else surface, pin.radius, pin.at)
            drawCircle(if (pin.highlighted) surface else border, pin.radius, pin.at, style = Stroke(1.5f * density))
            markerPaint.color = (if (pin.highlighted) onInk else ink).toArgb()
            markerPaint.textSize = (if (pin.endpoint) 12.5f else 10.5f) * density
            drawContext.canvas.nativeCanvas.drawText(pin.place.type.marker, pin.at.x, pin.at.y - (markerPaint.ascent() + markerPaint.descent()) / 2, markerPaint)
        }
        // Подписи: сначала выделенных (они важнее и занимают место первыми), затем остальных — без наездов.
        // Булавки «Откуда/Куда» тоже заняты: чужая подпись не должна их закрывать.
        val taken = pins.filter { it.highlighted }.map { RectF(it.at.x - it.radius, it.at.y - it.radius, it.at.x + it.radius, it.at.y + it.radius) }.toMutableList()
        for (pin in pins.sortedByDescending { it.highlighted }) {
            if (!((pin.highlighted || (pin.place.type.isCore && web >= 14)) && web >= 13)) continue
            val source = if (pin.highlighted) pin.place.name else pin.place.label
            val text = if (source.length > 24) source.take(23) + "…" else source
            labelPaint.textSize = (if (pin.highlighted) 11.5f else 10.5f) * density
            val boxWidth = labelPaint.measureText(text) + 14 * density
            val x = min(max(boxWidth / 2 + 6 * density, pin.at.x), size.width - boxWidth / 2 - 6 * density)
            val box = RectF(x - boxWidth / 2, pin.at.y + pin.radius + 5 * density, x + boxWidth / 2, pin.at.y + pin.radius + 27 * density)
            if (!pin.highlighted && taken.any { RectF.intersects(it, box) }) continue
            taken += box
            drawContext.canvas.nativeCanvas.drawRoundRect(box, 8.5f * density, 8.5f * density, boxFill)
            drawContext.canvas.nativeCanvas.drawRoundRect(box, 8.5f * density, 8.5f * density, boxStroke)
            drawContext.canvas.nativeCanvas.drawText(text, x, box.centerY() - (labelPaint.ascent() + labelPaint.descent()) / 2, labelPaint)
        }
    }
}

/** Улицы и здания в видимой части экрана — общая подложка карты студента и выбора мест отметки. */
internal fun DrawScope.drawCityBase(city: CityMap, zoom: Float, translation: Offset, fill: Color, line: Color, major: Color) {
    val visible = Rect(-translation.x / zoom, -translation.y / zoom, (size.width - translation.x) / zoom, (size.height - translation.y) / zoom)
    withTransform({ translate(translation.x, translation.y); scale(zoom, zoom, Offset.Zero) }) {
        city.shapes.forEach { shape ->
            if (shape.bounds.right >= visible.left && shape.bounds.left <= visible.right && shape.bounds.bottom >= visible.top && shape.bounds.top <= visible.bottom) {
                if (shape.polygon) {
                    drawPath(shape.path, fill)
                    drawPath(shape.path, line, style = Stroke(1f))
                } else drawPath(shape.path, if (shape.major) major.copy(alpha = .55f) else line, style = Stroke(if (shape.major) 3.2f else 1.4f, cap = StrokeCap.Round))
            }
        }
    }
}

/**
 * Карточка места из раздела FAQ, как PlaceDetailView в iOS: адрес, часы, телефон, пометка и маршрут —
 * в картах телефона (Яндекс, 2ГИС, Google — что установлено) или на карте Timora.
 */
@OptIn(ExperimentalMaterial3Api::class)
@Composable
fun PlaceDetailSheet(place: CampusPlace, onDismiss: () -> Unit, onShowMap: () -> Unit) {
    val context = LocalContext.current
    val uri = LocalUriHandler.current
    ModalBottomSheet(onDismissRequest = onDismiss, containerColor = TimoraColors.background,
        shape = RoundedCornerShape(topStart = TimoraRadius.hero, topEnd = TimoraRadius.hero)) {
        Column(Modifier.fillMaxWidth().padding(horizontal = TimoraSpacing.screen).navigationBarsPadding().padding(bottom = TimoraSpacing.xl),
            verticalArrangement = Arrangement.spacedBy(TimoraSpacing.m)) {
            TimoraCard(Modifier.fillMaxWidth(), radius = TimoraRadius.card, shadow = true, padding = PaddingValues(TimoraSpacing.l)) {
                Row(verticalAlignment = Alignment.CenterVertically, horizontalArrangement = Arrangement.spacedBy(TimoraSpacing.m)) {
                    Box(Modifier.size(41.dp).clip(RoundedCornerShape(TimoraRadius.small)).background(TimoraColors.surfaceMuted), contentAlignment = Alignment.Center) {
                        Icon(place.type.icon, null, Modifier.size(19.dp), tint = TimoraColors.ink)
                    }
                    Column(Modifier.weight(1f), verticalArrangement = Arrangement.spacedBy(2.dp)) {
                        Text(place.name, style = TimoraText.cardTitle)
                        Text(place.type.title, style = TimoraText.caption, color = TimoraColors.inkSecondary)
                    }
                    if (place.isDemo) TimoraBadge("ДЕМО", style = TimoraBadgeStyle.Warning)
                }
            }
            if (place.address.isNotBlank()) PlaceInfo(Icons.Outlined.Place, "Адрес", place.address)
            if (place.workingHours.isNotBlank()) PlaceInfo(Icons.Outlined.Schedule, "Часы работы", place.workingHours)
            if (place.phone.isNotBlank()) PlaceInfo(Icons.Outlined.Call, "Телефон", place.phone) {
                runCatching { context.startActivity(Intent(Intent.ACTION_DIAL, Uri.parse("tel:" + place.phone.filter { it.isDigit() || it == '+' }))) }
            }
            if (place.note.isNotBlank()) PlaceInfo(Icons.Outlined.Info, "Дополнительно", place.note)
            place.location?.let { location ->
                TimoraPrimaryButton("Построить маршрут", {
                    // Карты телефона сами предложат путь; нет ни одного приложения — открываем Яндекс.Карты в браузере.
                    val geo = Intent(Intent.ACTION_VIEW, Uri.parse("geo:${location.lat},${location.lon}?q=${location.lat},${location.lon}(${Uri.encode(place.name)})"))
                    val opened = runCatching { context.startActivity(Intent.createChooser(geo, "Открыть в картах")) }.isSuccess
                    if (!opened) runCatching { uri.openUri("https://yandex.ru/maps/?rtext=~${location.lat},${location.lon}&rtt=pd") }
                }, icon = Icons.Outlined.Directions)
                TimoraSecondaryButton("Показать на карте Timora", onShowMap, icon = Icons.Outlined.Map)
            }
            if (place.isDemo) TimoraOfflineNotice(message = "Это демонстрационная точка — реальный адрес уточняйте в деканате")
        }
    }
}

@Composable
private fun PlaceInfo(icon: ImageVector, title: String, value: String, onTap: (() -> Unit)? = null) {
    TimoraCard(Modifier.fillMaxWidth(), radius = TimoraRadius.medium, onTap = onTap, padding = PaddingValues(TimoraSpacing.l)) {
        Row(horizontalArrangement = Arrangement.spacedBy(TimoraSpacing.m)) {
            Icon(icon, null, Modifier.size(16.dp), tint = TimoraColors.inkSecondary)
            Column(verticalArrangement = Arrangement.spacedBy(2.dp)) {
                Text(title, style = TimoraText.caption, color = TimoraColors.inkSecondary)
                Text(value, style = TimoraText.callout)
            }
        }
    }
}
