package com.timora.nativeapp.data

import com.timora.nativeapp.BuildConfig
import java.net.URLDecoder
import java.net.URLEncoder
import java.security.MessageDigest
import java.security.SecureRandom
import java.util.UUID
import okio.ByteString.Companion.toByteString

/**
 * Вход через VK ID (OAuth 2.1 + PKCE), как VKAuth в iOS. Приложение открывает страницу VK ID в браузере,
 * VK возвращает код на адрес `vk<APP_ID>://vk.com/blank.html`, а обмен кода на профиль делает наш сервер
 * (`POST /api/vk/exchange`) — client_secret в приложении не хранится. Перехватить код чужому приложению
 * бесполезно: без verifier, который остаётся на телефоне, сервер VK его не примет.
 */
object VkId {
    val appId: String get() = BuildConfig.VK_APP_ID
    val redirectUri: String get() = "vk$appId://vk.com/blank.html"

    data class Request(val verifier: String, val state: String, val url: String)

    sealed interface Callback {
        data class Code(val code: String, val vkDeviceId: String) : Callback
        data class Failed(val message: String) : Callback
        data object Cancelled : Callback
    }

    fun newRequest(random: SecureRandom = SecureRandom(), state: String = UUID.randomUUID().toString()): Request {
        val verifier = base64Url(ByteArray(64).also(random::nextBytes))
        val challenge = base64Url(MessageDigest.getInstance("SHA-256").digest(verifier.toByteArray()))
        val query = listOf("response_type" to "code", "client_id" to appId, "redirect_uri" to redirectUri,
            "code_challenge" to challenge, "code_challenge_method" to "S256", "state" to state, "scope" to "vkid.personal_info")
            .joinToString("&") { (key, value) -> key + "=" + URLEncoder.encode(value, "UTF-8") }
        return Request(verifier, state, "https://id.vk.com/authorize?$query")
    }

    /** Разбор возврата из VK ID. Чужой state — ответ не на наш запрос, код не используем. */
    fun parse(callback: String, expectedState: String): Callback {
        if (callback.substringBefore('?') != redirectUri) return Callback.Failed("Некорректный адрес возврата из ВК.")
        val query = callback.substringAfter('?', "").substringBefore('#')
        val pairs = try {
            query.split('&').filter { '=' in it }.map {
                URLDecoder.decode(it.substringBefore('='), "UTF-8") to URLDecoder.decode(it.substringAfter('='), "UTF-8")
            }
        } catch (_: IllegalArgumentException) {
            return Callback.Failed("Не удалось разобрать ответ VK ID.")
        }
        val params = pairs.toMap()
        if (params.size != pairs.size || expectedState.isBlank() || params["state"] != expectedState)
            return Callback.Failed("Ответ VK ID не прошёл проверку — начните вход заново.")
        params["error"]?.let { error ->
            return if (error == "access_denied" || error == "cancelled") Callback.Cancelled
            else Callback.Failed(params["error_description"]?.takeIf(String::isNotBlank) ?: "ВКонтакте не подтвердил вход")
        }
        val code = params["code"]?.takeIf(String::isNotBlank) ?: return Callback.Failed("VK ID не вернул код авторизации.")
        val device = params["device_id"]?.takeIf(String::isNotBlank)
            ?: return Callback.Failed("VK ID не вернул идентификатор устройства. Повторите вход.")
        return Callback.Code(code, device)
    }

    fun isCallback(uri: String) = uri.startsWith("vk$appId://")

    /** base64url без «=» (RFC 7636). java.util.Base64 появился только в Android 8, а приложение работает с Android 6. */
    private fun base64Url(bytes: ByteArray) = bytes.toByteString().base64Url().trimEnd('=')
}
