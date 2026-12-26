package com.timora.nativeapp

import android.app.Application
import android.graphics.Bitmap
import androidx.compose.runtime.CompositionLocalProvider
import androidx.compose.ui.platform.LocalDensity
import androidx.compose.ui.test.*
import androidx.compose.ui.test.junit4.v2.createComposeRule
import androidx.compose.ui.unit.Density
import androidx.lifecycle.viewModelScope
import androidx.test.core.app.ApplicationProvider
import androidx.test.platform.app.InstrumentationRegistry
import com.timora.nativeapp.data.*
import com.timora.nativeapp.state.TimoraViewModel
import com.timora.nativeapp.ui.TimoraApp
import com.timora.nativeapp.ui.TimoraTheme
import kotlinx.coroutines.cancel
import okhttp3.OkHttpClient
import okhttp3.Protocol
import okhttp3.Response
import okhttp3.MediaType.Companion.toMediaType
import okhttp3.ResponseBody.Companion.toResponseBody
import okio.Buffer
import org.json.JSONObject
import com.timora.nativeapp.i18n.Tr
import org.junit.Before
import org.junit.After
import org.junit.Assert.*
import org.junit.Rule
import org.junit.Test
import java.io.File
import java.util.concurrent.ConcurrentHashMap
import java.util.concurrent.ConcurrentLinkedQueue

/** Runs the real guest screens and ViewModel, with all HTTP intercepted inside the test APK. */
class GuestJourneySmokeTest {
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
    private val answers = ConcurrentLinkedQueue<JSONObject>()
    private val store = object : SecretStore {
        val values = ConcurrentHashMap<String, String>()
        override fun get(name: String) = values[name]
        override fun put(name: String, value: String) { values[name] = value }
        override fun remove(name: String) { values.remove(name) }
        override fun clear() = values.clear()
    }
    private fun launch(guest: Boolean = false, fontScale: Float = 1f, needsConsent: Boolean = false) {
        val settings = JSONObject(store.get("settings") ?: "{}").put("holiday", "off")
        store.put("settings", settings.toString())
        if (guest) {
            store.put("guest", "true"); store.put("onboarding", "true"); store.put("group", "ИП-514")
        }
        val client = OkHttpClient.Builder().addInterceptor { chain ->
            val request = chain.request(); val path = request.url.encodedPath
            paths.add(path)
            val body = when (path) {
                "/health" -> """{"ok":true,"service":"native-api"}"""
                "/api/status" -> """{"endpoints":[]}"""
                "/api/screen" -> "{}"
                "/api/ads" -> """{"banners":[],"off":false}"""
                "/api/session/start" -> """{"token":"test-only-device-session"}"""
                "/api/institutions" -> """{"items":[{"id":"sibsutis","name":"Сибирский государственный университет телекоммуникаций и информатики","features":["schedule","grades"],"short":"СибГУТИ"},{"id":"ntkt","name":"Новосибирский колледж транспортных технологий им. Н. А. Лунина","features":["schedule"],"short":"НКТТ"},{"id":"nstu","name":"Новосибирский государственный технический университет","features":["schedule"],"short":"НГТУ"},{"id":"nsuada","name":"Новосибирский государственный университет архитектуры, дизайна и искусств","features":["schedule"],"short":"НГУАДИ"},{"id":"kemsu","name":"Кемеровский государственный университет","features":["schedule"],"short":"КемГУ"}]}"""
                "/api/groups" -> """{"groups":[{"id":"ИП-514","name":"ИП-514"}]}"""
                "/api/schedule" -> """{"lessons":[{"start":"09:00","end":"10:30","name":"Математика"}]}"""
                "/api/schedule/range" -> """{"days":{}}"""
                "/api/exams" -> """{"exams":[]}"""
                "/api/ai/capabilities" -> """{"enabled":true,"attachments":true,"models":["claude-haiku-5-5","qwen3.8-max"],"modelCosts":{"qwen3.8-max":2}}"""
                "/api/ai/limits" -> """{"remaining":5}"""
                "/api/ai/stream" -> {
                    val events = "data: {\"delta\":\"Сначала сформулируйте цель.\"}\n\ndata: [DONE]\n\n"
                    return@addInterceptor Response.Builder().request(request).protocol(Protocol.HTTP_1_1)
                        .code(200).message("OK").body(events.toResponseBody("text/event-stream".toMediaType())).build()
                }
                "/api/auth/email/start" -> """{"sent":true,"resendAfter":60}"""
                "/api/auth/email/confirm", "/api/account/me" -> {
                    val profile = JSONObject("""{"id":"test-profile","firstName":"Анна","lastName":"Студентова","email":"anna@example.org","emailVerified":true,"institution":"sibsutis","group":"ИП-514"}""")
                    if (!needsConsent) profile.put("consent", JSONObject())
                    profile.toString()
                }
                "/api/account/consent" -> """{"consent":{"version":"2026-10-13"}}"""
                "/api/eios/deadlines" -> """{"items":[]}"""
                "/api/grades" -> """{"grades":[]}"""
                "/api/eios/work" -> """{"items":[{"kind":"quiz","title":"Контрольный тест","course":"Математика","courseId":1,"cmid":2}]}"""
                "/api/eios/quiz" -> """{"quiz":{"id":3,"name":"Контрольный тест"},"canAttempt":true,"separateQuizPassword":true}"""
                "/api/eios/quiz/start" -> """{"attemptId":42}"""
                "/api/eios/quiz/page" -> """{"attempt":{"id":42,"page":0,"nextPage":-1,"pages":1},"questions":[{"number":"1","html":"<p>Выберите число</p><input type='hidden' name='q3:1_:sequencecheck' value='2'><input type='radio' name='q3:1_answer' value='1' checked>"}]}"""
                "/api/eios/quiz/save" -> {
                    val body = Buffer()
                    request.body?.writeTo(body)
                    answers.add(JSONObject(body.readUtf8()))
                    """{"state":"finished","review":{"grade":"5 / 5","canReview":true}}"""
                }
                "/api/app/notes/list" -> """{"notes":[],"groupNotes":[]}"""
                else -> null
            }
            Response.Builder().request(request).protocol(Protocol.HTTP_1_1).code(if (body == null) 404 else 200).message("Test")
                .body((body ?: "{}").toResponseBody("application/json".toMediaType())).build()
        }.build()
        compose.runOnUiThread {
            vm = TimoraViewModel(ApplicationProvider.getApplicationContext<Application>(), store,
                HttpTransport("https://test.invalid", client = client), {}, { false })
        }
        compose.setContent {
            val density = LocalDensity.current
            CompositionLocalProvider(LocalDensity provides Density(density.density, fontScale)) {
                TimoraTheme { TimoraApp(vm) }
            }
        }
        compose.waitUntil(10_000) { vm.state.value.ready && vm.state.value.busy.isEmpty() }
    }
    @After fun stop() { if (::vm.isInitialized) compose.runOnUiThread { vm.viewModelScope.cancel() } }

