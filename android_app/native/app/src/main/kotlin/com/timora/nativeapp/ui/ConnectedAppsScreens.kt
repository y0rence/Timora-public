package com.timora.nativeapp.ui

import androidx.compose.foundation.layout.*
import androidx.compose.foundation.lazy.items
import androidx.compose.material.icons.Icons
import androidx.compose.material.icons.outlined.*
import androidx.compose.material3.AlertDialog
import androidx.compose.material3.TextButton
import androidx.compose.runtime.*
import androidx.compose.ui.Alignment
import androidx.compose.ui.Modifier
import androidx.compose.ui.unit.dp
import com.timora.nativeapp.data.ApiException
import com.timora.nativeapp.data.ConnectInfo
import com.timora.nativeapp.data.ConnectedApp
import com.timora.nativeapp.state.TimoraViewModel
import kotlinx.coroutines.launch
import java.time.Instant
import java.time.ZoneId
import java.time.format.DateTimeFormatter

private fun describe(error: Throwable) = (error as? ApiException)?.message ?: "Не удалось связаться с сервером Timora"

/**
 * «Войти через Timora»: стороннее приложение просит доступ к аккаунту. Студент вошёл в Timora любым способом
 * (ЭИОС, Google, Яндекс ID, Telegram, ВКонтакте) и решает здесь. Доступ — только чтение, пароли не передаются.
 */
@Composable
fun ConnectConsentScreen(vm: TimoraViewModel, code: String, onBack: () -> Unit) {
    val scope = rememberCoroutineScope()
    var info by remember(code) { mutableStateOf<ConnectInfo?>(null) }
    var error by remember(code) { mutableStateOf<String?>(null) }
    var result by remember(code) { mutableStateOf<Boolean?>(null) }
    var sending by remember(code) { mutableStateOf(false) }
    LaunchedEffect(code) { runCatching { vm.api.connectInfo(code) }.onSuccess { info = it }.onFailure { error = describe(it) } }
    fun decide(allow: Boolean) {
        sending = true
        scope.launch {
            runCatching { vm.api.connectDecide(code, allow) }
                .onSuccess { result = allow; error = null }
                .onFailure { error = describe(it) }
            sending = false
        }
    }
    ScreenPage("Войти через Timora", onBack = onBack) {
        val current = info
        when {
            result != null && current != null -> item {
                TimoraEmptyState(if (result == true) "Доступ разрешён" else "Вход отклонён",
                    message = if (result == true) "Вернитесь в «${current.app}» — вход завершится сам."
                        else "«${current.app}» не получит доступ к аккаунту.",
                    icon = if (result == true) Icons.Outlined.CheckCircle else Icons.Outlined.Cancel,
                    actionTitle = "Готово", onAction = onBack)
            }
            current != null -> {
                item {
                    Column(verticalArrangement = Arrangement.spacedBy(12.dp)) {
                        Icon(Icons.Outlined.Shield, null, Modifier.size(30.dp), tint = TimoraColors.ink)
                        Text("«${current.app}» просит доступ к вашему аккаунту Timora", style = TimoraText.title)
                    }
                }
                item {
                    TimoraCard(Modifier.fillMaxWidth(), radius = TimoraRadius.medium, padding = PaddingValues(16.dp)) {
                        Column(verticalArrangement = Arrangement.spacedBy(8.dp)) {
                            current.scopeTitles.forEach { title ->
                                Row(verticalAlignment = Alignment.CenterVertically) {
                                    Icon(Icons.Outlined.CheckCircle, null, Modifier.size(18.dp), tint = TimoraColors.ink)
                                    Spacer(Modifier.width(8.dp))
                                    Text(title, style = TimoraText.callout)
                                }
                            }
                        }
                    }
                }
                item {
                    Text("Только чтение. Пароли приложению не передаются. Подтверждайте, только если сами начали вход в этом " +
                        "приложении — код ${current.code}. Отозвать доступ можно в любой момент: Профиль → Подключённые приложения.",
                        style = TimoraText.caption, color = TimoraColors.inkSecondary)
                }
                error?.let { item { Text(it, style = TimoraText.caption, color = TimoraColors.critical) } }
                item { TimoraPrimaryButton("Разрешить", { decide(true) }, isLoading = sending, isDisabled = sending) }
                item { TimoraSecondaryButton("Отклонить", { if (!sending) decide(false) }) }
            }
            error != null -> item { TimoraEmptyState("Код не подошёл", message = error.orEmpty(), icon = Icons.Outlined.WarningAmber) }
            else -> item { TimoraSkeletonList(count = 2) }
        }
    }
}

/** Профиль → «Подключённые приложения»: кому студент дал доступ, и кнопка отключить. */
@Composable
fun ConnectedAppsScreen(vm: TimoraViewModel, onBack: () -> Unit) {
    val scope = rememberCoroutineScope()
    var items by remember { mutableStateOf<List<ConnectedApp>?>(null) }
    var error by remember { mutableStateOf<String?>(null) }
    var pending by remember { mutableStateOf<ConnectedApp?>(null) }
    var loading by remember { mutableStateOf(false) }
    fun load() {
        loading = true
        scope.launch {
            runCatching { vm.api.connections() }.onSuccess { items = it; error = null }.onFailure { error = describe(it) }
            loading = false
        }
    }
    LaunchedEffect(Unit) { load() }
    val dateFormat = remember { DateTimeFormatter.ofPattern("dd.MM.yyyy").withZone(ZoneId.systemDefault()) }
    ScreenPage("Подключённые приложения", onBack = onBack, onRefresh = ::load, refreshing = loading,
        subtitle = "Сторонние проекты, которым вы разрешили читать данные аккаунта через «Войти через Timora»") {
        val list = items
        when {
            error != null && list == null -> item {
                TimoraEmptyState("Не удалось загрузить", message = error.orEmpty(), icon = Icons.Outlined.WarningAmber,
                    actionTitle = "Повторить", onAction = ::load)
            }
            list == null -> item { TimoraSkeletonList(count = 2) }
            list.isEmpty() -> item {
                TimoraEmptyState("Подключённых приложений нет",
                    message = "Когда вы войдёте через Timora в стороннем проекте, он появится здесь.", icon = Icons.Outlined.Apps)
            }
            else -> items(list, key = { it.id }) { app ->
                TimoraRow(app.app, subtitle = app.scopeTitles.joinToString(", ") +
                    " · подключено " + dateFormat.format(Instant.ofEpochSecond(app.connectedAt)),
                    icon = Icons.Outlined.Apps, trailingText = "Отключить", trailingTint = TimoraColors.critical,
                    onTap = { pending = app })
            }
        }
    }
    pending?.let { app ->
        AlertDialog(onDismissRequest = { pending = null },
            title = { Text("Отключить «${app.app}»?") },
            text = { Text("Приложение больше не сможет читать данные вашего аккаунта.") },
            confirmButton = {
                TextButton({
                    pending = null
                    scope.launch {
                        runCatching { vm.api.revokeConnection(app.id) }.onSuccess { items = it }.onFailure { error = describe(it) }
                    }
                }) { Text("Отключить", color = TimoraColors.critical) }
            },
            dismissButton = { TextButton({ pending = null }) { Text("Отмена") } })
    }
}
