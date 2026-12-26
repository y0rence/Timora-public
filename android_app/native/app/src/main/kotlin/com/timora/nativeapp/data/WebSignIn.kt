package com.timora.nativeapp.data

import java.net.URLDecoder

/**
 * Возврат из браузера после входа через Google или Яндекс ID: `timora://oauth/<провайдер>?state=…&code=…`
 * (или `&error=cancelled`). Код — наш одноразовый, не код провайдера: без токена сессии этого устройства
 * и state, который приложение сохранило перед входом, сервер его не примет (`/api/oauth/finish`).
 */
object WebSignIn {
    data class Callback(val provider: String, val state: String, val code: String, val error: String?)

    fun isCallback(uri: String) = uri.startsWith("timora://oauth/")

    fun parse(uri: String): Callback? {
        if (!isCallback(uri)) return null
        val provider = uri.removePrefix("timora://oauth/").substringBefore('?').substringBefore('/').lowercase()
        val query = uri.substringAfter('?', "").substringBefore('#')
        val values = query.split('&').filter { '=' in it }.associate {
            URLDecoder.decode(it.substringBefore('='), "UTF-8") to URLDecoder.decode(it.substringAfter('='), "UTF-8")
        }
        val state = values["state"].orEmpty()
        if (state.isBlank()) return null
        return Callback(provider, state, values["code"].orEmpty(), values["error"]?.ifBlank { null })
    }
}
