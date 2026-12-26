package com.timora.nativeapp.data

import com.timora.nativeapp.BuildConfig
import kotlinx.coroutines.CancellationException
import kotlinx.coroutines.CompletableDeferred
import kotlinx.coroutines.CoroutineScope
import kotlinx.coroutines.SupervisorJob
import kotlinx.coroutines.delay
import kotlinx.coroutines.Dispatchers
import kotlinx.coroutines.async
import kotlinx.coroutines.awaitAll
import kotlinx.coroutines.channels.Channel
import kotlinx.coroutines.channels.trySendBlocking
import kotlinx.coroutines.flow.channelFlow
import kotlinx.coroutines.flow.buffer
import kotlinx.coroutines.coroutineScope
import kotlinx.coroutines.suspendCancellableCoroutine
import kotlinx.coroutines.sync.Mutex
import kotlinx.coroutines.sync.withLock
import kotlinx.coroutines.launch
import kotlinx.coroutines.withContext
import kotlinx.coroutines.withTimeoutOrNull
import okhttp3.Call
import okhttp3.Callback
import okhttp3.EventListener
import okhttp3.HttpUrl.Companion.toHttpUrl
import okhttp3.HttpUrl.Companion.toHttpUrlOrNull
import okhttp3.MediaType.Companion.toMediaType
import okhttp3.OkHttpClient
import okhttp3.Request
import okhttp3.RequestBody.Companion.toRequestBody
import okhttp3.Response
import org.json.JSONArray
import org.json.JSONObject
import java.io.File
import java.io.IOException
import java.security.MessageDigest
import java.util.UUID
import java.util.concurrent.ConcurrentHashMap
import java.util.concurrent.TimeUnit
import java.util.concurrent.atomic.AtomicBoolean
import kotlin.coroutines.resume
import kotlin.coroutines.resumeWithException

class ApiException(override val message: String, val code: Int = 0, val offline: Boolean = false) : IOException(message)

data class RawResponse(val code: Int, val text: String)

/**
 * Выбор сервера, как `TimoraEndpoints` в iOS: вшитые адреса (основной mytimora.ru и запасной) плюс
 * список, присланный сервером (`/api/status` → `endpoints`), — так новый сервер появляется без обновления.
 *  • при запуске и возвращении в приложение замеряем `/health` у всех и берём самый быстрый живой;
 *  • запрос сорвался по сети (до сервера не дошёл) — один раз повторяем на следующем живом адресе;
 *  • упавший адрес 30 секунд считается нерабочим;
 *  • выбор и список помним между запусками ([onChange] → хранилище, [restore] при старте).
 */
