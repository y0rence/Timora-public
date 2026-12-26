package com.timora.nativeapp.data

import org.json.JSONObject
import org.junit.Assert.*
import org.junit.Test

/** 01.10: «Войти через Timora» — код из ссылки и ответы сервера. */
class ConnectedAppsTest {
    @Test fun codeFromLinkIsCleaned() {
        assertEquals("ABCD-EF23", ConnectInfo.cleanCode("abcd-ef23"))
        assertEquals("ABCD-EF23", ConnectInfo.cleanCode("ABCDEF23"))
        assertNull(ConnectInfo.cleanCode("bad"))
        assertNull(ConnectInfo.cleanCode("АБВГДЕЖЗ"))                     // только латиница и цифры
        assertNull(ConnectInfo.cleanCode(null))
    }

    @Test fun serverAnswersAreParsed() {
        val info = ConnectInfo.from(JSONObject("""{"code": "ABCD-EF23", "app": "Бот расписания",
            "scopes": ["profile"], "scopeTitles": ["имя, группа и вуз"], "expiresIn": 590}"""))
        assertEquals("Бот расписания", info.app)
        assertEquals(listOf("имя, группа и вуз"), info.scopeTitles)
        val app = ConnectedApp.from(JSONObject("""{"id": "a1b2c3d4", "app": "Сайт группы", "scopes": ["schedule"],
            "scopeTitles": ["расписание вашей группы"], "connectedAt": 1790000000.5, "lastUsedAt": null}"""))
        assertEquals(1790000000L, app.connectedAt)
        assertEquals("Сайт группы", app.app)
    }
}
