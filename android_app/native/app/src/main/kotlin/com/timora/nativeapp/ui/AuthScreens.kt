package com.timora.nativeapp.ui

import androidx.compose.ui.text.withLink
import android.content.ClipData
import android.content.ClipboardManager
import android.content.Context
import android.content.Intent
import android.graphics.BitmapFactory
import android.net.Uri
import androidx.activity.compose.rememberLauncherForActivityResult
import androidx.activity.result.contract.ActivityResultContracts
import androidx.activity.result.PickVisualMediaRequest
import androidx.compose.foundation.Image
import androidx.compose.foundation.background
import androidx.compose.foundation.border
import androidx.compose.foundation.clickable
import androidx.compose.foundation.layout.*
import androidx.compose.foundation.lazy.LazyColumn
import androidx.compose.foundation.lazy.LazyListScope
import androidx.compose.foundation.lazy.items
import androidx.compose.foundation.shape.CircleShape
import androidx.compose.foundation.shape.RoundedCornerShape
import androidx.compose.foundation.text.KeyboardActions
import androidx.compose.foundation.text.KeyboardOptions
import androidx.compose.material.icons.Icons
import androidx.compose.material.icons.automirrored.outlined.ArrowForward
import androidx.compose.material.icons.automirrored.outlined.FormatListBulleted
import androidx.compose.material.icons.automirrored.outlined.KeyboardArrowRight
import androidx.compose.material.icons.automirrored.outlined.Send
import androidx.compose.material.icons.filled.CheckCircle
import androidx.compose.material.icons.filled.Star
import androidx.compose.material.icons.outlined.*
import androidx.compose.material3.*
import androidx.compose.runtime.*
import androidx.compose.runtime.saveable.rememberSaveable
import androidx.compose.ui.Alignment
import androidx.compose.ui.Modifier
import androidx.compose.ui.draw.alpha
import androidx.compose.ui.draw.clip
import androidx.compose.ui.graphics.Color
import androidx.compose.ui.graphics.ImageBitmap
import androidx.compose.ui.graphics.asImageBitmap
import androidx.compose.ui.hapticfeedback.HapticFeedbackType
import androidx.compose.ui.layout.ContentScale
import androidx.compose.ui.platform.LocalContext
import androidx.compose.ui.platform.LocalHapticFeedback
import androidx.compose.ui.semantics.Role
import androidx.compose.ui.semantics.contentDescription
import androidx.compose.ui.semantics.semantics
import androidx.compose.ui.text.font.FontWeight
import androidx.compose.ui.text.input.ImeAction
import androidx.compose.ui.text.input.KeyboardCapitalization
import androidx.compose.ui.text.input.KeyboardType
import androidx.compose.ui.text.style.TextAlign
import androidx.compose.ui.text.style.TextOverflow
import androidx.compose.ui.unit.Dp
import androidx.compose.ui.unit.dp
import androidx.compose.ui.unit.sp
import com.timora.nativeapp.data.*
import com.timora.nativeapp.state.*
import kotlinx.coroutines.Dispatchers
import kotlinx.coroutines.delay
import kotlinx.coroutines.withContext

fun openExternal(context: Context, url: String, onError: (String) -> Unit) {
    val uri = runCatching { Uri.parse(url) }.getOrNull()
    if (uri == null || uri.scheme !in setOf("https", "http", "tg", "vk", "mailto", "geo")) {
        onError("Ссылка недоступна."); return
    }
    runCatching { context.startActivity(Intent(Intent.ACTION_VIEW, uri)) }
        .onFailure { onError("Не найдено приложение для открытия ссылки.") }
}

/**
 * Каркас экранов входа и онбординга — как в iOS: широкие поля (24), фон на тон светлее,
 * необязательная панель «назад» сверху и закреплённая кнопка снизу.
 */
@Composable
private fun AuthColumn(
    topBarTitle: String? = null,
    onBack: (() -> Unit)? = null,
    background: Color = TimoraColors.elevatedBackground,
    bottom: (@Composable () -> Unit)? = null,
    content: LazyListScope.() -> Unit,
) {
    Column(Modifier.fillMaxSize().background(background)) {
        if (topBarTitle != null || onBack != null) TimoraTopBar(topBarTitle.orEmpty(), onBack)
        LazyColumn(Modifier.weight(1f).fillMaxWidth(),
            contentPadding = PaddingValues(start = TimoraSpacing.screenWide, end = TimoraSpacing.screenWide, bottom = TimoraSpacing.xxl),
            content = content)
        if (bottom != null) Box(Modifier.fillMaxWidth().background(background).padding(start = TimoraSpacing.screenWide,
            end = TimoraSpacing.screenWide, top = TimoraSpacing.m, bottom = TimoraSpacing.xxl)) { bottom() }
    }
}

// MARK: - Вход

