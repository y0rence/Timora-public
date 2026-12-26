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

private class ConsentStore : SecretStore {
    val data = ConcurrentHashMap<String, String>()
    override fun get(name: String) = data[name]
    override fun put(name: String, value: String) { data[name] = value }
    override fun remove(name: String) { data.remove(name) }
    override fun clear() = data.clear()
}

/** Согласия на документы: один раз на аккаунт, а не на устройство. */
@OptIn(ExperimentalCoroutinesApi::class)
class ConsentFlowTest {
    private val main = Executors.newSingleThreadExecutor().asCoroutineDispatcher()
    private val server = MockWebServer()
    private val consentBodies = ConcurrentLinkedQueue<JSONObject>()
    private val models = mutableListOf<TimoraViewModel>()
    /** Принял ли аккаунт документы на сервере — сервер возвращает это в профиле при любом входе. */
    @Volatile private var serverHasConsent = false
    @Volatile private var failConsent = false

    private fun profile() = JSONObject("""{"id":"p1","firstName":"Иван","lastName":"Иванов","email":"","group":"","eiosLogin":"ivanov",
        "institution":"","settings":{},"avatar":{"version":0,"source":""}}""").apply {
        if (serverHasConsent) put("consent", JSONObject("""{"version":"2026-10-13","at":1.0,"documents":["terms","privacy","personal-data"]}"""))
    }

    @Before fun setup() {
        Dispatchers.setMain(main)
        server.dispatcher = object : Dispatcher() {
            override fun dispatch(request: RecordedRequest): MockResponse {
                val path = request.requestUrl!!.encodedPath
                val body = when (path) {
                    "/api/session/start" -> """{"token":"device-token"}"""
                    "/api/institutions" -> """{"items":[{"id":"sibsutis","name":"СибГУТИ"}]}"""
                    "/api/groups" -> """{"groups":[{"id":"ИП-514","name":"ИП-514"}]}"""
                    "/api/schedule" -> """{"lessons":[]}"""
                    "/api/schedule/range" -> """{"days":{}}"""
                    "/api/exams" -> """{"exams":[]}"""
                    "/api/auth/check" -> """{"ok":true}"""
                    "/api/account/me" -> profile().toString()
                    "/api/account/sync" -> profile().toString()
                    "/api/account/consent" -> {
                        consentBodies.add(JSONObject(request.body.readUtf8()))
                        if (failConsent) return MockResponse().setResponseCode(503)
                        serverHasConsent = true
                        """{"consent":{"version":"2026-10-13","at":1.0,"documents":["terms","privacy","personal-data"]}}"""
                    }
                    "/api/eios/deadlines" -> """{"items":[]}"""
                    "/api/session/revoke" -> """{"ok":true}"""
                    "/api/account/forget" -> """{"ok":true,"deleted":1}"""
                    else -> if (path.startsWith("/api/app/")) "{}" else return MockResponse().setResponseCode(500).setBody("Unexpected endpoint")
                }
                return MockResponse().setHeader("Content-Type", "application/json").setBody(body)
            }
        }
    }
    @After fun cleanup() {
        runBlocking { withContext(main) { models.forEach { it.viewModelScope.cancel() } } }
        server.shutdown(); Dispatchers.resetMain(); main.close()
    }
    private suspend fun model(store: SecretStore = ConsentStore()): TimoraViewModel = withContext(main) {
        store.put("institution", "sibsutis"); store.put("onboarding", "true")
        TimoraViewModel(Application(), store, HttpTransport(server.url("/").toString()), {}, { false }).also(models::add)
    }.also { idle(it) }
    private suspend fun idle(vm: TimoraViewModel) { withTimeout(10_000) { vm.state.first { it.ready && it.busy.isEmpty() } } }
    private suspend fun act(vm: TimoraViewModel, block: TimoraViewModel.() -> Unit) { withContext(main) { vm.block(); yield() }; idle(vm) }
    private suspend fun signIn(vm: TimoraViewModel) { act(vm) { enterSignIn() }; act(vm) { signInEios("ivanov", "secret-test-password") } }

