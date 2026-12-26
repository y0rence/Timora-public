package com.timora.nativeapp.ui.map

import androidx.compose.ui.geometry.Offset
import androidx.compose.ui.geometry.Rect
import androidx.compose.ui.geometry.Size
import androidx.compose.ui.graphics.Path
import androidx.compose.ui.graphics.PathFillType
import com.timora.nativeapp.data.CampusPlace
import com.timora.nativeapp.data.LatLon
import com.timora.nativeapp.data.PlaceType
import com.timora.nativeapp.data.russian
import org.json.JSONArray
import org.json.JSONObject
import kotlin.math.PI
import kotlin.math.abs
import kotlin.math.atan
import kotlin.math.cos
import kotlin.math.sinh
import kotlin.math.ln
import kotlin.math.max
import kotlin.math.pow
import kotlin.math.roundToInt
import kotlin.math.sin

/** Как добираться — те же способы, что в iOS и на сервере (`/api/route` → mode). */
enum class RouteMode(val key: String, val title: String) {
    Foot("foot", "Пешком"), Transit("transit", "Транспорт"), Car("car", "На машине")
}

/** Подписи маршрута, как `MapRoute.distanceText` / `durationText` в iOS. */
object MapText {
    fun distance(meters: Double): String = if (meters >= 1000) String.format(russian, "%.1f км", meters / 1000) else "${meters.roundToInt()} м"
    fun duration(seconds: Double): String {
        val minutes = max(1, (seconds / 60).roundToInt())
        return if (minutes < 60) "$minutes мин" else "${minutes / 60} ч ${minutes % 60} мин"
    }
}

/** Корпуса и общежития — по ним ориентируются, они подписаны всегда. */
val PlaceType.isCore get() = this == PlaceType.building || this == PlaceType.dormitory

/** Строка для поиска по месту: название, короткое имя, адрес, вид и пометка. */
val CampusPlace.searchText get() = listOf(name, shortName, address, type.title, note).joinToString(" ").lowercase(russian)

/**
 * Корпуса и общежития основного кампуса — без далеко стоящих объектов. КТИ на Выборной и соцзащита в
 * другом районе иначе уводят масштаб так, что подписи корпусов не читаются.
 */
fun campusCluster(places: List<CampusPlace>): List<CampusPlace> {
    val core = places.filter { it.type.isCore && it.location != null }
    if (core.size <= 1) return core
    val midLat = core.map { it.location!!.lat }.sorted()[core.size / 2]
    val midLon = core.map { it.location!!.lon }.sorted()[core.size / 2]
    return core.filter { abs(it.location!!.lat - midLat) < 0.02 && abs(it.location!!.lon - midLon) < 0.03 }
}

/** Mercator coordinates stay Double until projected into local pixels. */
private data class WorldPoint(val x: Double, val y: Double)
private fun project(point: LatLon): WorldPoint {
    val latitude = point.lat.coerceIn(-85.05112878, 85.05112878)
    val s = sin(latitude * PI / 180)
    return WorldPoint((point.lon + 180) / 360, .5 - ln((1 + s) / (1 - s)) / (4 * PI))
}

data class MapShape(val path: Path, val bounds: Rect, val polygon: Boolean, val major: Boolean)

/**
 * Геометрия города тяжёлая (десятки тысяч линий): разбираем её один раз за запуск и делим между
 * картой студента, превью в FAQ и выбором мест отметки старосты.
 */
object CityMapCache {
    @Volatile private var cached: CityMap? = null
    suspend fun load(fetch: suspend () -> JSONObject, center: LatLon? = null, force: Boolean = false): CityMap {
        if (!force) cached?.let { return it }
        val json = fetch()
        return kotlinx.coroutines.withContext(kotlinx.coroutines.Dispatchers.Default) { CityMap.fromGeoJson(json, center) }.also { cached = it }
    }
}

