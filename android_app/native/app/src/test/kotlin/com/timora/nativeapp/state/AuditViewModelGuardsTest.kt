package com.timora.nativeapp.state

import android.app.Application
import androidx.lifecycle.viewModelScope
import com.timora.nativeapp.data.Account
import com.timora.nativeapp.data.AuthProvider
import com.timora.nativeapp.data.HttpTransport
import com.timora.nativeapp.data.Retake
import com.timora.nativeapp.data.SecretStore
import kotlinx.coroutines.Dispatchers
import kotlinx.coroutines.ExperimentalCoroutinesApi
import kotlinx.coroutines.asCoroutineDispatcher
import kotlinx.coroutines.cancel
import kotlinx.coroutines.flow.first
import kotlinx.coroutines.runBlocking
import kotlinx.coroutines.test.resetMain
import kotlinx.coroutines.test.setMain
import kotlinx.coroutines.withContext
import kotlinx.coroutines.withTimeout
import kotlinx.coroutines.yield
import okhttp3.mockwebserver.Dispatcher
import okhttp3.mockwebserver.MockResponse
import okhttp3.mockwebserver.MockWebServer
import okhttp3.mockwebserver.RecordedRequest
import org.json.JSONObject
import org.junit.After
import org.junit.Assert.assertEquals
import org.junit.Assert.assertFalse
import org.junit.Assert.assertTrue
import org.junit.Before
import org.junit.Test
import java.util.concurrent.ConcurrentHashMap
import java.util.concurrent.Executors
import java.util.concurrent.atomic.AtomicInteger

private class GuardStore : SecretStore {
    private val data = ConcurrentHashMap<String, String>()
    override fun get(name: String) = data[name]
    override fun put(name: String, value: String) { data[name] = value }
    override fun remove(name: String) { data.remove(name) }
    override fun clear() = data.clear()
}

/**
 * Аудит AND-2 и ревью AND-A (ViewModel): что остаётся от прежнего аккаунта после выхода и что делает поздний ответ
 * сервера. Настоящий ViewModel + фиктивный сервер, как GuestModeTest и ConsentFlowTest.
 */
@OptIn(ExperimentalCoroutinesApi::class)
class AuditViewModelGuardsTest {
    private val main = Executors.newSingleThreadExecutor().asCoroutineDispatcher()
    private val server = MockWebServer()
    private val models = mutableListOf<TimoraViewModel>()
    /** Что сервер отвечает на подписки колокольчиков пересдач (per-account). */
    @Volatile private var subscriptions = """{"keys":[]}"""
    private val subscriptionRequests = AtomicInteger()

    @Before fun setup() {
        Dispatchers.setMain(main)
        server.dispatcher = object : Dispatcher() {
            override fun dispatch(request: RecordedRequest): MockResponse {
                val path = request.requestUrl!!.encodedPath
                val body = when (path) {
                    "/api/session/start" -> """{"token":"device-token"}"""
                    "/api/session/revoke" -> """{"ok":true}"""
                    "/api/institutions" -> """{"items":[{"id":"sibsutis","name":"СибГУТИ"}]}"""
                    "/api/groups" -> """{"groups":[{"id":"ИП-514","name":"ИП-514"}]}"""
                    "/api/schedule" -> """{"lessons":[]}"""
                    "/api/schedule/range" -> """{"days":{}}"""
                    "/api/exams" -> """{"exams":[]}"""
                    "/api/eios/deadlines" -> """{"items":[]}"""
                    "/api/auth/check" -> """{"ok":true}"""
                    "/api/account/me", "/api/account/sync" -> PROFILE
                    "/api/app/retakes/subscriptions" -> { subscriptionRequests.incrementAndGet(); subscriptions }
                    else -> if (path.startsWith("/api/app/")) "{}" else return MockResponse().setResponseCode(500).setBody("Unexpected endpoint")
                }
                return MockResponse().setHeader("Content-Type", "application/json").setBody(body)
            }
        }
        server.start()
    }

    @After fun cleanup() {
        runBlocking { withContext(main) { models.forEach { it.viewModelScope.cancel() } } }
        server.shutdown(); Dispatchers.resetMain(); main.close()
    }

    private suspend fun model(store: SecretStore): TimoraViewModel = withContext(main) {
        TimoraViewModel(Application(), store, HttpTransport(server.url("/").toString()), {}, { false }).also(models::add)
    }.also { idle(it) }
    private suspend fun idle(vm: TimoraViewModel) { withTimeout(10_000) { vm.state.first { it.ready && it.busy.isEmpty() } } }
    private suspend fun act(vm: TimoraViewModel, block: TimoraViewModel.() -> Unit) { withContext(main) { vm.block(); yield() }; idle(vm) }

    /** Хранилище вошедшего студента группы «ИП-514»: аккаунт, сессия устройства и выбранная группа. */
    private fun signedIn(group: String) = GuardStore().apply {
        put("account", Account(firstName = "Иван", lastName = "Иванов", provider = AuthProvider.EIOS).toJson().toString())
        put("device.id", "test-device"); put("device.token", "test-token")
        put("institution", "sibsutis"); put("group", group); put("onboarding", "true")
    }

    private fun retake(key: String) = Retake("Математика", "Доцент Петров", "2027-01-12", "", "Кафедра высшей математики",
        "Осенний семестр", key = key, day = "2027-01-12", time = "10:00")

    // AND-2-04: clearLocalAccount сбрасывал друзьями (friends.reset) и историю Mind, но не колокольчики пересдач:
    // следующий студент той же группы видел чужие включённые колокольчики, а load() по той же группе не перечитывал
    // подписки с сервера — и первое нажатие отправляло инверсию чужого состояния.
    @Test fun signOutForgetsRetakeBellsOfThePreviousAccount() = runBlocking {
        val vm = model(signedIn("ИП-514"))
        subscriptions = """{"keys":["k1"]}"""
        withContext(main) { vm.retakeBells.load("ИП-514") }
        assertTrue(vm.retakeBells.isOn(retake("k1")))
        act(vm) { signOut() }
        assertFalse(vm.state.value.authenticated)
        assertFalse("колокольчики прежнего аккаунта остались после выхода", vm.retakeBells.isOn(retake("k1")))
        assertEquals(emptySet<String>(), vm.retakeBells.keys)
    }

    @Test fun nextAccountOfTheSameGroupReadsItsOwnSubscriptions() = runBlocking {
        val vm = model(signedIn("ИП-514"))
        subscriptions = """{"keys":["k1"]}"""
        withContext(main) { vm.retakeBells.load("ИП-514") }
        withContext(main) { vm.retakeBells.reset() } // вышли из аккаунта
        subscriptionRequests.set(0)
        subscriptions = """{"keys":[]}""" // у нового студента той же группы колокольчики не включены
        withContext(main) { vm.retakeBells.load("ИП-514") }
        assertEquals("после выхода подписки той же группы перечитываются с сервера", 1, subscriptionRequests.get())
        assertFalse(vm.retakeBells.isOn(retake("k1")))
    }

    companion object {
        private val PROFILE = JSONObject("""{"id":"p1","firstName":"Иван","lastName":"Иванов","email":"","group":"","eiosLogin":"ivanov",
            "institution":"","settings":{},"avatar":{"version":0,"source":""}}""").toString()
    }
}
