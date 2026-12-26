package com.timora.nativeapp.ui

import androidx.compose.foundation.background
import androidx.compose.foundation.layout.*
import androidx.compose.foundation.lazy.items
import androidx.compose.material.icons.Icons
import androidx.compose.material.icons.outlined.*
import androidx.compose.material.icons.filled.CheckCircle
import androidx.compose.material3.*
import androidx.compose.runtime.*
import androidx.compose.runtime.saveable.rememberSaveable
import androidx.compose.ui.Alignment
import androidx.compose.ui.Modifier
import androidx.compose.ui.graphics.vector.ImageVector
import androidx.compose.ui.unit.dp
import com.timora.nativeapp.data.*
import com.timora.nativeapp.state.*

@Composable
fun OptionRow(title: String, subtitle: String, selected: Boolean,
              icon: ImageVector = Icons.Outlined.CheckCircle, onTap: () -> Unit) =
    TimoraCard(Modifier.fillMaxWidth(), radius = TimoraRadius.medium, onTap = onTap,
        fill = if (selected) TimoraColors.ink else TimoraColors.surface, padding = PaddingValues(16.dp)) {
        val foreground = if (selected) TimoraColors.onInk else TimoraColors.ink
        Row(verticalAlignment = Alignment.CenterVertically) {
            Icon(icon, null, Modifier.size(20.dp), tint = foreground)
            Spacer(Modifier.width(12.dp))
            Column(Modifier.weight(1f)) {
                Text(title, style = TimoraText.calloutStrong, color = foreground)
                if (subtitle.isNotBlank()) Text(subtitle, style = TimoraText.caption,
                    color = if (selected) TimoraColors.onInk.copy(alpha = .7f) else TimoraColors.inkSecondary)
            }
            Spacer(Modifier.width(8.dp))
            Icon(if (selected) Icons.Outlined.CheckCircle else Icons.Outlined.Circle, null,
                Modifier.size(20.dp), tint = foreground)
        }
    }

@Composable
fun ToggleRow(title: String, subtitle: String, value: Boolean, icon: ImageVector,
              onChanged: (Boolean) -> Unit) = TimoraCard(Modifier.fillMaxWidth(), radius = TimoraRadius.medium,
    padding = PaddingValues(horizontal = 16.dp, vertical = 12.dp)) {
    Row(verticalAlignment = Alignment.CenterVertically) {
        Icon(icon, null, Modifier.size(20.dp), tint = TimoraColors.ink)
        Spacer(Modifier.width(12.dp))
        Column(Modifier.weight(1f)) {
            Text(title, style = TimoraText.calloutStrong)
            Text(subtitle, style = TimoraText.caption, color = TimoraColors.inkSecondary)
        }
        Switch(value, onChanged, colors = SwitchDefaults.colors(
            checkedTrackColor = TimoraColors.ink, checkedThumbColor = TimoraColors.onInk))
    }
}

