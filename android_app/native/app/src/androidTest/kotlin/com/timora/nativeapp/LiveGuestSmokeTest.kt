package com.timora.nativeapp

import android.graphics.Bitmap
import androidx.compose.ui.graphics.asAndroidBitmap
import androidx.compose.ui.test.*
import androidx.compose.ui.test.junit4.v2.createAndroidComposeRule
import androidx.lifecycle.ViewModelProvider
import androidx.test.platform.app.InstrumentationRegistry
import com.timora.nativeapp.state.TimoraViewModel
import org.junit.Assert.*
import org.junit.Assume.assumeTrue
import org.junit.Rule
import org.junit.Test
import java.io.File
import java.time.LocalDate

/** Explicit opt-in public-schedule smoke; never signs in or sends a message. */
class LiveGuestSmokeTest {
    @get:Rule val compose = createAndroidComposeRule<MainActivity>()
    @Test fun publicScheduleInRealInstalledApp() {
        assumeTrue(InstrumentationRegistry.getArguments().getString("liveSmoke") == "true")
        lateinit var vm: TimoraViewModel
        compose.runOnUiThread { vm = ViewModelProvider(compose.activity)[TimoraViewModel::class.java] }
        compose.waitUntil(30_000) { vm.state.value.ready }
        // This smoke is for the isolated native debug app; do not affect an account.
        assumeTrue(vm.state.value.account == null)
        if (!vm.state.value.guest) compose.onNodeWithText("Продолжить как гость").performScrollTo().performClick()
        if (vm.state.value.group.isBlank()) {
            compose.waitUntil(30_000) { vm.state.value.groups.isNotEmpty() }
            compose.onNode(hasSetTextAction()).performTextInput("ИП-514")
            compose.onNode(hasText("ИП-514") and !hasSetTextAction()).performScrollTo().performClick()
            compose.onNodeWithText("Продолжить", substring = false).performClick()
        }
        compose.waitUntil(30_000) { vm.state.value.onboardingComplete && vm.state.value.group.isNotBlank() }
        compose.onNodeWithTag("tab-1").performClick()
        compose.runOnUiThread { vm.selectDate(LocalDate.of(2026, 9, 16)) }
        compose.waitUntil(45_000) { !vm.state.value.isBusy("schedule") }
        assertTrue("Real public schedule should contain lessons", vm.state.value.lessons.isNotEmpty())
        compose.onAllNodesWithText(vm.state.value.lessons.first().name).onFirst().performScrollTo().assertIsDisplayed()
        saveScreenshot("guest-schedule.png")
        compose.onNodeWithTag("tab-4").performClick()
        compose.onNodeWithText("Гостевой режим").assertIsDisplayed()
        saveScreenshot("guest-profile.png")
        assertNull(vm.state.value.account)

        val originalInstitution = vm.state.value.institution
        val originalGroup = vm.state.value.group
        try {
            for ((institution, group) in listOf("nstu" to "АА-66", "nsuada" to "22-501-1")) {
                compose.runOnUiThread { vm.selectInstitution(institution) }
                compose.waitUntil(30_000) { vm.state.value.institution == institution && !vm.state.value.isBusy("selection") }
                compose.waitUntil(30_000) { vm.state.value.groups.any { it.name == group } }
                compose.runOnUiThread { vm.selectGroup(group) }
                compose.waitUntil(30_000) { vm.state.value.group == group && !vm.state.value.isBusy("selection") }
                compose.onNodeWithTag("tab-1").performClick()
                compose.runOnUiThread { vm.selectDate(LocalDate.of(2026, 9, 16)) }
                compose.waitUntil(45_000) { !vm.state.value.isBusy("schedule") && vm.state.value.lessons.isNotEmpty() }
                compose.onAllNodesWithText(vm.state.value.lessons.first().name).onFirst().performScrollTo().assertIsDisplayed()
                saveScreenshot("guest-schedule-$institution.png")
                assertNull(vm.state.value.account)
            }
        } finally {
            compose.runOnUiThread { vm.selectInstitution(originalInstitution) }
            compose.waitUntil(30_000) { vm.state.value.institution == originalInstitution && !vm.state.value.isBusy("selection") }
            compose.runOnUiThread { vm.selectGroup(originalGroup) }
            compose.waitUntil(30_000) { vm.state.value.group == originalGroup && !vm.state.value.isBusy("selection") }
        }
    }
    private fun saveScreenshot(name: String) {
        val image = compose.onRoot().captureToImage().asAndroidBitmap()
        val folder = File(compose.activity.getExternalFilesDir(null), "qa").apply { mkdirs() }
        File(folder, name).outputStream().use { image.compress(Bitmap.CompressFormat.PNG, 100, it) }
    }
}
