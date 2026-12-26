package com.timora.nativeapp.data

import kotlinx.coroutines.*
import okhttp3.mockwebserver.MockResponse
import okhttp3.mockwebserver.MockWebServer
import org.json.JSONArray
import org.json.JSONObject
import org.junit.Assert.*
import org.junit.Test
import java.time.LocalDate
import java.util.concurrent.ConcurrentHashMap
import java.util.concurrent.atomic.AtomicInteger

private class RangeStore : SecretStore {
    private val values = ConcurrentHashMap<String, String>()
    override fun get(name: String) = values[name]
    override fun put(name: String, value: String) { values[name] = value }
    override fun remove(name: String) { values.remove(name) }
    override fun clear() = values.clear()
}

class ScheduleRangeTest {
    private val today = LocalDate.of(2026, 9, 14)
    private fun key(offset: Long = 0, institution: String = "nstu") = ScheduleKey(institution, "АА-66", today.plusDays(offset))

    @Test fun apiPostsRangeAndKeepsOnlyExplicitWellFormedDays() = runBlocking {
        val server = MockWebServer()
        try {
            server.enqueue(MockResponse().setBody("""{"days":{
                "13.09.2026":[],
                "14.09.2026":[{"start":"09:00","end":"10:30","name":"Математика"}],
                "15.09.2026":[],
                "16.09.2026":null,
                "17.09.2026":[null],
                "18.09.2026":{},
                "invalid":[]
            }}"""))
            val store = RangeStore().apply { put("device.id", "test-device"); put("device.token", "test-token") }
            val transport = HttpTransport(server.url("/").toString())
            val days = TimoraApi(DeviceSession(store, transport), transport).lessonsRange("nstu", "АА-66", today, today.plusDays(6))
            assertEquals(setOf(today, today.plusDays(1)), days.keys)
            assertEquals("Математика", days.getValue(today).single().name)
            assertEquals(emptyList<Lesson>(), days[today.plusDays(1)])
            assertFalse(days.containsKey(today.plusDays(2)))
            val request = server.takeRequest()
            assertEquals("/api/schedule/range", request.path); assertEquals("POST", request.method)
            assertEquals("Bearer test-token", request.getHeader("Authorization"))
            val body = JSONObject(request.body.readUtf8())
            assertEquals("nstu", body.getString("institution")); assertEquals("АА-66", body.getString("group"))
            assertEquals("14.09.2026", body.getString("from")); assertEquals("20.09.2026", body.getString("to"))
            assertEquals(1, server.requestCount)
        } finally { server.shutdown() }
    }

    @Test fun rangeCachesConfirmedEmptyDaysButLeavesMissingDaysUnknown() = runBlocking {
        val rangeCalls = AtomicInteger(); val dailyCalls = AtomicInteger()
        val repo = ScheduleRepository(this, RangeStore(), fetch = { dailyCalls.incrementAndGet(); emptyList() }, fetchRange = { range ->
            rangeCalls.incrementAndGet()
            assertEquals(today.minusDays(7), range.from); assertEquals(today.plusDays(7), range.to)
            mapOf(today to listOf(Lesson("09:00", "10:30", "Математика")), today.plusDays(1) to emptyList(), today.plusDays(8) to emptyList())
        })
        repo.prefetch("nstu", "АА-66", 7, today)
        assertEquals("Математика", repo.cached(key())?.single()?.name)
        assertEquals(emptyList<Lesson>(), repo.cached(key(1)))
        assertNull(repo.cached(key(2))); assertNull(repo.cached(key(8)))
        repo.prefetch("nstu", "АА-66", 7, today)
        assertEquals(1, rangeCalls.get()); assertEquals(0, dailyCalls.get())
    }

    @Test fun temporaryFailureDoesNotTriggerDailyFallbackOrImmediateRetry() = runBlocking {
        var time = 0L
        val rangeCalls = AtomicInteger(); val dailyCalls = AtomicInteger()
        val repo = ScheduleRepository(this, RangeStore(), fetch = { dailyCalls.incrementAndGet(); emptyList() },
            fetchRange = { rangeCalls.incrementAndGet(); throw ApiException("Unavailable", 503) }, nowMillis = { time })
        repeat(3) { repo.prefetch("nstu", "АА-66", 62, today) }
        assertEquals(1, rangeCalls.get()); assertEquals(0, dailyCalls.get()); assertNull(repo.cached(key()))
        time += 5 * 60_000L
        repo.prefetch("nstu", "АА-66", 62, today)
        assertEquals(2, rangeCalls.get()); assertEquals(0, dailyCalls.get())
    }