@Composable
fun ProfileScreen(vm: TimoraViewModel, state: TimoraUiState, navigate: (String) -> Unit) {
    var confirmLogout by remember { mutableStateOf(false) }
    if (state.guest && !state.authenticated) {
        ScreenPage("Профиль") {
            item { TimoraStateCard(Icons.Outlined.PersonOutline, "Гостевой режим",
                message = "${state.selectedInstitution?.short ?: state.institution} · ${state.group}\nРасписание и карта доступны без аккаунта.") }
            item { TimoraPrimaryButton("Войти в Timora", vm::enterSignIn, icon = Icons.Outlined.Login) }
            item { Text("Войдите, чтобы подключить личные данные, оценки и справки.",
                style = TimoraText.caption, color = TimoraColors.inkSecondary) }
            item { TimoraRow("Учебная группа", subtitle = state.group, icon = Icons.Outlined.Groups,
                showsChevron = true, onTap = { navigate("group") }) }
            // Те же пункты, что в профиле с аккаунтом и в iOS: карта живёт внутри «FAQ и полезное».
            item { TimoraRow("FAQ и полезное", subtitle = "Корпуса, общежития, службы и карта", icon = Icons.Outlined.HelpOutline,
                showsChevron = true, onTap = { navigate("faq") }) }
            item { TimoraRow("Настройки", subtitle = "Расписание, уведомления, вид и данные", icon = Icons.Outlined.Settings,
                showsChevron = true, onTap = { navigate("settings") }) }
        }
        return
    }
    val roles = state.roles
    val showsAttendance = state.institution == AcademicInstitution.SIBSUTIS && roles?.available == true
    val eiosAvailable = state.currentInstitution?.supportsEios == true
    LaunchedEffect(state.institution) { vm.loadRoles() }
    val uriHandler = androidx.compose.ui.platform.LocalUriHandler.current
    // Отключить Google или Яндекс — только после подтверждения; способ, которым вошли, отключить нельзя.
    var unlinking by remember { mutableStateOf<AuthProvider?>(null) }
    unlinking?.let { provider ->
        androidx.compose.material3.AlertDialog(onDismissRequest = { unlinking = null },
            title = { Text("Отключить ${provider.title}?") },
            text = { Text("Входить через ${provider.title} будет нельзя. Профиль, группа и заметки останутся.") },
            confirmButton = { androidx.compose.material3.TextButton({ vm.unlinkSocial(provider); unlinking = null }) {
                Text("Отключить", color = TimoraColors.critical) } },
            dismissButton = { androidx.compose.material3.TextButton({ unlinking = null }) { Text("Отмена") } })
    }
    ScreenPage("Профиль", onRefresh = { vm.refreshAccount(); vm.loadRoles() }, refreshing = state.isBusy("profile")) {
        item { TimoraCard(Modifier.fillMaxWidth(), shadow = true, padding = PaddingValues(16.dp), onTap = { navigate("editProfile") }) {
            Row(verticalAlignment = Alignment.CenterVertically) {
                Avatar(state.account?.avatarPath.orEmpty())
                Spacer(Modifier.width(16.dp))
                Column(Modifier.weight(1f)) {
                    Row(verticalAlignment = Alignment.CenterVertically) {
                        Text(state.account?.fullName ?: "Студент", Modifier.weight(1f, fill = false), style = TimoraText.cardTitle)
                        if (showsAttendance && roles != null) { Spacer(Modifier.width(5.dp)); VerifyBadge(roles.badge, 16.dp) }
                    }
                    Text(state.group.ifBlank { null }?.let { "Группа $it" } ?: "Группа не выбрана", style = TimoraText.callout,
                        color = TimoraColors.inkSecondary)
                    val subtitle = listOfNotNull(state.account?.provider?.title,
                        roles?.number?.takeIf { showsAttendance && it > 0 }?.let { "ID $it" }).joinToString(" · ")
                    if (subtitle.isNotBlank()) Text(subtitle, style = TimoraText.caption, color = TimoraColors.inkTertiary, maxLines = 1)
                }
                Icon(Icons.Outlined.ChevronRight, null, tint = TimoraColors.inkTertiary)
            }
        } }
        item { StarostaApplyCard(vm, state) }
        if (showsAttendance && roles != null) {
            item { Spacer(Modifier.height(8.dp)); TimoraSectionLabel("Посещаемость") }
            item { AttendanceSection(vm, state, roles, navigate) }
        }
        item { TimoraRow("Учёба и расписание", subtitle = "Вуз, группа и настройки расписания",
            icon = Icons.Outlined.CalendarToday, showsChevron = true, onTap = { navigate(SettingsTopic.SCHEDULE.route) }) }
        item { TimoraRow("Настройки", subtitle = "Уведомления, оформление, Mind и данные", icon = Icons.Outlined.Settings,
            showsChevron = true, onTap = { navigate("settings") }) }
        item { Spacer(Modifier.height(12.dp)); TimoraSectionLabel("Подключения") }
        item { TimoraRow("Почта", subtitle = state.account?.email?.takeIf(String::isNotBlank) ?: "Добавить адрес для входа",
            icon = Icons.Outlined.Email, trailingText = if (state.emailVerified) "Подтверждена" else null,
            showsChevron = true, onTap = { navigate("email") }) }
        item { TimoraRow("Telegram", subtitle = "Мини-приложение, бот и уведомления",
            leading = { BrandCircle(AuthProvider.TELEGRAM, size = TimoraSize.icon) },
            trailingText = if (AuthProvider.TELEGRAM in state.linkedProviders) "Подключён" else "—",
            trailingTint = if (AuthProvider.TELEGRAM in state.linkedProviders) TimoraColors.positive else TimoraColors.inkSecondary,
            showsChevron = true, onTap = { navigate("telegram") }) }
        item { TimoraRow("ВКонтакте", subtitle = "Мини-приложение и уведомления",
            leading = { BrandCircle(AuthProvider.VK, size = TimoraSize.icon) },
            trailingText = if (AuthProvider.VK in state.linkedProviders) "Подключён" else "—",
            trailingTint = if (AuthProvider.VK in state.linkedProviders) TimoraColors.positive else TimoraColors.inkSecondary,
            showsChevron = true, onTap = { navigate("vk") }) }
        // Google и Яндекс ID: подключено ли, подключить (страница сервиса) или отключить.
        listOf(AuthProvider.GOOGLE, AuthProvider.YANDEX).forEach { provider ->
            item {
                val linked = provider in state.linkedProviders || state.account?.provider == provider
                TimoraRow(provider.title, subtitle = if (provider == AuthProvider.GOOGLE) "Вход через аккаунт Google" else "Вход через аккаунт Яндекса",
                    leading = { BrandCircle(provider, size = TimoraSize.icon) },
                    trailingText = if (linked) "Подключён" else "Не подключён",
                    trailingTint = if (linked) TimoraColors.positive else TimoraColors.inkSecondary, showsChevron = true,
                    onTap = {
                        if (linked) { if (state.account?.provider != provider) unlinking = provider }
                        else vm.startWebSignIn(provider, link = true) { url ->
                            if (runCatching { uriHandler.openUri(url) }.isFailure) vm.showError("Не удалось открыть браузер") }
                    })
            }
        }
        item { if (eiosAvailable) TimoraRow("ЭИОС", subtitle = "Оценки, справки и данные профиля", icon = Icons.Outlined.VpnKey,
            trailingText = if (state.eiosLinked) "Подключён" else "Не подключён",
            trailingTint = if (state.eiosLinked) TimoraColors.positive else TimoraColors.inkSecondary,
            showsChevron = true, onTap = { navigate("eios") })
            else TimoraRow("ЭИОС", subtitle = "Оценки и справки ${state.selectedInstitution?.short.orEmpty()} — скоро", icon = Icons.Outlined.VpnKey,
                trailingText = "Скоро", trailingTint = TimoraColors.inkTertiary) }
        if (state.authenticated) item {
            TimoraRow("Подключённые приложения", subtitle = "Кому вы дали доступ через «Войти через Timora»",
                icon = Icons.Outlined.Apps, showsChevron = true, onTap = { navigate("connectedApps") })
        }
        item { Text("Один аккаунт Timora на все способы входа: группа, заметки и посещаемость общие.", style = TimoraText.caption,
            color = TimoraColors.inkTertiary) }
        item { Spacer(Modifier.height(12.dp)); TimoraSectionLabel("Сервисы") }
        item { TimoraRow("FAQ и полезное", subtitle = "Корпуса, общежития, службы и карта", icon = Icons.Outlined.HelpOutline,
            showsChevron = true, onTap = { navigate("faq") }) }
        item { if (state.currentInstitution?.supportsCertificates == true) TimoraRow("Заказать справку", subtitle = "Справки об обучении и другие документы", icon = Icons.Outlined.Description,
            showsChevron = true, onTap = { navigate("certificates") })
            else TimoraRow("Заказать справку", subtitle = "Справки об обучении и другие документы", icon = Icons.Outlined.Description,
                trailingText = "Скоро", trailingTint = TimoraColors.inkTertiary) }
        item { Spacer(Modifier.height(20.dp)); TimoraSecondaryButton("Выйти из аккаунта", { confirmLogout = true }, tint = TimoraColors.critical) }
    }
    if (confirmLogout) AlertDialog(onDismissRequest = { confirmLogout = false }, title = { Text("Выйти из аккаунта?") },
        text = { Text("«Выйти» очистит данные на устройстве. «Удалить аккаунт» дополнительно сотрёт профиль и привязки на сервере — восстановить их будет нельзя.") },
        confirmButton = {
            Column(horizontalAlignment = Alignment.End) {
                TextButton(onClick = { confirmLogout = false; vm.signOut() }) { Text("Выйти", color = TimoraColors.critical) }
                TextButton(onClick = { confirmLogout = false; navigate("deleteAccount") }) { Text("Выйти и удалить аккаунт", color = TimoraColors.critical) }
            }
        },
        dismissButton = { TextButton(onClick = { confirmLogout = false }) { Text("Отмена") } })
}