class HttpTransport(primary: String, fallback: String? = null, private val client: OkHttpClient = OkHttpClient.Builder()
    .connectTimeout(12, TimeUnit.SECONDS).readTimeout(30, TimeUnit.SECONDS)
    // HTTP доступен только в отладке и локальных тестах.
    .connectionSpecs(listOf(okhttp3.ConnectionSpec.MODERN_TLS, okhttp3.ConnectionSpec.CLEARTEXT))
    .retryOnConnectionFailure(false).followRedirects(false).followSslRedirects(false).build(),
    /** Дополнительные серверы проверяются через /health. */
    extras: List<String> = emptyList(), private val backgroundActivity: Boolean = false) {
    private val core = listOfNotNull(primary, fallback?.takeIf { it.isNotBlank() && it != primary }).map { it.trimEnd('/') }.distinct()
    /** Дополнительные адреса не считаются рабочими, пока не прошли пробу `/health` (см. [verified]). */
    private val acceptsRemote = core.first().startsWith("https://")
    private val extraUrls = cleanEndpoints(extras).filter { it !in core }
    private val builtIn = (core + extraUrls).distinct()
    // Совместимость с Android 6.
    private val verified: MutableSet<String> = java.util.Collections.newSetFromMap(ConcurrentHashMap<String, Boolean>())
    private fun usable(url: String) = url !in extraUrls || url in verified
    @Volatile private var remote: List<String> = emptyList()
    private val failures = ConcurrentHashMap<String, Long>()
    private val netherlandsHosts = setOf("mytimora.ru", "timoraspace.dev", "timoratable.duckdns.org", "ios.timoraspace.dev")
    private val novosibirskHosts = setOf("ru.mytimora.ru", "ru.timoraspace.dev")
    @Volatile private var preferredRegion: String? = null
    private val routeLock = Any()
    private var route: NetStatus.Route? = null
    @Volatile private var routeGeneration = 0L
    private val preflight = Mutex()

    private fun syncNetwork() {
        val current = NetStatus.route() ?: return
        synchronized(routeLock) {
            if (route == current) return
            route = current
            routeGeneration++
            failures.clear()
            confirmed.clear()
            verified.clear()
            preferredRegion = null
            lastTimings = emptyMap()
            if (!usable(baseUrl)) select(core.first())
            client.connectionPool.evictAll()
        }
    }

    private fun backups(active: String): List<String> {
        val ordered = preflightOrder(all, active).filter(::mayProbe)
            .sortedBy { preferredRegion != null && regionOf(it) != preferredRegion }
        return vpnOrder(ordered, NetStatus.vpn())
    }

    private fun regionOf(url: String): String? = when (url.toHttpUrl().host) {
        in netherlandsHosts -> "nl"
        in novosibirskHosts -> "nsk"
        else -> null
    }
    /** Выбранный адрес или список поменялись — сохранить (задаёт владелец хранилища). */
    @Volatile var onChange: ((selected: String, list: List<String>) -> Unit)? = null
    @Volatile var baseUrl: String = builtIn.first()
        private set
    /** Все известные адреса: вшитые плюс присланные сервером, без повторов. */
    val all: List<String> get() = (builtIn + remote).distinct()

    /** Выбор и список прошлого запуска. Выбранный раньше адрес, которого больше нет в списке, не берём. */
    fun restore(selected: String?, list: List<String>) {
        remote = cleanEndpoints(list)
        // Дополнительный адрес после перезапуска снова надо проверить: до пробы начинаем с основного.
        selected?.trimEnd('/')?.takeIf { it in all && usable(it) }?.let { baseUrl = it }
    }
    /** Список серверов из `/api/status`. Пустой список ничего не стирает. */
    fun remember(list: List<String>) {
        val cleaned = cleanEndpoints(list)
        if (cleaned.isEmpty() || cleaned == remote) return
        remote = cleaned
        onChange?.invoke(baseUrl, remote)
    }
    private fun cleanEndpoints(list: List<String>): List<String> = if (!acceptsRemote) emptyList() else list.mapNotNull { raw ->
        val url = raw.trim().trimEnd('/')
        val parsed = url.toHttpUrlOrNull() ?: return@mapNotNull null
        url.takeIf { parsed.isHttps && parsed.encodedPath == "/" && parsed.query == null &&
            parsed.fragment == null && parsed.username.isEmpty() && parsed.password.isEmpty() }
    }.distinct()
    private fun select(url: String) {
        if (baseUrl == url) return
        baseUrl = url
        onChange?.invoke(url, remote)
    }
    /** Следующий живой адрес после сбоя [broken]; null — запасных не осталось. */
    private fun failover(broken: String): String? {
        val now = System.currentTimeMillis()
        failures[broken] = now
        val next = backups(broken).firstOrNull(::usable)
        next?.let(::select)
        return next
    }
    /** Замеряет отклик всех адресов и переключается на самый быстрый живой (см. [choose]). */
    suspend fun pickFastest() {
        syncNetwork()
        val generation = routeGeneration
        val urls = all
        if (urls.size < 2) return
        val timings = coroutineScope {
            urls.map { url -> async { quickCheck(url, generation)?.let { url to it } } }.awaitAll()
        }.filterNotNull()
        synchronized(routeLock) {
            if (routeGeneration != generation) return
            lastTimings = timings.toMap()
            val regional = timings.filter { preferredRegion != null && regionOf(it.first) == preferredRegion }
            choose(regional.ifEmpty { timings }, baseUrl, urls)?.let(::select)
        }
    }
    /** Когда адрес последний раз точно ответил (настоящий запрос или проверка перед входом), мс. */
    private val confirmed = ConcurrentHashMap<String, Long>()

    /** Проверки перед входом используют тот же пул соединений и разделяются между одновременными запросами. */
    suspend fun ensureReachable(failed: String? = null) {
        syncNetwork()
        if (!NetStatus.online() || all.size < 2) return
        val broken = failed?.trimEnd('/')
        synchronized(routeLock) {
            broken?.let { failures[it] = System.currentTimeMillis(); confirmed.remove(it) }
        }
        preflight.withLock {
            val generation = routeGeneration
            val active = baseUrl
            if (active != broken && recentlyConfirmed(active)) return
            val candidates = (listOf(active) + backups(active)).filter { it != broken && mayProbe(it) }
                .ifEmpty { vpnOrder(all.filter { it != broken }, NetStatus.vpn()) }
            val winner = firstAnswering(candidates, generation) ?: return
            synchronized(routeLock) {
                if (routeGeneration == generation) select(winner)
            }
        }
    }

    private fun recentlyConfirmed(base: String): Boolean =
        confirmed[base]?.let { System.currentTimeMillis() - it < CONFIRMED_FRESH_MS } ?: false

    private fun mayProbe(url: String): Boolean =
        failures[url]?.let { System.currentTimeMillis() - it > FAILURE_COOLDOWN_MS } ?: true

    /** Успешная проба одновременно проверяет адрес и открывает соединение для следующего запроса. */
    private suspend fun quickCheck(base: String, generation: Long): Double? {
        val started = System.nanoTime()
        val call = client.newBuilder().callTimeout(3, TimeUnit.SECONDS).build()
            .newCall(Request.Builder().url("$base/health").header("Cache-Control", "no-cache").build())
        val health = suspendCancellableCoroutine<JSONObject?> { continuation ->
            continuation.invokeOnCancellation { call.cancel() }
            call.enqueue(object : Callback {
                override fun onFailure(call: Call, e: IOException) { if (continuation.isActive) continuation.resume(null) }
                override fun onResponse(call: Call, response: Response) {
                    val result = response.use {
                        runCatching {
                            val body = it.peekBody(2048).string()
                            if (isHealthy(it.code, body)) JSONObject(body) else null
                        }.getOrNull()
                    }
                    if (continuation.isActive) continuation.resume(result)
                }
            })
        }
        synchronized(routeLock) {
            if (routeGeneration != generation) return null
            if (health == null) {
                if (!recentlyConfirmed(base)) failures[base] = System.currentTimeMillis()
                return null
            }
            confirmed[base] = System.currentTimeMillis()
            failures.remove(base)
            verified.add(base)
            if (regionOf(base) != null) {
                health.optString("preferredRegion").takeIf { it == "nsk" || it == "nl" }?.let { preferredRegion = it }
            }
        }
        return (System.nanoTime() - started) / 1e9
    }

    private suspend fun firstAnswering(urls: List<String>, generation: Long): String? = if (urls.isEmpty()) null else coroutineScope {
        val winner = CompletableDeferred<String?>()
        val checks = urls.mapIndexed { index, url ->
            launch {
                if (index > 0) delay(250L * index)
                if (quickCheck(url, generation) != null) winner.complete(url)
            }
        }
        val watcher = launch { checks.forEach { it.join() }; winner.complete(null) }
        val result = winner.await()
        checks.forEach { it.cancel() }
        watcher.cancel()
        result
    }

    /** Отклик адресов по последнему замеру, секунды; не ответивший отсутствует. Нужен экрану настроек. */
    @Volatile var lastTimings: Map<String, Double> = emptyMap()
        private set

    /** Сервер отказал устаревшей сборке (426): приложение предложит обновиться (data/AppUpdate.kt). */
    @Volatile var onOutdated: (() -> Unit)? = null

    private fun request(path: String, body: JSONObject?, token: String?, query: Map<String, String>, base: String = baseUrl): Request {
        val url = base.trimEnd('/').toHttpUrl().newBuilder().addPathSegments(path.trimStart('/'))
        query.forEach { (key, value) -> url.addQueryParameter(key, value) }
        // X-Timora-Client: по versionCode сервер отключает устаревшие сборки, когда владелец задаст порог.
        return Request.Builder().url(url.build()).header("Accept", "application/json")
            .header("X-Timora-Client", "android/${BuildConfig.VERSION_CODE}").apply {
            if (backgroundActivity) header("X-Timora-Activity", "background")
            token?.takeIf(String::isNotBlank)?.let { header("Authorization", "Bearer $it") }
            if (body != null) post(body.toString().toRequestBody("application/json; charset=utf-8".toMediaType()))
        }.build()
    }
    private val safeReadPosts = setOf(
        "api/schedule", "api/schedule/range", "api/exams", "api/groups", "api/teachers",
        "api/teacher-schedule", "api/institutions", "api/retakes", "api/status",
        "api/app/study-practice/list", "api/app/study-practice/get", "api/app/textbooks/list",
        "api/app/sheets/list", "api/app/sheets/group/list",
        "downloads/latest.json",
    )

    private data class ReadAttempt(val base: String, val reply: RawResponse? = null, val failure: ApiException? = null)

    private suspend fun executeRead(path: String, body: JSONObject?, token: String?,
                                    query: Map<String, String>, timeoutSeconds: Long): RawResponse {
        val primary = baseUrl
        val generation = routeGeneration
        val addresses = listOf(primary) + backups(primary).take(5)
        val stagger = if (NetStatus.vpn()) 350L else 800L
        var gateway: RawResponse? = null
        var failure: ApiException? = null
        val result = withTimeoutOrNull(timeoutSeconds * 1000) {
            coroutineScope {
                val results = Channel<ReadAttempt>(addresses.size)
                val start = addresses.map { CompletableDeferred<Unit>() }
                val attempts = addresses.mapIndexed { index, base ->
                    launch {
                        if (index > 0) withTimeoutOrNull(stagger * index) { start[index].await() }
                        val attempt = try {
                            if (index > 0 && !recentlyConfirmed(base) && quickCheck(base, generation) == null) {
                                ReadAttempt(base)
                            } else {
                                ReadAttempt(base, executeOn(base, path, body, token, query, timeoutSeconds))
                            }
                        } catch (e: UnreachableException) {
                            ReadAttempt(base, failure = e.api)
                        } catch (e: ApiException) {
                            ReadAttempt(base, failure = e)
                        }
                        results.send(attempt)
                        start.getOrNull(index + 1)?.complete(Unit)
                    }
                }
                try {
                    repeat(addresses.size) {
                        val attempt = results.receive()
                        attempt.failure?.let {
                            if (!it.offline) throw it
                            failure = it
                        }
                        val response = attempt.reply
                        if (response != null && response.code !in 502..504) {
                            synchronized(routeLock) {
                                if (generation == routeGeneration) select(attempt.base)
                            }
                            return@coroutineScope response
                        }
                        if (gateway == null) gateway = response
                        synchronized(routeLock) {
                            if (generation == routeGeneration) {
                                failures[attempt.base] = System.currentTimeMillis()
                                confirmed.remove(attempt.base)
                            }
                        }
                    }
                    null
                } finally {
                    attempts.forEach { it.cancel() }
                    results.cancel()
                }
            }
        }
        return result ?: gateway ?: throw (failure ?: ApiException(NetStatus.unreachableText(), offline = true))
    }

    fun streamMind(body: JSONObject, token: String) = channelFlow {
        syncNetwork()
        ensureReachable()
        withContext(Dispatchers.IO) {
            withFailover { base ->
                val sending = AtomicBoolean(false)
                val streamingClient = client.newBuilder().retryOnConnectionFailure(false)
                    .readTimeout(75, TimeUnit.SECONDS).callTimeout(300, TimeUnit.SECONDS)
                    .eventListener(object : EventListener() {
                        override fun requestHeadersStart(call: Call) { sending.set(true) }
                    }).build()
                val request = request("api/ai/stream", body, token, emptyMap(), base).newBuilder()
                    .header("Accept", "text/event-stream").build()
                val call = streamingClient.newCall(request)
                suspendCancellableCoroutine<Unit> { continuation ->
                    continuation.invokeOnCancellation { call.cancel() }
                    call.enqueue(object : Callback {
                        override fun onFailure(call: Call, e: IOException) {
                            if (!continuation.isActive) return
                            val failure = mindStreamFailure(e)
                            continuation.resumeWithException(if (!sending.get() && unreachable(e) && failure is ApiException)
                                UnreachableException(failure) else failure)
                        }

                        override fun onResponse(call: Call, response: Response) {
                            response.use {
                                try {
                                    if (!response.isSuccessful) RawResponse(response.code, response.peekBody(4096).string()).decode()
                                    val responseBody = response.body ?: throw ApiException("Mind вернула пустой ответ")
                                    val type = responseBody.contentType()
                                    if (type?.type != "text" || type.subtype != "event-stream") {
                                        throw ApiException("Mind вернула неожиданный формат ответа")
                                    }
                                    readMindEvents(responseBody) { delta ->
                                        if (!trySendBlocking(delta).isSuccess) throw CancellationException()
                                    }
                                    if (continuation.isActive) continuation.resume(Unit)
                                } catch (error: Exception) {
                                    if (continuation.isActive) continuation.resumeWithException(mindStreamFailure(error))
                                }
                            }
                        }
                    })
                }
            }
        }
    }.buffer(0)

    suspend fun execute(path: String, body: JSONObject? = null, token: String? = null, query: Map<String, String> = emptyMap(), timeoutSeconds: Long = 30): RawResponse {
        syncNetwork()
        if (all.size > 1 && (body == null || path.trimStart('/') in safeReadPosts)) {
            return executeRead(path, body, token, query, timeoutSeconds)
        }
        return withFailover { base -> executeOn(base, path, body, token, query, timeoutSeconds) }
    }

    /**
     * Запрос до сервера не дошёл — повтор на другом адресе безопасен даже для изменений. Перебираем все живые адреса
     * (раньше — только один запасной): за VPN могут быть недоступны сразу несколько.
     */
    private suspend fun <T> withFailover(request: suspend (base: String) -> T): T {
        if (NetStatus.vpn()) ensureReachable()
        var current = baseUrl
        var attempts = 0
        while (true) {
            try {
                return request(current)
            } catch (e: UnreachableException) {
                attempts++
                if (attempts >= MAX_FAILOVER) throw e.api
                // Первый отвечающий адрес среди всех, в том числе обход VPN (16.11.2026): при включённом VPN молчат оба
                // основных сервера, и перебор по одному занял бы несколько таймаутов подряд.
                ensureReachable(failed = current)
                current = baseUrl.takeIf { it != current } ?: failover(current) ?: throw e.api
            }
        }
    }
    /**
     * Скачивает файл на диск порциями и по ходу считает SHA-256: установщику обновления (data/AppUpdate.kt) отдаём
     * только файл, совпавший с контрольной суммой из манифеста. Не соединилось — пробуем другой адрес, как остальные
     * запросы; оборвалось посреди файла или сумма не сошлась — ошибка, недокачанное удаляется.
     */
    suspend fun downloadToFile(path: String, target: File, sha256: String, timeoutSeconds: Long = 60,
                               onProgress: (done: Long, total: Long) -> Unit = { _, _ -> }): File = withFailover { base ->
        withContext(Dispatchers.IO) {
            val url = base.trimEnd('/').toHttpUrl().newBuilder().addPathSegments(path.trimStart('/')).build()
            val call = client.newBuilder().readTimeout(timeoutSeconds, TimeUnit.SECONDS).build().newCall(Request.Builder().url(url).build())
            call.timeout().timeout(10, TimeUnit.MINUTES)
            target.parentFile?.mkdirs()
            val partial = File(target.path + ".part")
            val digest = MessageDigest.getInstance("SHA-256")
            var done = 0L
            try {
                call.execute().use { response ->
                    if (!response.isSuccessful) throw decodeFailure(response.code)
                    val body = response.body ?: throw ApiException("Сервер прислал пустой файл")
                    val total = body.contentLength()
                    var reported = 0L
                    partial.outputStream().use { sink ->
                        val input = body.byteStream()
                        val buffer = ByteArray(64 * 1024)
                        while (true) {
                            val read = input.read(buffer)
                            if (read == -1) break
                            sink.write(buffer, 0, read)
                            digest.update(buffer, 0, read)
                            done += read
                            if (done - reported >= PROGRESS_STEP_BYTES) { reported = done; onProgress(done, total) }
                        }
                    }
                    onProgress(done, maxOf(total, done))
                }
                if (!digest.digest().toHex().equals(sha256.trim(), ignoreCase = true)) throw ApiException(CORRUPT_FILE, CODE_CORRUPT_FILE)
                if (!partial.renameTo(target)) partial.copyTo(target, overwrite = true)
                target
            } catch (e: CancellationException) {
                call.cancel()
                throw e
            } catch (e: Exception) {
                throw when {
                    e is ApiException -> e
                    // Запрос до сервера не дошёл — повтор на другом адресе; оборвалось посреди файла — пусть нажмут ещё раз.
                    done == 0L -> UnreachableException(ApiException(NetStatus.unreachableText(), offline = true))
                    else -> ApiException("Связь с Timora прервалась. Попробуйте ещё раз.", offline = true)
                }
            } finally {
                partial.delete()
            }
        }
    }
    /** Файл по одноразовой ссылке сервера (выгрузка журнала в .xlsx) — байты как есть, без разбора JSON. */
    suspend fun download(path: String, timeoutSeconds: Long = 60, token: String? = null): ByteArray = withContext(Dispatchers.IO) {
        ensureReachable()
        val url = baseUrl.trimEnd('/').toHttpUrl().newBuilder().addPathSegments(path.trimStart('/')).build()
        val call = client.newBuilder().readTimeout(timeoutSeconds, TimeUnit.SECONDS).build().newCall(Request.Builder().url(url).apply { token?.let { header("Authorization", "Bearer $it") } }.build())
        try {
            call.execute().use { response ->
                if (!response.isSuccessful) throw decodeFailure(response.code)
                val body = response.body ?: throw ApiException("Сервер прислал пустой файл")
                if (body.contentLength() > 24L * 1024 * 1024) throw ApiException("Файл слишком большой")
                body.bytes()
            }
        } catch (e: ApiException) { throw e } catch (e: IOException) { throw ApiException(NetStatus.unreachableText(), offline = true) }
    }
    private class UnreachableException(val api: ApiException) : IOException(api.message)
    companion object {
        /** Сколько адрес считается нерабочим после сетевого сбоя. */
        const val FAILURE_COOLDOWN_MS = 30_000L
        /** Сколько адресов пробуем за один запрос: основной, запасной, Новосибирск, обход VPN. */
        const val MAX_FAILOVER = 4
        /** Адрес, ответивший так недавно, перед входом не перепроверяем: соединение с ним ещё открыто. */
        const val CONFIRMED_FRESH_MS = 15_000L
        /** Скачанный файл обновления не совпал с контрольной суммой из манифеста. */
        const val CODE_CORRUPT_FILE = 490
        internal const val CORRUPT_FILE = "Файл обновления повреждён при загрузке. Попробуйте ещё раз."
        /** Приняли столько байтов — сообщили о прогрессе скачивания. */
        internal const val PROGRESS_STEP_BYTES = 256L * 1024

        internal fun vpnOrder(urls: List<String>, vpn: Boolean): List<String> =
            urls.sortedBy { url -> (url.toHttpUrl().host == "edge.timoraspace.dev") != vpn }

        /**
         * Порядок запасных адресов перед входом: сначала другой город (если путь до сервера режет провайдер, второй домен
         * того же сервера не поможет), потом остальные; текущий в список не входит.
         */
        fun preflightOrder(urls: List<String>, active: String): List<String> {
            val region = ServerRegion.of(active)
            val others = urls.filter { it != active }
            return others.filter { ServerRegion.of(it) != region } + others.filter { ServerRegion.of(it) == region }
        }
        /**
         * Адрес рабочий, только если /health ответил именно так, как отвечает Timora: `{"ok": true, "service": "native-api"}`.
         * Страница провайдера, заглушка хостинга или чужой сайт с кодом 200 — не сервер: на такой адрес приложение не уйдёт.
         */
        fun isHealthy(code: Int, body: String): Boolean = code in 200..299 && runCatching {
            JSONObject(body).let { it.optBoolean("ok") && it.optString("service") == "native-api" }
        }.getOrDefault(false)
        /**
         * Какой адрес выбрать по замерам (секунды). Текущий меняем, только если другой быстрее заметно —
         * больше чем на 20 % и на 30 мс, иначе приложение прыгало бы между равными серверами. Текущий не
         * ответил — берём самый быстрый. При равенстве — тот, что раньше в списке. null — никто не ответил.
         */
        fun choose(timings: List<Pair<String, Double>>, current: String, order: List<String>): String? {
            fun rank(url: String) = order.indexOf(url).let { if (it < 0) order.size else it }
            val best = timings.minWithOrNull(compareBy<Pair<String, Double>>({ it.second }, { rank(it.first) })) ?: return null
            val currentTime = timings.firstOrNull { it.first == current }?.second ?: return best.first
            val gain = currentTime - best.second
            return if (gain > 0.03 && gain > currentTime * 0.2) best.first else current
        }
    }
    /**
     * Запрос до сервера не дошёл — повтор на другом адресе безопасен. Таймаут СОЕДИНЕНИЯ сюда тоже относится:
     * так выглядит VPN, который молча отбрасывает пакеты к серверу (аудит 14.11.2026). Раньше это считалось
     * обычным сбоем: 12 секунд ожидания, «Нет соединения» — и ни одной попытки на другом адресе.
     * Таймаут ЧТЕНИЯ — нет: запрос мог дойти, и повтор изменения (заказ справки) нельзя.
     */
    private fun unreachable(e: IOException) = e is java.net.UnknownHostException || e is java.net.ConnectException ||
        e is java.net.NoRouteToHostException || e is javax.net.ssl.SSLException ||
        e is java.io.InterruptedIOException
    private suspend fun executeOn(base: String, path: String, body: JSONObject?, token: String?, query: Map<String, String>, timeoutSeconds: Long): RawResponse {
        val generation = routeGeneration
        val sending = AtomicBoolean(false)
        val requestClient = client.newBuilder().eventListener(object : EventListener() {
            override fun requestHeadersStart(call: Call) { sending.set(true) }
        }).apply {
            if (timeoutSeconds > 30) readTimeout(timeoutSeconds, TimeUnit.SECONDS)
        }.build()
        val call = requestClient.newCall(request(path, body, token, query, base))
        call.timeout().timeout(timeoutSeconds, TimeUnit.SECONDS)
        return suspendCancellableCoroutine { continuation ->
            continuation.invokeOnCancellation { call.cancel() }
            call.enqueue(object : Callback {
                override fun onFailure(call: Call, e: IOException) {
                    if (!continuation.isActive) return
                    val beforeRequest = !sending.get() && unreachable(e)
                    val message = if (beforeRequest || !NetStatus.online()) NetStatus.unreachableText()
                        else "Связь с Timora прервалась. Попробуйте ещё раз."
                    val failure = ApiException(message, offline = true)
                    continuation.resumeWithException(if (beforeRequest) UnreachableException(failure) else failure)
                }
                override fun onResponse(call: Call, response: Response) {
                    response.use {
                        try {
                            val source = it.body?.source()
                            val limit = 24L * 1024 * 1024
                            if (source?.request(limit + 1) == true) throw ApiException("Ответ сервера слишком большой")
                            val raw = RawResponse(it.code, source?.readUtf8().orEmpty())
                            if (continuation.isActive) {
                                synchronized(routeLock) {
                                    if (generation == routeGeneration && it.code !in 502..504) {
                                        confirmed[base] = System.currentTimeMillis()
                                        failures.remove(base)
                                    }
                                }
                                continuation.resume(raw)
                            }
                        } catch (e: Exception) {
                            if (continuation.isActive) continuation.resumeWithException(if (e is ApiException) e else ApiException("Не удалось прочитать ответ сервера", offline = true))
                        }
                        // Сервер отказал устаревшей сборке: приложение предложит обновиться (data/AppUpdate.kt).
                        if (it.code == 426) onOutdated?.invoke()
                    }
                }
            })
        }
    }
}

