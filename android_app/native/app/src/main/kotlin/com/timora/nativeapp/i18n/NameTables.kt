package com.timora.nativeapp.i18n

import org.json.JSONArray
import org.json.JSONObject

/**
 * Таблицы букв и имён для языка — те же, что python_backend/translit.py отдаёт мини-аппу (translit.tables).
 * Приложение переводит ФИО буквами языка сразу на телефоне, без сети: правила повторяют i18n.js мини-аппа
 * и проверяются золотыми примерами из Python (NameTranslitTest).
 */
class NameTables(
    val titles: List<Pair<String, String>>,
    val latin: Map<String, String>,
    val extra: Map<String, String>,
    val cons: Map<String, String>,
    val vow: Map<String, List<String>>,
    val final: Map<String, String>,
    val syl: Map<String, Map<String, String>>,
    val nasal: Map<String, String>,
    val names: Map<String, String>,
    val endings: List<Pair<String, String>>,
) {
    companion object {
        val EMPTY = NameTables(emptyList(), emptyMap(), emptyMap(), emptyMap(), emptyMap(), emptyMap(), emptyMap(), emptyMap(), emptyMap(), emptyList())

        fun from(json: JSONObject?): NameTables {
            if (json == null) return EMPTY
            return NameTables(
                titles = pairs(json.optJSONArray("titles")),
                latin = strings(json.optJSONObject("latin")),
                extra = strings(json.optJSONObject("extra")),
                cons = strings(json.optJSONObject("cons")),
                vow = lists(json.optJSONObject("vow")),
                final = strings(json.optJSONObject("final")),
                syl = nested(json.optJSONObject("syl")),
                nasal = strings(json.optJSONObject("nasal")),
                names = strings(json.optJSONObject("names")),
                endings = pairs(json.optJSONArray("endings")),
            )
        }

        private fun strings(obj: JSONObject?): Map<String, String> {
            if (obj == null) return emptyMap()
            val out = HashMap<String, String>(obj.length() * 2)
            for (key in obj.keys()) out[key] = obj.optString(key)
            return out
        }

        private fun lists(obj: JSONObject?): Map<String, List<String>> {
            if (obj == null) return emptyMap()
            val out = HashMap<String, List<String>>()
            for (key in obj.keys()) {
                val array = obj.optJSONArray(key)
                // В китайском гласная — одна строка, в хинди — пара (отдельная и знак при согласной).
                out[key] = if (array != null) List(array.length()) { array.optString(it) } else listOf(obj.optString(key))
            }
            return out
        }

        private fun nested(obj: JSONObject?): Map<String, Map<String, String>> {
            if (obj == null) return emptyMap()
            val out = HashMap<String, Map<String, String>>()
            for (key in obj.keys()) out[key] = strings(obj.optJSONObject(key))
            return out
        }

        private fun pairs(array: JSONArray?): List<Pair<String, String>> {
            if (array == null) return emptyList()
            return List(array.length()) { index ->
                val item = array.optJSONArray(index)
                (item?.optString(0) ?: "") to (item?.optString(1) ?: "")
            }
        }
    }
}