@Composable
fun CertificatesScreen(vm: TimoraViewModel, state: TimoraUiState, onBack: () -> Unit, onConnect: () -> Unit, navigate: (String) -> Unit = {}) {
    var selected by remember { mutableStateOf<CertificateType?>(null) }
    var amount by remember { mutableIntStateOf(1) }
    val uriHandler = androidx.compose.ui.platform.LocalUriHandler.current
    val connected = state.eiosLinked && state.currentInstitution?.supportsCertificates == true
    LaunchedEffect(connected, state.institution) { if (connected) vm.loadCertificates() }
    ScreenPage("Справки", onBack = onBack, onRefresh = if (state.eiosLinked) vm::refreshCertificates else null,
        refreshing = state.isBusy("certificates")) {
        item { Text("Заявка отправляется в личный кабинет вуза от вашего имени.",
            style = TimoraText.callout, color = TimoraColors.inkSecondary) }
        if (state.institution == "ngmu") item {
            TimoraRow("Открыть личный кабинет НГМУ", icon = Icons.Outlined.Description,
                showsChevron = true, onTap = { uriHandler.openUri("https://ngmu.ru/login") })
        }
        if (!connected) item {
            TimoraRow("Сначала подключите ЭИОС", subtitle = "Без него заявку отправить нельзя", icon = Icons.Outlined.VpnKey,
                showsChevron = true, onTap = onConnect)
        } else {
            item { TimoraSectionTitle("Какая справка нужна") }
            if (state.isBusy("certificates") && state.certificateTypes.isEmpty()) item { TimoraSkeletonList(count = 4) }
            else if (state.certificateTypes.isEmpty()) item {
                TimoraEmptyState("Список справок пока пуст", actionTitle = "Обновить", onAction = vm::loadCertificates)
            }
            items(state.certificateTypes, key = { it.id }) { type ->
                val title = type.title.ifBlank { type.id }
                TimoraRow(title, subtitle = CertificateHints.hint(title), icon = certificateIcon(title), showsChevron = true,
                    onTap = if (state.isBusy("certificate")) null else { { selected = type; amount = 1 } })
            }
            item { TimoraSectionTitle("Мои справки", Modifier.padding(top = 12.dp),
                trailing = state.certificates.size.takeIf { it > 0 }?.toString()) }
            if (state.certificates.isEmpty()) item {
                if (state.isBusy("certificates")) TimoraSkeletonList(count = 2)
                else TimoraEmptyState("Заявок пока нет", message = "Справки, заказанные здесь или на сайте вуза, появятся в этом списке.",
                    icon = Icons.Outlined.Description)
            }
            items(state.certificates, key = { it.id.ifBlank { it.text + it.created } }) { request ->
                CertificateCard(request) { navigate("certificate:" + request.id.ifBlank { request.text + request.created }) }
            }
        }
    }
    selected?.let { type -> AlertDialog(onDismissRequest = { selected = null }, title = { Text(type.title) },
        text = { Column(verticalArrangement = Arrangement.spacedBy(12.dp)) {
            Text(CertificateHints.hint(type.title), style = TimoraText.callout, color = TimoraColors.inkSecondary)
            Row(verticalAlignment = Alignment.CenterVertically) {
                Column(Modifier.weight(1f)) {
                    Text("Экземпляров", style = TimoraText.headline)
                    Text("до 4 за одну заявку", style = TimoraText.caption, color = TimoraColors.inkSecondary)
                }
                TimoraIconButton(Icons.Outlined.Remove, "Меньше", { if (amount > 1) amount-- }, enabled = amount > 1)
                Text("$amount", Modifier.width(36.dp), style = TimoraText.cardTitle, textAlign = androidx.compose.ui.text.style.TextAlign.Center)
                TimoraIconButton(Icons.Outlined.Add, "Больше", { if (amount < 4) amount++ }, enabled = amount < 4)
            }
        } },
        confirmButton = { TextButton(onClick = { val t = type; selected = null; vm.orderCertificate(t.title.ifBlank { t.id }, amount) }) {
            Text("Заказать · $amount ${plural(amount, "экземпляр", "экземпляра", "экземпляров")}") } },
        dismissButton = { TextButton(onClick = { selected = null }) { Text("Отмена") } }) }
}

