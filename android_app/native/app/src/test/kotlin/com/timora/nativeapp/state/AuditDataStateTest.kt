package com.timora.nativeapp.state

import android.app.Application
import androidx.lifecycle.viewModelScope
import com.timora.nativeapp.data.*
import com.timora.nativeapp.reminders.ScheduleWatch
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
import java.security.GeneralSecurityException
import java.time.LocalDate
import java.time.format.DateTimeFormatter
import java.util.Base64
import java.util.concurrent.ConcurrentHashMap
import java.util.concurrent.ConcurrentLinkedQueue
import java.util.concurrent.CountDownLatch
import java.util.concurrent.Executors
import java.util.concurrent.TimeUnit
import java.util.concurrent.atomic.AtomicInteger

private class MemoryStore : SecretStore {
    private val values = ConcurrentHashMap<String, String>()
    override fun get(name: String) = values[name]
    override fun put(name: String, value: String) { values[name] = value }
    override fun remove(name: String) { values.remove(name) }
    override fun clear() = values.clear()
}

/** Чтение «sync.at» встаёт на паузу, пока тест не разрешит: гонка «push настроек ↔ выход» становится детерминированной. */
private class GatedStore : SecretStore {
    private val values = ConcurrentHashMap<String, String>()
    @Volatile private var syncAtGate: CountDownLatch? = null
    override fun get(name: String): String? {
        syncAtGate?.takeIf { name == "sync.at" }?.await(15, TimeUnit.SECONDS)
        return values[name]
    }
    override fun put(name: String, value: String) { values[name] = value }
    override fun remove(name: String) { values.remove(name) }
    override fun clear() = values.clear()
    fun armSyncGate() { syncAtGate = CountDownLatch(1) }
    fun releaseSyncGate() { syncAtGate?.countDown() }
}

/** Хранилище, записывающее, из какой ветки выполняется put (AND-1-06). */
private class ThreadRecordingStore : SecretStore {
    private val values = ConcurrentHashMap<String, String>()
    val putThreads = ConcurrentLinkedQueue<String>()
    override fun get(name: String) = values[name]
    override fun put(name: String, value: String) { putThreads.add(Thread.currentThread().name); values[name] = value }
    override fun remove(name: String) { values.remove(name) }
    override fun clear() = values.clear()
}

/** Сырое хранилище под [EncryptedPrefsStore] (AND-1-02). */
private class MapBacking : KeyValueBacking {
    private val values = ConcurrentHashMap<String, String>()
    override fun all(): Map<String, String> = values.toMap()
    override fun get(key: String) = values[key]
    override fun put(key: String, value: String) { values[key] = value }
    override fun remove(key: String) { values.remove(key) }
    override fun clear() = values.clear()
    override fun replace(add: Map<String, String>, remove: Collection<String>) { remove.forEach(values::remove); values.putAll(add) }
}

/** Фейковый шифр в духе KeystoreCipher: «сбой ключа» только у одной записи (AND-1-02). */
private class SealedNameCipher(private val brokenFor: String) : ValueCipher {
    override fun seal(name: String, plain: String) = Base64.getEncoder().encodeToString((name + "|" + plain).toByteArray(Charsets.UTF_8))
    override fun open(name: String, sealed: String): String {
        if (name == brokenFor) throw GeneralSecurityException("Сбой ключа шифрования записи «$name»")
        val raw = String(Base64.getDecoder().decode(sealed), Charsets.UTF_8)
        val split = raw.indexOf('|')
        require(split > 0) { "Повреждено защищённое хранилище" }
        require(raw.substring(0, split) == name) { "Запись расшифрована под чужим именем" }
        return raw.substring(split + 1)
    }
}

/** Кластер AND-A «Android: данные и состояние»: каждый тест — подтверждение дефекта из аудита (AND-1-01…AND-1-07). */
@OptIn(ExperimentalCoroutinesApi::class)
class AuditDataStateTest {
    private val main = Executors.newSingleThreadExecutor().asCoroutineDispatcher()
    private val server = MockWebServer()
    private val models = mutableListOf<TimoraViewModel>()
    private val deadlineBodies = ConcurrentLinkedQueue<JSONObject>()
    private val markBodies = ConcurrentLinkedQueue<JSONObject>()
    private val journalAnswers = ConcurrentLinkedQueue<String>()
    private val markGate = CountDownLatch(1)
    private val scheduleCalls = ConcurrentHashMap<String, AtomicInteger>()
    /** День, на котором вторая загрузка группы ИП-514 приносит «замену» (AND-1-05). */
    @Volatile private var changedDayIso = ""
    @Volatile private var profileJson = """{"id":"p1","firstName":"Тест","lastName":"Студент","email":"","group":"","institution":"","settings":{}}"""
    private val deadlinesAnswer = """{"items":[{"id":"t1","kind":"assign","title":"Лабораторная работа 1","course":"Физика","due":4102444800}]}"""

