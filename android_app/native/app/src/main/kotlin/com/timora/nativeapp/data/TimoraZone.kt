package com.timora.nativeapp.data

import android.content.BroadcastReceiver
import android.content.Context
import android.content.Intent
import android.content.IntentFilter
import androidx.core.content.ContextCompat
import java.time.ZoneId
import java.util.TimeZone
import kotlinx.coroutines.flow.MutableStateFlow
import kotlinx.coroutines.flow.asStateFlow

/**
 * Часовой пояс вуза (16.11.2026, как iOS TimoraZone). «Сегодня», «сейчас» и даты запросов считаются в поясе вуза,
 * а не телефона: студент в поездке или с телефоном в другом поясе видит день и текущую пару своего вуза, и все части
 * приложения (экраны, виджет, напоминания) сходятся в одном дне. `TimeZone.setDefault` подхватывают `LocalDate.now()`,
 * `ZoneId.systemDefault()` и форматтеры дат во всём процессе. Пояс приходит с сервера (`tz` в /api/institutions).
 */
object TimoraZone {
    const val FALLBACK = "Asia/Novosibirsk"
    private const val PREFS = "timora.zone"
    private const val KEY = "id"

    // Capture the device zone before changing the process default to the campus zone.
    private val deviceZone = MutableStateFlow(ZoneId.systemDefault())
    val deviceTimeZone = deviceZone.asStateFlow()

    fun monitorDeviceTimeZone(context: Context) {
        val app = context.applicationContext
        val observer = object : BroadcastReceiver() {
            override fun onReceive(context: Context, intent: Intent) {
                val id = intent.getStringExtra("time-zone")
                val zone = id?.let { runCatching { ZoneId.of(it) }.getOrNull() }
                applyStored(app)
                if (zone != null) deviceZone.value = zone
            }
        }
        ContextCompat.registerReceiver(app, observer, IntentFilter(Intent.ACTION_TIMEZONE_CHANGED),
            ContextCompat.RECEIVER_NOT_EXPORTED)
    }

    /** Применяет пояс к процессу и запоминает его для виджетов и фоновых задач (они стартуют без экрана). */
    fun apply(context: Context?, id: String?) {
        // getTimeZone возвращает GMT для неизвестного id — так проверка дешевле полного списка поясов.
        val zoneId = id?.takeIf(String::isNotBlank)?.takeIf { TimeZone.getTimeZone(it).id == it } ?: FALLBACK
        if (TimeZone.getDefault().id != zoneId) TimeZone.setDefault(TimeZone.getTimeZone(zoneId))
        context?.applicationContext?.getSharedPreferences(PREFS, Context.MODE_PRIVATE)?.let { prefs ->
            if (prefs.getString(KEY, null) != zoneId) prefs.edit().putString(KEY, zoneId).apply()
        }
    }

    /** Пояс, сохранённый приложением; до первого выбора вуза — Новосибирск. */
    fun applyStored(context: Context) =
        apply(null, context.applicationContext.getSharedPreferences(PREFS, Context.MODE_PRIVATE).getString(KEY, FALLBACK))

    /** Пояс вуза: с сервера, а если его нет (старый кэш списка) — по городу. */
    fun idFor(institution: Institution?): String = institution?.tz?.takeIf(String::isNotBlank) ?: forCity(institution?.city.orEmpty())

    fun forCity(city: String): String = when (city.lowercase()) {
        "екатеринбург" -> "Asia/Yekaterinburg"
        "омск" -> "Asia/Omsk"
        "красноярск" -> "Asia/Krasnoyarsk"
        "иркутск" -> "Asia/Irkutsk"
        else -> FALLBACK
    }
}
