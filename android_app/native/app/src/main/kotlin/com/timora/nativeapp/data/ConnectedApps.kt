package com.timora.nativeapp.data

import org.json.JSONObject

/**
 * «Войти через Timora»: стороннее приложение (бот, сайт) показывает код и ссылку timora://connect?code=ABCD-EFGH.
 * Студент вошёл в Timora любым способом и здесь решает, дать ли доступ. Пароли приложение не видит.
 */
data class ConnectInfo(val code: String, val app: String, val scopeTitles: List<String>) {
    companion object {
        fun from(j: JSONObject) = ConnectInfo(j.text("code"), j.text("app"), j.strings("scopeTitles"))

        /** Код из ссылки: 8 латинских букв и цифр, «ABCD-EFGH»; иначе null. */
        fun cleanCode(raw: String?): String? {
            val letters = raw.orEmpty().uppercase().filter { it in 'A'..'Z' || it in '0'..'9' }
            return if (letters.length == 8) letters.take(4) + "-" + letters.drop(4) else null
        }
    }
}

data class ConnectedApp(val id: String, val app: String, val scopeTitles: List<String>, val connectedAt: Long) {
    companion object {
        fun from(j: JSONObject) = ConnectedApp(j.text("id"), j.text("app"), j.strings("scopeTitles"), j.optDouble("connectedAt", 0.0).toLong())
    }
}
