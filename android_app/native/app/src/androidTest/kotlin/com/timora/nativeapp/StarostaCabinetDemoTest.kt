package com.timora.nativeapp

import android.app.Application
import android.graphics.Bitmap
import androidx.compose.ui.geometry.Offset
import androidx.compose.ui.test.*
import androidx.compose.ui.test.junit4.v2.createComposeRule
import androidx.lifecycle.viewModelScope
import androidx.test.core.app.ApplicationProvider
import androidx.test.platform.app.InstrumentationRegistry
import com.timora.nativeapp.data.*
import com.timora.nativeapp.state.TimoraViewModel
import com.timora.nativeapp.ui.TimoraApp
import com.timora.nativeapp.ui.TimoraTheme
import kotlinx.coroutines.cancel
import okhttp3.MediaType.Companion.toMediaType
import okhttp3.OkHttpClient
import okhttp3.Protocol
import okhttp3.Response
import okhttp3.ResponseBody.Companion.toResponseBody
import com.timora.nativeapp.i18n.Tr
import org.junit.Before
import org.junit.After
import org.junit.Assert.*
import org.junit.Rule
import org.junit.Test
import java.io.File
import java.time.LocalDate
import java.time.ZoneId
import java.util.concurrent.ConcurrentHashMap
import java.util.concurrent.ConcurrentLinkedQueue

/**
 * Кабинет старосты на настоящих экранах и ViewModel: сервер подменён ответами в формате моста приложения,
 * данные вымышленные. По ходу снимаются скриншоты в files/qa — их видно без сервера и сети.
 */
class StarostaCabinetDemoTest {
    private lateinit var previousLanguage: String
    @Before fun useRussianLabels() {
        val app = ApplicationProvider.getApplicationContext<Application>()
        previousLanguage = Tr.savedChoice(app)
        Tr.choose(app, "ru")
    }
    @After fun restoreLanguage() {
        Tr.choose(ApplicationProvider.getApplicationContext<Application>(), previousLanguage)
    }
    @get:Rule val compose = createComposeRule()
    private lateinit var vm: TimoraViewModel
    private val paths = ConcurrentLinkedQueue<String>()
    private val bodies = ConcurrentHashMap<String, String>()
    private val today = LocalDate.now(ZoneId.of("Asia/Novosibirsk"))
    private val store = object : SecretStore {
        val values = ConcurrentHashMap<String, String>()
        override fun get(name: String) = values[name]
        override fun put(name: String, value: String) { values[name] = value }
        override fun remove(name: String) { values.remove(name) }
        override fun clear() = values.clear()
    }

