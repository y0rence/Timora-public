package com.timora.nativeapp.data

/** Координаты, уходящие на сервер в запросе отметки. Сам сервер их не хранит — только расстояние до корпуса. */
data class GeoFix(val latitude: Double, val longitude: Double, val accuracy: Double)

/** Одно сырое определение от провайдера. [accuracy] < 0 — точность неизвестна, [ageMs] — давность фикса. */
data class RawFix(val latitude: Double, val longitude: Double, val accuracy: Float, val mock: Boolean, val ageMs: Long = 0L)

/** Почему определить местоположение для отметки не вышло. Тексты — как в iOS (CheckinLocation.Failure). */
enum class LocationFailure(val opensAppSettings: Boolean = false, val opensLocationSettings: Boolean = false) {
    DENIED(opensAppSettings = true), APPROXIMATE(opensAppSettings = true), DISABLED(opensLocationSettings = true),
    UNAVAILABLE, SIMULATED, TIMEOUT, INACCURATE;

    fun message(accuracy: Double? = null) = when (this) {
        DENIED -> "Нет доступа к геолокации. Разрешите его в настройках Android → Timora → Разрешения."
        APPROXIMATE -> "Разрешена только приблизительная геопозиция — она ошибается на километры. Разрешите точную в настройках Android."
        DISABLED -> "Геолокация выключена. Включите её в шторке или настройках телефона и попробуйте ещё раз."
        UNAVAILABLE -> "Не получилось определить местоположение. Включите геолокацию и попробуйте ещё раз."
        SIMULATED -> "Местоположение подменено программой — так отметиться нельзя."
        TIMEOUT -> "GPS долго не отвечает. Подойдите ближе к окну и попробуйте ещё раз."
        INACCURATE -> "Геолокация слишком неточная" + (accuracy?.let { " (±${Math.round(it)} м)" } ?: "") +
            ". Выйдите к окну или на улицу и попробуйте ещё раз."
    }
}

sealed interface LocationOutcome {
    data class Found(val fix: GeoFix) : LocationOutcome
    data class Failed(val reason: LocationFailure, val accuracy: Double? = null) : LocationOutcome {
        val message get() = reason.message(accuracy)
    }
}

/**
 * Отбор лучшего определения за время ожидания — те же правила, что у iOS: берём самую точную точку и останавливаемся,
 * как только она не хуже [GOOD_ACCURACY] метров (в помещении первая точка почти всегда грубая, а сервер прощает
 * погрешность лишь до 25 м); подмену местоположения не принимаем никогда; слишком старые (из памяти телефона) пропускаем.
 */
class FixCollector(private val goodAccuracy: Float = GOOD_ACCURACY, private val maxAgeMs: Long = MAX_AGE_MS) {
    companion object {
        const val GOOD_ACCURACY = 25f
        /** Сервер отклоняет точность хуже 150 м (attendance.MAX_ACCURACY): не гоняем запрос зря, а объясняем сразу. */
        const val MAX_ACCURACY = 150f
        const val MAX_AGE_MS = 20_000L
        const val WAIT_MS = 10_000L
    }
    var best: RawFix? = null; private set
    var simulated = false; private set

    /** Принять точку; true — она уже достаточно точная, ждать дальше не нужно. */
    fun offer(fix: RawFix): Boolean {
        if (fix.mock) { simulated = true; return true }
        if (fix.accuracy < 0f || fix.ageMs > maxAgeMs || !fix.latitude.isFinite() || !fix.longitude.isFinite()) return false
        if (fix.latitude !in -90.0..90.0 || fix.longitude !in -180.0..180.0) return false
        if (best == null || fix.accuracy < best!!.accuracy) best = fix
        return best!!.accuracy <= goodAccuracy
    }

    fun result(): LocationOutcome {
        if (simulated) return LocationOutcome.Failed(LocationFailure.SIMULATED)
        val fix = best ?: return LocationOutcome.Failed(LocationFailure.TIMEOUT)
        if (fix.accuracy > MAX_ACCURACY) return LocationOutcome.Failed(LocationFailure.INACCURATE, fix.accuracy.toDouble())
        return LocationOutcome.Found(GeoFix(fix.latitude, fix.longitude, fix.accuracy.toDouble()))
    }
}
