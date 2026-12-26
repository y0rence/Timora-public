package com.timora.nativeapp.data

import java.time.Instant
import java.time.ZoneId
import java.time.format.DateTimeFormatter
import java.time.temporal.ChronoUnit

/**
 * Подпись под расписанием: насколько свежие данные на экране. Свежее не прячем и устаревшее не выдаём за новое:
 * нет сети — прямо так и пишем, вместе с временем, когда расписание получено в последний раз.
 */
object FreshnessLabel {
    /** Почему расписание не обновилось: «Нет сети» только без сети; с VPN — VPN; иначе — сервер (NetStatus). */
    fun staleReason(online: Boolean = NetStatus.online(), vpn: Boolean = NetStatus.vpn()): String = when {
        !online -> "Нет сети"
        vpn -> "VPN не пускает к Timora"
        else -> "Сервер не отвечает"
    }

    private val clock = DateTimeFormatter.ofPattern("HH:mm")

    fun text(syncedAt: Long, stale: Boolean, now: Long = System.currentTimeMillis(), zone: ZoneId = ZoneId.systemDefault(),
             reason: String = staleReason()): String? {
        if (syncedAt <= 0L) return if (stale) "$reason · показано сохранённое расписание" else null
        val moment = Instant.ofEpochMilli(syncedAt).atZone(zone)
        val day = moment.toLocalDate()
        val daysAgo = ChronoUnit.DAYS.between(day, Instant.ofEpochMilli(now).atZone(zone).toLocalDate())
        val time = moment.format(clock)
        // «в 14:32», «вчера в 14:32» или «03.10 в 14:32» — по тому, сколько суток назад.
        val at = when {
            daysAgo <= 0L -> "в $time"
            daysAgo == 1L -> "вчера в $time"
            else -> "${"%02d".format(day.dayOfMonth)}.${"%02d".format(day.monthValue)} в $time"
        }
        if (stale) return "$reason · расписание от ${at.removePrefix("в ")}"
        val minutes = (now - syncedAt) / 60_000
        return when {
            minutes < 1 -> "Обновлено только что"
            minutes < 60 -> "Обновлено $minutes мин назад"
            else -> "Обновлено $at"
        }
    }
}