@Composable
fun AuthScreen(vm: TimoraViewModel, state: TimoraUiState, onEios: () -> Unit, onSocial: (AuthProvider) -> Unit,
               onGuest: () -> Unit, onBack: (() -> Unit)? = null) {
    val busy = state.isBusy("auth") || state.isBusy("social") || state.isBusy("email")
    AuthColumn(onBack = onBack) {
        item {
            Column(Modifier.fillMaxWidth().padding(top = if (onBack == null) 42.dp else 8.dp),
                horizontalAlignment = Alignment.CenterHorizontally, verticalArrangement = Arrangement.spacedBy(TimoraSpacing.m)) {
                TimoraBrandMark(size = 52.dp)
                Text("Timora", style = TimoraText.custom(28, FontWeight.Bold))
            }
        }
        item {
            TimoraScreenTitle("Вход в Timora", Modifier.padding(top = TimoraSpacing.xxxl),
                subtitle = "Войдите, чтобы продолжить с вашим расписанием и данными")
        }
        item {
            Box(Modifier.padding(top = TimoraSpacing.xxl)) { EmailCodeForm(vm, state, signIn = true) }
        }
        item {
            TextButton(onClick = onGuest, enabled = !busy, modifier = Modifier.fillMaxWidth().padding(top = 8.dp)) {
                if (state.isBusy("auth")) CircularProgressIndicator(Modifier.size(16.dp), strokeWidth = 2.dp)
                else Text("Продолжить как гость", color = TimoraColors.ink, style = TimoraText.calloutStrong)
            }
        }
        item { TimoraDividerLabel("Или через сервис", Modifier.padding(vertical = TimoraSpacing.l)) }
        item {
            Row(Modifier.fillMaxWidth(), horizontalArrangement = Arrangement.SpaceEvenly,
                verticalAlignment = Alignment.CenterVertically) {
                listOf(AuthProvider.VK, AuthProvider.TELEGRAM, AuthProvider.GOOGLE, AuthProvider.YANDEX, AuthProvider.EIOS).forEach { provider ->
                    val label = "Войти через ${provider.title}"
                    Box(Modifier.size(48.dp).clip(CircleShape).semantics { contentDescription = label }
                        .clickable(enabled = !busy, role = Role.Button, onClickLabel = label) {
                            if (provider == AuthProvider.EIOS) onEios() else onSocial(provider)
                        }, contentAlignment = Alignment.Center) {
                        BrandCircle(provider, size = 42.dp)
                        if (state.isBusy("social") && state.socialProvider == provider) {
                            CircularProgressIndicator(Modifier.size(20.dp), color = Color.White, strokeWidth = 2.dp)
                        }
                    }
                }
            }
        }
        item {
            Text(androidx.compose.ui.text.buildAnnotatedString {
                append(com.timora.nativeapp.i18n.Tr.t("Продолжая, вы соглашаетесь с "))
                withLink(androidx.compose.ui.text.LinkAnnotation.Url(PrivacyLinks.POLICY,
                    androidx.compose.ui.text.TextLinkStyles(androidx.compose.ui.text.SpanStyle(color = TimoraColors.inkSecondary,
                        textDecoration = androidx.compose.ui.text.style.TextDecoration.Underline)))) { append(com.timora.nativeapp.i18n.Tr.t("Политикой конфиденциальности")) }
                append(".")
            }, Modifier.fillMaxWidth().padding(top = TimoraSpacing.xxl, bottom = TimoraSpacing.xxl), style = TimoraText.caption,
                color = TimoraColors.inkSecondary, textAlign = TextAlign.Center)
        }
    }
}

@Composable
private fun EmailCodeForm(vm: TimoraViewModel, state: TimoraUiState, signIn: Boolean, onConfirmed: () -> Unit = {}) {
    var address by rememberSaveable { mutableStateOf(if (signIn) "" else state.account?.email.orEmpty()) }
    var sentTo by rememberSaveable { mutableStateOf("") }
    var resendAt by rememberSaveable { mutableLongStateOf(0L) }
    var code by remember { mutableStateOf("") }
    var seconds by remember { mutableIntStateOf(0) }
    val busy = state.isBusy("auth") || state.isBusy("email") || state.isBusy("social")
    val email = address.trim()
    val valid = android.util.Patterns.EMAIL_ADDRESS.matcher(email).matches()
    LaunchedEffect(resendAt) {
        do {
            seconds = ((resendAt - android.os.SystemClock.elapsedRealtime() + 999) / 1000).coerceAtLeast(0).toInt()
            if (seconds > 0) delay(1000)
        } while (seconds > 0)
    }
    fun send() {
        if (busy || !valid || sentTo.isNotEmpty() && seconds > 0) return
        val target = sentTo.ifEmpty { email }
        vm.requestEmailCode(target, signIn) { cooldown ->
            sentTo = target
            code = ""
            seconds = cooldown
            resendAt = android.os.SystemClock.elapsedRealtime() + cooldown * 1000L
        }
    }
    fun submit() {
        if (sentTo.isBlank()) send()
        else if (!busy && code.length == 6) vm.confirmEmail(sentTo, code, signIn, onConfirmed)
    }
    Column(verticalArrangement = Arrangement.spacedBy(12.dp)) {
        if (sentTo.isEmpty()) {
            TimoraTextField(address, { address = it.take(254) }, "Электронная почта", icon = Icons.Outlined.Email,
                enabled = !busy, keyboardOptions = KeyboardOptions(keyboardType = KeyboardType.Email, imeAction = ImeAction.Send),
                keyboardActions = KeyboardActions(onSend = { submit() }))
        } else {
            Text("Код отправлен на $sentTo", style = TimoraText.caption, color = TimoraColors.inkSecondary)
            TimoraTextField(code, { code = it.filter { digit -> digit in '0'..'9' }.take(6) }, "Код из письма",
                icon = Icons.Outlined.Pin, enabled = !busy,
                keyboardOptions = KeyboardOptions(keyboardType = KeyboardType.Number, imeAction = ImeAction.Go),
                keyboardActions = KeyboardActions(onGo = { submit() }))
        }
        TimoraPrimaryButton(if (sentTo.isBlank()) "Получить код" else "Подтвердить код", ::submit,
            isLoading = state.isBusy("email"), isDisabled = busy || if (sentTo.isBlank()) !valid else code.length != 6)
        if (sentTo.isNotEmpty()) {
            TextButton(onClick = { sentTo = ""; code = ""; vm.clearFeedback() }, enabled = !busy) {
                Text("Изменить почту")
            }
            TextButton(onClick = ::send, enabled = !busy && seconds == 0) {
                Text(if (seconds == 0) "Отправить код снова" else "Новый код через $seconds с")
            }
        }
    }
}