    @Test fun emailCodeOpensGroupForReturningStudent() {
        launch()
        compose.onNodeWithContentDescription("Электронная почта").performTextInput("anna@example.org")
        compose.onNodeWithText("Получить код").performClick()
        compose.waitUntil(10_000) { "/api/auth/email/start" in paths && !vm.state.value.isBusy("email") }
        compose.onNodeWithContentDescription("Код из письма").performTextInput("123456")
        compose.onNodeWithText("Подтвердить код").performClick()
        compose.waitUntil(10_000) { vm.state.value.authenticated && vm.state.value.group == "ИП-514" }
        assertTrue(vm.state.value.emailVerified)
        assertTrue("/api/auth/email/confirm" in paths)
    }

    @Test fun acceptedConsentIsSavedWithoutFetchingTheProfileAgain() {
        launch(needsConsent = true)
        compose.runOnUiThread { vm.confirmEmail("anna@example.org", "123456", signIn = true) }
        compose.waitUntil(10_000) { vm.state.value.consentRequired && !vm.state.value.isBusy("email") }
        val previousProfileReads = paths.count { it == "/api/account/me" }
        compose.runOnUiThread { vm.acceptConsent() }
        compose.waitUntil(10_000) { !vm.state.value.consentRequired && !vm.state.value.isBusy("consent") }
        assertEquals(previousProfileReads, paths.count { it == "/api/account/me" })
        assertEquals("test-profile", store.get("consent.account"))
        compose.runOnUiThread { vm.refreshAccount() }
        compose.waitUntil(10_000) { paths.count { it == "/api/account/me" } > previousProfileReads && !vm.state.value.isBusy("profile") }
        assertFalse(vm.state.value.consentRequired)
    }

