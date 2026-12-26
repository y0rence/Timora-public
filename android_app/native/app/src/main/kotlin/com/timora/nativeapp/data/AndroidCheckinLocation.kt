package com.timora.nativeapp.data

import android.Manifest
import android.annotation.SuppressLint
import android.content.Context
import android.content.pm.PackageManager
import android.location.Location
import android.location.LocationManager
import android.os.Build
import android.os.Handler
import android.os.Looper
import android.os.SystemClock
import androidx.core.content.ContextCompat
import androidx.core.location.LocationListenerCompat
import kotlinx.coroutines.Dispatchers
import kotlinx.coroutines.suspendCancellableCoroutine
import kotlinx.coroutines.withContext
import kotlin.coroutines.resume

/**
 * Местоположение для отметки на паре — как CheckinLocation в iOS: один раз, по нажатию студента, без фонового слежения.
 * Слушаем сразу все включённые источники (GPS, сеть, у Android 12+ — совмещённый), берём самую точную точку и
 * останавливаемся, когда она не хуже 25 м или через 10 секунд. Раньше выбирался один источник без повтора: в помещении
 * GPS молчал, а сеть, которая ответила бы за секунду, не опрашивалась вовсе.
 */
object AndroidCheckinLocation {
    private fun granted(context: Context, permission: String) =
        ContextCompat.checkSelfPermission(context, permission) == PackageManager.PERMISSION_GRANTED

    /** Включённые источники местоположения; пусто — геолокация выключена на телефоне. */
    private fun enabledProviders(manager: LocationManager): List<String> {
        val names = buildList {
            add(LocationManager.GPS_PROVIDER); add(LocationManager.NETWORK_PROVIDER)
            if (Build.VERSION.SDK_INT >= 31) add(LocationManager.FUSED_PROVIDER)
        }
        return names.filter { runCatching { manager.isProviderEnabled(it) }.getOrDefault(false) }
    }

    private fun raw(location: Location) = RawFix(
        location.latitude, location.longitude, if (location.hasAccuracy()) location.accuracy else -1f,
        mock = if (Build.VERSION.SDK_INT >= 31) location.isMock else @Suppress("DEPRECATION") location.isFromMockProvider,
        ageMs = (SystemClock.elapsedRealtimeNanos() - location.elapsedRealtimeNanos) / 1_000_000L)

    /** [onAccuracy] — лучшая точность на данный момент (метры): экран показывает «±40 м», пока идёт определение. */
    @SuppressLint("MissingPermission")
    suspend fun current(context: Context, onAccuracy: (Float) -> Unit = {}): LocationOutcome {
        val fine = granted(context, Manifest.permission.ACCESS_FINE_LOCATION)
        val coarse = granted(context, Manifest.permission.ACCESS_COARSE_LOCATION)
        if (!fine && !coarse) return LocationOutcome.Failed(LocationFailure.DENIED)
        // «Приблизительная геопозиция» (Android 12+) ошибается на километры — отметка по ней невозможна.
        if (!fine) return LocationOutcome.Failed(LocationFailure.APPROXIMATE)
        val manager = context.getSystemService(Context.LOCATION_SERVICE) as? LocationManager
            ?: return LocationOutcome.Failed(LocationFailure.UNAVAILABLE)
        val providers = enabledProviders(manager)
        if (providers.isEmpty()) return LocationOutcome.Failed(LocationFailure.DISABLED)
        return withContext(Dispatchers.Main.immediate) {
            suspendCancellableCoroutine { continuation ->
                val collector = FixCollector()
                val handler = Handler(Looper.getMainLooper())
                var finished = false
                lateinit var listener: LocationListenerCompat
                fun finish(outcome: LocationOutcome = collector.result()) {
                    if (finished) return
                    finished = true
                    handler.removeCallbacksAndMessages(null)
                    runCatching { manager.removeUpdates(listener) }
                    if (continuation.isActive) continuation.resume(outcome)
                }
                fun offer(location: Location) {
                    val done = collector.offer(raw(location))
                    collector.best?.let { onAccuracy(it.accuracy) }
                    if (done) finish()
                }
                listener = LocationListenerCompat { location -> offer(location) }
                continuation.invokeOnCancellation { handler.post { finished = true; runCatching { manager.removeUpdates(listener) } } }
                var started = 0
                try {
                    for (provider in providers) {
                        // Свежая точка из памяти телефона (до 20 с) — в зачёт, но ждать её не будем: старую отбросит сборщик.
                        runCatching { manager.getLastKnownLocation(provider) }.getOrNull()?.let(::offer)
                        if (finished) return@suspendCancellableCoroutine
                        runCatching { manager.requestLocationUpdates(provider, 1000L, 0f, listener, Looper.getMainLooper()) }
                            .onSuccess { started++ }
                    }
                } catch (_: SecurityException) { return@suspendCancellableCoroutine finish(LocationOutcome.Failed(LocationFailure.DENIED)) }
                if (started == 0) return@suspendCancellableCoroutine finish(LocationOutcome.Failed(LocationFailure.UNAVAILABLE))
                handler.postDelayed({ finish() }, FixCollector.WAIT_MS)
            }
        }
    }
}
