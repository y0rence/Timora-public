package com.timora.nativeapp.data

import kotlinx.coroutines.async
import kotlinx.coroutines.runBlocking
import kotlinx.coroutines.withTimeout
import okhttp3.mockwebserver.MockResponse
import okhttp3.mockwebserver.MockWebServer
import okhttp3.mockwebserver.SocketPolicy
import org.json.JSONObject
import org.junit.Assert.*
import org.junit.Test

/** Выбор между серверами (Новосибирск / Нидерланды): рабочим считается только тот, кто отвечает как Timora. */
class ServerSelectionTest {
    private val healthy = """{"ok":true,"service":"native-api"}"""

    @Test fun onlyARealTimoraHealthAnswerCounts() {
        assertTrue(HttpTransport.isHealthy(200, healthy))
        assertFalse(HttpTransport.isHealthy(404, "<!doctype html>"))                       // сайт без API (как ru.mytimora.ru сейчас)
        assertFalse(HttpTransport.isHealthy(200, "<html>Войдите в Wi-Fi</html>"))           // страница провайдера
        assertFalse(HttpTransport.isHealthy(200, """{"ok":true}"""))                        // чужой сервис
        assertFalse(HttpTransport.isHealthy(200, """{"ok":false,"service":"native-api"}"""))
        assertFalse(HttpTransport.isHealthy(503, healthy))
        assertFalse(HttpTransport.isHealthy(200, ""))
    }

    @Test fun regionNamesAreHumanReadable() {
        assertEquals("Новосибирск", ServerRegion.of("https://ru.mytimora.ru"))
        assertEquals("Нидерланды", ServerRegion.of("https://mytimora.ru"))
        assertEquals("Нидерланды", ServerRegion.of("https://timoratable.duckdns.org"))
        assertEquals("Локальный сервер", ServerRegion.of("http://10.0.2.2:8090"))
        assertEquals("nl2.example", ServerRegion.of("https://nl2.example"))
        assertEquals("Новосибирск · 35 мс", ServerRegion.describe("https://ru.mytimora.ru", 0.0354))
        assertEquals("Нидерланды · 1 мс", ServerRegion.describe("https://mytimora.ru", 0.0001))
        assertEquals("Нидерланды", ServerRegion.describe("https://mytimora.ru", null))
    }

    @Test fun aServerThatAnswersWithAnythingButTimoraIsNeverChosen() = runBlocking {
        val timora = MockWebServer(); val captive = MockWebServer()
        repeat(4) { timora.enqueue(MockResponse().setBody(healthy)); captive.enqueue(MockResponse().setBody("<html>login</html>")) }
        timora.start(); captive.start()
        try {
            val good = timora.url("/").toString().trimEnd('/'); val bad = captive.url("/").toString().trimEnd('/')
            // Текущий — «серверная заглушка»: приложение должно уйти на настоящий Timora.
            val transport = HttpTransport(bad, good)
            transport.pickFastest()
            assertEquals(good, transport.baseUrl)
            assertEquals(setOf(good), transport.lastTimings.keys)
        } finally { timora.shutdown(); captive.shutdown() }
    }

    @Test fun deadCurrentServerIsReplacedByTheLiveOne() = runBlocking {
        val live = MockWebServer()
        repeat(4) { live.enqueue(MockResponse().setBody(healthy)) }
        live.start()
        try {
            val good = live.url("/").toString().trimEnd('/')
            val transport = HttpTransport("http://127.0.0.1:1", good)
            var chosen = ""
            transport.onChange = { selected, _ -> chosen = selected }
            transport.pickFastest()
            assertEquals(good, transport.baseUrl); assertEquals(good, chosen)
            assertNotNull(transport.lastTimings[good])
        } finally { live.shutdown() }
    }

    /** 15.11: перед входом мёртвый текущий адрес сменяем на живой, а порядок запасных — сначала другой город. */
    @Test fun signInPreflightMovesToALiveServer() = runBlocking {
        val live = MockWebServer()
        repeat(4) { live.enqueue(MockResponse().setBody(healthy)) }
        live.start()
        try {
            val good = live.url("/").toString().trimEnd('/')
            val transport = HttpTransport("http://127.0.0.1:1", good)
            transport.ensureReachable()
            assertEquals(good, transport.baseUrl)
            val order = HttpTransport.preflightOrder(listOf("https://mytimora.ru", "https://ru.mytimora.ru", "https://timoraspace.dev"), "https://mytimora.ru")
            assertEquals(listOf("https://ru.mytimora.ru", "https://timoraspace.dev"), order)
        } finally { live.shutdown() }
    }

