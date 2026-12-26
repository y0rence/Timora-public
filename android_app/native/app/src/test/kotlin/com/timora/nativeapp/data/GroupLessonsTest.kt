package com.timora.nativeapp.data

import com.timora.nativeapp.ui.groupLessonWhen
import com.timora.nativeapp.ui.repeatTitle
import kotlinx.coroutines.runBlocking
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

private class MapStore : SecretStore {
    private val data = ConcurrentHashMap<String, String>()
    override fun get(name: String) = data[name]
    override fun put(name: String, value: String) { data[name] = value }
    override fun remove(name: String) { data.remove(name) }
    override fun clear() = data.clear()
}

/** Пары, добавленные старостой: разбор «custom» у пары, формат запросов к серверу, подписи в списке. */
class GroupLessonsTest {
    private val server = MockWebServer()
    private val calls = ConcurrentLinkedQueue<Pair<String, JSONObject>>()

    @Before fun setup() {
        server.dispatcher = object : Dispatcher() {
            override fun dispatch(request: RecordedRequest): MockResponse {
                val path = request.requestUrl!!.encodedPath
                val body = request.body.readUtf8().takeIf(String::isNotBlank)?.let(::JSONObject) ?: JSONObject()
                calls.add(path to body)
                val answer = when (path) {
                    "/api/session/start" -> """{"token":"t"}"""
                    "/api/app/lessons/list" -> """{"items":[{"id":4,"name":"Базы данных","type":"Лабораторная работа","teacher":"Иванов И. И.",
                        "room":"а.422","start":"09:50","end":"11:25","repeat":"weekly","date":"2026-10-13","until":"","next":"2026-10-20","by":"deputy"}],"canEdit":true}"""
                    "/api/app/lessons/save" -> """{"item":{"id":7,"name":"Физика","type":"","teacher":"","room":"","start":"13:45","end":"15:20",
                        "repeat":"once","date":"2026-10-14","until":"","next":"2026-10-14","by":"starosta"}}"""
                    "/api/app/lessons/delete" -> """{"ok":true}"""
                    else -> return MockResponse().setResponseCode(500)
                }
                return MockResponse().setHeader("Content-Type", "application/json").setBody(answer)
            }
        }
    }
    @After fun cleanup() = server.shutdown()

    private fun api(): TimoraApi {
        val transport = HttpTransport(server.url("/").toString())
        return TimoraApi(DeviceSession(MapStore(), transport), transport)
    }

    @Test fun lessonKeepsCustomMarkThroughTheCache() {
        val lesson = Lesson.from(JSONObject("""{"start":"09:50","end":"11:25","name":"Базы данных","type":"","teachers":[],"room":"",
            "custom":{"id":4,"by":"deputy","repeat":"biweekly"}}"""))
        assertEquals(LessonCustom(4, "deputy", "biweekly"), lesson.custom)
        assertEquals("✏️ Добавил староста", lesson.custom!!.signed)                  // заместитель подписывается так же
        assertEquals(lesson, Lesson.from(JSONObject(lesson.toJson().toString())))        // кэш расписания не теряет подпись
        val plain = Lesson.from(JSONObject("""{"start":"08:00","end":"09:35","name":"Математика"}"""))
        assertNull(plain.custom)
        assertFalse(plain.toJson().has("custom") && !plain.toJson().isNull("custom"))
        assertEquals("✏️ Добавил староста", LessonCustom(1, "starosta", "once").signed)
    }

    @Test fun listIsReadFromTheBridge() = runBlocking {
        val entries = api().groupLessons("sibsutis", "ИП-514")
        val body = calls.first { it.first == "/api/app/lessons/list" }.second
        assertEquals("sibsutis", body.getString("institution")); assertEquals("ИП-514", body.getString("group"))
        assertEquals(1, entries.size)
        assertEquals("deputy", entries[0].by); assertTrue(entries[0].recurring); assertEquals("2026-10-20", entries[0].next)
    }

