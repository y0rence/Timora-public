package com.timora.nativeapp.data

import com.timora.nativeapp.reminders.ScheduleWatch
import com.timora.nativeapp.ui.map.MapText
import com.timora.nativeapp.ui.map.campusCluster
import kotlinx.coroutines.runBlocking
import okhttp3.mockwebserver.MockResponse
import okhttp3.mockwebserver.MockWebServer
import org.json.JSONObject
import org.junit.Assert.*
import org.junit.Test

/** Перенос из iOS: выбор сервера, баннер техработ, маршруты карты, изменения расписания, справки и таблицы. */
class IosParityTest {
    private val a = "https://mytimora.ru"
    private val b = "https://timoratable.duckdns.org"

    @Test fun fastestServerWinsOnlyWhenClearlyFaster() {
        // Разница 10 мс — не повод прыгать между равными серверами.
        assertEquals(a, HttpTransport.choose(listOf(a to .20, b to .19), a, listOf(a, b)))
        // Быстрее и на 20 %, и на 30 мс — переходим.
        assertEquals(b, HttpTransport.choose(listOf(a to .40, b to .20), a, listOf(a, b)))
        // Текущий не ответил — берём самый быстрый из ответивших.
        assertEquals(b, HttpTransport.choose(listOf(b to .9), a, listOf(a, b)))
        // При равенстве — тот, что раньше в списке; никто не ответил — ничего не меняем.
        assertEquals(a, HttpTransport.choose(listOf(b to .3, a to .3), "https://other.example", listOf(a, b)))
        assertNull(HttpTransport.choose(emptyList(), a, listOf(a, b)))
    }

    @Test fun serverListFromStatusIsRememberedOnlyForHttpsBuilds() {
        val release = HttpTransport(a, b)
        var saved: Pair<String, List<String>>? = null
        release.onChange = { selected, list -> saved = selected to list }
        release.remember(listOf("https://nl2.mytimora.ru/", "http://insecure.example", "https://x.example/path", " "))
        assertEquals(listOf(a, b, "https://nl2.mytimora.ru"), release.all)
        assertEquals(a to listOf("https://nl2.mytimora.ru"), saved)
        // Пустой список ничего не стирает; выбор прошлого запуска восстанавливается, только если адрес ещё известен.
        release.remember(emptyList())
        assertEquals(3, release.all.size)
        release.restore("https://nl2.mytimora.ru", listOf("https://nl2.mytimora.ru"))
        assertEquals("https://nl2.mytimora.ru", release.baseUrl)
        release.restore("https://gone.example", emptyList())
        assertEquals("https://nl2.mytimora.ru", release.baseUrl)

        // Сборка для локального сервера не уходит на боевые адреса из ответа сервера.
        val local = HttpTransport("http://10.0.2.2:8090")
        local.remember(listOf(a))
        assertEquals(listOf("http://10.0.2.2:8090"), local.all)
    }

    @Test fun networkFailureSwitchesToTheNextServerAndRemembersIt() = runBlocking {
        val server = MockWebServer()
        // Первый ответ — проверка /health перед повтором на другом адресе (ensureReachable), дальше — два запроса.
        server.enqueue(MockResponse().setBody("""{"ok":true,"service":"native-api"}"""))
        server.enqueue(MockResponse().setBody("""{"ok":true}"""))
        server.enqueue(MockResponse().setBody("""{"ok":true}"""))
        server.start()
        try {
            val backup = server.url("/").toString().trimEnd('/')
            // Порт 1 закрыт: соединение не устанавливается — запрос до сервера не дошёл, повтор безопасен.
            val transport = HttpTransport("http://127.0.0.1:1", backup)
            var remembered = ""
            transport.onChange = { selected, _ -> remembered = selected }
            assertEquals(200, transport.execute("health").code)
            assertEquals(backup, transport.baseUrl)
            assertEquals(backup, remembered)
            // Дальше запросы сразу идут на рабочий адрес.
            assertEquals(200, transport.execute("health").code)
            assertEquals(3, server.requestCount)     // проверка /health + два запроса
        } finally { server.shutdown() }
    }