    private val roles = """{"available":true,"number":1042,"enabled":true,"consent":true,"badge":"gold","verified":true,
        "role":"starosta","lastName":"Петрова","firstName":"Анна","middleName":"Сергеевна","group":"ИП-514"}"""
    private val overview get() = """{"group":"ИП-514","role":"starosta","isStarosta":true,"scheme":"plus_minus",
        "schemes":{"plus_minus":"+ − у","n":"н у","check":"✓ у"},"mode":"geo_code",
        "modes":{"tap":"Просто отметиться","code":"Код в аудитории","geo":"По геолокации","geo_code":"Геолокация и код","starosta":"Отмечает только староста"},
        "radius":75,"radii":[50,75,100],"points":[{"lat":55.0118,"lon":82.9477,"title":"Корпус 1"}],"maxPoints":3,
        "today":[{"subjectId":1,"discipline":"Объектно-ориентированное программирование","type":"Практика","subgroup":"",
          "date":"$today","start":"09:50","end":"11:25","mode":"geo_code","open":true,"opens":"${today}T09:40","closes":"${today}T10:10","present":17,"total":24},
          {"subjectId":2,"discipline":"Математика","type":"Лекция","subgroup":"","date":"$today","start":"11:40","end":"13:15",
          "mode":"tap","open":false,"opens":"${today}T11:30","closes":"${today}T12:00","present":0,"total":24}],
        "subjects":[{"id":1,"discipline":"Объектно-ориентированное программирование","type":"Практика","subgroup":"","tracked":true,"held":6,"total":16},
          {"id":2,"discipline":"Математика","type":"Лекция","subgroup":"","tracked":true,"held":5,"total":17},
          {"id":3,"discipline":"Физическая культура","type":"Практика","subgroup":"","tracked":false,"held":4,"total":16}],
        "roster":[{"id":11,"fullName":"Алексеев Дмитрий Игоревич","subgroup":"1","linked":true},
          {"id":12,"fullName":"Белова Мария Андреевна","subgroup":"1","linked":true},
          {"id":13,"fullName":"Воронцов Кирилл Олегович","subgroup":"2","linked":false},
          {"id":14,"fullName":"Петрова Анна Сергеевна","subgroup":"2","linked":true}],
        "subgroups":["1","2"]}"""
    private val requests = """{"group":"ИП-514","role":"starosta",
        "requests":[{"userId":"u3","number":1077,"fullName":"Воронцов Кирилл Олегович","role":"student","request":"student","inRoster":true}],
        "members":[{"userId":"u4","number":1042,"fullName":"Петрова Анна Сергеевна","role":"starosta","self":true},
          {"userId":"u1","number":1050,"fullName":"Алексеев Дмитрий Игоревич","role":"deputy","method":"code"},
          {"userId":"u2","number":1061,"fullName":"Белова Мария Андреевна","role":"student","method":"starosta"}],
        "invite":{"code":"482913","group":"ИП-514","telegramLink":"https://t.me/TimoraTable_bot?start=join-482913","vkLink":""}}"""
    private val journal get() = """{"subject":{"id":1,"discipline":"Объектно-ориентированное программирование","type":"Практика","subgroup":"","tracked":true,"mode":"","held":6,"total":16},
        "scheme":"plus_minus","upcoming":10,
        "columns":[{"date":"${today.minusDays(14)}","start":"09:50"},{"date":"${today.minusDays(7)}","start":"09:50"},{"date":"$today","start":"09:50"}],
        "students":[{"id":11,"fullName":"Алексеев Дмитрий Игоревич","marks":["present","present","present"],"via":["","code","geo_code:34"],"percent":100},
          {"id":12,"fullName":"Белова Мария Андреевна","marks":["present","absent",""],"via":["","",""],"percent":50},
          {"id":13,"fullName":"Воронцов Кирилл Олегович","marks":["excused","present",""],"via":["","",""],"percent":50},
          {"id":14,"fullName":"Петрова Анна Сергеевна","marks":["present","present","present"],"via":["","",""],"percent":100}]}"""

