package com.timora.nativeapp.data

import org.junit.Assert.*
import org.junit.Test
import java.io.File

class AppUpdateTest {
    private fun release(version: String = "1.9.0", bytes: Long = 3_020_062) =
        AppRelease(version, "/downloads/Timora-Android-$version.apk", "ab".repeat(32), bytes, "Кнопка обновления")

    private fun manifest(version: String = "1.9.0", url: String = "/downloads/Timora-Android-1.9.0.apk", sha: String = "ab".repeat(32)) =
        """{"version":"$version","url":"$url","sha256":"$sha","bytes":3020062,"notes":"Кнопка обновления"}"""

    @Test fun versionsCompareAsNumberChains() {
        assertTrue(isNewer("1.10.0", "1.9.0"))
        assertTrue(isNewer("1.9.1", "1.9.0"))
        assertTrue(isNewer("2.0", "1.99.9"))
        assertFalse(isNewer("1.9.0", "1.9.0"))
        assertFalse(isNewer("1.9", "1.9.0"))
        assertFalse(isNewer("1.9.0", "1.9"))
        assertFalse(isNewer("1.8.2", "1.9.0"))
        assertEquals(listOf(1, 9, 0), versionParts("1.9.0"))
        assertNull(versionParts("1.9.0-beta"))
        assertNull(versionParts(""))
        assertNull(versionParts("1..0"))
    }

    @Test fun garbageNeverCountsAsANewerVersion() {
        // Манифест с чепухой вместо номера не заставляет качать «обновление».
        assertFalse(isNewer("", "1.9.0"))
        assertFalse(isNewer("latest", "1.9.0"))
        assertFalse(isNewer("1.9.0-beta", "1.9.0"))
        // А вот номер самой сборки не разобрался — новой считаем любую корректную: обновиться вернее, чем застрять.
        assertTrue(isNewer("1.8.2", "dev"))
    }

    @Test fun manifestIsParsedAndMistakesAreRejected() {
        assertEquals(release(), AppRelease.parse(manifest()))
        assertEquals("Timora-Android-1.9.0.apk", release().fileName)
        for (bad in listOf("{}", "not json", manifest(version = "1.9.0-beta"), manifest(version = "latest"),
                           manifest(url = "https://evil.example/Timora-Android-1.9.0.apk"),
                           manifest(url = "/api/downloads/Timora-Android-1.9.0.apk"),
                           manifest(url = "/downloads/../Timora-Android-1.9.0.apk"),
                           manifest(url = "/downloads/установщик.apk"), manifest(sha = "abc"))) {
            assertNull(bad, AppRelease.parse(bad))
        }
        val bare = AppRelease.parse("""{"version":"1.9.0","url":"/downloads/Timora-Android-1.9.0.apk","sha256":"${"ab".repeat(32)}","bytes":-5}""")!!
        assertEquals("", bare.notes)
        assertEquals(0L, bare.bytes)
    }

    @Test fun cardOffersOneActionAtATime() {
        assertEquals(AppUpdateAction.CHECK, actionFor(AppUpdateState()))
        assertEquals(AppUpdateAction.CHECK, actionFor(AppUpdateState(upToDate = true)))
        assertEquals(AppUpdateAction.CHECK, actionFor(AppUpdateState(required = true)))
        assertEquals(AppUpdateAction.DOWNLOAD, actionFor(AppUpdateState(release = release())))
        assertEquals(AppUpdateAction.INSTALL, actionFor(AppUpdateState(release = release(), downloaded = true)))
        assertEquals(AppUpdateAction.NONE, actionFor(AppUpdateState(release = release(), downloading = true)))
        assertEquals(AppUpdateAction.NONE, actionFor(AppUpdateState(release = release(), checking = true)))
        assertEquals(AppUpdateAction.NONE, actionFor(AppUpdateState(checking = true)))
        // Ошибка кнопки не убирает: пусть нажмут ещё раз.
        assertEquals(AppUpdateAction.DOWNLOAD, actionFor(AppUpdateState(release = release(), error = "Связь прервалась")))
        assertEquals(AppUpdateAction.INSTALL, actionFor(AppUpdateState(release = release(), downloaded = true, required = true)))
    }

    @Test fun busyCoversBothWaits() {
        assertFalse(AppUpdateState().busy)
        assertTrue(AppUpdateState(checking = true).busy)
        assertTrue(AppUpdateState(release = release(), downloading = true, progress = 0.4f).busy)
        assertFalse(AppUpdateState(release = release(), downloaded = true).busy)
    }

    @Test fun sizeIsShownWithoutFalsePrecision() {
        assertEquals("3 МБ", sizeText(3_020_062))
        assertEquals("12 МБ", sizeText(12_582_912))
        assertEquals("830 КБ", sizeText(850_000))
        assertEquals("0 КБ", sizeText(0))
    }

    @Test fun fileDigestIsTheSha256OfItsBytes() {
        val file = File.createTempFile("timora-update", ".apk")
        try {
            file.writeBytes("new build".toByteArray())
            assertEquals("9893f46b04f2b89047dac4860978f401114b41f20aedf9abac1a7bb218496321", sha256(file))
            file.appendBytes("!".toByteArray())
            assertNotEquals("9893f46b04f2b89047dac4860978f401114b41f20aedf9abac1a7bb218496321", sha256(file))
        } finally {
            file.delete()
        }
    }

    @Test fun outdatedBuildIsToldToUpdate() {
        val error = decodeFailure(426)
        assertEquals(426, error.code)
        assertEquals("Эта версия Timora больше не поддерживается — обновите приложение.", error.message)
        // Скачанный файл не совпал с суммой — ошибка со своим кодом, карточка предложит качать заново.
        assertEquals(HttpTransport.CODE_CORRUPT_FILE, decodeFailure(HttpTransport.CODE_CORRUPT_FILE).code)
        assertEquals(HttpTransport.CORRUPT_FILE, ApiException(HttpTransport.CORRUPT_FILE, HttpTransport.CODE_CORRUPT_FILE).message)
    }

    @Test fun manifestLivesNextToTheApkOnTheSite() {
        // Сборка сайта (tools/build_site.py) кладёт манифест именно сюда, рядом с APK.
        assertEquals("downloads/latest.json", AppUpdates.MANIFEST)
        assertTrue(AppUpdates.CHECK_EVERY_MS >= 24 * 60 * 60 * 1000L)
    }
}