/** Выбор сервера переживает перезапуск: и приложение, и фоновая проверка расписания идут на один адрес. */
fun HttpTransport.persistIn(store: SecretStore) {
    // Одна сбойная запись не должна помешать восстановлению остальных и подписке на сохранение (AND-1-02).
    val saved = try { store.get("endpoint.list")?.let { raw -> runCatching { JSONArray(raw).let { a -> (0 until a.length()).map(a::getString) } }.getOrNull() } }
        catch (e: CancellationException) { throw e } catch (_: Exception) { null }
    val previous = try { store.get("endpoint.selected") } catch (e: CancellationException) { throw e } catch (_: Exception) { null }
    restore(previous, saved.orEmpty())
    // Шифрование Keystore и commit() на диск — не на потоке вызывающего (у приложения это главная ветка):
    // смена сервера случается как раз при плохой сети. Порядок записей сохраняем мьютексом (AND-1-06).
    val persistScope = CoroutineScope(SupervisorJob() + Dispatchers.IO)
    val inOrder = Mutex()
    onChange = { chosen, list -> persistScope.launch {
        inOrder.withLock {
            try { store.put("endpoint.selected", chosen); store.put("endpoint.list", JSONArray(list).toString()) }
            catch (e: CancellationException) { throw e } catch (_: Exception) { }
        }
    } }
}