/** Immutable geometry is parsed once off the UI thread, never during drawing. */
class CityMap private constructor(
    val shapes: List<MapShape>,
    val contentSize: Size,
    val center: Offset,
    private val minX: Double,
    private val minY: Double,
    private val mapScale: Double,
) {
    fun pixelFor(point: LatLon): Offset = project(point).let {
        Offset(((it.x - minX) * mapScale).toFloat(), ((it.y - minY) * mapScale).toFloat())
    }

    /** Масштаб экрана в привычных уровнях веб-карты (15 — квартал, 17 — дом), как zoom в iOS. */
    fun webZoom(zoom: Float, density: Float): Double = ln(mapScale * zoom / density / 256) / ln(2.0)
    fun scaleFor(webZoom: Double, density: Float): Float = (2.0.pow(webZoom) * 256 * density / mapScale).toFloat()
    /** Сколько пикселей карты (при масштабе 1) приходится на [meters] у точки. */
    fun metersToPixels(point: LatLon, meters: Double): Float {
        val east = LatLon(point.lat, point.lon + meters / (111_320 * cos(point.lat * PI / 180)).coerceAtLeast(1.0))
        return (pixelFor(east).x - pixelFor(point).x).coerceAtLeast(1e-3f)
    }
    /** Масштаб, при котором [meters] вокруг точки занимают [widthPx] экрана. */
    fun scaleToShow(point: LatLon, meters: Double, widthPx: Float): Float = widthPx / metersToPixels(point, meters)
    /** Обратная проекция: точка карты (при масштабе 1) → широта и долгота. */
    fun locationFor(pixel: Offset): LatLon {
        val x = pixel.x / mapScale + minX
        val y = pixel.y / mapScale + minY
        return LatLon(atan(sinh(PI * (1 - 2 * y))) * 180 / PI, x * 360 - 180)
    }

    companion object {
        fun fromGeoJson(geo: JSONObject, center: LatLon? = null): CityMap {
            data class Shape(val rings: List<List<WorldPoint>>, val polygon: Boolean, val major: Boolean)
            val raw = ArrayList<Shape>()
            fun points(array: JSONArray?): List<WorldPoint> = if (array == null) emptyList() else
                (0 until array.length()).mapNotNull { index ->
                    val coordinate = array.optJSONArray(index) ?: return@mapNotNull null
                    val lon = coordinate.optDouble(0, Double.NaN)
                    val lat = coordinate.optDouble(1, Double.NaN)
                    if (lon.isFinite() && lat.isFinite() && lon in -180.0..180.0 && lat in -90.0..90.0)
                        project(LatLon(lat, lon)) else null
                }
            fun line(array: JSONArray?, major: Boolean) {
                points(array).takeIf { it.size >= 2 }?.let { raw += Shape(listOf(it), false, major) }
            }
            fun polygon(array: JSONArray?) {
                if (array == null) return
                val rings = (0 until array.length()).map { points(array.optJSONArray(it)) }.filter { it.size >= 3 }
                if (rings.isNotEmpty()) raw += Shape(rings, true, false)
            }
            val features = geo.optJSONArray("features") ?: JSONArray()
            for (index in 0 until features.length()) {
                val feature = features.optJSONObject(index) ?: continue
                val geometry = feature.optJSONObject("geometry") ?: continue
                val coordinates = geometry.optJSONArray("coordinates") ?: continue
                val major = feature.optJSONObject("properties")?.optString("layer") == "major"
                when (geometry.optString("type")) {
                    "LineString" -> line(coordinates, major)
                    "MultiLineString" -> for (i in 0 until coordinates.length()) line(coordinates.optJSONArray(i), major)
                    "Polygon" -> polygon(coordinates)
                    "MultiPolygon" -> for (i in 0 until coordinates.length()) polygon(coordinates.optJSONArray(i))
                }
            }
            require(raw.isNotEmpty()) { "Карта пока недоступна" }
            var minX = Double.POSITIVE_INFINITY
            var minY = Double.POSITIVE_INFINITY
            var maxX = Double.NEGATIVE_INFINITY
            var maxY = Double.NEGATIVE_INFINITY
            raw.forEach { shape -> shape.rings.forEach { ring -> ring.forEach {
                minX = minOf(minX, it.x); minY = minOf(minY, it.y)
                maxX = maxOf(maxX, it.x); maxY = maxOf(maxY, it.y)
            } } }
            val scale = 6000.0 / max(maxX - minX, maxY - minY).coerceAtLeast(1e-9)
            fun pixel(point: WorldPoint) = Offset(((point.x - minX) * scale).toFloat(), ((point.y - minY) * scale).toFloat())
            val shapes = raw.map { shape ->
                val path = Path().apply { fillType = PathFillType.EvenOdd }
                shape.rings.forEach { ring ->
                    ring.forEachIndexed { i, world ->
                        val p = pixel(world)
                        if (i == 0) path.moveTo(p.x, p.y) else path.lineTo(p.x, p.y)
                    }
                    if (shape.polygon) path.close()
                }
                MapShape(path, path.getBounds(), shape.polygon, shape.major)
            }
            val size = Size(((maxX - minX) * scale).toFloat(), ((maxY - minY) * scale).toFloat())
            return CityMap(shapes, size, center?.let { pixel(project(it)) } ?: Offset(size.width / 2, size.height / 2), minX, minY, scale)
        }
    }
}
