package com.timora.nativeapp.data

import org.junit.Assert.*
import org.junit.Test
import java.time.LocalDateTime
import java.time.ZoneId

class FreshnessLabelTest {
    private val zone = ZoneId.of("Asia/Novosibirsk")
    private fun at(day: Int, hour: Int, minute: Int) = LocalDateTime.of(2026, 10, day, hour, minute).atZone(zone).toInstant().toEpochMilli()
    private val now = at(12, 15, 0)
    private fun label(synced: Long, stale: Boolean) = FreshnessLabel.text(synced, stale, now, zone, reason = "Нет сети")

    @Test fun freshDataIsDescribedByAge() {
        assertEquals("Обновлено только что", label(now - 20_000, false))
        assertEquals("Обновлено 1 мин назад", label(now - 60_000, false))
        assertEquals("Обновлено 42 мин назад", label(now - 42 * 60_000L, false))
    }

    @Test fun olderThanAnHourShowsTheClockTime() {
        assertEquals("Обновлено в 12:30", label(at(12, 12, 30), false))
        assertEquals("Обновлено вчера в 21:05", label(at(11, 21, 5), false))
        assertEquals("Обновлено 03.10 в 08:00", label(at(3, 8, 0), false))
    }

    @Test fun staleDataSaysThereIsNoNetworkAndWhenItWasReceived() {
        assertEquals("Нет сети · расписание от 14:32", label(at(12, 14, 32), true))
        assertEquals("Нет сети · расписание от вчера в 18:10", label(at(11, 18, 10), true))
        assertEquals("Нет сети · расписание от 03.10 в 08:00", label(at(3, 8, 0), true))
    }

    @Test fun neverSyncedHasNoLabelUnlessWeAreOffline() {
        assertNull(label(0L, false))
        assertEquals("Нет сети · показано сохранённое расписание", label(0L, true))
    }

    @Test fun staleLabelNeverClaimsToBeFresh() {
        // Даже секунду назад сохранённое при обрыве сети — не «только что».
        val text = label(now - 5_000, true)!!
        assertTrue(text, text.startsWith("Нет сети"))
        assertFalse(text.contains("только что"))
    }

    @Test fun reasonIsNoNetworkOnlyWithoutNetwork() {
        assertEquals("Нет сети", FreshnessLabel.staleReason(online = false, vpn = true))
        assertEquals("VPN не пускает к Timora", FreshnessLabel.staleReason(online = true, vpn = true))
        assertEquals("Сервер не отвечает", FreshnessLabel.staleReason(online = true, vpn = false))
        assertTrue(NetStatus.unreachableText(online = true, vpn = true).startsWith("VPN не пускает"))
        assertEquals("Нет соединения с интернетом", NetStatus.unreachableText(online = false, vpn = false))
    }
}
