package com.timora.nativeapp.data

import com.timora.nativeapp.state.TimoraUiState
import org.json.JSONObject
import org.junit.Assert.*
import org.junit.Test

/** 01.10: реклама по вузам — баннер со списком вузов видят только их студенты, без списка — все. */
class AdsTargetingTest {
    private val ads = AdsState.from(JSONObject("""{"adsOff": false, "rotateSeconds": 10, "banners": [
        {"id": "all", "image": "/a.jpg", "link": "https://example.com/a", "place": "main", "slot": 1, "institutions": []},
        {"id": "nstu", "image": "/n.jpg", "link": "https://example.com/n", "place": "main", "slot": 2, "institutions": ["nstu"]},
        {"id": "top", "image": "/t.jpg", "link": "https://example.com/t", "place": "top", "institutions": ["nstu", "kemsu"]},
        {"id": "old", "image": "/o.jpg", "link": "https://example.com/o", "place": "main", "slot": 3}]}"""))

    @Test fun bannersKeepTheirInstitutions() {
        assertEquals(listOf("nstu", "kemsu"), ads.banners.first { it.id == "top" }.institutions)
        assertTrue(ads.banners.first { it.id == "old" }.institutions.isEmpty())       // старый баннер — для всех
        val restored = PromoBanner.from(ads.banners.first { it.id == "nstu" }.toJson())
        assertEquals(listOf("nstu"), restored.institutions)
        assertTrue(restored.isShownFor("nstu"))
        assertFalse(restored.isShownFor("sibsutis"))
    }

    @Test fun homeShowsOnlyAdsOfTheChosenInstitution() {
        val sibsutis = TimoraUiState(institution = "sibsutis", ads = ads)
        assertEquals(setOf("all", "old"), sibsutis.mainPromos.map { it.id }.toSet())
        assertNull(sibsutis.topPromo)
        val nstu = sibsutis.copy(institution = "nstu")                      // смена вуза — без нового запроса
        assertEquals(setOf("all", "nstu", "old"), nstu.mainPromos.map { it.id }.toSet())
        assertEquals("top", nstu.topPromo?.id)
        assertTrue(nstu.copy(ads = ads.copy(adsOff = true)).mainPromos.isEmpty())
    }
}