    @Test fun mindCanSwitchModelAndReadStream() {
        store.put("settings", """{"mindEnabled":true}""")
        launch(guest = true)
        compose.onNodeWithTag("tab-4").performClick()
        compose.waitUntil(10_000) { vm.mind.state.value.selectedModel != null }
        compose.onNodeWithText("Claude Haiku 5.5").performClick()
        compose.onNodeWithText("Qwen 3.8 Max · 2").performClick()
        compose.onNodeWithText("Qwen 3.8 Max").assertIsDisplayed()
        compose.onNode(hasSetTextAction()).performTextInput("Как составить план?")
        compose.onNodeWithContentDescription("Отправить").performClick()
        compose.waitUntil(10_000) { vm.mind.state.value.messages.lastOrNull()?.text == "Сначала сформулируйте цель." }
        compose.onNodeWithText("Сначала сформулируйте цель.", substring = true).assertIsDisplayed()
        assertTrue("/api/ai/stream" in paths)
    }

    @Test fun eiosTestSubmitsVisiblePageAndShowsReview() {
        store.put("account", """{"firstName":"Анна","lastName":"Студентова","provider":"EIOS"}""")
        store.put("eios.login", "test-student")
        store.put("eios.password", "test-account")
        store.put("consent.account", "test-profile")
        store.put("onboarding", "true")
        store.put("institution", "sibsutis")
        store.put("institution.chosen", "true")
        store.put("group", "ИП-514")
        launch()
        compose.onNodeWithTag("tab-2").performClick()
        compose.onNodeWithText("Задания и тесты ЭИОС").performScrollTo().performClick()
        compose.waitUntil(10_000) { compose.onAllNodesWithText("Контрольный тест").fetchSemanticsNodes().isNotEmpty() }
        compose.onNodeWithText("Контрольный тест").performClick()
        compose.waitUntil(10_000) { compose.onAllNodesWithText("Начать тест").fetchSemanticsNodes().isNotEmpty() }
        compose.onNodeWithText("Начать тест").performClick()
        compose.waitUntil(15_000) {
            compose.onAllNodes(hasText("Завершить") and isEnabled()).fetchSemanticsNodes().isNotEmpty()
        }
        compose.onNodeWithText("Завершить").performClick()
        compose.onNodeWithText("Завершить тест").performClick()
        compose.waitUntil(10_000) { compose.onAllNodesWithText("5 / 5").fetchSemanticsNodes().isNotEmpty() }
        compose.onNodeWithText("5 / 5").assertIsDisplayed()
        val payload = answers.single()
        assertTrue(payload.getBoolean("finish"))
        assertEquals("test-account", payload.getString("password"))
        assertEquals("", payload.getString("quiz_password"))
        val fields = payload.getJSONArray("data").objects().associate { it.getString("name") to it.getString("value") }
        assertEquals(mapOf("q3:1_:sequencecheck" to "2", "q3:1_answer" to "1"), fields)
    }

    @Test fun practiceCardsSwipeAndQuizShowsCorrectAndWrongChoices() {
        val client = OkHttpClient.Builder().addInterceptor { chain ->
            val data = when (chain.request().url.encodedPath) {
                "/api/session/start" -> """{"token":"test-practice"}"""
                "/api/app/study-practice/list" -> """{"items":[]}"""
                "/api/app/study-practice/quiz" -> """{"questions":[{"prompt":"Сколько будет два плюс два?","options":["3","4","5","6"],"correct":1}]}"""
                else -> """{"ok":true,"service":"native-api"}"""
            }
            Response.Builder().request(chain.request()).protocol(Protocol.HTTP_1_1).code(200).message("OK")
                .body(data.toResponseBody("application/json".toMediaType())).build()
        }.build()
        val transport = HttpTransport("https://test.invalid", client = client)
        val api = TimoraApi(DeviceSession(store, transport), transport)
        val group = java.util.UUID.randomUUID().toString()
        compose.setContent {
            TimoraTheme {
                com.timora.nativeapp.ui.LessonPracticeActions(api,
                    Lesson("10:00", "11:35", "Математика"), java.time.LocalDate.of(2026, 11, 24),
                    "sibsutis", group, compact = true)
            }
        }
        compose.onNodeWithContentDescription("Карточки и тест").performClick()
        compose.onNodeWithText("Карточки для заучивания").performClick()
        compose.onNodeWithText("Список: слово — перевод").performTextInput("apple — яблоко\npear — груша")
        compose.onNodeWithText("Сделать карточки").performClick()
        compose.onNodeWithText("apple").assertIsDisplayed()
        compose.onNodeWithTag("study-card").performClick()
        compose.onNodeWithText("яблоко").assertIsDisplayed()
        compose.onNodeWithTag("study-card").performTouchInput { swipeRight() }
        compose.onNodeWithText("pear").assertIsDisplayed()
        compose.onNodeWithTag("study-card").performTouchInput { swipeLeft() }
        compose.onNodeWithText("На повторение: 1").assertIsDisplayed()
        compose.onNodeWithText("Проверить себя").performClick()
        compose.onNodeWithText("Ввести перевод").performClick()
        val translation = if (compose.onAllNodesWithText("apple").fetchSemanticsNodes().isNotEmpty()) "ЯБЛОКО." else "ГРУША."
        compose.onNode(hasSetTextAction()).performTextInput(translation)
        compose.onNodeWithText("Проверить ответ").performClick()
        compose.onNodeWithText("Верно").assertIsDisplayed()
        compose.onNodeWithContentDescription("Закрыть").performClick()
        compose.onNodeWithText("Проверить себя").performClick()
        compose.onNodeWithText("Верно или неверно").performClick()
        compose.onNodeWithText("Верно").performClick()
        compose.onNodeWithText("Далее").performClick()
        compose.onNodeWithText("Неверно").performClick()
        compose.onNodeWithText("Верно").assertIsDisplayed()
        compose.onNodeWithContentDescription("Закрыть").performClick()
        compose.onNodeWithContentDescription("Закрыть").performClick()
        compose.onNodeWithContentDescription("Карточки и тест").performClick()
        compose.onNodeWithText("Подготовка к тесту").performClick()
        compose.onNodeWithText("Тема, вопросы или конспект").performTextInput("Математика")
        compose.onNodeWithText("Составить тест").performClick()
        compose.waitUntil(10_000) { compose.onAllNodesWithText("Сколько будет два плюс два?").fetchSemanticsNodes().isNotEmpty() }
        compose.onNodeWithText("3", substring = false).performClick()
        compose.onNodeWithText("Неверный ответ").assertIsDisplayed()
        compose.onNodeWithText("Верный ответ").assertIsDisplayed()
    }

