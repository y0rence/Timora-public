package com.timora.nativeapp.state

import com.timora.nativeapp.data.*
import kotlinx.coroutines.CancellationException
import kotlinx.coroutines.CoroutineScope
import kotlinx.coroutines.Dispatchers
import kotlinx.coroutines.Job
import kotlinx.coroutines.cancelAndJoin
import kotlinx.coroutines.flow.MutableStateFlow
import kotlinx.coroutines.flow.asStateFlow
import kotlinx.coroutines.flow.update
import kotlinx.coroutines.launch
import kotlinx.coroutines.withContext
import org.json.JSONArray
import org.json.JSONObject
import java.util.UUID

data class MindMessage(
    val user: Boolean, val text: String, val labels: List<String> = emptyList(),
    val voice: Boolean = false, val id: String = UUID.randomUUID().toString(),
    val time: Long = System.currentTimeMillis(),
) {
    fun toJson() = json("user" to user, "text" to text, "labels" to JSONArray(labels),
        "voice" to voice, "id" to id, "time" to time)

    companion object {
        fun from(value: JSONObject): MindMessage {
            val labels = value.optJSONArray("labels") ?: JSONArray()
            return MindMessage(value.optBoolean("user"), value.optString("text"),
                List(labels.length()) { labels.optString(it) }, value.optBoolean("voice"),
                value.getString("id"), value.optLong("time"))
        }
    }
}

data class MindUiState(
    val messages: List<MindMessage> = emptyList(),
    val capabilities: MindCapabilities? = null,
    val model: String = "",
    val remaining: Int? = null,
    val streaming: Boolean = false,
    val loading: Boolean = false,
    val ready: Boolean = false,
    val error: String? = null,
) {
    val selectedModel get() = capabilities?.models?.firstOrNull { it.id == model } ?: capabilities?.models?.firstOrNull()
}

class MindStore(private val api: TimoraApi, private val store: SecretStore, private val scope: CoroutineScope) {
    private val data = MutableStateFlow(MindUiState())
    val state = data.asStateFlow()
    private var reply: Job? = null
    private var availability: Job? = null
    private var historyWrites: Job? = null

    suspend fun restore() {
        val restored = withContext(Dispatchers.IO) {
            val messages = runCatching {
                JSONArray(store.get("mind.history") ?: "[]").objects().map(MindMessage::from).takeLast(40)
            }.getOrDefault(emptyList())
            MindUiState(messages = messages, model = store.get("mind.model").orEmpty(), ready = true)
        }
        data.value = restored
    }

    fun refresh() {
        if (availability?.isActive == true) return
        availability = scope.launch {
            data.update { it.copy(loading = true, error = null) }
            try {
                val capabilities = api.mindCapabilities()
                data.update { it.copy(capabilities = capabilities) }
                if (capabilities.enabled) refreshLimit()
            } catch (error: ApiException) {
                data.update { it.copy(error = error.message) }
            } finally {
                data.update { it.copy(loading = false) }
            }
        }
    }

    private suspend fun refreshLimit() {
        try {
            val value = api.mindLimits()
            data.update { it.copy(remaining = value.optInt("remaining", -1).takeIf { count -> count >= 0 }) }
        } catch (_: ApiException) {
            // A quota read failure should not hide the chat or replace the last known balance.
        }
    }

    fun choose(id: String) {
        val snapshot = data.value
        if (snapshot.streaming || snapshot.capabilities?.models?.none { it.id == id } != false) return
        data.update { it.copy(model = id) }
        save()
    }

    fun send(text: String, attachments: List<MindAttachment>, voice: Boolean): Boolean {
        val snapshot = data.value
        val question = text.trim().take(12_000)
        val model = snapshot.selectedModel
        if (!snapshot.ready || reply?.isActive == true || snapshot.capabilities?.enabled != true || model == null ||
            (snapshot.remaining ?: Int.MAX_VALUE) < model.cost) return false
        if (question.length < 2 && attachments.isEmpty()) return false
        if (attachments.size > MindAttachmentCount || attachments.sumOf { it.encoded.length } > MindEncodedBytes ||
            attachments.isNotEmpty() && !snapshot.capabilities.attachments) return false

        val pending = MindMessage(user = false, text = "")
        val messages = snapshot.messages.takeLast(38) +
            MindMessage(user = true, text = question, labels = attachments.map { it.name }, voice = voice) + pending
        data.update { it.copy(messages = messages, streaming = true, error = null) }
        save()
        reply = scope.launch {
            val buffer = StringBuilder()
            var lastFrame = 0L
            var failure: String? = null
            try {
                val body = withContext(Dispatchers.Default) {
                    val history = snapshot.messages.filter { it.text.isNotBlank() }.takeLast(10).map {
                        json("role" to if (it.user) "user" else "assistant", "text" to it.text.take(12_000))
                    }
                    json("question" to question.ifBlank { "Разбери вложение и помоги с ним." },
                        "model" to model.id, "history" to JSONArray(history),
                        "attachments" to JSONArray(attachments.map(MindAttachment::toJson)))
                }
                api.streamMind(body).collect { delta ->
                    buffer.append(delta)
                    val now = System.nanoTime()
                    if (now - lastFrame >= 70_000_000L) {
                        updateReply(pending, buffer.toString())
                        lastFrame = now
                    }
                }
                if (buffer.isBlank()) failure = "Mind не вернула текст ответа"
            } catch (error: ApiException) {
                failure = error.message
                if (error.code == 429) data.update { it.copy(remaining = 0) }
            } finally {
                if (data.value.messages.lastOrNull()?.id == pending.id) {
                    updateReply(pending, buffer.toString(), finished = true, error = failure)
                    save()
                }
            }
            refreshLimit()
        }
        return true
    }

    private fun updateReply(pending: MindMessage, text: String, finished: Boolean = false, error: String? = null) {
        data.update {
            if (it.messages.lastOrNull()?.id != pending.id) it
            else it.copy(messages = it.messages.dropLast(1) +
                listOfNotNull(pending.copy(text = text).takeUnless { text.isBlank() && finished }),
                streaming = !finished, error = error)
        }
    }

    fun stop() { reply?.cancel() }

    fun clear() {
        stop()
        data.update { it.copy(messages = emptyList(), streaming = false, error = null) }
        save()
    }

    suspend fun reset() {
        reply?.cancelAndJoin()
        availability?.cancelAndJoin()
        historyWrites?.join()
        data.value = MindUiState(ready = true)
    }

    private fun save() {
        val snapshot = data.value
        val previous = historyWrites
        historyWrites = scope.launch {
            previous?.join()
            withContext(Dispatchers.IO) {
                try {
                    store.put("mind.history", JSONArray(snapshot.messages.filter { it.text.isNotBlank() || it.labels.isNotEmpty() }
                        .map(MindMessage::toJson)).toString())
                    store.put("mind.model", snapshot.model)
                } catch (error: CancellationException) {
                    throw error
                } catch (_: Exception) {
                    data.update { it.copy(error = "Не удалось сохранить историю Mind на устройстве") }
                }
            }
        }
    }
}
