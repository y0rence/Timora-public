package com.timora.nativeapp.data

/** Принятие документов при первом входе в аккаунт. Согласие хранится на сервере — на аккаунте, а не на телефоне. */
object ConsentPolicy {
    /** Версия документов, которую человек принимает; меняется вместе с текстом документов на сайте. */
    const val VERSION = "2026-10-13"
    /** Коды документов, которые сервер требует принять все сразу (profile_sync.CONSENT_DOCUMENTS). */
    val DOCUMENTS = listOf("terms", "privacy", "personal-data")

    enum class Decision {
        /** Согласий нет нигде: показать экран. */
        ASK,
        /** Сервер знает о согласии — не спрашиваем. */
        SKIP,
        /** Сервер ответа о согласии не дал, но на этом телефоне оно уже принято (сервер откатили или запись не дошла) — не спрашиваем и тихо досылаем. */
        SKIP_AND_UPLOAD,
    }

    /**
     * Решение после входа. Главное правило: вышел из всех аккаунтов и вошёл снова в аккаунт, у которого согласия уже есть, —
     * повторно не спрашиваем, поэтому смотрим на ответ сервера по АККАУНТУ ([serverHasConsent]), а локальная отметка
     * ([localAccountId], стирается при выходе) лишь подстраховка на случай, когда сервер отметку не вернул.
     */
    fun decide(serverHasConsent: Boolean, localAccountId: String, profileId: String): Decision = when {
        serverHasConsent -> Decision.SKIP
        localAccountId.isNotBlank() && localAccountId == profileId -> Decision.SKIP_AND_UPLOAD
        else -> Decision.ASK
    }
}
