package com.timora.nativeapp.data

import kotlinx.coroutines.*
import org.junit.Assert.*
import org.junit.Test
import java.time.LocalDate
import java.util.concurrent.ConcurrentHashMap
import java.util.concurrent.atomic.AtomicInteger

private class FreshnessStore : SecretStore {
    val values = ConcurrentHashMap<String, String>()
    override fun get(name: String) = values[name]
    override fun put(name: String, value: String) { values[name] = value }
    override fun remove(name: String) { values.remove(name) }
    override fun clear() = values.clear()
}

/** Расписание не должно оставаться «вечно свежим» в кэше: срок годности, офлайн-пометка и диапазонное обновление. */
class ScheduleFreshnessTest {
    private val today = LocalDate.of(2026, 10, 12)
    private fun key(offset: Long = 0) = ScheduleKey("sibsutis", "ИП-514", today.plusDays(offset))
    private fun lessons(name: String) = listOf(Lesson("09:00", "10:30", name))

    private class Clock(var now: Long = 1_000_000L) { operator fun invoke() = now }

    @Test fun nearDayIsServedFromCacheForFiveMinutesThenRefetched() = runBlocking {
        val clock = Clock(); val calls = AtomicInteger()
        val repo = ScheduleRepository(CoroutineScope(SupervisorJob()), FreshnessStore(), fetch = { calls.incrementAndGet(); lessons("v${calls.get()}") }, nowMillis = clock::invoke)
        val first = repo.loadFresh(key(), today)
        assertTrue(first.fromNetwork); assertFalse(first.stale)
        assertEquals("v1", first.lessons.single().name)

        clock.now += 4 * 60_000L
        val cached = repo.loadFresh(key(), today)
        assertFalse(cached.fromNetwork); assertEquals(1, calls.get())          // 4 минуты — ещё свежо
        assertEquals("v1", cached.lessons.single().name)

        clock.now += 2 * 60_000L                                                // всего 6 минут
        val refreshed = repo.loadFresh(key(), today)
        assertTrue(refreshed.fromNetwork); assertEquals(2, calls.get())
        assertEquals("v2", refreshed.lessons.single().name)
    }

    @Test fun dayWithOnlyStarostaLessonsIsAlwaysRevalidated() = runBlocking {
        // 14.10: в кэше застрял день из одной пары старосты (расписание вуза на него ещё не загрузилось) —
        // такой день не считается свежим и перепроверяется при каждом открытии.
        val clock = Clock(); val calls = AtomicInteger()
        val custom = Lesson("09:50", "11:25", "Математика", custom = LessonCustom(2, "deputy", "once"))
        val repo = ScheduleRepository(CoroutineScope(SupervisorJob()), FreshnessStore(),
            fetch = { if (calls.incrementAndGet() == 1) listOf(custom) else listOf(custom, Lesson("11:40", "13:15", "Логика")) },
            nowMillis = clock::invoke)
        assertEquals(1, repo.loadFresh(key(1), today).lessons.size)
        clock.now += 30_000L                                                   // полминуты — обычный день был бы свежим
        val again = repo.loadFresh(key(1), today)
        assertTrue(again.fromNetwork); assertEquals(2, again.lessons.size)
        clock.now += 30_000L
        assertFalse(repo.loadFresh(key(1), today).fromNetwork)                // нормальный день — снова из кэша
    }

    @Test fun farDayStaysFreshForThreeHours() = runBlocking {
        val clock = Clock(); val calls = AtomicInteger()
        val repo = ScheduleRepository(CoroutineScope(SupervisorJob()), FreshnessStore(), fetch = { calls.incrementAndGet(); lessons("far") }, nowMillis = clock::invoke)
        repo.loadFresh(key(10), today)
        clock.now += 2 * 60 * 60_000L
        assertFalse(repo.loadFresh(key(10), today).fromNetwork)
        assertEquals(1, calls.get())
        clock.now += 90 * 60_000L                                              // 3,5 часа
        assertTrue(repo.loadFresh(key(10), today).fromNetwork)
        assertEquals(2, calls.get())
    }

    @Test fun expiryIsMeasuredByDistanceFromToday() {
        assertEquals(ScheduleFreshness.NEAR_MS, ScheduleFreshness.maxAgeMs(today, today))
        assertEquals(ScheduleFreshness.NEAR_MS, ScheduleFreshness.maxAgeMs(today.minusDays(1), today))
        assertEquals(ScheduleFreshness.NEAR_MS, ScheduleFreshness.maxAgeMs(today.plusDays(2), today))
        assertEquals(ScheduleFreshness.FAR_MS, ScheduleFreshness.maxAgeMs(today.plusDays(3), today))
        assertEquals(ScheduleFreshness.FAR_MS, ScheduleFreshness.maxAgeMs(today.minusDays(30), today))
    }

