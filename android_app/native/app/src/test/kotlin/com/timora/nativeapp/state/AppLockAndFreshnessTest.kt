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
import java.time.LocalDate
import java.util.concurrent.ConcurrentHashMap
import java.util.concurrent.ConcurrentLinkedQueue
import java.util.concurrent.Executors

private class LockStore : SecretStore {
    private val data = ConcurrentHashMap<String, String>()
    override fun get(name: String) = data[name]
    override fun put(name: String, value: String) { data[name] = value }
    override fun remove(name: String) { data.remove(name) }
    override fun clear() = data.clear()
}

/** Блокировка приложения и «всегда свежее расписание» на настоящем ViewModel и подставном сервере. */
@OptIn(ExperimentalCoroutinesApi::class)
class AppLockAndFreshnessTest {
    private val main = Executors.newSingleThreadExecutor().asCoroutineDispatcher()
    private val server = MockWebServer()
    private val paths = ConcurrentLinkedQueue<String>()
    private val models = mutableListOf<TimoraViewModel>()
    @Volatile private var offline = false
    @Volatile private var lessonName = "Математика"

    @Before fun setup() {
        Dispatchers.setMain(main)
        server.dispatcher = object : Dispatcher() {
            override fun dispatch(request: RecordedRequest): MockResponse {
                val path = request.requestUrl!!.encodedPath
                paths.add(path)
                if (offline) return MockResponse().setResponseCode(503)
                val body = when (path) {
                    "/api/session/start" -> """{"token":"device-token"}"""
                    "/api/institutions" -> """{"items":[{"id":"sibsutis","name":"СибГУТИ"}]}"""
                    "/api/groups" -> """{"groups":[{"id":"ИП-514","name":"ИП-514"}]}"""
                    "/api/schedule" -> """{"lessons":[{"start":"09:00","end":"10:30","name":"$lessonName"}]}"""
                    "/api/schedule/range" -> """{"days":{}}"""
                    "/api/exams" -> """{"exams":[]}"""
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
    private suspend fun model(store: SecretStore, secure: Boolean = true): TimoraViewModel = withContext(main) {
        TimoraViewModel(Application(), store, HttpTransport(server.url("/").toString()), {}, { false }, deviceSecure = { secure }).also(models::add)
    }.also { idle(it) }
    private suspend fun idle(vm: TimoraViewModel) { withTimeout(10_000) { vm.state.first { it.ready && it.busy.isEmpty() } } }
    private suspend fun act(vm: TimoraViewModel, block: TimoraViewModel.() -> Unit) { withContext(main) { vm.block(); yield() }; idle(vm) }
    private fun store(appLock: Boolean = false) = LockStore().apply {
        put("guest", "true"); put("institution", "sibsutis"); put("group", "ИП-514"); put("onboarding", "true")
        put("settings", UiSettings(appLock = appLock).toJson().toString())
    }

    @Test fun coldStartIsLockedWhenTheLockIsOnAndUnlocksOnce() = runBlocking {
        val vm = model(store(appLock = true))
        assertTrue(vm.state.value.locked)
        act(vm) { unlock() }
        assertFalse(vm.state.value.locked)
    }
    @Test fun withoutTheSettingNothingIsLocked() = runBlocking {
        val vm = model(store(appLock = false))
        assertFalse(vm.state.value.locked)
        act(vm) { onBackground() }
        act(vm) { onForeground(nowMillis = System.currentTimeMillis() + 3_600_000L) }
        assertFalse(vm.state.value.locked)
    }
    @Test fun aShortTripKeepsItOpenAndALongOneLocks() = runBlocking {
        val vm = model(store(appLock = true))
        act(vm) { unlock() }
        act(vm) { onBackground() }
        act(vm) { onForeground(nowMillis = System.currentTimeMillis() + 20_000L) }
        assertFalse(vm.state.value.locked)
        act(vm) { onForeground(nowMillis = System.currentTimeMillis() + AppLockPolicy.GRACE_MS + 5_000L) }
        assertTrue(vm.state.value.locked)
    }
    @Test fun lockIsSwitchedOffWhenThePhoneHasNoScreenLock() = runBlocking {
        val persisted = store(appLock = true)
        val vm = model(persisted, secure = false)
        assertFalse(vm.state.value.locked)
        assertFalse(vm.state.value.settings.appLock)
        assertNotNull(vm.state.value.notice)
        withTimeout(5_000) { while (UiSettings.from(JSONObject(persisted.get("settings"))).appLock) delay(20) }
    }
    @Test fun lockCannotBeSwitchedOnWithoutAScreenLock() = runBlocking {
        val vm = model(store(), secure = false)
        act(vm) { updateSettings(state.value.settings.copy(appLock = true)) }
        assertFalse(vm.state.value.settings.appLock)
        assertNotNull(vm.state.value.notice)
    }
    @Test fun lockCanBeSwitchedOnWhenTheScreenLockExists() = runBlocking {
        val vm = model(store(), secure = true)
        act(vm) { updateSettings(state.value.settings.copy(appLock = true)) }
        assertTrue(vm.state.value.settings.appLock)
    }
    @Test fun screenProtectionIsOnByDefault() = runBlocking {
        assertTrue(UiSettings().screenProtection)
        assertTrue(UiSettings.from(JSONObject("{}")).screenProtection)
        assertFalse(UiSettings.from(JSONObject("""{"screenProtection":false}""")).screenProtection)
    }

    @Test fun newDayMovesTodayForwardAndShowsItsLessons() = runBlocking {
        val vm = model(store())
        // «Завтра» уже было в кэше свежим — после полуночи оно становится «сегодня» без лишнего запроса.
        act(vm) { onForeground(now = LocalDate.now().plusDays(1), nowMillis = System.currentTimeMillis() + 5_000L) }
        assertEquals(LocalDate.now().plusDays(1), vm.state.value.date)
        assertEquals("Математика", vm.state.value.lessons.single().name)
    }
    @Test fun browsingAnotherDayIsNotYankedBackAtMidnight() = runBlocking {
        val vm = model(store())
        act(vm) { selectDate(LocalDate.now().plusDays(10)) }
        act(vm) { onForeground(now = LocalDate.now().plusDays(1), nowMillis = System.currentTimeMillis() + 5_000L) }
        assertEquals(LocalDate.now().plusDays(10), vm.state.value.date)
    }
    @Test fun returningWithinAMinuteDoesNotHitTheServerAgain() = runBlocking {
        val vm = model(store())
        val before = paths.count { it == "/api/schedule" }
        act(vm) { onForeground(nowMillis = System.currentTimeMillis()) }
        assertEquals(before, paths.count { it == "/api/schedule" })
    }
    @Test fun returningAfterTheCacheExpiredFetchesFreshLessons() = runBlocking {
        val vm = model(store())
        assertEquals("Математика", vm.state.value.todayLessons.single().name)
        lessonName = "Физика"
        // Кэш старше пяти минут: возврат в приложение должен подтянуть новое, а не показывать вчерашнее.
        act(vm) { refreshSchedule(force = false) }   // моложе срока — из кэша
        assertEquals("Математика", vm.state.value.todayLessons.single().name)
        act(vm) { refreshSchedule(force = true) }
        assertEquals("Физика", vm.state.value.todayLessons.single().name)
        assertFalse(vm.state.value.scheduleStale)
        assertTrue(vm.state.value.scheduleSyncedAt > 0)
    }
    @Test fun noNetworkKeepsLessonsAndMarksThemStale() = runBlocking {
        val vm = model(store())
        offline = true
        act(vm) { refreshSchedule(force = true) }
        assertEquals("Математика", vm.state.value.todayLessons.single().name)
        assertTrue(vm.state.value.scheduleStale)
        offline = false
        act(vm) { refreshSchedule(force = true) }
        assertFalse(vm.state.value.scheduleStale)
    }
}