    private fun launch() {
        store.put("account", Account("Анна", "Петрова", provider = AuthProvider.TELEGRAM).toJson().toString())
        store.put("institution", "sibsutis"); store.put("institution.chosen", "true")
        store.put("group", "ИП-514"); store.put("onboarding", "true")
        val lessons = """[{"start":"09:50","end":"11:25","name":"Объектно-ориентированное программирование","type":"Практика","room":"а.422 (К.5)"},
            {"start":"11:40","end":"13:15","name":"Математика","type":"Лекция","room":"а.218 (К.1)"}]"""
        val client = OkHttpClient.Builder().addInterceptor { chain ->
            val request = chain.request(); val path = request.url.encodedPath
            paths.add(path)
            request.body?.let { body -> val buffer = okio.Buffer(); body.writeTo(buffer); bodies[path] = buffer.readUtf8() }
            val body = when (path) {
                "/api/ads" -> """{"banners":[],"off":false}"""
                "/api/session/start" -> """{"token":"test-only-device-session"}"""
                "/api/institutions" -> """{"items":[{"id":"sibsutis","name":"Сибирский государственный университет телекоммуникаций и информатики","short":"СибГУТИ",
                    "features":["schedule","exams","teachers","groups","grades","certificates"]}]}"""
                "/api/groups" -> """{"groups":[{"id":"ИП-514","name":"ИП-514"}]}"""
                "/api/schedule" -> """{"lessons":$lessons}"""
                "/api/schedule/range" -> """{"days":{"${today.format(apiDate)}":$lessons}}"""
                "/api/account/me", "/api/account/sync" -> """{"id":"demo-profile","consent":{"version":"1"},"firstName":"Анна","lastName":"Петрова","group":"ИП-514"}"""
                "/api/app/textbooks/list" -> """{"items":[],"canPublish":true}"""
                "/api/app/roles" -> roles
                "/api/app/att/overview", "/api/app/att/settings", "/api/app/att/points", "/api/app/att/deputy" -> overview
                "/api/app/roles/group", "/api/app/roles/decide" -> requests
                "/api/app/att/journal" -> journal
                "/api/app/att/mark" -> """{"percent":67}"""
                "/api/app/att/code" -> """{"code":"4821","secondsLeft":23,"period":30,"present":17,"total":24,"open":true,"closes":"${today}T10:10"}"""
                "/api/app/att/me" -> """{"state":"ok","group":"ИП-514","classes":[]}"""
                "/api/app/att/my" -> """{"state":"ok","group":"ИП-514","scheme":"plus_minus","subjects":[]}"""
                "/api/app/notes/list" -> """{"notes":[],"groupNotes":[],"canShare":true,"groupMember":true}"""
                "/api/exams" -> """{"exams":[]}"""
                "/api/status" -> """{"endpoints":[],"maintenance":{"title":"Технические работы","message":"Сервис вуза недоступен, расписание появится позже","scheduleWorks":true}}"""
                "/api/map/city" -> """{"type":"FeatureCollection","features":[
                    {"type":"Feature","properties":{"layer":"major"},"geometry":{"type":"LineString","coordinates":[[82.940,55.008],[82.956,55.015]]}},
                    {"type":"Feature","properties":{},"geometry":{"type":"LineString","coordinates":[[82.944,55.016],[82.951,55.007]]}},
                    {"type":"Feature","properties":{},"geometry":{"type":"Polygon","coordinates":[[[82.9470,55.0114],[82.9484,55.0114],[82.9484,55.0122],[82.9470,55.0122],[82.9470,55.0114]]]}}]}"""
                else -> "{}"
            }
            Response.Builder().request(request).protocol(Protocol.HTTP_1_1).code(200).message("OK")
                .body(body.toResponseBody("application/json".toMediaType())).build()
        }.build()
        compose.runOnUiThread {
            vm = TimoraViewModel(ApplicationProvider.getApplicationContext<Application>(), store,
                HttpTransport("https://test.invalid", client = client), {}, { false }, { _, _, _, _, _ -> 0 })
        }
        compose.setContent { TimoraTheme { TimoraApp(vm) } }
        compose.waitUntil(15_000) { vm.state.value.ready && vm.state.value.roles?.isLeader == true }
    }
    @After fun stop() { if (::vm.isInitialized) compose.runOnUiThread { vm.viewModelScope.cancel() } }

