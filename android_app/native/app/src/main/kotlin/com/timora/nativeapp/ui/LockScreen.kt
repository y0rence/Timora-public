package com.timora.nativeapp.ui

import android.app.Activity
import android.app.KeyguardManager
import androidx.activity.compose.rememberLauncherForActivityResult
import androidx.activity.result.contract.ActivityResultContracts
import androidx.compose.foundation.background
import androidx.compose.foundation.layout.*
import androidx.compose.material.icons.Icons
import androidx.compose.material.icons.outlined.LockOpen
import androidx.compose.runtime.*
import androidx.compose.ui.Alignment
import androidx.compose.ui.Modifier
import androidx.compose.ui.platform.LocalContext
import androidx.compose.ui.text.style.TextAlign
import androidx.compose.ui.unit.dp

/**
 * Экран блокировки. Пока он показан, остальное приложение не собирается вовсе (оценки и журнал нельзя прочитать ни
 * глазами, ни службой доступности). Разблокирует системный запрос телефона: код, шаблон или отпечаток.
 */
@Composable
fun LockScreen(onUnlocked: () -> Unit) {
    val context = LocalContext.current
    val launcher = rememberLauncherForActivityResult(ActivityResultContracts.StartActivityForResult()) { result ->
        if (result.resultCode == Activity.RESULT_OK) onUnlocked()
    }
    fun ask() {
        val keyguard = context.getSystemService(KeyguardManager::class.java)
        // null — экран блокировки с телефона убрали; об этом позаботится политика блокировки при следующем возврате.
        keyguard?.createConfirmDeviceCredentialIntent("Timora", com.timora.nativeapp.i18n.Tr.t("Подтвердите, что это вы, чтобы открыть расписание и оценки"))
            ?.let(launcher::launch)
    }
    // Запрос — сразу при показе: нажимать кнопку нужно, только если его закрыли.
    LaunchedEffect(Unit) { ask() }
    Column(Modifier.fillMaxSize().background(TimoraColors.background).padding(TimoraSpacing.screen),
        horizontalAlignment = Alignment.CenterHorizontally, verticalArrangement = Arrangement.Center) {
        TimoraBrandMark(size = 64.dp)
        Spacer(Modifier.height(20.dp))
        Text("Timora заблокирована", style = TimoraText.custom(24, androidx.compose.ui.text.font.FontWeight.Bold), color = TimoraColors.ink)
        Spacer(Modifier.height(8.dp))
        Text("Данные скрыты. Подтвердите себя кодом, шаблоном или отпечатком телефона.",
            style = TimoraText.body, color = TimoraColors.inkSecondary, textAlign = TextAlign.Center)
        Spacer(Modifier.height(28.dp))
        TimoraPrimaryButton("Разблокировать", ::ask, icon = Icons.Outlined.LockOpen)
    }
}