    @Test fun noNetworkReturnsStaleCacheMarkedAsStale() = runBlocking {
        val clock = Clock(); var online = true
        val repo = ScheduleRepository(CoroutineScope(SupervisorJob()), FreshnessStore(), fetch = { if (online) lessons("saved") else throw ApiException("Нет сети", offline = true) }, nowMillis = clock::invoke)
        repo.loadFresh(key(), today)
        val savedAt = repo.fetchedAt(key())
        online = false; clock.now += 30 * 60_000L
        val stale = repo.loadFresh(key(), today)
        assertTrue(stale.stale); assertFalse(stale.fromNetwork)
        assertEquals("saved", stale.lessons.single().name)
        assertEquals(savedAt, stale.fetchedAt)                                  // возраст не «омолаживается»
    }

    @Test fun noNetworkAndNoCacheIsAnError() = runBlocking {
        val repo = ScheduleRepository(CoroutineScope(SupervisorJob()), FreshnessStore(), fetch = { throw ApiException("Нет сети", offline = true) })
        try { repo.loadFresh(key(), today); fail("ожидали ошибку") } catch (e: ApiException) { assertTrue(e.offline) }
    }

    @Test fun forceAlwaysGoesToTheNetwork() = runBlocking {
        val calls = AtomicInteger()
        val repo = ScheduleRepository(CoroutineScope(SupervisorJob()), FreshnessStore(), fetch = { calls.incrementAndGet(); lessons("x") })
        repo.loadFresh(key(), today)
        repo.loadFresh(key(), today, force = true)
        assertEquals(2, calls.get())
    }

    @Test fun cacheWithoutTimestampFromOlderVersionIsNotTrustedAsFresh() = runBlocking {
        val store = FreshnessStore(); val calls = AtomicInteger()
        store.put(key().storageKey, org.json.JSONArray(lessons("old").map(Lesson::toJson)).toString())
        store.put("schedule.index", org.json.JSONArray(listOf(key().storageKey)).toString())
        val repo = ScheduleRepository(CoroutineScope(SupervisorJob()), store, fetch = { calls.incrementAndGet(); lessons("new") })
        assertFalse(repo.isFresh(key(), today))
        val loaded = repo.loadFresh(key(), today)
        assertTrue(loaded.fromNetwork); assertEquals("new", loaded.lessons.single().name)
    }

    @Test fun rangeRefreshStoresNamedDaysWithFreshTimestampAndSkipsTheRest() = runBlocking {
        val clock = Clock(); val daily = AtomicInteger(); val ranges = AtomicInteger()
        val repo = ScheduleRepository(CoroutineScope(SupervisorJob()), FreshnessStore(), fetch = { daily.incrementAndGet(); lessons("daily") }, nowMillis = clock::invoke,
            fetchRange = { ranges.incrementAndGet(); mapOf(today to lessons("a"), today.plusDays(1) to emptyList()) })
        val saved = repo.refreshRange("sibsutis", "ИП-514", today, today.plusDays(6))!!
        assertEquals(setOf(today, today.plusDays(1)), saved.keys)
        assertEquals(1, ranges.get())
        assertTrue(repo.isFresh(key(), today)); assertTrue(repo.isFresh(key(1), today))
        assertFalse(repo.isFresh(key(2), today))                                // дня не было в ответе — неизвестен
        assertEquals("a", repo.loadFresh(key(), today).lessons.single().name)
        assertEquals(0, daily.get())
    }

    @Test fun rangeRefreshIsUnavailableWithoutRangeEndpoint() = runBlocking {
        val repo = ScheduleRepository(CoroutineScope(SupervisorJob()), FreshnessStore(), fetch = { emptyList() })
        assertNull(repo.refreshRange("sibsutis", "ИП-514", today, today.plusDays(6)))
    }

    @Test fun clearForgetsTimestampsToo() = runBlocking {
        val store = FreshnessStore()
        val repo = ScheduleRepository(CoroutineScope(SupervisorJob()), store, fetch = { lessons("x") })
        repo.loadFresh(key(), today)
        assertTrue(store.values.keys.any { it.endsWith("@t") })
        repo.clear()
        assertTrue(store.values.keys.none { it.startsWith("schedule") })
        assertFalse(repo.isFresh(key(), today))
    }

    @Test fun evictedDaysTakeTheirTimestampWithThem() = runBlocking {
        val store = FreshnessStore()
        val repo = ScheduleRepository(CoroutineScope(SupervisorJob()), store, fetch = { lessons("x") }, capacity = 2)
        repo.loadFresh(key(0), today); repo.loadFresh(key(1), today); repo.loadFresh(key(2), today)
        assertEquals(2, store.values.keys.count { it.endsWith("@t") })
        assertNull(store.get(key(0).storageKey + "@t"))
    }
}