    @Test fun nothingAnswersKeepsTheCurrentServer() = runBlocking {
        val transport = HttpTransport("http://127.0.0.1:1", "http://127.0.0.1:2")
        transport.pickFastest()
        assertEquals("http://127.0.0.1:1", transport.baseUrl)
        assertTrue(transport.lastTimings.isEmpty())
    }

    @Test fun aSilentRouteDoesNotDelayScheduleUntilThePrimaryTimeout() = runBlocking {
        MockWebServer().use { primary ->
            MockWebServer().use { backup ->
                primary.enqueue(MockResponse().setSocketPolicy(SocketPolicy.NO_RESPONSE))
                backup.enqueue(MockResponse().setBody(healthy))
                backup.enqueue(MockResponse().setBody("""{"lessons":[]}"""))
                val bad = primary.url("/").toString().trimEnd('/')
                val good = backup.url("/").toString().trimEnd('/')
                val transport = HttpTransport(bad, good)
                val result = withTimeout(2_500) {
                    transport.execute("api/schedule", JSONObject(), timeoutSeconds = 10)
                }
                assertEquals(200, result.code)
                assertEquals(good, transport.baseUrl)
                assertEquals("/health", backup.takeRequest().path)
                assertEquals("/api/schedule", backup.takeRequest().path)
            }
        }
    }

    @Test fun aWriteWithAnUnknownOutcomeIsSentOnce() = runBlocking {
        MockWebServer().use { primary ->
            MockWebServer().use { backup ->
                primary.enqueue(MockResponse().setSocketPolicy(SocketPolicy.NO_RESPONSE))
                val transport = HttpTransport(primary.url("/").toString(), backup.url("/").toString())
                try {
                    transport.execute("api/app/study-practice/publish", JSONObject(), timeoutSeconds = 1)
                    fail("Expected a response timeout")
                } catch (e: ApiException) {
                    assertTrue(e.offline)
                }
                assertEquals(1, primary.requestCount)
                assertEquals(0, backup.requestCount)
            }
        }
    }

    @Test fun simultaneousPreflightsShareTheSuccessfulProbe() = runBlocking {
        MockWebServer().use { primary ->
            primary.enqueue(MockResponse().setBody(healthy))
            val transport = HttpTransport(primary.url("/").toString(), "http://127.0.0.1:1")
            val checks = List(5) { async { transport.ensureReachable() } }
            checks.forEach { it.await() }
            assertEquals(1, primary.requestCount)
        }
    }

    @Test fun theIndependentRouteIsTheFirstBackupWithVPN() {
        val nsk = "https://ru.mytimora.ru"
        val edge = "https://edge.timoraspace.dev"
        assertEquals(listOf(edge, nsk), HttpTransport.vpnOrder(listOf(nsk, edge), vpn = true))
        assertEquals(listOf(nsk, edge), HttpTransport.vpnOrder(listOf(edge, nsk), vpn = false))
    }

    @Test fun extraAddressesNeedHttpsAndAreListedAfterTheCoreOnes() {
        val transport = HttpTransport("https://mytimora.ru", "https://timoratable.duckdns.org",
            extras = listOf("https://ru.mytimora.ru/", "http://insecure.example", "https://mytimora.ru"))
        assertEquals(listOf("https://mytimora.ru", "https://timoratable.duckdns.org", "https://ru.mytimora.ru"), transport.all)
    }

    @Test fun anUnverifiedExtraIsNotUsedForFailoverOrRestore() {
        val transport = HttpTransport("https://mytimora.ru", "https://timoratable.duckdns.org", extras = listOf("https://ru.mytimora.ru"))
        // Сохранённый выбор дополнительного адреса не применяется, пока он не прошёл пробу в этом запуске.
        transport.restore("https://ru.mytimora.ru", emptyList())
        assertEquals("https://mytimora.ru", transport.baseUrl)
        transport.restore("https://timoratable.duckdns.org", emptyList())
        assertEquals("https://timoratable.duckdns.org", transport.baseUrl)
    }
}