private fun certificateIcon(title: String) = title.lowercase(russian).let { t -> when {
    "требован" in t -> Icons.Outlined.AccountBalance; "сесси" in t -> Icons.Outlined.Assessment; "пенсион" in t -> Icons.Outlined.Payments
    "соцзащит" in t -> Icons.Outlined.VolunteerActivism; "приказ" in t -> Icons.Outlined.ListAlt; else -> Icons.Outlined.Description
} }

/** Заявка: этап по статусу ЭИОС (принята → готовят → готова → выдана) и полоса прогресса. */
@Composable
private fun CertificateCard(request: CertificateRequest, onTap: () -> Unit) = TimoraCard(Modifier.fillMaxWidth(), radius = TimoraRadius.medium,
    padding = PaddingValues(16.dp), onTap = onTap) {
    val stage = request.stage
    Column(verticalArrangement = Arrangement.spacedBy(8.dp)) {
        Row(verticalAlignment = Alignment.Top) {
            Column(Modifier.weight(1f)) {
                Text(request.text, style = TimoraText.calloutStrong)
                Text(listOfNotNull(request.created.takeIf(String::isNotBlank)?.let { "от $it" },
                    request.amount.toIntOrNull()?.takeIf { it > 1 }?.let { "$it экз." }).joinToString(" · ").ifBlank { request.status },
                    style = TimoraText.caption, color = TimoraColors.inkSecondary)
            }
        }
        // Статус словами (подана → принята в обработку → готова) и шкала из трёх делений под ним.
        TimoraBadge(stage.badge, style = certificateBadge(stage))
        if (stage != CertificateStage.REJECTED) Row(horizontalArrangement = Arrangement.spacedBy(4.dp)) {
            repeat(CertificateStage.steps.size) { index ->
                Box(Modifier.weight(1f).height(4.dp).background(if (stage.step > index) TimoraColors.ink else TimoraColors.border,
                    androidx.compose.foundation.shape.RoundedCornerShape(2.dp)))
            }
        }
        Text(stage.detail, style = TimoraText.caption, color = if (stage == CertificateStage.REJECTED) TimoraColors.critical else TimoraColors.inkTertiary)
    }
}