    @Test fun textbookReaderReopensOnSavedPage() {
        val context = ApplicationProvider.getApplicationContext<Application>()
        val owner = java.util.UUID.randomUUID().toString()
        store.put("device.id", owner)
        val id = java.util.UUID.randomUUID().toString()
        val folder = File(context.filesDir, "textbooks/$owner").apply { mkdirs() }
        val prefs = context.getSharedPreferences("textbooks-$owner", 0)
        try {
            val pdf = android.graphics.pdf.PdfDocument()
            try {
                for (n in 1..3) {
                    val page = pdf.startPage(android.graphics.pdf.PdfDocument.PageInfo.Builder(240, 320, n).create())
                    pdf.finishPage(page)
                }
                File(folder, "$id.pdf").outputStream().use(pdf::writeTo)
            } finally { pdf.close() }
            prefs.edit().putString("name.$id", "Учебный PDF").commit()
            val client = OkHttpClient.Builder().addInterceptor { chain ->
                val data = when (chain.request().url.encodedPath) {
                    "/api/session/start" -> """{"token":"test-device"}"""
                    "/api/app/textbooks/list" -> """{"items":[],"canPublish":true}"""
                    else -> """{"ok":true,"service":"native-api"}"""
                }
                Response.Builder().request(chain.request()).protocol(Protocol.HTTP_1_1).code(200).message("OK")
                    .body(data.toResponseBody("application/json".toMediaType())).build()
            }.build()
            val transport = HttpTransport("https://test.invalid", client = client)
            val api = TimoraApi(DeviceSession(store, transport), transport)
            compose.setContent { TimoraTheme { com.timora.nativeapp.ui.TextbooksScreen(api, "sibsutis", "ИП-514") {} } }
            compose.waitUntil(10_000) { compose.onAllNodesWithText("Добавить PDF для группы").fetchSemanticsNodes().isNotEmpty() }
            compose.onNodeWithText("Учебный PDF").performClick()
            compose.waitUntil(10_000) { compose.onAllNodesWithText("1 / 3").fetchSemanticsNodes().isNotEmpty() }
            compose.onNodeWithText("Далее").performClick()
            compose.waitUntil(10_000) { prefs.getInt("page.$id", 0) == 1 }
            compose.onNodeWithContentDescription("Страница 2").assertIsDisplayed()
            compose.onNodeWithText("2 / 3").assertIsDisplayed()
            compose.onNodeWithText("К учебникам").performClick()
            compose.onNodeWithText("Учебный PDF").performClick()
            compose.waitUntil(10_000) { compose.onAllNodesWithText("2 / 3").fetchSemanticsNodes().isNotEmpty() }
            compose.onNodeWithText("К учебникам").performClick()
            compose.onNodeWithText("Удалить").performClick()
            compose.onNodeWithText("Отмена").performClick()
            assertTrue(File(folder, "$id.pdf").exists())
            compose.onNodeWithText("Удалить").performClick()
            compose.onNode(hasText("Удалить") and androidx.compose.ui.test.hasAnyAncestor(androidx.compose.ui.test.isDialog())).performClick()
            compose.waitUntil(10_000) { !prefs.contains("page.$id") && !prefs.contains("name.$id") }
            assertTrue(!File(folder, "$id.pdf").exists())
            compose.onNodeWithText("Учебный PDF").assertDoesNotExist()
        } finally {
            prefs.edit().clear().commit()
            folder.deleteRecursively()
        }
    }

