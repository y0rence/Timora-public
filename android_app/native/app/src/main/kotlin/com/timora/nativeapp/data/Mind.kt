package com.timora.nativeapp.data

import kotlinx.coroutines.CancellationException
import okhttp3.ResponseBody
import org.json.JSONArray
import org.json.JSONObject

internal const val MindAttachmentCount = 4
internal const val MindFileBytes = 6 * 1024 * 1024
internal const val MindEncodedBytes = 11 * 1024 * 1024

private const val MindResponseChars = 100_000

data class MindAttachment(val name: String, val mime: String, val encoded: String) {
    val isImage get() = mime.startsWith("image/")
    internal fun toJson() = json("name" to name, "mime" to mime, "data" to encoded,
        "kind" to if (isImage) "image" else "file")
}

data class MindModel(val id: String, val cost: Int) {
    val title get() = when (id) {
        "claude-haiku-5-5" -> "Claude Haiku 5.5"
        "gemini-3.8-flash" -> "Gemini 3.8 Flash"
        "qwen3.8-max" -> "Qwen 3.8 Max"
        else -> id
    }
}

data class MindCapabilities(val enabled: Boolean, val attachments: Boolean, val models: List<MindModel>) {
    companion object {
        fun from(reply: JSONObject): MindCapabilities {
            val costs = reply.optJSONObject("modelCosts")
            val models = reply.optJSONArray("models") ?: JSONArray()
            return MindCapabilities(reply.optBoolean("enabled"), reply.optBoolean("attachments"),
                List(models.length()) { models.optString(it) }.filter(String::isNotBlank).distinct()
                    .map { MindModel(it, costs?.optInt(it, 1)?.coerceAtLeast(1) ?: 1) })
        }
    }
}

/** A response is complete only after the terminal event. A closed socket can leave a partial answer. */
internal fun readMindEvents(body: ResponseBody, emit: (String) -> Unit) {
    val source = body.source()
    var total = 0
    var eventBytes = 0
    val data = StringBuilder()
    while (!source.exhausted()) {
        val line = source.readUtf8LineStrict(128 * 1024)
        eventBytes += line.length
        if (eventBytes > 128 * 1024) throw ApiException("Ответ Mind слишком большой")
        if (line.isNotEmpty()) {
            if (line.startsWith("data:")) {
                if (data.isNotEmpty()) data.append('\n')
                data.append(line.substring(5).removePrefix(" "))
            }
            continue
        }
        eventBytes = 0
        if (data.isEmpty()) continue
        val packet = data.toString()
        data.clear()
        if (packet == "[DONE]") return
        val event = JSONObject(packet)
        when (event.optString("error")) {
            "" -> Unit
            "limit" -> throw ApiException("Лимит Mind исчерпан", 429)
            else -> throw ApiException("Модель сейчас не отвечает. Попробуйте ещё раз.")
        }
        val text = event.optString("delta")
        total += text.length
        if (total > MindResponseChars) throw ApiException("Ответ Mind слишком большой")
        if (text.isNotEmpty()) emit(text)
    }
    throw ApiException("Связь с Mind прервалась. Попробуйте ещё раз.", offline = true)
}

internal fun mindStreamFailure(error: Exception): Exception = when (error) {
    is ApiException, is CancellationException -> error
    else -> ApiException("Связь с Mind прервалась. Попробуйте ещё раз.", offline = true)
}