@Composable
fun EmailBindingScreen(vm: TimoraViewModel, state: TimoraUiState, onBack: () -> Unit) {
    ScreenPage("Почта", onBack = onBack, subtitle = "Подтвердите адрес, чтобы входить по коду из письма") {
        if (state.emailVerified) {
            item { TimoraStateCard(Icons.Outlined.CheckCircle, "Почта подтверждена", message = state.account?.email.orEmpty()) }
        }
        item { EmailCodeForm(vm, state, signIn = false) { onBack() } }
    }
}

// MARK: - ЭИОС

@Composable
fun EiosScreen(vm: TimoraViewModel, state: TimoraUiState, onBack: () -> Unit) {
    var login by rememberSaveable { mutableStateOf("") }
    // Пароль никогда не кладём в сохраняемое состояние Activity.
    var password by remember { mutableStateOf("") }
    // Как в iOS, пароль стирается после успешного входа, а при ошибке остаётся — не заставляем набирать заново.
    LaunchedEffect(state.eiosLinked) { if (state.eiosLinked) password = "" }
    val options = state.availableInstitutions.filter { it.supportsEios }
    var selected by rememberSaveable { mutableStateOf(state.institution) }
    var choosing by remember { mutableStateOf(false) }
    val institution = options.firstOrNull { it.id == selected }
    val submit = {
        if (institution != null && login.isNotBlank() && password.isNotBlank() && !state.isBusy("auth")) {
            vm.signInEios(login.trim(), password, institution.id)
        }
    }
    AuthColumn(topBarTitle = "ЭИОС", onBack = onBack) {
        if (state.eiosLinked) {
            item { TimoraScreenTitle("ЭИОС", Modifier.padding(top = TimoraSpacing.s), subtitle = "Логин и пароль от сайта вуза") }
            item { TimoraStateCard(Icons.Outlined.CheckCircle, "ЭИОС подключён", Modifier.padding(top = TimoraSpacing.xxl),
                message = "Оценки и справки синхронизируются автоматически.") }
            item { TimoraSecondaryButton("Отключить ЭИОС", vm::unlinkEios, Modifier.padding(top = TimoraSpacing.m),
                icon = Icons.Outlined.LinkOff, tint = TimoraColors.critical) }
            return@AuthColumn
        }
        item { TimoraScreenTitle("Вход через ЭИОС", Modifier.padding(top = TimoraSpacing.s), subtitle = "Те же логин и пароль, что на сайте вуза") }
        item {
            Column(Modifier.padding(top = TimoraSpacing.xxl), verticalArrangement = Arrangement.spacedBy(TimoraSpacing.l)) {
                if (!state.authenticated) {
                    Box {
                        TimoraRow("Учебное заведение", subtitle = institution?.title ?: "Выберите вуз",
                            icon = Icons.Outlined.AccountBalance, showsChevron = true,
                            onTap = { if (!state.isBusy("auth")) choosing = true })
                        DropdownMenu(choosing, onDismissRequest = { choosing = false }) {
                            options.forEach { option ->
                                DropdownMenuItem(text = { Text(option.subtitle) }, onClick = {
                                    if (selected != option.id) { login = ""; password = "" }
                                    selected = option.id
                                    choosing = false
                                })
                            }
                        }
                    }
                }
                TimoraTextField(login, { login = it }, "Логин ЭИОС", label = "Логин", icon = Icons.Outlined.Person,
                    keyboardOptions = KeyboardOptions(autoCorrectEnabled = false, imeAction = ImeAction.Next))
                TimoraTextField(password, { password = it }, "••••••••", label = "Пароль", icon = Icons.Outlined.Lock,
                    isSecure = true, keyboardOptions = KeyboardOptions(imeAction = ImeAction.Go),
                    keyboardActions = KeyboardActions(onGo = { submit() }))
            }
        }
        item { TimoraPrimaryButton("Войти", submit, Modifier.padding(top = TimoraSpacing.xxl),
            isLoading = state.isBusy("auth"), isDisabled = institution == null || login.isBlank() || password.isBlank()) }
        item {
            TimoraCard(Modifier.fillMaxWidth().padding(top = TimoraSpacing.xxl), radius = TimoraRadius.medium,
                padding = PaddingValues(TimoraSpacing.l)) {
                Column(verticalArrangement = Arrangement.spacedBy(TimoraSpacing.s)) {
                    Row(verticalAlignment = Alignment.CenterVertically) {
                        Icon(Icons.Outlined.Security, null, Modifier.size(18.dp), tint = TimoraColors.ink)
                        Spacer(Modifier.width(TimoraSpacing.s))
                        Text("Что происходит с паролем", style = TimoraText.headline)
                    }
                    Text("Пароль передаётся по HTTPS серверу Timora только для запросов к ЭИОС. На устройстве он хранится в защищённом хранилище, вне резервных копий.",
                        style = TimoraText.caption, color = TimoraColors.inkSecondary)
                }
            }
        }
    }
}

// MARK: - Telegram и ВКонтакте

/**
 * Привязка через бота — как `TelegramSignInView` в iOS: код, открытие бота, подписка на канал.
 * Статус проверяется сам каждые 4 секунды, кнопка «Я подтвердил» не нужна.
 */
