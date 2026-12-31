package com.timora.nativeapp.data

import kotlinx.coroutines.*
import okhttp3.mockwebserver.MockResponse
import okhttp3.mockwebserver.MockWebServer
import org.json.JSONObject
import org.junit.Assert.*
import org.junit.Test
import java.time.LocalDate
import java.util.concurrent.ConcurrentHashMap
import java.util.concurrent.atomic.AtomicInteger

private class MemoryStore : SecretStore {
    private val values = ConcurrentHashMap<String, String>()
    override fun get(name: String) = values[name]
    override fun put(name: String, value: String) { values[name] = value }
    override fun remove(name: String) { values.remove(name) }
    override fun clear() = values.clear()
}

class ContractsTest {
    @Test fun concurrentExpiredTokensShareOneRenewal() = runBlocking {
        val server = MockWebServer()
        try {
            server.enqueue(MockResponse().setBody("{\"token\":\"new-token\"}"))
            val store = MemoryStore().apply { put("device.id", "test-device"); put("device.token", "old-token") }
            val session = DeviceSession(store, HttpTransport(server.url("/").toString()))
            assertEquals("old-token", session.ensure())
            val tokens = (1..12).map { async { session.renew("old-token") } }.awaitAll()
            assertEquals(List(12) { "new-token" }, tokens)
            assertEquals(1, server.requestCount)
            val request = server.takeRequest()
            assertEquals("/api/session/start", request.path)
            assertEquals("Bearer old-token", request.getHeader("Authorization"))
            assertEquals("new-token", store.get("device.token"))
        } finally { server.shutdown() }
    }
    @Test fun failedRenewalPreservesPreviousDeviceProof() = runBlocking {
        val server = MockWebServer()
        try {
            server.enqueue(MockResponse().setResponseCode(503))
            val store = MemoryStore().apply { put("device.id", "test-device"); put("device.token", "old-token") }
            val session = DeviceSession(store, HttpTransport(server.url("/").toString()))
            session.ensure()
            try { session.renew("old-token"); fail("Expected failure") } catch (_: ApiException) { }
            assertEquals("old-token", store.get("device.token"))
            assertEquals("test-device", store.get("device.id"))
        } finally { server.shutdown() }
    }
    @Test fun accountDeletionIsNeverReplayedOnUnauthorized() = runBlocking {
        val server = MockWebServer()
        try {
            server.enqueue(MockResponse().setResponseCode(401))
            val store = MemoryStore().apply { put("device.id", "test-device"); put("device.token", "old-token") }
            val transport = HttpTransport(server.url("/").toString())
            val api = TimoraApi(DeviceSession(store, transport), transport)
            try { api.forgetAccount(); fail("Expected unauthorized") } catch (e: ApiException) { assertEquals(401, e.code) }
            assertEquals(1, server.requestCount)
            assertEquals("/api/account/forget", server.takeRequest().path)
        } finally { server.shutdown() }
    }
    @Test fun readOnlyRequestRenewsOnceThenUsesTheNewToken() = runBlocking {
        val server = MockWebServer()
        try {
            server.enqueue(MockResponse().setResponseCode(401).setBody("""{"detail":"session token required"}"""))
            server.enqueue(MockResponse().setBody("{\"token\":\"renewed-token\"}"))
            server.enqueue(MockResponse().setBody("{\"items\":[{\"id\":\"sibsutis\",\"name\":\"СибГУТИ\"}]}"))
            val store = MemoryStore().apply { put("device.id", "test-device"); put("device.token", "old-token") }
            val transport = HttpTransport(server.url("/").toString())
            val result = TimoraApi(DeviceSession(store, transport), transport).institutions()
            assertEquals("sibsutis", result.single().id)
            assertEquals("Bearer old-token", server.takeRequest().getHeader("Authorization"))
            assertEquals("/api/session/start", server.takeRequest().path)
            assertEquals("Bearer renewed-token", server.takeRequest().getHeader("Authorization"))
            assertEquals(3, server.requestCount)
        } finally { server.shutdown() }
    }
    @Test fun certificateOrderRequiresConfirmedKindAmountAndStatus() = runBlocking {
        val server = MockWebServer()
        try {
            val store = MemoryStore().apply { put("device.id", "device"); put("device.token", "token") }
            val transport = HttpTransport(server.url("/").toString())
            val api = TimoraApi(DeviceSession(store, transport), transport)
            val ok = """{"ok":true,"items":[{"id":"1","text":"По месту требования","amount":"2","stage":"submitted"}]}"""
            for (reply in listOf("""{"ok":true,"items":[]}""", ok.replace("submitted", "rejected"),
                    ok.replace("2", "1"), ok.replace("true", "false"), ok.replace("По месту требования", "История приказов"))) {
                server.enqueue(MockResponse().setBody(reply))
                try { api.orderCertificate("По месту требования", 2, "student", "pass"); fail("Unconfirmed order") }
                catch (_: ApiException) {}
            }
            server.enqueue(MockResponse().setBody(ok))
            assertEquals("1", api.orderCertificate("По месту требования", 2, "student", "pass").single().id)
            assertEquals(6, server.requestCount)
        } finally { server.shutdown() }
    }
    @Test fun certificatesSendOnlyExplicitStudentCredentials() = runBlocking {
        val server = MockWebServer()
        try {
            server.enqueue(MockResponse().setBody("{\"items\":[]}"))
            val store = MemoryStore().apply { put("device.id", "test-device"); put("device.token", "test-token") }
            val transport = HttpTransport(server.url("/").toString())
            TimoraApi(DeviceSession(store, transport), transport).certificates("student", "test-password")
            val request = server.takeRequest()
            assertEquals("POST", request.method)
            assertEquals("/api/certificates/list", request.path)
            val body = JSONObject(request.body.readUtf8())
            assertEquals("student", body.getString("login")); assertEquals("test-password", body.getString("password"))
        } finally { server.shutdown() }
    }
    @Test fun logicalAccountFailureCannotBePresentedAsSuccess() = runBlocking {
        val server = MockWebServer()
        try {
            server.enqueue(MockResponse().setBody("{\"ok\":false}"))
            server.enqueue(MockResponse().setBody("{\"id\":\"\",\"error\":\"sync failed\"}"))
            val store = MemoryStore().apply { put("device.id", "test-device"); put("device.token", "test-token") }
            val transport = HttpTransport(server.url("/").toString())
            val api = TimoraApi(DeviceSession(store, transport), transport)
            try { api.forgetAccount(); fail("Deletion requires ok=true") } catch (_: ApiException) { }
            try { api.syncAccount(Account("Test"), "ИП-514"); fail("Sync requires profile id") } catch (_: ApiException) { }
            assertEquals("test-token", store.get("device.token"))
        } finally { server.shutdown() }
    }
    @Test fun scheduleCoalescesRequestsAndSeparatesInstitutions() = runBlocking {
        val count = AtomicInteger()
        val repo = ScheduleRepository(this, MemoryStore(), fetch = { key ->
            count.incrementAndGet(); delay(20)
            listOf(Lesson("09:00", "10:30", key.institution))
        })
        val key = ScheduleKey("sibsutis", "ИП-514", LocalDate.of(2026, 9, 12))
        val results = (1..8).map { async { repo.load(key) } }.awaitAll()
        assertEquals(1, count.get()); assertTrue(results.all { it.single().name == "sibsutis" })
        assertEquals("nstu", repo.load(key.copy(institution = "nstu")).single().name)
        assertEquals(2, count.get())
        assertEquals("sibsutis", repo.cached(key)?.single()?.name)
    }
    @Test fun clearingScheduleCancelsInflightAndPreventsCacheResurrection() = runBlocking {
        val entered = CompletableDeferred<Unit>(); val scope = CoroutineScope(SupervisorJob() + Dispatchers.Default)
        try {
            val repo = ScheduleRepository(scope, MemoryStore(), fetch = { entered.complete(Unit); awaitCancellation() })
            val key = ScheduleKey("sibsutis", "ИП-514", LocalDate.now())
            val pending = async { repo.load(key) }
            entered.await(); repo.clear(); pending.join()
            assertTrue(pending.isCancelled); assertNull(repo.cached(key))
        } finally { scope.cancel() }
    }
    @Test fun changingInstitutionCancelsNetworkQueueButKeepsOfflineDays() = runBlocking {
        val entered = CompletableDeferred<Unit>(); val scope = CoroutineScope(SupervisorJob() + Dispatchers.Default)
        try {
            val repo = ScheduleRepository(scope, MemoryStore(), fetch = { key ->
                if (key.institution == "waiting") { entered.complete(Unit); awaitCancellation() }
                listOf(Lesson("09:00", "10:30", key.institution))
            })
            val saved = ScheduleKey("sibsutis", "ИП-514", LocalDate.now())
            repo.load(saved)
            val pending = async { repo.load(saved.copy(institution = "waiting")) }
            entered.await(); repo.cancelPending(); pending.join()
            assertTrue(pending.isCancelled)
            assertEquals("sibsutis", repo.cached(saved)?.single()?.name)
            assertEquals("nstu", repo.load(saved.copy(institution = "nstu")).single().name)
        } finally { scope.cancel() }
    }
    @Test fun straightMapFallbackIsPreservedAsSuch() {
        val route = RoutePlan.from(JSONObject("{\"geometry\":[[55.0,82.9],[55.1,83.0]],\"engine\":\"straight\",\"note\":\"Маршрутизатор недоступен\"}"))
        assertEquals("straight", route.engine); assertFalse(route.note.isBlank()); assertEquals(2, route.geometry.size)
    }
}
