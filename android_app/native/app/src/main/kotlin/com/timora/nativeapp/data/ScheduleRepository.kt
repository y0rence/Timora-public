package com.timora.nativeapp.data

import kotlinx.coroutines.CoroutineScope
import kotlinx.coroutines.CoroutineStart
import kotlinx.coroutines.CancellationException
import kotlinx.coroutines.Deferred
import kotlinx.coroutines.Dispatchers
import kotlinx.coroutines.Job
import kotlinx.coroutines.NonCancellable
import kotlinx.coroutines.async
import kotlinx.coroutines.coroutineScope
import kotlinx.coroutines.currentCoroutineContext
import kotlinx.coroutines.ensureActive
import kotlinx.coroutines.sync.Mutex
import kotlinx.coroutines.sync.Semaphore
import kotlinx.coroutines.sync.withLock
import kotlinx.coroutines.sync.withPermit
import kotlinx.coroutines.withContext
import kotlinx.coroutines.yield
import org.json.JSONArray
import java.time.LocalDate

/** Keys always include institution/group/day, so late responses cannot cross students. */
data class ScheduleKey(val institution: String, val group: String, val date: LocalDate) {
    val storageKey get() = "schedule:${institution.length}:$institution:${group.length}:$group:$date"
}
data class ScheduleRangeKey(val institution: String, val group: String, val from: LocalDate, val to: LocalDate)

/**
 * Срок годности дня в кэше. Ближайшие дни (вчера…послезавтра) меняются чаще всего — переносы, замены — поэтому их
 * перепроверяем через 5 минут; дальние — через 3 часа. Кэш не «вечный»: сколько бы он ни лежал, по истечении срока
 * следующее открытие дня идёт в сеть, а старые данные показываются только пока сети нет.
 */
object ScheduleFreshness {
    const val NEAR_MS = 5 * 60_000L
    const val FAR_MS = 3 * 60 * 60_000L
    fun maxAgeMs(date: LocalDate, today: LocalDate): Long =
        if (kotlin.math.abs(java.time.temporal.ChronoUnit.DAYS.between(today, date)) <= 2) NEAR_MS else FAR_MS
}

/** День расписания и его возраст: [stale] — сети не было, показан кэш; [fromNetwork] — данные только что получены. */
data class LoadedDay(val lessons: List<Lesson>, val stale: Boolean, val fetchedAt: Long?, val fromNetwork: Boolean)