    @Test fun gatewayFailureRetriesOnlyReadRequests() = runBlocking {
        val primary = MockWebServer()
        val backup = MockWebServer()
        primary.start()
        backup.start()
        try {
            val origin = primary.url("/").toString().trimEnd('/')
            val mirror = backup.url("/").toString().trimEnd('/')
            val transport = HttpTransport(origin, mirror)
            primary.enqueue(MockResponse().setResponseCode(503))
            val write = transport.execute("api/app/study-practice/publish", org.json.JSONObject())
            assertEquals(503, write.code)
            assertEquals(0, backup.requestCount)
            primary.enqueue(MockResponse().setResponseCode(502))
            backup.enqueue(MockResponse().setBody("""{"ok":true,"service":"native-api"}"""))
            backup.enqueue(MockResponse().setBody("""{"lessons":[]}"""))
            assertEquals(200, transport.execute("api/schedule", org.json.JSONObject()).code)
            assertEquals(mirror, transport.baseUrl)
            assertEquals("/health", backup.takeRequest().path)
            assertEquals("/api/schedule", backup.takeRequest().path)
        } finally {
            primary.shutdown()
            backup.shutdown()
        }
    }

    @Test fun maintenanceBannerComesFromStatusAndIgnoresEmptyMessages() = runBlocking {
        val server = MockWebServer()
        server.enqueue(MockResponse().setBody("""{"token":"test-only-device-session"}"""))
        server.enqueue(MockResponse().setBody("""{"endpoints":["https://nl2.example"],"planAgeHours":3,
            "maintenance":{"title":"Технические работы","message":"Сервис вуза недоступен, расписание появится позже","scheduleWorks":false}}"""))
        server.enqueue(MockResponse().setBody("""{"maintenance":null,"endpoints":[]}"""))
        server.enqueue(MockResponse().setResponseCode(500))
        server.start()
        try {
            val store = MemoryStore()
            val transport = HttpTransport(server.url("/").toString())
            val api = TimoraApi(DeviceSession(store, transport), transport)
            val notice = api.serviceStatus()!!
            assertEquals("Технические работы", notice.title)
            assertFalse(notice.scheduleWorks)
            assertNull(api.serviceStatus())
            // Сбой статуса — не ошибка для студента: баннера просто нет.
            assertNull(api.serviceStatus())
            assertNull(MaintenanceNotice.from(JSONObject().put("title", "Работы").put("message", " ")))
            assertEquals("Технические работы", MaintenanceNotice.from(JSONObject().put("message", "Скоро вернёмся"))!!.title)
        } finally { server.shutdown() }
    }

    @Test fun errorTextsMatchIos() {
        assertEquals("Слишком много запросов — попробуйте через минуту.", decodeFailure(429).message)
        assertEquals("Сервер временно недоступен. Попробуйте позже.", decodeFailure(502).message)
        assertEquals("Сервер вернул ошибку 418.", decodeFailure(418).message)
    }

    @Test fun routeTextsAreRussianAndRounded() {
        assertEquals("850 м", MapText.distance(849.6))
        assertEquals("1,2 км", MapText.distance(1234.0))
        assertEquals("1 мин", MapText.duration(10.0))
        assertEquals("12 мин", MapText.duration(700.0))
        assertEquals("1 ч 5 мин", MapText.duration(3900.0))
    }

    @Test fun campusFitSkipsFarAwayPlacesAndServices() {
        fun place(id: String, type: PlaceType, lat: Double, lon: Double) = CampusPlace(id, id, "", type, "", LatLon(lat, lon), "")
        val places = listOf(
            place("k1", PlaceType.building, 55.0136, 82.9495), place("k2", PlaceType.building, 55.0140, 82.9510),
            place("o1", PlaceType.dormitory, 55.0121, 82.9480),
            place("kti", PlaceType.building, 55.0850, 82.9900),          // другой район — не тянет масштаб
            place("soc", PlaceType.socialService, 55.0130, 82.9490),     // не корпус и не общежитие
        )
        assertEquals(listOf("k1", "k2", "o1"), campusCluster(places).map { it.id })
    }

    @Test fun scheduleWatchDescribesMovesAdditionsAndRemovals() {
        val math = Lesson("09:50", "11:25", "Математика", "Лекция", room = "а.210")
        val physics = Lesson("11:40", "13:15", "Физика", "Практика", room = "а.301")
        assertEquals(emptyList<String>(), ScheduleWatch.describe(listOf(math, physics), listOf(math, physics)))
        val moved = math.copy(start = "13:45", end = "15:20", room = "а.422")
        assertEquals(listOf("«Математика»: 09:50 → 13:45, ауд. а.422"), ScheduleWatch.describe(listOf(math), listOf(moved)))
        val lab = Lesson("15:35", "17:10", "Программирование", "Лабораторная")
        assertEquals(listOf("добавлена «Программирование» в 15:35", "убрана «Физика» (11:40)"),
            ScheduleWatch.describe(listOf(math, physics), listOf(math, lab)))
    }

