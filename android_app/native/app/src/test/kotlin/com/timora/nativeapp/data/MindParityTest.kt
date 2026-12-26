package com.timora.nativeapp.data

import kotlinx.coroutines.flow.toList
import kotlinx.coroutines.runBlocking
import okhttp3.mockwebserver.Dispatcher
import okhttp3.mockwebserver.MockResponse
import okhttp3.mockwebserver.MockWebServer
import okhttp3.mockwebserver.RecordedRequest
import org.json.JSONObject
import org.junit.Assert.*
import org.junit.Test
import java.util.concurrent.TimeUnit

class MindParityTest {
    @Test fun streamPreservesChunksAndUsesCurrentDeviceSession() = runBlocking {
        MockWebServer().use { server ->
            route(server, "data: {\"delta\":\"Привет\"}\n\ndata: {\"delta\":\"!\"}\n\ndata: [DONE]\n\n")
            val transport = HttpTransport(server.url("/").toString())
            val api = TimoraApi(DeviceSession(session(), transport), transport)
            assertEquals(listOf("Привет", "!"), api.streamMind(json("question" to "Учёба")).toList())
            assertEquals("/api/ai/stream", server.takeRequest(1, TimeUnit.SECONDS)?.path)
        }
    }

    @Test fun interruptedStreamIsNeverMarkedComplete() = runBlocking {
        MockWebServer().use { server ->
            route(server, "data: {\"delta\":\"Начало\"}\n\n")
            val transport = HttpTransport(server.url("/").toString())
            val seen = mutableListOf<String>()
            val error = runCatching { transport.streamMind(json(), "device-test-token").toList(seen) }.exceptionOrNull()
            assertTrue((error as ApiException).offline)
            assertEquals(listOf("Начало"), seen)
        }
    }

    @Test fun serverQuotaStopsTheStream() = runBlocking {
        MockWebServer().use { server ->
            route(server, "data: {\"error\":\"limit\"}\n\ndata: [DONE]\n\n")
            val transport = HttpTransport(server.url("/").toString())
            val error = runCatching { transport.streamMind(json(), "device-test-token").toList() }.exceptionOrNull()
            assertEquals(429, (error as ApiException).code)
        }
    }

    @Test fun emailSignInAndEmailBindingAreSeparateDeviceOperations() = runBlocking {
        MockWebServer().use { server ->
            server.enqueue(MockResponse().setBody("""{"sent":true,"resendAfter":63}"""))
            server.enqueue(MockResponse().setBody("""{"id":"known","emailVerified":true}"""))
            server.enqueue(MockResponse().setBody("""{"sent":false,"already":true}"""))
            val transport = HttpTransport(server.url("/").toString())
            val api = TimoraApi(DeviceSession(session(), transport), transport)
            assertEquals(63, api.requestEmailCode("student@example.org", signIn = true))
            assertEquals("known", api.confirmEmail("student@example.org", "123456", signIn = true).getString("id"))
            assertNull(api.requestEmailCode("student@example.org", signIn = false))
            listOf("/api/auth/email/start", "/api/auth/email/confirm", "/api/account/email/start").forEach { path ->
                val request = server.takeRequest(1, TimeUnit.SECONDS)!!
                assertEquals(path, request.path)
                assertEquals("Bearer device-test-token", request.getHeader("Authorization"))
                val body = JSONObject(request.body.readUtf8())
                assertEquals("test-device", body.getString("device_id"))
                assertEquals("student@example.org", body.getString("email"))
                if (path.endsWith("confirm")) assertEquals("123456", body.getString("code"))
            }
        }
    }

    @Test fun eiosDeviceAndQuizPasswordUseSeparateFields() = runBlocking {
        MockWebServer().use { server ->
            server.enqueue(MockResponse().setBody("""{"attemptId":42}"""))
            val transport = HttpTransport(server.url("/").toString())
            val api = TimoraApi(DeviceSession(session(), transport), transport)
            assertEquals(42, api.eiosContent("quiz/start", "student", "from-account",
                json("quiz" to 12, "quiz_password" to "from-teacher", "password" to "ignored"), readOnly = false).getInt("attemptId"))
            val request = server.takeRequest(1, TimeUnit.SECONDS)!!
            val body = JSONObject(request.body.readUtf8())
            assertEquals("from-account", body.getString("password"))
            assertEquals("from-teacher", body.getString("quiz_password"))
        }
    }

    private fun route(server: MockWebServer, events: String) {
        server.dispatcher = object : Dispatcher() {
            override fun dispatch(request: RecordedRequest): MockResponse {
                if (request.path != "/api/ai/stream") return MockResponse().setResponseCode(404)
                if (request.getHeader("Authorization") != "Bearer device-test-token") return MockResponse().setResponseCode(401)
                if (request.getHeader("Accept") != "text/event-stream") return MockResponse().setResponseCode(400)
                return MockResponse().setHeader("Content-Type", "text/event-stream; charset=utf-8").setChunkedBody(events, 7)
            }
        }
    }

    private fun session() = object : SecretStore {
        private val values = mutableMapOf("device.id" to "test-device", "device.token" to "device-test-token")
        override fun get(name: String) = values[name]
        override fun put(name: String, value: String) { values[name] = value }
        override fun remove(name: String) { values.remove(name) }
        override fun clear() { values.clear() }
    }
}