class ScheduleRepository(
    private val scope: CoroutineScope,
    private val store: SecretStore,
    private val fetch: suspend (ScheduleKey) -> List<Lesson>,
    private val capacity: Int = 140,
    private val fetchRange: (suspend (ScheduleRangeKey) -> Map<LocalDate, List<Lesson>>)? = null,
    private val nowMillis: () -> Long = System::currentTimeMillis,
) {
    private val mutex = Mutex()
    private val requests = Semaphore(3)
    private val cache = LinkedHashMap<ScheduleKey, List<Lesson>>(capacity, .75f, true)
    private val inFlight = mutableMapOf<ScheduleKey, Deferred<List<Lesson>>>()
    private val attempts = LinkedHashMap<ScheduleRangeKey, Long>()
    private var prefetchJob: Job? = null
    private var generation = 0L
    init { require(capacity > 0) }
    suspend fun cached(key: ScheduleKey): List<Lesson>? = mutex.withLock {
        cache[key]?.let { return it }
        withContext(Dispatchers.IO) { store.get(key.storageKey) }?.let { raw ->
            runCatching { JSONArray(raw).objects().map(Lesson::from) }.getOrNull()?.also { cache[key] = it; trimMemory() }
        }
    }
    suspend fun load(key: ScheduleKey, force: Boolean = false): List<Lesson> {
        if (!force) cached(key)?.let { return it }
        val task = mutex.withLock {
            inFlight[key] ?: run {
                val expected = generation // Capture before dispatch; a switched context cannot adopt a new generation.
                scope.async(start = CoroutineStart.LAZY) {
                    try {
                        val lessons = requests.withPermit { fetch(key) }
                        currentCoroutineContext().ensureActive()
                        mutex.withLock { if (expected == generation) saveLocked(key, lessons) }
                        lessons
                    } finally {
                        val finished = currentCoroutineContext()[Job]
                        withContext(NonCancellable) {
                            mutex.withLock { if (inFlight[key] === finished) inFlight.remove(key) }
                        }
                    }
                }.also { inFlight[key] = it; it.start() }
            }
        }
        return task.await()
    }
    private fun timeKey(key: ScheduleKey) = key.storageKey + "@t"
    /** Когда день последний раз получен с сервера (мс); null — неизвестно (запись старой версии). */
    suspend fun fetchedAt(key: ScheduleKey): Long? = withContext(Dispatchers.IO) { store.get(timeKey(key))?.toLongOrNull() }
    suspend fun isFresh(key: ScheduleKey, today: LocalDate = LocalDate.now()): Boolean {
        val at = fetchedAt(key) ?: return false
        val age = nowMillis() - at
        return age in 0 until ScheduleFreshness.maxAgeMs(key.date, today)
    }
    /**
     * Свежий день: из кэша, если он моложе срока годности; иначе из сети. Сети нет, а кэш есть — отдаём кэш с пометкой
     * [LoadedDay.stale], чтобы экран честно написал «данные от …», а не выдавал старое за новое.
     */
    suspend fun loadFresh(key: ScheduleKey, today: LocalDate = LocalDate.now(), force: Boolean = false): LoadedDay {
        val cached = cached(key)
        // День, где в кэше только пары старосты, подозрителен: так выглядит ответ, пока расписание вуза на этот день ещё
        // не загрузилось. Такой день всегда перепроверяем у сервера, а не держим до конца срока годности.
        val suspicious = cached != null && cached.isNotEmpty() && cached.all { it.custom != null }
        if (!force && cached != null && !suspicious && isFresh(key, today)) return LoadedDay(cached, false, fetchedAt(key), false)
        return try {
            val lessons = load(key, force = true)
            LoadedDay(lessons, false, fetchedAt(key) ?: nowMillis(), true)
        } catch (cancelled: CancellationException) { throw cancelled }
        catch (e: Exception) {
            if (cached != null) LoadedDay(cached, true, fetchedAt(key), false) else throw e
        }
    }
    /**
     * Несколько дней одним запросом (неделя, фоновая проверка). В кэш попадают только даты, названные в ответе:
     * пропущенный день остаётся «неизвестным», а не «без пар». Возвращает сохранённые дни; нет диапазонного запроса — null.
     */
    suspend fun refreshRange(institution: String, group: String, from: LocalDate, to: LocalDate): Map<LocalDate, List<Lesson>>? {
        val ranged = fetchRange ?: return null
        val expected = mutex.withLock { generation }
        val result = requests.withPermit { ranged(ScheduleRangeKey(institution, group, from, to)) }
        for ((date, lessons) in result) {
            currentCoroutineContext().ensureActive()
            mutex.withLock { if (generation == expected) saveLocked(ScheduleKey(institution, group, date), lessons) }
            yield()
        }
        return result
    }
    suspend fun prefetch(institution: String, group: String, days: Int, center: LocalDate = LocalDate.now()): Unit = coroutineScope {
        if (group.isBlank() || days <= 0) return@coroutineScope
        // Honor the user's offline window, bounded by both server and local cache limits.
        val radius = minOf(days, 69, (capacity - 1) / 2)
        val range = ScheduleRangeKey(institution, group, center.minusDays(radius.toLong()), center.plusDays(radius.toLong()))
        val owner = currentCoroutineContext()[Job]!!
        val expected = mutex.withLock {
            attempts[range]?.let { if (nowMillis() - it < 5 * 60_000L) return@coroutineScope }
            prefetchJob?.cancel()
            prefetchJob = owner
            generation
        }
        try {
            val missing = (-radius..radius).map { ScheduleKey(institution, group, center.plusDays(it.toLong())) }
                .filter { cached(it) == null }
            if (missing.isEmpty()) return@coroutineScope
            if (fetchRange != null) {
                try {
                    // Only one background network slot, leaving two available to visible screens.
                    val result = requests.withPermit { fetchRange.invoke(range) }
                    for (key in missing) {
                        currentCoroutineContext().ensureActive()
                        result[key.date]?.let { savePrefetched(key, it, expected) }
                        yield() // Encrypted writes must not hold the cache lock for the whole semester.
                    }
                    rememberAttempt(range, expected)
                    return@coroutineScope
                } catch (cancelled: CancellationException) { throw cancelled }
                catch (e: ApiException) {
                    if (e.code != 422) { rememberAttempt(range, expected); return@coroutineScope }
                } catch (_: Exception) { rememberAttempt(range, expected); return@coroutineScope }
            }
            // Unsupported providers get a single serial warm-up, closest days first.
            // Stop on the first failure; a 503 must never turn into another 125 requests.
            for (key in missing.sortedBy { kotlin.math.abs(it.date.toEpochDay() - center.toEpochDay()) }) {
                currentCoroutineContext().ensureActive()
                if (cached(key) != null || mutex.withLock { key in inFlight }) continue
                try {
                    val lessons = requests.withPermit { fetch(key) }
                    currentCoroutineContext().ensureActive()
                    savePrefetched(key, lessons, expected)
                } catch (cancelled: CancellationException) { throw cancelled }
                catch (_: Exception) { break }
                yield()
            }
            rememberAttempt(range, expected)
        } finally {
            withContext(NonCancellable) { mutex.withLock { if (prefetchJob === owner) prefetchJob = null } }
        }
    }
    private suspend fun savePrefetched(key: ScheduleKey, lessons: List<Lesson>, expected: Long) = mutex.withLock {
        // A foreground refresh wins over a slower background response.
        if (generation == expected && key !in cache && key !in inFlight) saveLocked(key, lessons)
    }
    private suspend fun rememberAttempt(range: ScheduleRangeKey, expected: Long) = mutex.withLock {
        if (generation == expected) {
            attempts.remove(range); attempts[range] = nowMillis()
            while (attempts.size > 32) attempts.remove(attempts.keys.first())
        }
    }
    /** Caller owns mutex; persist index and eviction with the day. */
    private suspend fun saveLocked(key: ScheduleKey, lessons: List<Lesson>) {
        withContext(Dispatchers.IO) {
            store.put(key.storageKey, lessons.jsonArray(Lesson::toJson).toString())
            store.put(timeKey(key), nowMillis().toString())
            val old = readIndex()
            val keys = (old.filterNot { it == key.storageKey } + key.storageKey).takeLast(capacity)
            (old - keys.toSet()).forEach { store.remove(it); store.remove("$it@t") }
            store.put("schedule.index", JSONArray(keys).toString())
        }
        cache[key] = lessons; trimMemory()
    }
    private fun trimMemory() { while (cache.size > capacity) cache.remove(cache.keys.first()) }
    suspend fun clear() = mutex.withLock {
        generation++
        prefetchJob?.cancel(); prefetchJob = null; attempts.clear()
        inFlight.values.forEach { it.cancel() }; inFlight.clear(); cache.clear()
        withContext(Dispatchers.IO) { readIndex().forEach { store.remove(it); store.remove("$it@t") }; store.remove("schedule.index") }
    }
    suspend fun cancelPending() = mutex.withLock {
        // Switching university should release the three network slots immediately.
        generation++
        prefetchJob?.cancel(); prefetchJob = null
        inFlight.values.forEach { it.cancel() }; inFlight.clear()
    }
    private fun readIndex(): List<String> = runCatching {
        val a = JSONArray(store.get("schedule.index") ?: "[]")
        (0 until a.length()).map(a::getString)
    }.getOrDefault(emptyList())
}
