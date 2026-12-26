package com.timora.nativeapp.data

import org.json.JSONObject
import org.junit.Assert.*
import org.junit.Test

/** 29.09: вход через Google и Яндекс ID, статусы справок, реклама для тёмной темы и провайдеры в профиле. */
class SignInAndAdsTest {
    @Test fun browserReturnAfterGoogleOrYandexIsParsed() {
        val ok = WebSignIn.parse("timora://oauth/google?state=abc%2Bdef&code=one-time")
        assertEquals(WebSignIn.Callback("google", "abc+def", "one-time", null), ok)
        val cancelled = WebSignIn.parse("timora://oauth/yandex?state=s1&error=cancelled")
        assertEquals("cancelled", cancelled?.error)
        assertEquals("yandex", cancelled?.provider)
        // Без state ответ не наш; другие ссылки timora:// — не возврат из входа.
        assertNull(WebSignIn.parse("timora://oauth/google?code=x"))
        assertFalse(WebSignIn.isCallback("timora://schedule"))
    }

    @Test fun certificateStatusesAreSubmittedProcessingReady() {
        assertEquals(listOf("Подана", "Принята в обработку", "Готова"), CertificateStage.steps.map { it.title })
        assertEquals(3, CertificateStage.ISSUED.step)
        assertEquals(listOf(CertificateStage.SUBMITTED, CertificateStage.REJECTED), CertificateStage.timeline(CertificateStage.REJECTED))
        assertEquals(CertificateStage.ISSUED, CertificateStage.timeline(CertificateStage.ISSUED).last())
    }

    @Test fun bannerUsesTheDarkImageOnlyWhenItExists() {
        val both = PromoBanner.from(JSONObject("""{"id":"a","image":"/a.jpg","imageDark":"/ad.jpg","link":"https://x.ru","place":"main","slot":1}"""))
        assertEquals("/ad.jpg", both.imageFor(dark = true))
        assertEquals("/a.jpg", both.imageFor(dark = false))
        val old = PromoBanner.from(JSONObject("""{"id":"b","image":"/b.jpg","link":"https://x.ru","place":"top"}"""))
        assertEquals("/b.jpg", old.imageFor(dark = true))
        // Интервал слотов по умолчанию — 10 секунд, как на сервере.
        assertEquals(10, AdsState.from(JSONObject("""{"adsOff":false,"banners":[]}""")).rotateSeconds)
    }

    @Test fun googleAndYandexAreWebProviders() {
        assertTrue(AuthProvider.GOOGLE.isWeb && AuthProvider.YANDEX.isWeb)
        assertFalse(AuthProvider.VK.isWeb || AuthProvider.TELEGRAM.isWeb)
        assertEquals(listOf("google", "yandex"), listOf(AuthProvider.GOOGLE, AuthProvider.YANDEX).map { it.apiName })
    }
}