@Composable
fun SocialScreen(vm: TimoraViewModel, state: TimoraUiState, provider: AuthProvider, onBack: () -> Unit) {
    val context = LocalContext.current
    val social = state.socialState
    val channelUrl = state.socialLink?.groupUrl?.takeIf(String::isNotBlank)
        ?: state.socialStatus?.groupUrl?.takeIf(String::isNotBlank) ?: provider.fallbackChannelUrl
    LaunchedEffect(provider) {
        vm.openSocial(provider)
        while (true) {
            delay(4_000)
            if (vm.state.value.socialState.isLinked) break
            vm.checkSocial()
        }
    }
    val telegram = provider == AuthProvider.TELEGRAM
    AuthColumn(topBarTitle = provider.title, onBack = onBack) {
        item {
            TimoraScreenTitle("Вход через ${provider.title}", Modifier.padding(top = TimoraSpacing.s),
                // Подписка на канал и сообщество необязательна (27.10.2026).
                subtitle = if (telegram) "Подтвердите аккаунт в боте — и вход готов"
                else "Отправьте код сообществу Timora — и вход готов")
        }
        item { SocialStatusCard(social, provider, state.isBusy("social"), Modifier.padding(top = TimoraSpacing.l)) }
        val gap = Modifier.padding(top = TimoraSpacing.l)
        when (social) {
            SocialState.NotLinked -> item {
                TimoraPrimaryButton("Получить код", { vm.startSocial(provider) }, gap,
                    icon = Icons.AutoMirrored.Outlined.Send, isLoading = state.isBusy("social"))
            }
            is SocialState.AwaitingConfirmation -> {
                item { SocialCodeCard(social.code, social.deepLink, provider, gap) { openExternal(context, it, vm::showError) } }
                item { SocialSubscriptionCard(provider, required = false, gap) { openExternal(context, channelUrl, vm::showError) } }
            }
            is SocialState.AwaitingSubscription -> {
                item { SocialSubscriptionCard(provider, required = true, gap) { openExternal(context, channelUrl, vm::showError) } }
                item { TimoraSecondaryButton("Я подписался — проверить", vm::checkSocial, gap, icon = Icons.Outlined.Refresh) }
            }
            is SocialState.Linked -> item {
                TimoraStateCard(Icons.Outlined.CheckCircle, "${provider.title} подтверждён", gap,
                    message = if (state.authenticated) "Аккаунт привязан." else "Продолжаем настройку профиля.")
            }
            is SocialState.Unavailable -> item {
                TimoraStateCard(Icons.Outlined.Build, "Вход через ${provider.title} недоступен", gap,
                    message = social.reason, actionTitle = "Повторить", onAction = vm::checkSocial)
            }
        }
        item { SocialHowItWorksCard(provider, gap) }
        if (provider in state.linkedProviders) item {
            TimoraSecondaryButton("Отключить ${provider.title}", { vm.unlinkSocial(provider) }, gap, tint = TimoraColors.critical)
        }
    }
}

@Composable
private fun SocialStatusCard(state: SocialState, provider: AuthProvider, working: Boolean, modifier: Modifier = Modifier) {
    TimoraCard(modifier.fillMaxWidth(), radius = TimoraRadius.card, shadow = true, padding = PaddingValues(TimoraSpacing.l)) {
        Row(verticalAlignment = Alignment.CenterVertically) {
            Box(Modifier.size(44.dp).clip(RoundedCornerShape(TimoraRadius.small)).background(TimoraColors.surfaceMuted),
                contentAlignment = Alignment.Center) {
                if (state.isLinked) Icon(Icons.Filled.CheckCircle, null, Modifier.size(22.dp), tint = TimoraColors.positive)
                else if (provider == AuthProvider.VK) VKLogo(size = 22.dp, color = TimoraColors.vk)
                else Icon(Icons.AutoMirrored.Outlined.Send, null, Modifier.size(20.dp), tint = TimoraColors.ink)
            }
            Spacer(Modifier.width(TimoraSpacing.l))
            Column(Modifier.weight(1f), verticalArrangement = Arrangement.spacedBy(3.dp)) {
                Text("Статус", style = TimoraText.caption, color = TimoraColors.inkSecondary)
                Text(state.title, style = TimoraText.cardTitle)
            }
            if (working) CircularProgressIndicator(Modifier.size(18.dp), color = TimoraColors.ink, strokeWidth = 2.dp)
        }
    }
}

@Composable
private fun SocialCodeCard(code: String, deepLink: String, provider: AuthProvider, modifier: Modifier = Modifier,
                           open: (String) -> Unit) {
    val context = LocalContext.current
    val haptics = LocalHapticFeedback.current
    var copied by remember { mutableStateOf(false) }
    LaunchedEffect(copied) { if (copied) { delay(3_000); copied = false } }
    val copy = {
        (context.getSystemService(Context.CLIPBOARD_SERVICE) as ClipboardManager)
            .setPrimaryClip(ClipData.newPlainText("Код привязки Timora", code))
        haptics.performHapticFeedback(HapticFeedbackType.Confirm)
        copied = true
    }
    val vk = provider == AuthProvider.VK
    TimoraCard(modifier.fillMaxWidth(), radius = TimoraRadius.card, padding = PaddingValues(TimoraSpacing.l)) {
        Column(verticalArrangement = Arrangement.spacedBy(TimoraSpacing.m)) {
            TimoraOverline(if (vk) "Шаг 1 · код для сообщества" else "Шаг 1 · код для бота")
            // Код копируется тапом по нему и кнопкой — вводить руками не нужно.
            Row(Modifier.fillMaxWidth().clip(RoundedCornerShape(TimoraRadius.medium)).background(TimoraColors.surfaceMuted)
                .clickable(role = Role.Button, onClickLabel = "Скопировать код", onClick = copy)
                .padding(horizontal = TimoraSpacing.l, vertical = TimoraSpacing.m), verticalAlignment = Alignment.CenterVertically) {
                Text(code, Modifier.weight(1f), style = TimoraText.custom(30, FontWeight.Bold).copy(letterSpacing = 6.sp))
                Icon(if (copied) Icons.Filled.CheckCircle else Icons.Outlined.ContentCopy, null, Modifier.size(20.dp),
                    tint = if (copied) TimoraColors.positive else TimoraColors.inkSecondary)
            }
            Text(when {
                copied && vk -> "Код скопирован — отправьте его сообществу Timora."
                copied -> "Код скопирован — вставьте его в чат с ботом."
                vk -> "Нажмите на код, чтобы скопировать, и отправьте его сообществу Timora. Код действует 15 минут."
                else -> "Нажмите на код, чтобы скопировать. Через «Открыть бота» он подставится сам. Код действует 15 минут."
            }, style = TimoraText.caption, color = if (copied) TimoraColors.positive else TimoraColors.inkSecondary)
            if (deepLink.isNotBlank()) TimoraPrimaryButton(provider.botTitle, { open(deepLink) }, icon = Icons.AutoMirrored.Outlined.Send)
            TimoraSecondaryButton(if (copied) "Скопировано" else "Скопировать код", copy,
                icon = if (copied) Icons.Outlined.Check else Icons.Outlined.ContentCopy)
        }
    }
}