    @Test fun saveSendsEveryFieldAndDropsUntilForOneOff() = runBlocking {
        val draft = GroupLessonDraft(name = " Физика ", teacher = " Петров П. П. ", room = "б.1", start = "13:45", end = "15:20",
            repeat = "once", date = "2026-10-14", until = "2026-12-01")
        val saved = api().saveGroupLesson("sibsutis", "ИП-514", draft)
        val body = calls.first { it.first == "/api/app/lessons/save" }.second
        assertEquals("Физика", body.getString("name")); assertEquals("Петров П. П.", body.getString("teacher"))
        assertEquals("", body.getString("until")); assertEquals(0, body.getInt("id")); assertEquals("once", body.getString("repeat"))
        assertEquals(7, saved.id)
        val weekly = draft.copy(repeat = "weekly").toJson()
        assertEquals("2026-12-01", weekly.getString("until"))
    }

    @Test fun deleteCanTargetOneDay() = runBlocking {
        api().deleteGroupLesson("sibsutis", "ИП-514", 4, "2026-10-20")
        api().deleteGroupLesson("sibsutis", "ИП-514", 4)
        val bodies = calls.filter { it.first == "/api/app/lessons/delete" }.map { it.second }
        assertEquals(listOf("2026-10-20", ""), bodies.map { it.getString("day") })
        assertTrue(bodies.all { it.getInt("id") == 4 })
    }

    @Test fun listCaptionsReadWell() {
        val weekly = GroupLessonEntry(4, "Базы данных", "", "", "", "09:50", "11:25", "weekly", "2026-10-13", "2026-12-01", "2026-10-20", "starosta")
        assertTrue(groupLessonWhen(weekly).startsWith("Каждую неделю · "))
        assertTrue(groupLessonWhen(weekly).endsWith("до 1 декабря"))
        val once = weekly.copy(repeat = "once", until = "", date = "2026-10-14")
        assertEquals("ср, 14 октября", groupLessonWhen(once))
        assertEquals("Раз в 2 недели", repeatTitle("biweekly"))
        assertEquals(LocalDate.of(2026, 10, 14), LocalDate.parse(once.date))
    }

    @Test fun leaderOfAnotherUniversityEditsOnlyThere() {
        val leader = RolesState.from(JSONObject("""{"number":5,"badge":"gold","verified":true,"role":"starosta","institution":"nstu","group":"АВТ-111"}"""))
        assertTrue(leader.isLeader); assertEquals("nstu", leader.institution)
        val here = com.timora.nativeapp.state.TimoraUiState(roles = leader, institution = "nstu", group = "АВТ-111")
        assertTrue(here.canEditLessons)
        assertFalse(here.copy(institution = "sibsutis").canEditLessons)            // однофамильная группа в другом вузе — нельзя
        assertFalse(here.copy(group = "").canEditLessons)
        assertFalse(here.copy(group = "АВТ-112").canEditLessons)                   // выбрал в профиле чужую группу — нельзя
        assertTrue(here.copy(group = "авт 111").canEditLessons)                    // написание группы не важно
        assertFalse(here.copy(roles = leader.copy(verified = false)).canEditLessons)
        val old = RolesState.from(JSONObject("""{"number":1,"badge":"gold","verified":true,"role":"starosta","group":"ИП-514"}"""))
        assertTrue(com.timora.nativeapp.state.TimoraUiState(roles = old, institution = "sibsutis", group = "ИП-514").canEditLessons)   // без поля вуза — СибГУТИ
    }

    @Test fun certNotifyIsOnByDefaultAndSynced() {
        assertTrue(UiSettings().certNotify)
        assertTrue(UiSettings.from(JSONObject("{}")).certNotify)                      // у старых сохранённых настроек — тоже включено
        val off = UiSettings().withSynced("certNotify", false)
        assertFalse(off.certNotify); assertFalse(off.synced("certNotify"))
        assertFalse(UiSettings.from(off.toJson()).certNotify)
        assertTrue("certNotify" in UiSettings.syncedKeys)
    }
}
