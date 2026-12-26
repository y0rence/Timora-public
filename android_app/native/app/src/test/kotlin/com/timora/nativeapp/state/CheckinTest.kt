package com.timora.nativeapp.state

import android.app.Application
import androidx.lifecycle.viewModelScope
import com.timora.nativeapp.data.*
import kotlinx.coroutines.*
import kotlinx.coroutines.flow.first
import kotlinx.coroutines.test.resetMain
import kotlinx.coroutines.test.setMain
import okhttp3.mockwebserver.Dispatcher
import okhttp3.mockwebserver.MockResponse
import okhttp3.mockwebserver.MockWebServer
import okhttp3.mockwebserver.RecordedRequest
import org.json.JSONObject
import org.junit.After
import org.junit.Assert.*
import org.junit.Before
import org.junit.Test
import java.util.concurrent.ConcurrentHashMap
import java.util.concurrent.ConcurrentLinkedQueue
import java.util.concurrent.Executors

private class CheckinStore : SecretStore {
    private val data = ConcurrentHashMap<String, String>()
    override fun get(name: String) = data[name]
    override fun put(name: String, value: String) { data[name] = value }
    override fun remove(name: String) { data.remove(name) }
    override fun clear() = data.clear()
}

/** Отметка на паре: куда уходят координаты, что делает приложение при ошибках сервера. */
@OptIn(ExperimentalCoroutinesApi::class)
class CheckinTest {
    private val main = Executors.newSingleThreadExecutor().asCoroutineDispatcher()
    private val server = MockWebServer()
    private val bodies = ConcurrentLinkedQueue<JSONObject>()
    private val paths = ConcurrentLinkedQueue<String>()
    private val models = mutableListOf<TimoraViewModel>()
    @Volatile private var failCheckin: String? = null

    @Before fun setup() {
        Dispatchers.setMain(main)
        server.dispatcher = object : Dispatcher() {
            override fun dispatch(request: RecordedRequest): MockResponse {
                val path = request.requestUrl!!.encodedPath
                paths.add(path)
                val body = when (path) {
                    "/api/session/start" -> """{"token":"device-token"}"""
                    "/api/institutions" -> """{"items":[{"id":"sibsutis","name":"СибГУТИ"}]}"""
                    "/api/groups" -> """{"groups":[{"id":"ИП-514","name":"ИП-514"}]}"""
                    "/api/schedule" -> """{"lessons":[]}"""
                    "/api/schedule/range" -> """{"days":{}}"""
                    "/api/exams" -> """{"exams":[]}"""
                    "/api/app/att/checkin" -> {
                        bodies.add(JSONObject(request.body.readUtf8()))
                        failCheckin?.let { return MockResponse().setResponseCode(400).setHeader("Content-Type", "application/json").setBody("""{"detail":"$it"}""") }
                        """{"status":"present"}"""
                    }
                    else -> return MockResponse().setResponseCode(500).setBody("Unexpected endpoint")
                }
                return MockResponse().setHeader("Content-Type", "application/json").setBody(body)
            }
        }
    }
    @After fun cleanup() {
        runBlocking { withContext(main) { models.forEach { it.viewModelScope.cancel() } } }
        server.shutdown(); Dispatchers.resetMain(); main.close()
    }
    private suspend fun model(): TimoraViewModel = withContext(main) {
        val store = CheckinStore().apply { put("guest", "true"); put("institution", "sibsutis"); put("group", "ИП-514"); put("onboarding", "true") }
        TimoraViewModel(Application(), store, HttpTransport(server.url("/").toString()), {}, { false }).also(models::add)
    }.also { idle(it) }
    private suspend fun idle(vm: TimoraViewModel) { withTimeout(10_000) { vm.state.first { it.ready && it.busy.isEmpty() } } }
    private suspend fun act(vm: TimoraViewModel, block: TimoraViewModel.() -> Unit) { withContext(main) { vm.block(); yield() }; idle(vm) }
    private fun lesson(mode: String) = MyClass(1, "Математика", "", "", "2026-10-13", "09:50", "11:25", mode, "422", "корпус", 75, "", "", "")
    private val fix = GeoFix(55.0123, 82.9456, 18.0)