@Composable
private fun SocialSubscriptionCard(provider: AuthProvider, required: Boolean, modifier: Modifier = Modifier, subscribe: () -> Unit) {
    val shape = RoundedCornerShape(TimoraRadius.card)
    TimoraCard(modifier.fillMaxWidth().then(if (required) Modifier.border(1.5.dp, TimoraColors.warning.copy(alpha = .5f), shape) else Modifier),
        radius = TimoraRadius.card, shadow = required, padding = PaddingValues(TimoraSpacing.l)) {
        Column(verticalArrangement = Arrangement.spacedBy(TimoraSpacing.m)) {
            TimoraOverline(if (required) "Остался шаг · подписка" else "Шаг 2 · подписка")
            Text("Подпишитесь на ${provider.subscriptionTarget}", style = TimoraText.cardTitle)
            Text("Без подписки на ${provider.subscriptionTarget} привязка не активируется. Если отписаться — ${provider.title} отключится.",
                style = TimoraText.caption, color = TimoraColors.inkSecondary)
            TimoraPrimaryButton("Подписаться", subscribe, icon = Icons.Outlined.Campaign)
        }
    }
}

@Composable
private fun SocialHowItWorksCard(provider: AuthProvider, modifier: Modifier = Modifier) {
    TimoraCard(modifier.fillMaxWidth(), radius = TimoraRadius.medium, padding = PaddingValues(TimoraSpacing.l)) {
        Column(verticalArrangement = Arrangement.spacedBy(TimoraSpacing.s)) {
            Row(verticalAlignment = Alignment.CenterVertically) {
                Icon(Icons.AutoMirrored.Outlined.FormatListBulleted, null, Modifier.size(18.dp), tint = TimoraColors.ink)
                Spacer(Modifier.width(TimoraSpacing.s))
                Text("Как это работает", style = TimoraText.headline)
            }
            Text(if (provider == AuthProvider.VK)
                "1. Приложение получает одноразовый код с сервера.\n2. Вы отправляете его сообществу Timora или открываете мини-приложение ВК.\n3. Сервер проверяет подписку на сообщество.\n4. После подписки привязка активируется.\n\nКлюч сообщества хранится только на сервере."
            else "1. Приложение получает одноразовый код с сервера.\n2. Вы открываете бота — он связывает аккаунт с этим устройством.\n3. Бот проверяет подписку на канал Timora.\n4. После подписки вход завершается.\n\nТокен бота хранится только на сервере и в приложение не попадает.",
                style = TimoraText.caption, color = TimoraColors.inkSecondary)
        }
    }
}

// MARK: - Имя

/** Шаг после входа: имя и фамилия. Дальше — выбор группы. */
@Composable
fun ProfileSetupScreen(vm: TimoraViewModel, state: TimoraUiState) {
    var first by rememberSaveable { mutableStateOf(state.account?.firstName.orEmpty()) }
    var last by rememberSaveable { mutableStateOf(state.account?.lastName.orEmpty()) }
    val valid = first.trim().length >= 2
    val save = { if (valid) vm.saveProfile(first.trim(), last.trim()) }
    AuthColumn {
        item { TimoraBrandMark(Modifier.padding(top = TimoraSpacing.xxl), size = 44.dp) }
        item { TimoraScreenTitle("Как вас зовут?", Modifier.padding(top = TimoraSpacing.xxl),
            subtitle = "Имя видно только вам — оно нужно для приветствия и профиля") }
        item {
            Column(Modifier.padding(top = TimoraSpacing.xxl), verticalArrangement = Arrangement.spacedBy(TimoraSpacing.l)) {
                TimoraTextField(first, { first = it }, "Иван", label = "Имя", icon = Icons.Outlined.Person,
                    keyboardOptions = KeyboardOptions(capitalization = KeyboardCapitalization.Words, imeAction = ImeAction.Next))
                TimoraTextField(last, { last = it }, "Иванов", label = "Фамилия", icon = Icons.Outlined.Badge,
                    keyboardOptions = KeyboardOptions(capitalization = KeyboardCapitalization.Words, imeAction = ImeAction.Go),
                    keyboardActions = KeyboardActions(onGo = { save() }))
            }
        }
        item { TimoraPrimaryButton("Продолжить", save, Modifier.padding(top = TimoraSpacing.xxl),
            isLoading = state.isBusy("profile"), isDisabled = !valid) }
        state.account?.provider?.let { provider -> item {
            Text("Вход подтверждён: ${provider.title}", Modifier.fillMaxWidth().padding(top = TimoraSpacing.xl),
                style = TimoraText.caption, color = TimoraColors.inkTertiary, textAlign = TextAlign.Center)
        } }
    }
}

// MARK: - Выбор вуза

/**
 * Выбор учебного заведения. Порядок онбординга: сначала вуз, потом группа — список групп зависит от вуза.
 * Тот же экран открывается из настроек: там выбор применяется сразу.
 */