    @Test fun starostaOpensCabinetJournalCodeRequestsRosterAndSettings() {
        launch()
        // Баннер техработ приходит из /api/status и скрывается крестиком, как в iOS.
        compose.waitUntil(10_000) { compose.onAllNodesWithTag("maintenance").fetchSemanticsNodes().isNotEmpty() }
        compose.onNodeWithText("Сервис вуза недоступен, расписание появится позже").assertIsDisplayed()
        saveScreenshot("maintenance-banner.png")
        compose.onNode(hasAnyAncestor(hasTestTag("maintenance")) and hasClickAction()).performClick()
        compose.waitUntil(5_000) { compose.onAllNodesWithTag("maintenance").fetchSemanticsNodes().isEmpty() }
        assertEquals("Сервис вуза недоступен, расписание появится позже", store.get("maintenance.dismissed"))
        compose.onNodeWithTag("tab-3").performClick()
        compose.onNode(hasScrollToIndexAction()).performScrollToNode(hasText("Кабинет старосты"))
        compose.onNodeWithText("Кабинет старосты").performClick()
        compose.waitUntil(15_000) { vm.state.value.cabinet.overview != null && vm.state.value.cabinet.requests != null }
        compose.onNodeWithText("Сегодня").assertIsDisplayed()
        saveScreenshot("cabinet-journal.png")
        compose.onNodeWithText("Учебники группы").performClick()
        compose.waitUntil(10_000) {
            compose.onAllNodesWithText("Добавить PDF для группы").fetchSemanticsNodes().isNotEmpty()
        }
        compose.onNodeWithText("Личные").assertDoesNotExist()
        compose.onNodeWithText("К кабинету старосты").performClick()


        compose.onNodeWithText("Показать код").performClick()
        compose.waitUntil(10_000) { compose.onAllNodesWithText("4 8 2 1").fetchSemanticsNodes().isNotEmpty() }
        saveScreenshot("cabinet-code.png")
        compose.onNodeWithContentDescription("Закрыть").performClick()

        compose.onNode(hasScrollToIndexAction()).performScrollToNode(hasText("Объектно-ориентированное программирование"))
        compose.onNodeWithText("Объектно-ориентированное программирование").performClick()
        compose.waitUntil(10_000) { vm.state.value.cabinet.journal != null }
        compose.onNodeWithText("Белова М. А.").assertIsDisplayed()
        compose.onAllNodesWithText("−")[0].performClick()      // «не был» → «уважительная»
        compose.waitUntil(10_000) { bodies["/api/app/att/mark"]?.contains("\"excused\"") == true }
        saveScreenshot("cabinet-grid.png")
        compose.onNodeWithContentDescription("Назад").performClick()

        compose.onNodeWithText("Заявки · 1").performClick()
        compose.onNodeWithText("482 913").assertIsDisplayed()
        saveScreenshot("cabinet-requests.png")

        compose.onNodeWithText("Список").performClick()
        compose.onNode(hasScrollToIndexAction()).performScrollToNode(hasText("В списке — 4"))
        compose.onNodeWithText("В списке — 4").assertIsDisplayed()
        saveScreenshot("cabinet-roster.png")

        compose.onNodeWithText("Настройки").performClick()
        compose.onNodeWithText("Как отмечаются студенты").assertIsDisplayed()
        saveScreenshot("cabinet-settings.png")

        // Места отметки — на карте Timora: точка добавляется нажатием, номер её убирает.
        compose.onNode(hasScrollToIndexAction()).performScrollToNode(hasText("Изменить на карте"))
        compose.onNodeWithText("Изменить на карте").performClick()
        compose.waitUntil(15_000) { compose.onAllNodesWithTag("points-map").fetchSemanticsNodes().isNotEmpty() }
        compose.onNode(hasText("Корпус 1") and hasSetTextAction()).assertIsDisplayed()   // название места в поле ввода
        compose.onNodeWithTag("points-map").performTouchInput { click(Offset(width * 0.25f, height * 0.7f)) }
        compose.waitUntil(5_000) { compose.onAllNodesWithContentDescription("Убрать точку 2").fetchSemanticsNodes().isNotEmpty() }
        saveScreenshot("cabinet-points-map.png")
        compose.onNodeWithText("Отмена").performClick()
        compose.waitUntil(5_000) { compose.onAllNodesWithTag("points-map").fetchSemanticsNodes().isEmpty() }
        assertTrue(paths.contains("/api/app/att/overview"))
    }

    private fun saveScreenshot(name: String) {
        compose.waitForIdle()
        Thread.sleep(400)
        val instrumentation = InstrumentationRegistry.getInstrumentation()
        val bitmap = instrumentation.uiAutomation.takeScreenshot()
        val folder = File(instrumentation.targetContext.getExternalFilesDir(null), "qa").apply { mkdirs() }
        File(folder, name).outputStream().use { bitmap.compress(Bitmap.CompressFormat.PNG, 100, it) }
    }
}
