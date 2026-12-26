package com.timora.nativeapp.data

import org.junit.After
import org.junit.Assert.assertEquals
import org.junit.Test
import java.time.Instant
import java.time.LocalDate
import java.time.ZoneId
import java.util.TimeZone

/** 16.11: дни и «сейчас» — в поясе вуза, а не телефона (вечером у телефона в другом поясе «сегодня» было завтрашним). */
class TimoraZoneTest {
    private val original = TimeZone.getDefault()
    @After fun restore() = TimeZone.setDefault(original)

    @Test fun institutionZoneDrivesToday() {
        // 22:30 по Москве 16.11 = 02:30 17.11 по Новосибирску.
        val moment = Instant.parse("2026-11-16T19:30:00Z")
        TimoraZone.apply(null, "Asia/Novosibirsk")
        assertEquals(LocalDate.of(2026, 11, 17), moment.atZone(ZoneId.systemDefault()).toLocalDate())
        TimoraZone.apply(null, "Europe/Moscow")
        assertEquals(LocalDate.of(2026, 11, 16), moment.atZone(ZoneId.systemDefault()).toLocalDate())
        TimoraZone.apply(null, "Not/AZone")
        assertEquals("Asia/Novosibirsk", TimeZone.getDefault().id)
    }

    @Test fun zoneComesFromServerOrCity() {
        assertEquals("Asia/Yekaterinburg", TimoraZone.idFor(Institution("urfu", "УрФУ", "УрФУ", emptyList(), city = "Екатеринбург", tz = "Asia/Yekaterinburg")))
        assertEquals("Asia/Omsk", TimoraZone.idFor(Institution("sibadi", "СибАДИ", "СибАДИ", emptyList(), city = "Омск")))
        assertEquals("Asia/Novosibirsk", TimoraZone.idFor(null))
    }
}
