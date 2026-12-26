package com.timora.nativeapp.data

import org.junit.Assert.*
import org.junit.Test

class ConsentPolicyTest {
    @Test fun serverConsentMeansDoNotAskEvenOnANewPhone() {
        assertEquals(ConsentPolicy.Decision.SKIP, ConsentPolicy.decide(true, "", "p1"))
        assertEquals(ConsentPolicy.Decision.SKIP, ConsentPolicy.decide(true, "someone-else", "p1"))
    }
    @Test fun noConsentAnywhereAsks() {
        assertEquals(ConsentPolicy.Decision.ASK, ConsentPolicy.decide(false, "", "p1"))
        assertEquals(ConsentPolicy.Decision.ASK, ConsentPolicy.decide(false, "p2", "p1"))     // отметка другого аккаунта — не наша
    }
    @Test fun localAcceptanceOfThisAccountIsReUploadedNotAskedAgain() {
        assertEquals(ConsentPolicy.Decision.SKIP_AND_UPLOAD, ConsentPolicy.decide(false, "p1", "p1"))
    }
    @Test fun requiredDocumentsMatchTheServer() {
        assertEquals(listOf("terms", "privacy", "personal-data"), ConsentPolicy.DOCUMENTS)
        assertTrue(Regex("""\d{4}-\d{2}-\d{2}""").matches(ConsentPolicy.VERSION))
    }
}