    private fun jsonReply(payload: String) = MockResponse().setHeader("Content-Type", "application/json").setBody(payload)

    /** Ответ /api/schedule: у ИП-514 на «дне замены» вторая загрузка приносит дополнительную пару (AND-1-05). */
    private fun scheduleAnswer(request: RecordedRequest): String {
        val body = JSONObject(request.body.readUtf8())
        val group = body.optString("group"); val date = body.optString("date")
        val count = scheduleCalls.computeIfAbsent("$group|$date") { AtomicInteger() }.incrementAndGet()
        val base = """{"lessons":[{"start":"09:50","end":"11:25","name":"Физика","type":"Лекция","room":"301","teachers":["Иванов И.И."]}]}"""
        val extended = """{"lessons":[{"start":"09:50","end":"11:25","name":"Физика","type":"Лекция","room":"301","teachers":["Иванов И.И."]},
            {"start":"13:00","end":"14:30","name":"Физкультура","type":"Практика","room":"зал 1"}]}"""
        return if (group == "ИП-514" && date == changedDayIso && count >= 2) extended else base
    }

    private fun subjectJournal(subjectId: Int, discipline: String) = """{"subject":{"id":$subjectId,"discipline":"$discipline",
        "type":"Лекция","subgroup":"","tracked":true,"mode":"starosta","held":1,"total":10},"scheme":"plus_minus",
        "columns":[{"date":"2026-12-18","start":"09:50"}],"students":[{"id":1,"fullName":"Студент Один","subgroup":"",
        "marks":[""],"via":[""]}],"upcoming":0}"""

    @Before fun setup() {
        Dispatchers.setMain(main)
        server.dispatcher = object : Dispatcher() {
            override fun dispatch(request: RecordedRequest): MockResponse {
                val path = request.requestUrl!!.encodedPath
                when (path) {
                    "/api/session/start" -> return jsonReply("""{"token":"device-token"}""")
                    "/api/institutions" -> return jsonReply("""{"items":[{"id":"sibsutis","name":"СибГУТИ","features":["schedule"]}]}""")
                    "/api/groups" -> return jsonReply("""{"groups":[{"id":"ИП-514","name":"ИП-514"},{"id":"ИП-515","name":"ИП-515"}]}""")
                    "/api/status" -> return jsonReply("""{"endpoints":[],"maintenance":null}""")
                    "/api/ads" -> return jsonReply("""{"adsOff":false,"banners":[]}""")
                    "/api/account/me" -> return jsonReply(profileJson)
                    "/api/eios/deadlines" -> { deadlineBodies.add(JSONObject(request.body.readUtf8())); return jsonReply(deadlinesAnswer) }
                    "/api/app/att/journal" -> return jsonReply(journalAnswers.poll() ?: "{}")
                    "/api/app/att/mark" -> {
                        markBodies.add(JSONObject(request.body.readUtf8()))
                        markGate.await(15, TimeUnit.SECONDS)                          // ответ держим до сигнала теста
                        return jsonReply("""{"percent":80}""")
                    }
                    "/api/app/sync/settings" -> return jsonReply("{}")
                    "/api/schedule" -> return jsonReply(scheduleAnswer(request))
                    "/api/schedule/range" -> return jsonReply("""{"days":{}}""")
                    "/api/exams" -> return jsonReply("""{"exams":[]}""")
                    else -> if (path.startsWith("/api/app/")) return jsonReply("{}")
                }
                return MockResponse().setResponseCode(500).setBody("Unexpected endpoint: $path")
            }
        }
    }

    @After fun cleanup() {
        markGate.countDown()
        runBlocking { withContext(main) { models.forEach { it.viewModelScope.cancel() } } }
        server.shutdown(); Dispatchers.resetMain(); main.close()
    }

    private fun guestStore(group: String = "ИП-514") = MemoryStore().apply {
        put("guest", "true"); put("institution", "sibsutis"); put("onboarding", "true")
        if (group.isNotBlank()) put("group", group)
    }

    private suspend fun model(store: SecretStore): TimoraViewModel = withContext(main) {
        TimoraViewModel(Application(), store, HttpTransport(server.url("/").toString()), {}, { false }).also(models::add)
    }.also { idle(it) }
    private suspend fun idle(vm: TimoraViewModel) { withTimeout(10_000) { vm.state.first { it.ready && it.busy.isEmpty() } } }
    private suspend fun act(vm: TimoraViewModel, block: TimoraViewModel.() -> Unit) { withContext(main) { vm.block(); yield() }; idle(vm) }