    @Test fun firstSignInToANewAccountAsksForTheDocuments() = runBlocking {
        val vm = model(); signIn(vm)
        assertTrue(vm.state.value.authenticated)
        assertTrue(vm.state.value.consentRequired)
        assertTrue(consentBodies.isEmpty())                                        // пока человек не принял — на сервер ничего не уходит
    }
    @Test fun acceptingSendsAllDocumentsAndVersionAndClosesTheScreen() = runBlocking {
        val vm = model(); signIn(vm)
        act(vm) { acceptConsent() }
        val body = consentBodies.single()
        assertEquals(ConsentPolicy.VERSION, body.getString("version"))
        assertEquals(ConsentPolicy.DOCUMENTS, (0 until body.getJSONArray("documents").length()).map { body.getJSONArray("documents").getString(it) })
        assertFalse(vm.state.value.consentRequired)
    }
    @Test fun failedAcceptanceKeepsTheScreenOpenSoItCanBeRetried() = runBlocking {
        val vm = model(); signIn(vm)
        failConsent = true
        act(vm) { acceptConsent() }
        assertTrue(vm.state.value.consentRequired); assertNotNull(vm.state.value.error)
        failConsent = false
        act(vm) { acceptConsent() }
        assertFalse(vm.state.value.consentRequired)
    }
    @Test fun anAccountThatAlreadyHasConsentIsNotAsked() = runBlocking {
        serverHasConsent = true
        val vm = model(); signIn(vm)
        assertTrue(vm.state.value.authenticated)
        assertFalse(vm.state.value.consentRequired)
        assertTrue(consentBodies.isEmpty())
    }
    @Test fun signingOutOfEverythingAndBackIntoTheSameAccountDoesNotAskAgain() = runBlocking {
        val store = ConsentStore()
        val vm = model(store); signIn(vm)
        act(vm) { acceptConsent() }
        act(vm) { signOut() }                                                       // выход стирает всё на телефоне, в том числе локальную отметку
        assertFalse(vm.state.value.authenticated)
        assertNull(store.get("consent.account"))
        signIn(vm)                                                                  // заходит в тот же аккаунт — сервер вернул согласие
        assertTrue(vm.state.value.authenticated)
        assertFalse(vm.state.value.consentRequired)
        assertEquals(1, consentBodies.size)                                         // принимали один раз за всё время
    }
    @Test fun aNewPhoneSigningIntoAnOldAccountIsNotAsked() = runBlocking {
        serverHasConsent = true                                                     // аккаунт принял документы раньше, на другом телефоне
        val vm = model(ConsentStore()); signIn(vm)
        assertFalse(vm.state.value.consentRequired)
    }
    @Test fun decliningSignsOutAndLeavesTheServerDataAlone() = runBlocking {
        val vm = model(); signIn(vm)
        act(vm) { declineConsent() }
        assertFalse(vm.state.value.authenticated)
        assertFalse(vm.state.value.consentRequired)
        assertTrue(consentBodies.isEmpty())
    }
    @Test fun localAcceptanceWithoutServerRecordIsQuietlyUploaded() = runBlocking {
        val store = ConsentStore().apply { put("consent.account", "p1") }
        val vm = model(store); signIn(vm)
        assertFalse(vm.state.value.consentRequired)
        withTimeout(5_000) { while (consentBodies.isEmpty()) delay(20) }
        assertEquals(ConsentPolicy.VERSION, consentBodies.first().getString("version"))
    }
    @Test fun guestsAreNeverAskedBecauseNothingPersonalIsCollected() = runBlocking {
        val vm = model()
        act(vm) { continueAsGuest() }
        assertTrue(vm.state.value.guest); assertFalse(vm.state.value.consentRequired)
    }
}