@Composable
fun InstitutionSelectionScreen(vm: TimoraViewModel, state: TimoraUiState, onboarding: Boolean = false,
                               onBack: (() -> Unit)? = null) {
    var query by rememberSaveable { mutableStateOf("") }
    // На онбординге ничего не выбрано заранее: «Продолжить» доступна только после явного выбора.
    var selectedId by rememberSaveable { mutableStateOf(if (onboarding) "" else state.institution) }
    LaunchedEffect(Unit) { vm.loadInstitutions() }
    val needle = query.trim().lowercase(russian)
    val results = remember(state.institutions, needle) {
        val source = state.availableInstitutions
        val matched = if (needle.isEmpty()) source else source.filter { needle in it.searchText }
        // Подключённые — сверху, «скоро» — в конце: заглушек много, вузы не должны в них тонуть.
        matched.filter { it.isEnabled } + matched.filterNot { it.isEnabled }
    }
    AuthColumn(
        topBarTitle = if (onboarding) null else "Учебное заведение", onBack = onBack,
        background = if (onboarding) TimoraColors.elevatedBackground else TimoraColors.background,
        bottom = if (!onboarding) null else { {
            TimoraPrimaryButton("Продолжить", { vm.selectInstitution(selectedId) },
                isLoading = state.isBusy("selection"), isDisabled = selectedId.isBlank())
        } },
    ) {
        if (onboarding) item { TimoraBrandMark(Modifier.padding(top = TimoraSpacing.l), size = 44.dp) }
        item { TimoraScreenTitle("Выберите вуз", Modifier.padding(top = if (onboarding) TimoraSpacing.xxl else TimoraSpacing.s),
            subtitle = "От него зависят расписание, группы и доступные сервисы") }
        item { TimoraSearchField(query, { query = it }, "Поиск по названию или городу", Modifier.padding(top = TimoraSpacing.xxl)) }
        item { TimoraSectionLabel(if (results.isEmpty()) "Ничего не найдено" else "Учебные заведения",
            Modifier.padding(top = TimoraSpacing.xxl, bottom = TimoraSpacing.m)) }
        if (results.isEmpty()) item {
            TimoraEmptyState("Вуз не найден", message = "Попробуйте другой запрос — например, «НГТУ» или «Новосибирск».",
                icon = Icons.Outlined.Search)
        } else items(results, key = { it.id }) { institution ->
            InstitutionRow(institution, selectedId == institution.id, Modifier.padding(bottom = TimoraSpacing.m)) {
                if (!institution.isEnabled) vm.showNotice("Это учебное заведение скоро появится")
                else {
                    selectedId = institution.id
                    if (!onboarding) { vm.selectInstitution(institution.id); onBack?.invoke() }
                }
            }
        }
    }
}

@Composable
private fun InstitutionRow(institution: AcademicInstitution, selected: Boolean, modifier: Modifier = Modifier, onTap: () -> Unit) {
    val shape = RoundedCornerShape(TimoraRadius.medium)
    val enabled = institution.isEnabled
    TimoraCard(modifier.fillMaxWidth().alpha(if (enabled) 1f else .55f)
        .then(if (selected) Modifier.border(1.5.dp, TimoraColors.ink, shape) else Modifier),
        radius = TimoraRadius.medium, onTap = onTap,
        padding = PaddingValues(horizontal = TimoraSpacing.l, vertical = TimoraSpacing.m)) {
        Row(Modifier.heightIn(min = 48.dp), verticalAlignment = Alignment.CenterVertically) {
            val hasLogo = institution.logo.isNotBlank()
            // У логотипа белая подложка: фирменные знаки нарисованы на белом.
            Box(Modifier.size(40.dp).clip(RoundedCornerShape(TimoraRadius.small))
                .background(if (hasLogo) Color.White else if (selected) TimoraColors.ink else TimoraColors.surfaceMuted),
                contentAlignment = Alignment.Center) {
                val letters: @Composable () -> Unit = {
                    Text(institutionAbbreviation(institution.title), style = TimoraText.custom(11, FontWeight.Bold,
                        when { hasLogo -> Color(0xFF141414); selected -> TimoraColors.onInk; enabled -> TimoraColors.ink; else -> TimoraColors.inkSecondary }),
                        maxLines = 1, overflow = TextOverflow.Clip)
                }
                if (hasLogo) RemoteImage(institution.logo, Modifier.fillMaxSize().padding(3.dp), grayscale = !enabled, placeholder = letters)
                else letters()
            }
            Spacer(Modifier.width(TimoraSpacing.l))
            Column(Modifier.weight(1f), verticalArrangement = Arrangement.spacedBy(3.dp)) {
                Row(verticalAlignment = Alignment.CenterVertically) {
                    Text(institution.title, Modifier.weight(1f, fill = false), style = TimoraText.custom(17, FontWeight.SemiBold,
                        if (enabled) TimoraColors.ink else TimoraColors.inkSecondary), maxLines = 1, overflow = TextOverflow.Ellipsis)
                    if (!enabled) { Spacer(Modifier.width(TimoraSpacing.xs)); TimoraBadge("Скоро") }
                }
                val note = institution.comingSoonNote
                Text(if (!enabled || note.isEmpty()) institution.subtitle else "${institution.city} · $note",
                    style = TimoraText.caption, color = TimoraColors.inkSecondary, maxLines = 2, overflow = TextOverflow.Ellipsis)
            }
            if (enabled) {
                Spacer(Modifier.width(TimoraSpacing.s))
                Icon(if (selected) Icons.Outlined.Check else Icons.AutoMirrored.Outlined.KeyboardArrowRight, null, Modifier.size(20.dp),
                    tint = if (selected) TimoraColors.ink else TimoraColors.inkTertiary)
            }
        }
    }
}

/** Названия вузов — сами аббревиатуры («НГТУ»), берём до четырёх букв; у длинных названий — инициалы слов. */
private fun institutionAbbreviation(title: String): String {
    val words = title.split(' ').filter(String::isNotBlank)
    return if (words.size >= 2) words.take(3).map { it.first() }.joinToString("").uppercase(russian)
    else title.take(4).uppercase(russian)
}

// MARK: - Выбор группы

private fun normalizedGroupSearch(value: String) =
    value.lowercase(russian).replace('ё', 'е').filter(Char::isLetterOrDigit)