private fun certificateBadge(stage: CertificateStage) = when (stage) {
    CertificateStage.SUBMITTED -> TimoraBadgeStyle.Neutral; CertificateStage.PROCESSING -> TimoraBadgeStyle.Warning
    CertificateStage.READY, CertificateStage.ISSUED -> TimoraBadgeStyle.Positive; CertificateStage.REJECTED -> TimoraBadgeStyle.Critical
}

/** «Где сейчас справка»: этапы по очереди, текущий выделен; потяните вниз — статус перечитается из ЭИОС. */
@Composable
fun CertificateStatusScreen(vm: TimoraViewModel, state: TimoraUiState, key: String, onBack: () -> Unit) {
    val request = state.certificates.firstOrNull { it.id.ifBlank { it.text + it.created } == key }
    ScreenPage("Справка", onBack = onBack, onRefresh = vm::refreshCertificates, refreshing = state.isBusy("certificates")) {
        if (request == null) { item { TimoraEmptyState("Заявка не найдена", message = "Обновите список справок.") }; return@ScreenPage }
        val stage = request.stage
        item {
            Column(verticalArrangement = Arrangement.spacedBy(6.dp)) {
                Text(request.text, style = TimoraText.cardTitle)
                Row(horizontalArrangement = Arrangement.spacedBy(16.dp)) {
                    if (request.created.isNotBlank()) SmallIconLabel(Icons.Outlined.CalendarToday, "от ${request.created}", true)
                    request.amount.toIntOrNull()?.takeIf { it > 0 }?.let { SmallIconLabel(Icons.Outlined.ContentCopy, "$it экз.", true) }
                }
            }
        }
        item { TimoraSectionTitle("Где сейчас справка", Modifier.padding(top = 8.dp)) }
        item {
            val timeline = CertificateStage.timeline(stage)
            val current = timeline.indexOf(stage).coerceAtLeast(0)
            TimoraCard(Modifier.fillMaxWidth(), radius = TimoraRadius.card, padding = PaddingValues(16.dp)) {
                Column(verticalArrangement = Arrangement.spacedBy(14.dp)) {
                    timeline.forEachIndexed { index, step ->
                        val done = index < current; val now = index == current
                        val tint = when { step == CertificateStage.REJECTED -> TimoraColors.critical; done || now -> TimoraColors.ink; else -> TimoraColors.inkTertiary }
                        Row(verticalAlignment = Alignment.Top) {
                            Icon(if (done) Icons.Filled.CheckCircle else if (now) Icons.Outlined.RadioButtonChecked else Icons.Outlined.RadioButtonUnchecked,
                                null, Modifier.size(22.dp), tint = tint)
                            Spacer(Modifier.width(12.dp))
                            Column(Modifier.weight(1f)) {
                                Row(verticalAlignment = Alignment.CenterVertically) {
                                    Text(step.title, style = TimoraText.calloutStrong, color = if (done || now) TimoraColors.ink else TimoraColors.inkTertiary)
                                    if (now) { Spacer(Modifier.width(8.dp)); TimoraBadge("СЕЙЧАС ЗДЕСЬ", style = certificateBadge(step)) }
                                }
                                if (done || now) Text(step.detail, style = TimoraText.caption, color = TimoraColors.inkSecondary)
                            }
                        }
                    }
                }
            }
        }
        if (request.status.isNotBlank()) item {
            Text("Статус в ЭИОС: «${request.status}»" + (request.updated.takeIf(String::isNotBlank)?.let { " · обновлён $it" } ?: ""),
                style = TimoraText.caption, color = TimoraColors.inkTertiary)
        }
        item { Text("Потяните вниз, чтобы проверить статус ещё раз.", style = TimoraText.caption, color = TimoraColors.inkTertiary) }
    }
}

