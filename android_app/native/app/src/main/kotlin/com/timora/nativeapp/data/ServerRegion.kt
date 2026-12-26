package com.timora.nativeapp.data

/** Человеческое название сервера для настроек: где он стоит. Приложение выбирает адрес само — это лишь подсказка. */
object ServerRegion {
    fun of(url: String): String {
        val host = runCatching { java.net.URI(url).host.orEmpty().lowercase() }.getOrDefault("")
        return when {
            host.isBlank() -> "Сервер"
            host.startsWith("ru.") || host.startsWith("nsk.") || host.contains("novosibirsk") -> "Новосибирск"
            host == "edge.timoraspace.dev" -> "Резервный маршрут"
            host.endsWith("mytimora.ru") || host.endsWith("duckdns.org") || host.endsWith("timoraspace.dev") -> "Нидерланды"
            host == "10.0.2.2" || host == "127.0.0.1" || host == "localhost" -> "Локальный сервер"
            else -> host
        }
    }
    /** «Новосибирск · 35 мс» или просто «Нидерланды», если замера ещё не было. */
    fun describe(url: String, seconds: Double?): String =
        of(url) + (seconds?.let { " · ${Math.max(1L, Math.round(it * 1000))} мс" } ?: "")
}