    /** AND-1-01: «Пароль ЭИОС на сервере» — дедлайны запрашиваются с пустым локальным паролем, как оценки и справки. */
    @Test fun deadlinesAreRequestedWhenOnlyTheServerHoldsTheEiosPassword() = runBlocking {
        profileJson = """{"id":"p1","firstName":"Тест","lastName":"Студент","eiosLogin":"ivanov","hasEiosPassword":true,
            "institution":"sibsutis","settings":{}}"""
        val store = MemoryStore().apply {
            put("account", """{"id":"p1","firstName":"Тест","lastName":"Студент"}""")
            put("institution", "sibsutis"); put("group", "ИП-514"); put("onboarding", "true")
            put("eios.login", "ivanov"); put("eios.institution", "sibsutis"); put("eios.password.saved", "true")
        }
        val vm = model(store)
        act(vm) { loadCourseTasks() }
        val request = withTimeoutOrNull(6_000) { while (deadlineBodies.isEmpty()) delay(20); deadlineBodies.poll() }
        assertNotNull("AND-1-01: /api/eios/deadlines не вызван, хотя пароль сохранён на сервере", request)
        assertEquals("ivanov", request!!.getString("login"))
        assertEquals("", request.getString("password"))
        withTimeout(6_000) { vm.state.first { it.courseTasks.isNotEmpty() } }
        assertEquals("Лабораторная работа 1", vm.state.value.courseTasks.single().title)
    }

    /** AND-1-02: одна нечитаемая запись хранилища не должна оставлять приложение навсегда на «loading». */
    @Test fun oneUnreadableRecordCostsOnlyItsOwnField() = runBlocking {
        val store = EncryptedPrefsStore(MapBacking(), SealedNameCipher(brokenFor = "settings"))
        store.put("institution", "sibsutis"); store.put("group", "ИП-514"); store.put("onboarding", "true")
        store.put("settings", UiSettings(highlightChanges = false).toJson().toString())
        val vm = withContext(main) {
            TimoraViewModel(Application(), store, HttpTransport(server.url("/").toString()), {}, { false }).also(models::add)
        }
        val becameReady = withTimeoutOrNull(10_000) { vm.state.first { it.ready && it.busy.isEmpty() }; true } ?: false
        assertTrue("AND-1-02: bootstrap не завершился — одна сбойная запись делает запуск невозможным", becameReady)
        assertEquals("sibsutis", vm.state.value.institution)
        assertEquals("ИП-514", vm.state.value.group)
        assertTrue("AND-1-02: сбой записи «settings» должен стоить только её поля (настройки по умолчанию)",
            vm.state.value.settings.highlightChanges)
    }

    /** AND-1-03: запоздавший ответ att/mark по одному предмету не должен переписать клетку в журнале другого. */
    @Test fun lateMarkForAnotherSubjectDoesNotTouchTheOpenJournal() = runBlocking {
        val vm = model(guestStore())
        journalAnswers.add(subjectJournal(101, "Математика"))
        journalAnswers.add(subjectJournal(202, "Физика"))
        act(vm) { openJournal(101) }
        assertEquals(101, vm.state.value.cabinet.journal!!.subject.id)
        withContext(main) { vm.cycleMark(0, 0) }
        assertEquals("present", vm.state.value.cabinet.journal!!.students[0].marks[0])   // оптимистичная отметка на месте
        withTimeout(5_000) { while (markBodies.isEmpty()) delay(20) }                    // запрос по предмету 101 дошёл до сервера
        act(vm) { openJournal(202) }                                                     // староста открыл журнал другого предмета
        assertEquals(202, vm.state.value.cabinet.journal!!.subject.id)
        markGate.countDown()                                                             // только теперь приходит ответ по предмету 101
        withTimeoutOrNull(3_000) { while (vm.state.value.cabinet.journal!!.students[0].marks[0] != "present") delay(20) }
        assertEquals("AND-1-03: ответ att/mark по предмету 101 переписал открытый журнал предмета 202",
            202, vm.state.value.cabinet.journal!!.subject.id)
        assertEquals("AND-1-03: чужая отметка появилась в клетке журнала другого предмета",
            "", vm.state.value.cabinet.journal!!.students[0].marks[0])
    }

    /** AND-1-04: синхронизация настроек, начатая перед выходом, не должна ничего дописать и дослать после него. */
    @Test fun settingsPushStartedBeforeSignOutWritesNothingAfterIt() = runBlocking {
        val store = GatedStore()
        store.put("account", """{"id":"p1","firstName":"Тест","lastName":"Студент"}""")
        store.put("institution", "sibsutis"); store.put("group", "ИП-514"); store.put("onboarding", "true")
        val vm = model(store)
        store.armSyncGate()                                                              // push настроек замрёт на первом же чтении
        withContext(main) {
            vm.updateSettings(vm.state.value.settings.copy(countdown = false))
            vm.signOut()
        }
        withTimeout(10_000) { vm.state.first { it.ready && it.account == null && it.busy.isEmpty() } }
        assertNull(store.get("account"))
        store.releaseSyncGate()
        val resurrected = withTimeoutOrNull(4_000) { while (store.get("sync.at") == null) delay(20); true } ?: false
        assertFalse("AND-1-04: «sync.at» записана в хранилище после выхода из аккаунта", resurrected)
        assertNull(store.get("device.id"))
        assertNull(store.get("device.token"))
    }