    @Test fun guestCanChooseGroupAndReadScheduleWithoutAccount() {
        launch()
        compose.onNodeWithText("Продолжить как гость").performScrollTo().performClick()
        compose.onNode(hasSetTextAction()).performTextInput("СибГУТИ")
        compose.onNode(hasText("СибГУТИ") and hasClickAction() and !hasSetTextAction()).performClick()
        compose.onNodeWithText("Продолжить", substring = false).performClick()
        compose.onNodeWithText("Выберите группу").assertIsDisplayed()
        compose.onNodeWithText("ИП-514").performScrollTo().performClick()
        compose.onNodeWithText("Продолжить", substring = false).performClick()
        compose.waitUntil(10_000) { vm.state.value.onboardingComplete && vm.state.value.lessons.isNotEmpty() }
        compose.waitUntil(10_000) { compose.onAllNodesWithTag("tab-1").fetchSemanticsNodes().isNotEmpty() }
        compose.onNodeWithTag("tab-1").performClick().assertIsSelected()
        compose.onNodeWithText("Математика").performScrollTo().assertIsDisplayed()
        assertTrue(vm.state.value.guest); assertNull(vm.state.value.account)
        assertEquals("ИП-514", store.get("group"))
        assertTrue(paths.none { it.startsWith("/api/account/") })
    }

    @Test fun guestProfileCanOpenAndCancelSignInWithoutLosingGroup() {
        launch(guest = true)
        compose.onNodeWithTag("tab-3").performClick()
        compose.onNodeWithText("Гостевой режим").assertIsDisplayed()
        compose.onNodeWithText("Войти в Timora").performClick()
        compose.onNodeWithText("Вход в Timora").assertIsDisplayed()
        compose.onNodeWithContentDescription("Назад").performClick()
        compose.waitUntil(10_000) { !vm.state.value.signInRequested }
        compose.onNodeWithTag("tab-1").performClick().assertIsSelected()
        compose.onNodeWithText("Математика").performScrollTo().assertIsDisplayed()
        assertTrue(vm.state.value.guest); assertNull(vm.state.value.account)
        assertEquals("ИП-514", vm.state.value.group)
        assertTrue(paths.none { it.startsWith("/api/account/") || it.startsWith("/api/auth/") })
    }

    @Test fun institutionMenuCanScrollAndSelectLastUniversity() = verifyInstitutionMenu(1f, "institution-menu-normal.png")

    @Test fun institutionMenuCanScrollAndSelectWithLargeFont() = verifyInstitutionMenu(2f, "institution-menu-large-font.png")

    private fun verifyInstitutionMenu(fontScale: Float, screenshot: String) {
        launch(fontScale = fontScale)
        compose.onNodeWithText("Продолжить как гость").performScrollTo().performClick()
        compose.onNodeWithText("Выберите вуз").assertIsDisplayed()
        compose.onNode(hasSetTextAction()).performTextInput("КемГУ")
        val list = compose.onNode(hasScrollToIndexAction())
        list.performScrollToNode(hasText("КемГУ") and hasClickAction() and !hasSetTextAction())
        saveScreenshot(screenshot)
        compose.onNode(hasText("КемГУ") and hasClickAction() and !hasSetTextAction()).performClick()
        compose.onNodeWithText("Продолжить", substring = false).performClick()
        compose.waitUntil(10_000) { vm.state.value.institution == "kemsu" && !vm.state.value.isBusy("groups") }
        compose.onNodeWithText("Выберите группу").assertExists()
    }

    private fun saveScreenshot(name: String) {
        compose.mainClock.advanceTimeBy(500)
        compose.waitForIdle()
        val instrumentation = InstrumentationRegistry.getInstrumentation()
        val bitmap = instrumentation.uiAutomation.takeScreenshot()
        val folder = File(instrumentation.targetContext.getExternalFilesDir(null), "qa").apply { mkdirs() }
        File(folder, name).outputStream().use { bitmap.compress(Bitmap.CompressFormat.PNG, 100, it) }
    }
}
