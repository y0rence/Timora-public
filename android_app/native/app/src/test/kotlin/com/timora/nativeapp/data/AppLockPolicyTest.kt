package com.timora.nativeapp.data

import org.junit.Assert.*
import org.junit.Test

class AppLockPolicyTest {
    private val now = 10_000_000L
    @Test fun disabledOrUnsecuredPhoneNeverLocks() {
        assertFalse(AppLockPolicy.shouldLock(false, true, 0L, now, false))
        assertFalse(AppLockPolicy.shouldLock(true, false, 0L, now, true))     // нечем разблокировать — не запираем
    }
    @Test fun coldStartLocks() = assertTrue(AppLockPolicy.shouldLock(true, true, 0L, now, false))
    @Test fun shortTripToAnotherAppDoesNotLock() {
        assertFalse(AppLockPolicy.shouldLock(true, true, now - 30_000, now, false))
        assertFalse(AppLockPolicy.shouldLock(true, true, now - (AppLockPolicy.GRACE_MS - 1), now, false))
    }
    @Test fun aMinuteInTheBackgroundLocks() {
        assertTrue(AppLockPolicy.shouldLock(true, true, now - AppLockPolicy.GRACE_MS, now, false))
        assertTrue(AppLockPolicy.shouldLock(true, true, now - 3_600_000L, now, false))
    }
    @Test fun lockedStaysLockedUntilUnlocked() = assertTrue(AppLockPolicy.shouldLock(true, true, now - 1_000, now, true))
    @Test fun settingMustBeSwitchedOffWhenTheScreenLockIsRemoved() {
        assertTrue(AppLockPolicy.mustDisable(true, false))
        assertFalse(AppLockPolicy.mustDisable(true, true))
        assertFalse(AppLockPolicy.mustDisable(false, false))
    }
}