/** Выбор учебной группы внутри выбранного вуза. На онбординге — кнопка «Продолжить» внизу. */
@Composable
fun GroupSelectionScreen(vm: TimoraViewModel, state: TimoraUiState, onboarding: Boolean = false, onBack: (() -> Unit)? = null) {
    var query by rememberSaveable(state.institution) { mutableStateOf("") }
    var selected by rememberSaveable(state.institution) { mutableStateOf(if (onboarding) "" else state.group) }
    LaunchedEffect(state.institution) { if (state.groups.isEmpty()) vm.loadGroups() }
    val needle = normalizedGroupSearch(query)
    val results = remember(state.groups, state.favoriteGroups, needle) {
        if (needle.isNotEmpty()) state.groups.filter { normalizedGroupSearch("${it.name} ${it.institute} ${it.speciality}").contains(needle) }
        else {
            // Пустой поиск: сперва избранные, затем остальные.
            val favorites = state.groups.filter { state.isFavorite(it.name) }
            favorites + state.groups.filterNot { state.isFavorite(it.name) }
        }
    }
    val loading = state.isBusy("groups")
    AuthColumn(
        topBarTitle = if (onboarding) null else "Группа", onBack = onBack,
        background = if (onboarding) TimoraColors.elevatedBackground else TimoraColors.background,
        bottom = if (!onboarding) null else { {
            TimoraPrimaryButton("Продолжить", { vm.selectGroup(selected); vm.completeOnboarding() },
                isLoading = state.isBusy("selection"), isDisabled = selected.isBlank())
        } },
    ) {
        if (onboarding) item { TimoraBrandMark(Modifier.padding(top = TimoraSpacing.l), size = 44.dp) }
        item { TimoraScreenTitle("Выберите группу", Modifier.padding(top = if (onboarding) TimoraSpacing.xxl else TimoraSpacing.s),
            subtitle = "Найдите свою учебную группу — расписание подтянется автоматически") }
        if (onboarding) state.currentInstitution?.let { institution -> item {
            // Какой вуз выбран — видно сразу; сменить его можно одним нажатием, не теряя шаг.
            Text("${institution.title} · сменить вуз", Modifier.padding(top = TimoraSpacing.s)
                .clickable(role = Role.Button) { vm.resetInstitutionChoice() },
                style = TimoraText.captionStrong, color = TimoraColors.inkSecondary)
        } }
        item { TimoraSearchField(query, { query = it }, "Поиск по номеру или названию", Modifier.padding(top = TimoraSpacing.xxl)) }
        item {
            Row(Modifier.padding(top = TimoraSpacing.xxl, bottom = TimoraSpacing.m), verticalAlignment = Alignment.CenterVertically) {
                TimoraSectionLabel(when {
                    query.isNotBlank() -> "Результаты поиска"
                    state.groups.none { state.isFavorite(it.name) } -> "Все группы"
                    else -> "Избранные и все группы"
                }, Modifier.weight(1f))
                if (loading) CircularProgressIndicator(Modifier.size(16.dp), color = TimoraColors.inkSecondary, strokeWidth = 2.dp)
            }
        }
        val error = state.groupsError
        if (error != null && (state.groupsUsingCache || (results.isEmpty() && !loading))) item {
            TimoraOfflineNotice(Modifier.padding(bottom = TimoraSpacing.m), message = error, onRetry = vm::loadGroups)
        }
        if (results.isEmpty()) item {
            if (loading) TimoraSkeletonList(count = 4)
            else TimoraEmptyState("Группа не найдена", message = "Проверьте номер группы или попробуйте другой запрос.",
                icon = Icons.Outlined.Search, actionTitle = "Обновить список", onAction = vm::loadGroups)
        } else items(results, key = { "${it.id}:${it.name}" }) { group ->
            GroupRow(group, selected == group.name, state.isFavorite(group.name), Modifier.padding(bottom = TimoraSpacing.m)) {
                selected = group.name
                if (!onboarding) { vm.selectGroup(group.name); onBack?.invoke() }
            }
        }
    }
}

@Composable
private fun GroupRow(group: StudyGroup, selected: Boolean, favorite: Boolean, modifier: Modifier = Modifier, onTap: () -> Unit) {
    val shape = RoundedCornerShape(TimoraRadius.medium)
    TimoraCard(modifier.fillMaxWidth().then(if (selected) Modifier.border(1.5.dp, TimoraColors.ink, shape) else Modifier),
        radius = TimoraRadius.medium, onTap = onTap, padding = PaddingValues(horizontal = TimoraSpacing.l)) {
        Row(Modifier.height(72.dp), verticalAlignment = Alignment.CenterVertically) {
            Box(Modifier.size(40.dp).clip(RoundedCornerShape(TimoraRadius.small))
                .background(if (selected) TimoraColors.ink else TimoraColors.surfaceMuted), contentAlignment = Alignment.Center) {
                Text(groupAbbreviation(group.name), style = TimoraText.captionStrong,
                    color = if (selected) TimoraColors.onInk else TimoraColors.ink)
            }
            Spacer(Modifier.width(TimoraSpacing.l))
            Column(Modifier.weight(1f), verticalArrangement = Arrangement.spacedBy(3.dp)) {
                Row(verticalAlignment = Alignment.CenterVertically) {
                    Text(group.name, style = TimoraText.custom(17, FontWeight.SemiBold))
                    if (favorite) { Spacer(Modifier.width(TimoraSpacing.xs)); Icon(Icons.Filled.Star, "Избранная", Modifier.size(12.dp), tint = TimoraColors.warning) }
                }
                Text(group.subtitle.ifBlank { "Учебная группа" }, style = TimoraText.caption, color = TimoraColors.inkSecondary,
                    maxLines = 1, overflow = TextOverflow.Ellipsis)
            }
            Spacer(Modifier.width(TimoraSpacing.s))
            Icon(if (selected) Icons.Outlined.Check else Icons.AutoMirrored.Outlined.KeyboardArrowRight, null, Modifier.size(20.dp),
                tint = if (selected) TimoraColors.ink else TimoraColors.inkTertiary)
        }
    }
}