/** Тексты ошибок — как TimoraErrorText в iOS, чтобы студент видел одно и то же на любом телефоне. */
internal fun decodeFailure(code: Int): ApiException = ApiException(when (code) {
    401, 403 -> "Требуется повторная авторизация"
    429 -> "Слишком много запросов — попробуйте через минуту."
    426 -> "Эта версия Timora больше не поддерживается — обновите приложение."
    in 500..599 -> "Сервер временно недоступен. Попробуйте позже."
    else -> "Сервер вернул ошибку $code."
}, code)
private fun ByteArray.toHex(): String = joinToString("") { "%02x".format(it.toInt() and 0xff) }
internal fun RawResponse.decode(): JSONObject {
    if (code !in 200..299) {
        // Понятный текст сервера («Код группы не подошёл») важнее общего «ошибка (400)».
        val detail = if (sessionRejected()) "" else errorDetail()
        throw if (detail.isNotBlank() && detail.length < 300) ApiException(detail, code) else decodeFailure(code)
    }
    return try { JSONObject(text) } catch (_: Exception) { throw ApiException("Не удалось прочитать ответ сервера") }
}

private fun RawResponse.errorDetail() = runCatching { JSONObject(text).opt("detail") as? String }.getOrNull().orEmpty()

internal fun RawResponse.sessionRejected() = code == 401 && when (errorDetail().lowercase()) {
    "unauthorized", "session token required" -> true
    else -> false
}