@Composable
fun ReportScreen(vm: TimoraViewModel, state: TimoraUiState, onBack: () -> Unit) {
    var text by rememberSaveable { mutableStateOf("") }
    ScreenPage("Сообщить о проблеме", onBack = onBack) {
        item { OutlinedTextField(text, { text = it }, Modifier.fillMaxWidth().heightIn(min = 180.dp),
            label = { Text("Что случилось?") }, shape = androidx.compose.foundation.shape.RoundedCornerShape(18.dp)) }
        item { TimoraPrimaryButton("Отправить", { vm.report(text) }, isLoading = state.isBusy("report"), isDisabled = text.isBlank()) }
    }
}

/** «Частные таблицы»: оценки из Google-таблиц преподавателей рядом с оценками ЭИОС, как в iOS. */
@Composable
fun PrivateGradesScreen(vm: TimoraViewModel, state: TimoraUiState, onBack: () -> Unit) {
    var name by rememberSaveable { mutableStateOf(state.roles?.fullName?.ifBlank { null } ?: state.account?.fullName.orEmpty()) }
    var url by rememberSaveable { mutableStateOf("") }
    ScreenPage("Частные таблицы", onBack = onBack) {
        item { Text("Добавьте ссылку на таблицу и своё ФИО — Timora найдёт вашу строку и покажет оценки вместе с остальными.",
            style = TimoraText.callout, color = TimoraColors.inkSecondary) }
        item { TimoraTextField(name, { name = it }, "Как записано в таблице", label = "ФИО") }
        item { TimoraTextField(url, { url = it.trim() }, "https://docs.google.com/spreadsheets/…", label = "Ссылка на Google-таблицу") }
        item { TimoraPrimaryButton("Добавить таблицу", { vm.addPrivateSheet(name, url); url = "" },
            isLoading = state.isBusy("privateSheet"), isDisabled = name.isBlank() || url.isBlank(), icon = Icons.Outlined.Add) }
        item { TimoraSectionTitle("Подключённые таблицы", Modifier.padding(top = 8.dp), trailing = "${state.privateSheets.size}") }
        if (state.privateSheets.isEmpty()) item {
            TimoraEmptyState("Таблиц пока нет", message = "Добавьте первую таблицу — оценки из неё появятся в разделе «Оценки».",
                icon = Icons.Outlined.TableChart)
        } else items(state.privateSheets, key = { it.id }) { sheet ->
            TimoraCard(Modifier.fillMaxWidth(), radius = TimoraRadius.medium, padding = PaddingValues(14.dp)) {
                Row(verticalAlignment = Alignment.CenterVertically) {
                    Column(Modifier.weight(1f)) {
                        Text(sheet.title.ifBlank { "Частная таблица" }, style = TimoraText.calloutStrong)
                        Text(sheet.fullName, style = TimoraText.caption, color = TimoraColors.inkSecondary)
                        Text(when (sheet.status) {
                            "loading" -> "Загружаем…"
                            "failed" -> sheet.error.ifBlank { "Проверьте ссылку или доступ к Google-таблице" }
                            else -> "${sheet.count} ${plural(sheet.count, "оценка", "оценки", "оценок")}" + if (sheet.lastSync > 0)
                                " · обновлено ${java.time.Instant.ofEpochMilli(sheet.lastSync).atZone(java.time.ZoneId.systemDefault()).toLocalDateTime().format(java.time.format.DateTimeFormatter.ofPattern("dd.MM HH:mm"))}" else ""
                        }, style = TimoraText.caption, color = if (sheet.status == "failed") TimoraColors.critical else TimoraColors.inkTertiary)
                    }
                    IconButton({ vm.refreshPrivateSheet(sheet.id) }, enabled = sheet.status != "loading") {
                        Icon(Icons.Outlined.Refresh, "Обновить", tint = TimoraColors.inkSecondary) }
                    IconButton({ vm.removePrivateSheet(sheet.id) }) { Icon(Icons.Outlined.DeleteOutline, "Удалить", tint = TimoraColors.critical) }
                }
            }
        }
    }
}
