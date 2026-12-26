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
import okhttp3.mockwebserver.SocketPolicy
import org.json.JSONObject
import org.junit.After
import org.junit.Assert.*
import org.junit.Before
import org.junit.Test
import java.util.concurrent.ConcurrentHashMap
import java.util.concurrent.ConcurrentLinkedQueue
import java.util.concurrent.Executors
import java.time.LocalDate

private class GuestStore : SecretStore {
    private val data = ConcurrentHashMap<String, String>()
    override fun get(name: String) = data[name]
    override fun put(name: String, value: String) { data[name] = value }
    override fun remove(name: String) { data.remove(name) }
    override fun clear() = data.clear()
}

/** Real ViewModel + mocked HTTP; entering guest mode never fabricates account proof. */
@OptIn(ExperimentalCoroutinesApi::class)
class GuestModeTest {
    private val main = Executors.newSingleThreadExecutor().asCoroutineDispatcher()
    private val server = MockWebServer()
    private val paths = ConcurrentLinkedQueue<String>()
    private val ranges = ConcurrentLinkedQueue<JSONObject>()
    private val models = mutableListOf<TimoraViewModel>()
    @Volatile private var confirmSocial = false
    @Volatile private var offline = false
    @Volatile private var holdSibsutisRange = false

    @Before fun setup() {
        Dispatchers.setMain(main)
        server.dispatcher = object : Dispatcher() {
            override fun dispatch(request: RecordedRequest): MockResponse {
                val path = request.requestUrl!!.encodedPath
                paths.add(path)
                if (offline) return MockResponse().setResponseCode(503)
                val body = when (path) {
                    "/api/session/start" -> """{"token":"guest-device-token"}"""
                    "/api/institutions" -> """{"items":[{"id":"sibsutis","name":"СибГУТИ"},{"id":"nstu","name":"НГТУ"}]}"""
                    "/api/groups" -> """{"groups":[{"id":"ИП-514","name":"ИП-514"},{"id":"ПМ-51","name":"ПМ-51"}]}"""
                    "/api/schedule" -> """{"lessons":[{"start":"09:00","end":"10:30","name":"Математика"}]}"""
                    "/api/schedule/range" -> {
                        val range = JSONObject(request.body.readUtf8()); ranges.add(range)
                        if (holdSibsutisRange && range.optString("institution") == "sibsutis") return MockResponse().setSocketPolicy(SocketPolicy.NO_RESPONSE)
                        """{"days":{}}"""
                    }
                    "/api/exams" -> """{"exams":[]}"""
                    "/api/ai/capabilities" -> """{"enabled":false}"""
                    "/api/vk/link" -> """{"code":"test-code","deepLink":"https://vk.com/test"}"""
                    "/api/vk/status" -> """{"linked":$confirmSocial,"subscribed":false,"name":"Тестовый Студент"}"""
                    "/api/account/me" -> if (confirmSocial) """{"id":"verified-id","firstName":"Тестовый","lastName":"Студент","vkId":123}""" else return MockResponse().setResponseCode(404)
                    "/api/auth/check" -> return MockResponse().setResponseCode(401)
                    "/api/account/forget" -> """{"ok":true,"deleted":0}"""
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
    private suspend fun model(store: SecretStore): TimoraViewModel = withContext(main) {
        TimoraViewModel(Application(), store, HttpTransport(server.url("/").toString()), {}, { false }).also(models::add)
    }.also { idle(it) }
    private suspend fun idle(vm: TimoraViewModel) {
        withTimeout(10_000) { vm.state.first { it.ready && it.busy.isEmpty() } }
    }
    private suspend fun act(vm: TimoraViewModel, block: TimoraViewModel.() -> Unit) {
        withContext(main) { vm.block(); yield() }; idle(vm)
    }
    private fun guestStore() = GuestStore().apply {
        put("guest", "true"); put("institution", "sibsutis"); put("group", "ИП-514"); put("onboarding", "true")
    }

    @Test fun guestChoiceSurvivesViewModelRecreationWithoutAnAccount() = runBlocking {
        val store = GuestStore(); val first = model(store)
        act(first) { continueAsGuest() }
        act(first) { selectGroup("ИП-514") }
        act(first) { completeOnboarding() }
        withContext(main) { first.viewModelScope.cancel() }
        val restored = model(store)
        assertTrue(restored.state.value.guest)
        assertFalse(restored.state.value.authenticated)
        assertEquals("ИП-514", restored.state.value.group)
        assertTrue(restored.state.value.onboardingComplete)
        assertNull(store.get("account"))
        assertTrue(paths.none { it.startsWith("/api/account/") })
    }
    @Test fun guestCanChangeUniversityAndGroupWithoutProfileSync() = runBlocking {
        val store = guestStore(); val vm = model(store)
        act(vm) { selectInstitution("nstu") }
        assertEquals("", vm.state.value.group)
        act(vm) { selectGroup("ПМ-51") }
        assertEquals("nstu", store.get("institution")); assertEquals("ПМ-51", store.get("group"))
        assertEquals("Математика", vm.state.value.lessons.single().name)
        assertNull(vm.state.value.account)
        assertTrue(paths.none { it.startsWith("/api/account/") })
    }
    @Test fun switchingUniversityReleasesPendingPreloadAndUsesNewGroupRange() = runBlocking {
        holdSibsutisRange = true
        val store = guestStore()
        val vm = withContext(main) {
            TimoraViewModel(Application(), store, HttpTransport(server.url("/").toString()), {}, { false }).also(models::add)
        }
        withTimeout(5_000) { while (ranges.isEmpty()) delay(10) }
        // Warm-up starts after visible today/tomorrow have already reached the screen.
        assertEquals("Математика", vm.state.value.todayLessons.single().name)
        assertTrue(vm.state.value.isBusy("prefetch"))
        withTimeout(3_000) { act(vm) { selectInstitution("nstu") } }
        act(vm) { selectGroup("ПМ-51") }
        assertEquals("nstu", vm.state.value.institution)
        assertEquals("ПМ-51", vm.state.value.group)
        assertEquals(listOf("sibsutis", "nstu"), ranges.map { it.getString("institution") })
        assertEquals("ПМ-51", ranges.last().getString("group"))
        assertFalse(vm.state.value.isBusy("prefetch"))
        assertNull(store.get(ScheduleKey("sibsutis", "ИП-514", LocalDate.now().plusDays(4)).storageKey))
        assertNull(vm.state.value.error)
    }
    @Test fun requestingAndCancellingSignInKeepsTheGuestSchedule() = runBlocking {
        val store = guestStore(); val vm = model(store)
        act(vm) { enterSignIn() }
        assertTrue(vm.state.value.signInRequested); assertTrue(vm.state.value.guest)
        assertEquals("ИП-514", vm.state.value.group)
        act(vm) { returnToGuest() }
        assertFalse(vm.state.value.signInRequested); assertTrue(vm.state.value.guest)
        assertEquals("Математика", vm.state.value.todayLessons.single().name)
        withContext(main) { vm.viewModelScope.cancel() }
        assertFalse(model(store).state.value.signInRequested)
    }
    @Test fun offlineGuestRestartRestoresHomeAndScheduleFromTheSameGroupCache() = runBlocking {
        val store = guestStore(); val initial = model(store)
        assertEquals("Математика", initial.state.value.todayLessons.single().name)
        withContext(main) { initial.viewModelScope.cancel() }
        offline = true
        val restored = model(store)
        assertTrue(restored.state.value.guest); assertNull(restored.state.value.account)
        assertEquals("ИП-514", restored.state.value.group)
        assertEquals("Математика", restored.state.value.lessons.single().name)
        assertEquals("Математика", restored.state.value.todayLessons.single().name)
        assertEquals("Математика", restored.state.value.tomorrowLessons.single().name)
        // Сети нет: сохранённое расписание показано без ошибки-тоста, но честно помечено как устаревшее.
        assertTrue(restored.state.value.scheduleStale)
        assertNotNull(com.timora.nativeapp.data.FreshnessLabel.text(restored.state.value.scheduleSyncedAt, true))
    }
    @Test fun guestPersonalActionsDoNotReachPrivateEndpoints() = runBlocking {
        val vm = model(guestStore())
        val before = paths.size
        act(vm) { loadGrades() }
        act(vm) { addPrivateSheet("Test Student", "https://docs.google.com/spreadsheets/d/1AbCdEfGhIjKlMn/edit") }
        act(vm) { refreshAccount() }
        act(vm) { saveProfile("Test", "Student") }
        act(vm) { unlinkSocial(AuthProvider.TELEGRAM) }
        act(vm) { unlinkEios() }
        act(vm) { loadCertificates() }
        act(vm) { orderCertificate("test") }
        act(vm) { signOut() }
        assertEquals(before, paths.size)
        assertNull(vm.state.value.account); assertTrue(vm.state.value.guest)
        assertTrue(vm.state.value.signInRequested)
    }
    /** Гость тоже может стереть свои данные (как в iOS 6.4): сервер — по устройству, телефон — целиком. */
    @Test fun guestDeletionWipesDeviceDataOnServerAndPhone() = runBlocking {
        val store = guestStore(); val vm = model(store)
        val before = paths.size
        act(vm) { deleteAccount() }
        assertEquals(listOf("/api/account/forget"), paths.drop(before))
        assertNull(store.get("group")); assertNull(store.get("guest"))
        assertFalse(vm.state.value.guest); assertNull(vm.state.value.account)
    }
    @Test fun failedRealSignInLeavesGuestAndSelectionIntact() = runBlocking {
        val store = guestStore(); val vm = model(store)
        act(vm) { enterSignIn(); signInEios("test-student", "invalid-test-password") }
        assertTrue(vm.state.value.guest); assertNull(vm.state.value.account)
        assertEquals("ИП-514", vm.state.value.group)
        assertNull(store.get("account")); assertNotNull(vm.state.value.error)
    }
    @Test fun verifiedSocialSignInPreservesGuestSelectionAndBecomesAccount() = runBlocking {
        val store = guestStore(); val vm = model(store)
        act(vm) { enterSignIn(); startSocial(AuthProvider.VK) }
        act(vm) { checkSocial() }
        assertNull(vm.state.value.account)
        confirmSocial = true
        act(vm) { checkSocial() }
        assertFalse(vm.state.value.guest); assertFalse(vm.state.value.signInRequested)
        assertEquals(AuthProvider.VK, vm.state.value.account?.provider)
        assertEquals("ИП-514", vm.state.value.group)
        assertEquals("sibsutis", vm.state.value.institution)
        assertNotNull(store.get("account")); assertNull(store.get("guest"))
        assertEquals("Тестовый", JSONObject(store.get("account")!!).getString("firstName"))
    }
}