    @Test fun geoModeSendsCoordinatesAndAccuracy() = runBlocking {
        val vm = model()
        act(vm) { checkin(lesson("geo"), fix = fix) }
        val body = bodies.single()
        assertEquals(55.0123, body.getDouble("lat"), 1e-9); assertEquals(82.9456, body.getDouble("lon"), 1e-9)
        assertEquals(18.0, body.getDouble("accuracy"), 1e-9)
        assertEquals("", body.getString("code"))
        assertEquals("Отмечено: вы на паре", vm.state.value.notice)
    }
    @Test fun codeAndTapModesNeverSendCoordinates() = runBlocking {
        val vm = model()
        act(vm) { checkin(lesson("code"), "1234", fix = fix) }                 // координаты не нужны — не отправляем
        act(vm) { checkin(lesson("tap"), fix = fix) }
        assertEquals(2, bodies.size)
        bodies.forEach { assertFalse(it.toString(), it.has("lat") || it.has("lon") || it.has("accuracy")) }
        assertEquals("1234", bodies.first().getString("code"))
    }
    @Test fun geoModeWithoutAFixDoesNotCallTheServer() = runBlocking {
        val vm = model()
        act(vm) { checkin(lesson("geo")) }
        assertTrue(bodies.isEmpty())
        assertTrue(vm.state.value.error!!.contains("определите местоположение"))
    }
    @Test fun geoAndCodeUsesTheFixTakenBeforeTheCodeDialog() = runBlocking {
        val vm = model()
        act(vm) { holdFix(fix) }
        act(vm) { checkin(lesson("geo_code"), "4321") }
        val body = bodies.single()
        assertEquals("4321", body.getString("code")); assertEquals(55.0123, body.getDouble("lat"), 1e-9)
    }
    @Test fun heldFixExpiresAfterNinetySeconds() = runBlocking {
        val vm = model()
        val start = System.currentTimeMillis()
        act(vm) { holdFix(fix, start) }
        act(vm) { checkin(lesson("geo_code"), "4321", now = start + 91_000L) }
        assertTrue(bodies.isEmpty())
        assertNotNull(vm.state.value.error)
    }
    @Test fun heldFixIsForgottenWhenTheDialogIsClosed() = runBlocking {
        val vm = model()
        act(vm) { holdFix(fix) }
        act(vm) { requestCode(null) }
        act(vm) { checkin(lesson("geo_code"), "4321") }
        assertTrue(bodies.isEmpty())
    }
    @Test fun wrongCodeKeepsTheFixSoTheNextTryDoesNotNeedGpsAgain() = runBlocking {
        val vm = model()
        act(vm) { holdFix(fix) }
        failCheckin = "Код не подошёл. Осталось попыток: 4."
        act(vm) { checkin(lesson("geo_code"), "0000") }
        assertEquals("Код не подошёл. Осталось попыток: 4.", vm.state.value.error)
        failCheckin = null
        act(vm) { checkin(lesson("geo_code"), "1111") }
        assertEquals(2, bodies.size)
        assertEquals(55.0123, bodies.last().getDouble("lat"), 1e-9)
    }
    @Test fun usedFixIsNotReusedForTheNextCheckin() = runBlocking {
        val vm = model()
        act(vm) { holdFix(fix) }
        act(vm) { checkin(lesson("geo_code"), "1111") }
        act(vm) { checkin(lesson("geo_code"), "2222") }                        // точку уже потратили — нужна новая
        assertEquals(1, bodies.size)
    }
    @Test fun serverRefusalIsShownAsIsAndStatusStaysUnmarked() = runBlocking {
        val vm = model()
        failCheckin = "Вы примерно в 240 м от корпуса, а отметиться можно в радиусе 75 м."
        act(vm) { checkin(lesson("geo"), fix = fix) }
        assertTrue(vm.state.value.error!!.startsWith("Вы примерно в 240 м"))
        assertNull(vm.state.value.notice)
    }
}