class DeviceSession(private val store: SecretStore, private val transport: HttpTransport) {
    private val mutex = Mutex()
    private var cached: String? = null
    private var device: String? = null
    suspend fun deviceId(): String = mutex.withLock { withContext(Dispatchers.IO) { deviceUnlocked() } }
    private fun deviceUnlocked(): String = device ?: store.get("device.id")?.takeIf(String::isNotBlank)?.also { device = it }
        ?: UUID.randomUUID().toString().also { store.put("device.id", it); device = it }
    suspend fun ensure(): String = mutex.withLock {
        cached?.let { return it }
        withContext(Dispatchers.IO) { store.get("device.token") }?.takeIf(String::isNotBlank)?.let { cached = it; return it }
        issueUnlocked(null)
    }
    suspend fun renew(rejected: String): String = mutex.withLock {
        // Every concurrent 401 for one old token must share the same rotation.
        cached?.takeIf { it != rejected }?.let { return it }
        issueUnlocked(rejected)
    }
    private suspend fun issueUnlocked(previous: String?): String {
        val id = withContext(Dispatchers.IO) { deviceUnlocked() }
        // Без токена не работает ни один вход: сначала убеждаемся, что сервер отвечает (HttpTransport.ensureReachable).
        transport.ensureReachable()
        val response = transport.execute("api/session/start", json("device_id" to id, "platform" to "android"), previous, timeoutSeconds = 20).decode()
        val token = response.text("token").takeIf(String::isNotBlank) ?: throw ApiException("Сервер не выдал сессию устройства")
        // Keep previous proof until replacement is issued and durably persisted.
        withContext(Dispatchers.IO) { store.put("device.token", token) }
        cached = token
        return token
    }
    suspend fun clearIdentity() = mutex.withLock {
        withContext(Dispatchers.IO) { store.remove("device.token"); store.remove("device.id") }
        cached = null; device = null
    }
}