    /** AND-1-05: смена группы сбрасывает карту «ЗАМЕНА» прежней группы — общие пары не должны подсвечиваться. */
    @Test fun changingGroupDropsTheChangeMarksOfTheOldGroup() = runBlocking {
        val day = LocalDate.now().plusDays(3)
        changedDayIso = day.format(DateTimeFormatter.ofPattern("dd.MM.yyyy"))
        val vm = model(guestStore(group = ""))                                           // без группы: bootstrap не трогает расписание
        act(vm) { selectGroup("ИП-514") }
        act(vm) { selectDate(day) }                                                      // первая загрузка дня — базовый день
        act(vm) { refreshSchedule(force = true) }                                        // вторая — сервер прислал дополнительную пару
        assertTrue("сценарий: у пары дня группы ИП-514 появилась «замена»", vm.state.value.changedLessons.containsKey(day))
        act(vm) { selectGroup("ИП-515") }
        assertTrue("AND-1-05: карта «ЗАМЕНА» пережила смену группы", vm.state.value.changedLessons.isEmpty())
        act(vm) { selectDate(day) }
        assertFalse("AND-1-05: «ЗАМЕНА» из прежней группы подсвечена у пары новой группы",
            vm.state.value.isChanged(vm.state.value.lessons.single(), day))
    }

    /** AND-1-06: смена сервера не должна выполнять шифрование Keystore и commit() на главной ветке. */
    @Test fun endpointPersistenceRunsOffTheMainThread() = runBlocking {
        val primary = MockWebServer(); val backup = MockWebServer()
        primary.dispatcher = object : Dispatcher() {
            override fun dispatch(request: RecordedRequest): MockResponse = jsonReply("""{"detail":"bad gateway"}""").setResponseCode(502)
        }
        backup.dispatcher = object : Dispatcher() {
            override fun dispatch(request: RecordedRequest): MockResponse = when (request.requestUrl!!.encodedPath) {
                "/api/schedule" -> jsonReply("""{"lessons":[]}""")
                else -> jsonReply("""{"ok":true,"service":"native-api"}""")              // /health
            }
        }
        primary.start(); backup.start()
        try {
            val backupBase = backup.url("/").toString().trimEnd('/')
            val recording = ThreadRecordingStore()
            val transport = HttpTransport(primary.url("/").toString(), backup.url("/").toString())
            transport.persistIn(recording)
            var mainThreadName = ""
            val response = withContext(main) {
                mainThreadName = Thread.currentThread().name
                transport.execute("api/schedule", JSONObject())
            }
            assertEquals(200, response.code)
            assertEquals(backupBase, transport.baseUrl)
            withTimeout(5_000) { while (recording.get("endpoint.selected") == null) delay(20) }
            assertEquals(backupBase, recording.get("endpoint.selected"))
            assertTrue("AND-1-06: выбор сервера не сохранён вовсе", recording.putThreads.isNotEmpty())
            assertTrue("AND-1-06: шифрование и commit() выполнены на главной ветке ($mainThreadName): ${recording.putThreads}",
                recording.putThreads.none { it == mainThreadName })
        } finally { primary.shutdown(); backup.shutdown() }
    }

    /** AND-1-07: фоновая проверка расписания, застигнутая выходом, ничего не пишет и не показывает. */
    @Test fun backgroundCheckDropsResultsWhenSignedOutMidFetch() = runBlocking {
        val store = MemoryStore()
        store.put("group", "ИП-514"); store.put("institution", "sibsutis")
        store.put("settings", """{"scheduleChanges":true}""")
        store.put("watch.key", "sibsutis|ИП-514")
        store.put("watch.snapshot", """{"2026-12-18":[{"start":"09:50","end":"11:25","name":"Физика","type":"Лекция","room":"301"}]}""")
        val today = LocalDate.now()
        val changes = ScheduleWatch.check(Application(), store,
            fetch = { _, _, _, _ ->
                store.clear()                                                            // человек вышел, пока проверка была в сети
                mapOf(today to listOf(Lesson("09:50", "11:25", "Физика", "Лекция")))
            }, today)
        assertNull("AND-1-07: снимок прежней группы записан после выхода", store.get("watch.snapshot"))
        assertNull(store.get("watch.key"))
        assertTrue(changes.isEmpty())
    }
}
