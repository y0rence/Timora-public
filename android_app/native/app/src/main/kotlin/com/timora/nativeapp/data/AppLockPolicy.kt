package com.timora.nativeapp.data

/**
 * Когда приложение просит разблокировать себя. Блокировка опирается на экран блокировки самого телефона (код, шаблон,
 * отпечаток) — своего пароля у приложения нет, поэтому забыть его нельзя, а снять защиту может только владелец телефона.
 */
object AppLockPolicy {
    /** Сколько можно побыть в фоне без повторного запроса: переключиться в мессенджер и вернуться — не повод вводить код. */
    const val GRACE_MS = 60_000L

    /**
     * [backgroundedAt] — когда приложение ушло в фон (0 — ещё не уходило: холодный запуск, блокируем). Блокировка
     * включена, но телефон больше не защищён кодом ([deviceSecure] = false), не запирает: иначе человек остался бы
     * снаружи собственных данных, не имея способа ввести код.
     */
    fun shouldLock(enabled: Boolean, deviceSecure: Boolean, backgroundedAt: Long, now: Long, alreadyLocked: Boolean): Boolean {
        if (!enabled || !deviceSecure) return false
        if (alreadyLocked) return true
        if (backgroundedAt <= 0L) return true
        return now - backgroundedAt >= GRACE_MS
    }

    /** Нужно ли выключить настройку: включена, а экран блокировки с телефона убрали. */
    fun mustDisable(enabled: Boolean, deviceSecure: Boolean) = enabled && !deviceSecure
}