    @Test fun certificateStatusIsGuessedFromUniversityWording() {
        assertEquals(CertificateStage.REJECTED, CertificateStage.guess("Отказано"))
        assertEquals(CertificateStage.ISSUED, CertificateStage.guess("Выдана студенту"))
        assertEquals(CertificateStage.READY, CertificateStage.guess("Готова к выдаче"))
        assertEquals(CertificateStage.PROCESSING, CertificateStage.guess("Подготовка"))
        assertEquals(CertificateStage.PROCESSING, CertificateStage.guess("В работе"))
        assertEquals(CertificateStage.SUBMITTED, CertificateStage.guess("Новая"))
    }

    @Test fun privateSheetLinkIsRecognisedWithSheetTab() {
        assertEquals("1AbCdEfGhIjKlMn|0", PrivateSheet.key("https://docs.google.com/spreadsheets/d/1AbCdEfGhIjKlMn/edit#gid=0"))
        assertEquals("1AbCdEfGhIjKlMn|", PrivateSheet.key("https://docs.google.com/spreadsheets/d/1AbCdEfGhIjKlMn/edit"))
        assertNull(PrivateSheet.key("https://example.com/sheet"))
        assertEquals("петров петр петрович", PrivateSheet.normalizedName("  Петров  Пётр ПЕТРОВИЧ "))
    }

    @Test fun syncedSettingsRoundTripByKey() {
        var settings = UiSettings()
        for (key in UiSettings.syncedKeys) {
            settings = settings.withSynced(key, false)
            assertFalse(key, settings.synced(key))
            settings = settings.withSynced(key, true)
            assertTrue(key, settings.synced(key))
        }
        // Выключенные «окна» гасят и их показ на главной.
        assertFalse(UiSettings(windowsOnHome = true).withSynced("windows", false).windowsOnHome)
    }

    @Test fun vkIdRequestUsesPkceS256AndServerRedirect() {
        val request = VkId.newRequest(state = "state-1")
        assertTrue(request.url.startsWith("https://id.vk.com/authorize?"))
        assertTrue("client_id=${VkId.appId}" in request.url)
        assertTrue("redirect_uri=vk${VkId.appId}%3A%2F%2Fvk.com%2Fblank.html" in request.url)
        assertTrue("code_challenge_method=S256" in request.url && "state=state-1" in request.url)
        val challenge = okio.ByteString.of(*request.verifier.toByteArray()).sha256().base64Url().trimEnd('=')
        assertTrue("code_challenge=$challenge" in request.url)
        assertTrue(request.verifier.length >= 43 && request.verifier.none { it == '+' || it == '/' || it == '=' })
        assertNotEquals(request.verifier, VkId.newRequest().verifier)
    }

    @Test fun vkIdCallbackIsAcceptedOnlyForOurState() {
        val back = "vk${VkId.appId}://vk.com/blank.html"
        assertEquals(VkId.Callback.Code("abc", "dev-1"), VkId.parse("$back?code=abc&state=s1&device_id=dev-1&type=code_v2", "s1"))
        assertTrue(VkId.parse("$back?code=abc&state=other", "s1") is VkId.Callback.Failed)
        assertTrue(VkId.parse("$back?code=abc&state=s1", "") is VkId.Callback.Failed)
        assertEquals(VkId.Callback.Cancelled, VkId.parse("$back?error=access_denied&state=s1", "s1"))
        assertEquals(VkId.Callback.Failed("Доступ запрещён"), VkId.parse("$back?error=invalid_request&error_description=%D0%94%D0%BE%D1%81%D1%82%D1%83%D0%BF+%D0%B7%D0%B0%D0%BF%D1%80%D0%B5%D1%89%D1%91%D0%BD&state=s1", "s1"))
        assertTrue(VkId.parse("$back?state=s1", "s1") is VkId.Callback.Failed)
        assertTrue(VkId.isCallback("$back?code=1") && !VkId.isCallback("timora://schedule"))
    }

    private class MemoryStore : SecretStore {
        private val values = mutableMapOf<String, String>()
        override fun get(name: String) = values[name]
        override fun put(name: String, value: String) { values[name] = value }
        override fun remove(name: String) { values.remove(name) }
        override fun clear() = values.clear()
    }
}