private fun groupAbbreviation(name: String): String {
    val letters = name.split(Regex("[^\\p{L}]+")).filter(String::isNotBlank).map { it.first() }
    return (if (letters.size >= 2) letters.take(2).joinToString("") else name.take(2)).uppercase(russian)
}

// MARK: - Профиль (фото, имя, почта)

@Composable
fun Avatar(path: String, modifier: Modifier = Modifier, size: Dp = 56.dp, onTap: (() -> Unit)? = null) {
    val context = LocalContext.current
    val bitmap by produceState<ImageBitmap?>(null, path) {
        value = withContext(Dispatchers.IO) { runCatching {
            if (path.isBlank()) return@runCatching null
            // Своё фото хранится файлом «…/avatar.jpg?v=версия»: версия нужна только чтобы перечитать картинку.
            val uri = Uri.parse(path).let { if (it.scheme.isNullOrBlank()) Uri.fromFile(java.io.File(path.substringBefore('?'))) else it }
            val bounds = BitmapFactory.Options().apply { inJustDecodeBounds = true }
            context.contentResolver.openInputStream(uri)?.use { BitmapFactory.decodeStream(it, null, bounds) }
            var sample = 1
            while (bounds.outWidth / sample > 512 || bounds.outHeight / sample > 512) sample *= 2
            context.contentResolver.openInputStream(uri)?.use { BitmapFactory.decodeStream(it, null,
                BitmapFactory.Options().apply { inSampleSize = sample }) }?.asImageBitmap()
        }.getOrNull() }
    }
    Box(modifier.size(size).clip(CircleShape).background(TimoraColors.surfaceMuted)
        .then(if (onTap != null) Modifier.clickable(onClick = onTap) else Modifier), contentAlignment = Alignment.Center) {
        if (bitmap != null) Image(bitmap!!, "Фото профиля", Modifier.fillMaxSize(), contentScale = ContentScale.Crop)
        else Icon(if (onTap == null) Icons.Outlined.Person else Icons.Outlined.AddAPhoto, "Фото профиля", tint = TimoraColors.inkSecondary)
    }
}

@Composable
fun EditProfileScreen(vm: TimoraViewModel, state: TimoraUiState, setup: Boolean = false, onBack: (() -> Unit)? = null,
                      navigate: (String) -> Unit = {}) {
    var first by rememberSaveable { mutableStateOf(state.account?.firstName.orEmpty()) }
    var last by rememberSaveable { mutableStateOf(state.account?.lastName.orEmpty()) }
    var submitted by remember { mutableStateOf(false) }
    var photoMenu by remember { mutableStateOf(false) }
    val avatar = state.account?.avatarPath.orEmpty()
    // Фото из галереи сразу уходит в аккаунт — его увидят iOS и мини-аппы, как в iOS-приложении.
    val picker = rememberLauncherForActivityResult(ActivityResultContracts.PickVisualMedia()) { uri -> if (uri != null) vm.setAvatar(uri) }
    fun pick() = picker.launch(PickVisualMediaRequest(ActivityResultContracts.PickVisualMedia.ImageOnly))
    LaunchedEffect(state.isBusy("profile"), state.account) {
        if (submitted && !state.isBusy("profile") && state.error == null && state.account?.firstName == first.trim()) {
            submitted = false; onBack?.invoke()
        }
    }
    ScreenPage(if (setup) "Как вас зовут?" else "Профиль", onBack = onBack,
        subtitle = if (setup) "Добавьте имя и фото — так Timora будет узнавать вас" else null) {
        item { Column(Modifier.fillMaxWidth().padding(vertical = 12.dp), horizontalAlignment = Alignment.CenterHorizontally) {
            Box {
                Avatar(avatar, size = 96.dp, onTap = { if (avatar.isBlank()) pick() else photoMenu = true })
                DropdownMenu(photoMenu, { photoMenu = false }) {
                    DropdownMenuItem({ Text("Заменить фото") }, { photoMenu = false; pick() })
                    DropdownMenuItem({ Text("Удалить фото", color = TimoraColors.critical) }, { photoMenu = false; vm.removeAvatar() })
                }
            }
            Spacer(Modifier.height(8.dp))
            TextButton(onClick = { if (avatar.isBlank()) pick() else photoMenu = true }, enabled = !state.isBusy("avatar")) {
                Text(if (avatar.isBlank()) "Загрузить фото" else "Изменить фото", style = TimoraText.calloutStrong, color = TimoraColors.ink)
            }
        } }
        item { TimoraTextField(first, { first = it }, "Имя", label = "Имя") }
        item { TimoraTextField(last, { last = it }, "Фамилия", label = "Фамилия") }
        if (!setup) item { TimoraRow("Почта", subtitle = state.account?.email?.takeIf(String::isNotBlank) ?: "Добавить адрес",
            icon = Icons.Outlined.Email, trailingText = if (state.emailVerified) "Подтверждена" else null,
            showsChevron = true, onTap = { navigate("email") }) }
        if (!setup) item { TimoraRow("Учебная группа", subtitle = "Расписание и сессия загружаются для неё", icon = Icons.Outlined.Groups,
            trailingText = state.group.ifBlank { "—" }, showsChevron = true, onTap = { navigate("group") }) }
        item { Spacer(Modifier.height(8.dp)); TimoraPrimaryButton(if (setup) "Продолжить" else "Сохранить", {
            submitted = true; vm.saveProfile(first.trim(), last.trim())
        }, isLoading = state.isBusy("profile"), isDisabled = first.isBlank() || last.isBlank()) }
        if (!setup) item { Text("Имя, группа и фото общие для приложения и мини-аппов Timora. Способ входа (${state.account?.provider?.title ?: "—"}) " +
            "изменить нельзя — для смены выйдите из аккаунта.", style = TimoraText.caption, color = TimoraColors.inkTertiary) }
    }
}