    @Test fun unsupportedRangeFallsBackSequentiallyAndStopsAtFirstFailure() = runBlocking {
        val calls = mutableListOf<ScheduleKey>(); val active = AtomicInteger(); val peak = AtomicInteger(); val rangeCalls = AtomicInteger()
        val repo = ScheduleRepository(this, RangeStore(), fetch = { key ->
            calls.add(key); peak.accumulateAndGet(active.incrementAndGet(), ::maxOf)
            try {
                yield()
                if (calls.size == 2) throw ApiException("Unavailable", 503)
                emptyList()
            } finally { active.decrementAndGet() }
        }, fetchRange = { rangeCalls.incrementAndGet(); throw ApiException("Unsupported", 422) })
        repo.prefetch("nstu", "АА-66", 62, today)
        repo.prefetch("nstu", "АА-66", 62, today)
        assertEquals(1, rangeCalls.get()); assertEquals(2, calls.size); assertEquals(1, peak.get())
        assertEquals(today, calls.first().date); assertEquals(emptyList<Lesson>(), repo.cached(key()))
        assertNull(repo.cached(calls.last()))
    }

    @Test fun cancelledCallerCancelsRangeNetworkWithoutLeavingDetachedWork() = runBlocking {
        val entered = CompletableDeferred<Unit>(); val cancelled = CompletableDeferred<Unit>()
        val repo = ScheduleRepository(this, RangeStore(), fetch = { emptyList() }, fetchRange = {
            entered.complete(Unit)
            try { awaitCancellation() } finally { cancelled.complete(Unit) }
        })
        val pending = launch { repo.prefetch("nstu", "АА-66", 7, today) }
        entered.await(); pending.cancelAndJoin()
        assertTrue(cancelled.isCompleted); assertNull(repo.cached(key()))
    }

    @Test fun institutionSwitchCancelsRangeAndLateResponseCannotResurrectCache() = runBlocking {
        val entered = CompletableDeferred<Unit>(); val release = CompletableDeferred<Unit>()
        val repo = ScheduleRepository(this, RangeStore(), fetch = { listOf(Lesson("09:00", "10:30", it.institution)) }, fetchRange = {
            withContext(NonCancellable) { entered.complete(Unit); release.await() }
            mapOf(today to listOf(Lesson("09:00", "10:30", "old")))
        })
        val pending = launch { repo.prefetch("nstu", "АА-66", 7, today) }
        entered.await(); repo.cancelPending()
        try {
            assertEquals("nsuada", withTimeout(1_000) { repo.load(key(institution = "nsuada")) }.single().name)
        } finally { release.complete(Unit) }
        pending.join()
        assertTrue(pending.isCancelled); assertNull(repo.cached(key()))
        assertEquals("nsuada", repo.cached(key(institution = "nsuada"))?.single()?.name)
    }

    @Test fun visibleDayLoadsDuringRangeAndWinsOverItsOlderResponse() = runBlocking {
        val entered = CompletableDeferred<Unit>(); val release = CompletableDeferred<Unit>()
        val repo = ScheduleRepository(this, RangeStore(), fetch = { listOf(Lesson("09:00", "10:30", "fresh")) }, fetchRange = {
            entered.complete(Unit); release.await()
            mapOf(today to listOf(Lesson("09:00", "10:30", "old")))
        })
        val pending = launch { repo.prefetch("nstu", "АА-66", 7, today) }
        entered.await()
        try { assertEquals("fresh", withTimeout(1_000) { repo.load(key(), force = true) }.single().name) }
        finally { release.complete(Unit) }
        pending.join()
        assertEquals("fresh", repo.cached(key())?.single()?.name)
    }

    @Test fun preloadWindowAndBothCachesRemainBounded() = runBlocking {
        val store = RangeStore()
        val repo = ScheduleRepository(this, store, capacity = 5, fetch = { emptyList() }, fetchRange = { range ->
            assertEquals(4L, range.to.toEpochDay() - range.from.toEpochDay())
            (0L..4L).associate { range.from.plusDays(it) to emptyList<Lesson>() }
        })
        repo.prefetch("nstu", "АА-66", Int.MAX_VALUE, today)
        assertEquals(emptyList<Lesson>(), repo.cached(key()))
        repo.prefetch("nstu", "АА-66", Int.MAX_VALUE, today.plusDays(5))
        assertEquals(5, JSONArray(store.get("schedule.index")).length())
        assertNull(repo.cached(key())); assertNull(store.get(key().storageKey))
        assertEquals(emptyList<Lesson>(), repo.cached(key(5)))
    }
}
