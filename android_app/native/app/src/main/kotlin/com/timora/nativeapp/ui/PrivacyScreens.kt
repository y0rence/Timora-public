package com.timora.nativeapp.ui

import com.timora.nativeapp.i18n.AppLanguage
import com.timora.nativeapp.i18n.Tr
import androidx.activity.result.contract.ActivityResultContracts
import androidx.activity.compose.rememberLauncherForActivityResult
import androidx.compose.foundation.layout.*
import androidx.compose.foundation.lazy.items
import androidx.compose.material.icons.Icons
import androidx.compose.material.icons.automirrored.outlined.Send
import androidx.compose.material.icons.outlined.*
import androidx.compose.material3.*
import androidx.compose.runtime.*
import androidx.compose.ui.Alignment
import androidx.compose.ui.Modifier
import androidx.compose.ui.platform.LocalContext
import androidx.compose.ui.unit.dp
import com.timora.nativeapp.BuildConfig
import com.timora.nativeapp.data.*
import com.timora.nativeapp.state.*
import com.timora.nativeapp.reminders.LessonReminders
import kotlinx.coroutines.launch

/** Документы о персональных данных — те же, что указаны в сторах. */
object PrivacyLinks {
    const val POLICY = "https://mytimora.ru/app/privacy.html"
    const val CHOICES = "https://mytimora.ru/app/privacy-choices.html"
    const val TERMS = "https://mytimora.ru/terms"
}

internal enum class SettingsTopic(val title: String, val detail: String, val keywords: String, val icon: androidx.compose.ui.graphics.vector.ImageVector) {
    SCHEDULE("Учёба и расписание", "Вуз, группа, окна и заметки", "университет преподаватель друзья", Icons.Outlined.CalendarToday),
    NOTIFICATIONS("Уведомления", "Напоминания, изменения расписания и справки", "звук пуш", Icons.Outlined.NotificationsNone),
    WIDGETS("Виджеты и календарь", "Пары на главном экране телефона и в календаре", "экран завтра", Icons.Outlined.Widgets),
    APPEARANCE("Оформление", "Тема, язык, праздники и панель вкладок", "светлая тёмная цвет язык", Icons.Outlined.Palette),
    MIND("Timora Mind", "Вкладка помощника и подсказки в ЭИОС", "чат ии модель микрофон", Icons.Outlined.AutoAwesome),
    PRIVACY("Приватность и данные", "Кэш, защита экрана и данные аккаунта", "пароль удалить память блокировка", Icons.Outlined.Lock),
    ABOUT("О Timora", "Сервер, VPN, поддержка и обновление", "впн сеть регион реклама версия", Icons.Outlined.Info);

    val route get() = "settings:$name"
}

@Composable
internal fun SettingsIndex(onBack: () -> Unit, navigate: (String) -> Unit) {
    var search by androidx.compose.runtime.saveable.rememberSaveable { mutableStateOf("") }
    val terms = search.trim().lowercase().replace('ё', 'е').split(Regex("\\s+")).filter(String::isNotBlank)
    val topics = SettingsTopic.entries.filter {
        val text = "${it.title} ${it.detail} ${it.keywords}".lowercase().replace('ё', 'е')
        terms.all(text::contains)
    }
    ScreenPage("Настройки", onBack = onBack) {
        item { TimoraTextField(search, { search = it.take(100) }, "Поиск по настройкам", icon = Icons.Outlined.Search) }
        if (topics.isEmpty()) item { TimoraEmptyState("Ничего не найдено", message = "Попробуйте другое слово") }
        items(topics, key = { it.name }) { topic ->
            TimoraRow(topic.title, subtitle = topic.detail, icon = topic.icon, showsChevron = true,
                onTap = { navigate(topic.route) })
        }
    }
}

/**
 * Настройки по смыслу, как в iOS: учёба → расписание → внешний вид → офлайн и память →
 * аккаунт → конфиденциальность → Timora. Зависимые пункты видны, только когда включён главный.
 */
@OptIn(androidx.compose.foundation.layout.ExperimentalLayoutApi::class)
@Composable
internal fun SettingsScreen(vm: TimoraViewModel, state: TimoraUiState, topic: SettingsTopic, onBack: () -> Unit, navigate: (String) -> Unit) {
    val context = LocalContext.current
    val settings = state.settings
    var confirmClear by remember { mutableStateOf(false) }
    var confirmAdsOff by remember { mutableStateOf(false) }
    fun update(next: UiSettings) = vm.updateSettings(next)
    // Разрешения спрашиваем в момент включения, как в iOS: без них настройка не включается.
    var pendingAfterNotifications by remember { mutableStateOf<UiSettings?>(null) }
    val notificationPermission = rememberLauncherForActivityResult(ActivityResultContracts.RequestPermission()) { granted ->
        val next = pendingAfterNotifications; pendingAfterNotifications = null
        if (granted && next != null) update(next)
        else vm.showError("Разрешите уведомления в настройках Android — без них напоминать не получится")
    }
    fun withNotifications(next: UiSettings) {
        if (LessonReminders.canNotify(context) || android.os.Build.VERSION.SDK_INT < 33) update(next)
        else { pendingAfterNotifications = next; notificationPermission.launch(android.Manifest.permission.POST_NOTIFICATIONS) }
    }
    val calendarPermission = rememberLauncherForActivityResult(ActivityResultContracts.RequestMultiplePermissions()) { granted ->
        if (granted.values.all { it }) update(state.settings.copy(calendarSync = true))
        else vm.showError("Нет доступа к Календарю — разрешите его в настройках Android")
    }
    var vpnHelp by remember { mutableStateOf(false) }
    if (vpnHelp) {
        val domains = listOf("mytimora.ru", "ru.mytimora.ru", "vk.mytimora.ru", "timoraspace.dev",
            "ru.timoraspace.dev", "ios.timoraspace.dev", "edge.timoraspace.dev", "timoratable.duckdns.org").joinToString("\n")
        AlertDialog(onDismissRequest = { vpnHelp = false }, title = { Text("VPN и Timora") },
            text = { Text("В настройках VPN добавьте Timora в исключения для приложений или направьте эти домены напрямую.\n\n$domains") },
            confirmButton = { TextButton(onClick = {
                val clipboard = context.getSystemService(android.content.Context.CLIPBOARD_SERVICE) as android.content.ClipboardManager
                clipboard.setPrimaryClip(android.content.ClipData.newPlainText("Домены Timora", domains))
                vpnHelp = false
            }) { Text("Скопировать домены") } },
            dismissButton = { TextButton(onClick = { vpnHelp = false }) { Text("Закрыть") } })
    }
    ScreenPage(topic.title, onBack = onBack) {
        when (topic) {
        SettingsTopic.SCHEDULE -> {
            item { TimoraSectionLabel("Учёба") }
            item { TimoraRow("Учебное заведение", subtitle = state.selectedInstitution?.short ?: state.institution,
                icon = Icons.Outlined.AccountBalance, showsChevron = true, onTap = { navigate("institution") }) }
            item { TimoraRow("Учебная группа", subtitle = state.group.ifBlank { "Не выбрана" }, icon = Icons.Outlined.Groups,
                showsChevron = true, onTap = { navigate("group") }) }
            item { Footer("Расписание, сессия и оценки загружаются для выбранных вуза и группы.") }

            item { Spacer(Modifier.height(8.dp)); TimoraSectionLabel("Расписание") }
            item { ToggleRow("Окна между парами", "Свободные промежутки в расписании", settings.windows, Icons.Outlined.Coffee) {
                update(settings.copy(windows = it, windowsOnHome = it && settings.windowsOnHome)) } }
            if (settings.windows) item { ToggleRow("Окна на главной", "Показывать их и в списке «Сегодня»", settings.windowsOnHome,
                Icons.Outlined.Home) { update(settings.copy(windowsOnHome = it)) } }
            item { ToggleRow("Подсветка замен", "Отмечать пары, которые изменились", settings.highlightChanges, Icons.Outlined.Autorenew) {
                update(settings.copy(highlightChanges = it)) } }
            item { ToggleRow("Свайп по дням", "В расписании: справа налево — следующий день, слева направо — предыдущий", settings.swipeDays,
                Icons.Outlined.SwipeLeft) { update(settings.copy(swipeDays = it)) } }
            if (state.institution == AcademicInstitution.SIBSUTIS) item { TimoraRow("Расписание преподавателя",
                subtitle = if (state.teacherMode.isActive) "Вкл. · ${state.teacherMode.name}" else "Выкл.",
                icon = Icons.Outlined.School, showsChevron = true, onTap = { navigate("teacherMode") }) }
            item { ToggleRow("Друзья на главной", "Вместо «Ближайшего дедлайна» — кто из друзей сейчас на паре", vm.friends.isEnabled,
                Icons.Outlined.Groups) { vm.friends.updateEnabled(it) } }
            if (vm.friends.isEnabled) item { TimoraRow("Друзья", subtitle = "Добавить по ID или вручную, избранные — на главной",
                icon = Icons.Outlined.Groups, showsChevron = true, onTap = { navigate("friends") }) }
            item { ToggleRow("Сколько осталось до конца пары", "Минуты рядом с «Идёт сейчас» на главной", settings.countdown,
                Icons.Outlined.Timer) { update(settings.copy(countdown = it)) } }
            item { ToggleRow("Заметки к парам", "Кнопка «Заметка» у каждой пары", settings.lessonNotes, Icons.Outlined.StickyNote2) {
                update(settings.copy(lessonNotes = it)); if (it) { vm.loadNotes(); vm.showNotice("Готово: у каждой пары в расписании появилась кнопка «Заметка»") } } }
            if (state.institution == AcademicInstitution.SIBSUTIS) item { ToggleRow("Заметки старосты", when {
                    !settings.groupNotes -> "Объявления старосты у пар: контрольная, перенос, что принести"
                    state.canShareNotes -> "Вы староста: в окне заметки есть «Для всей группы»"
                    state.groupNotesMember -> "Заметки старосты вашей группы видны у пар"
                    else -> "Видны подтверждённым студентам группы — подтвердитесь в «Посещаемости»"
                }, settings.groupNotes, Icons.Outlined.PushPin) {
                update(settings.copy(groupNotes = it)); vm.loadNotes(); if (it) vm.showNotice("Заметки старосты появятся у пар в расписании") } }
            item { Footer("Заметки к парам хранятся в аккаунте Timora зашифрованными — их видите только вы, в приложении и мини-аппах.") }
        }
        SettingsTopic.ABOUT -> {
            item { TimoraRow("VPN и Timora", subtitle = "Как подключиться напрямую", icon = Icons.Outlined.Wifi,
                showsChevron = true, onTap = { vpnHelp = true }) }

            if (state.serverUrl.isNotBlank()) {
                item { Spacer(Modifier.height(8.dp)); TimoraSectionLabel("Подключение") }
                item { TimoraRow("Сервер выбирается автоматически", subtitle = ServerRegion.describe(state.serverUrl, state.serverSeconds),
                    icon = Icons.Outlined.Dns, showsChevron = false, onTap = { vm.refreshServiceStatus(pickServer = true) }) }
                item { Footer("Приложение само выбирает самый быстрый из доступных серверов — Новосибирск или Нидерланды — и переключается, " +
                    "если один из них не отвечает. Нажмите на строку, чтобы проверить заново.") }
            }

            item { Spacer(Modifier.height(8.dp)); TimoraSectionLabel("Timora") }
            item { ToggleRow("Показывать рекламу", "Баннеры на главной, без всплывающих окон", !state.adsOff, Icons.Outlined.Campaign) { enabled ->
                if (enabled) vm.setAdsEnabled(true) else confirmAdsOff = true } }
            item { TimoraRow("Сообщить о проблеме", subtitle = "Ошибка в расписании, приложении или идея", icon = Icons.Outlined.ReportGmailerrorred,
                showsChevron = true, onTap = { navigate("report") }) }
            item { TimoraRow("Поддержка в Telegram", subtitle = "Ответим на вопрос лично", icon = Icons.AutoMirrored.Outlined.Send,
                showsChevron = true, onTap = { openExternal(context, SUPPORT_URL, vm::showError) }) }
            item { Footer("Реклама оплачивает серверы и обновление расписания — поэтому Timora бесплатна.") }
            item { AppUpdateCard(vm.appUpdates) }
            item {
                Column(Modifier.fillMaxWidth().padding(top = 12.dp), horizontalAlignment = Alignment.CenterHorizontally) {
                    Text("Timora ${BuildConfig.VERSION_NAME} (${BuildConfig.VERSION_CODE})", style = TimoraText.captionStrong, color = TimoraColors.inkSecondary)
                    Text("Расписание, оценки и сессия в одном приложении", style = TimoraText.caption, color = TimoraColors.inkTertiary)
                }
            }
        }
        SettingsTopic.MIND -> {
            item { Spacer(Modifier.height(8.dp)); TimoraSectionLabel("Timora Mind") }
            item { ToggleRow("Показывать вкладку Mind", "Чат, голосовой ввод и вложения", settings.mindEnabled, Icons.Outlined.AutoAwesome) {
                if (!it) vm.mind.stop()
                update(settings.copy(mindEnabled = it))
            } }
            if (state.institution == AcademicInstitution.SIBSUTIS && state.eiosLinked) {
                item { ToggleRow("Подсказки Mind в ЭИОС", "Пояснения к вопросам во время прохождения тестов", settings.mindTutor,
                    Icons.Outlined.Lightbulb) { update(settings.copy(mindTutor = it)) } }
            }
        }
        SettingsTopic.NOTIFICATIONS -> {
            item { Spacer(Modifier.height(8.dp)); TimoraSectionLabel("Уведомления") }
            item { ToggleRow("Напоминать о парах", when {
                    !settings.reminders -> "Уведомление перед началом занятия"
                    state.scheduledReminders > 0 -> "Запланировано: ${state.scheduledReminders} ${reminderWord(state.scheduledReminders)}"
                    else -> "Появятся, когда загрузится расписание"
                }, settings.reminders, Icons.Outlined.NotificationsActive) { enabled ->
                if (enabled) withNotifications(settings.copy(reminders = true)) else update(settings.copy(reminders = false))
            } }
            if (settings.reminders) item {
                Row(Modifier.fillMaxWidth(), horizontalArrangement = Arrangement.spacedBy(8.dp), verticalAlignment = Alignment.CenterVertically) {
                    Text("За", style = TimoraText.callout, color = TimoraColors.inkSecondary)
                    LessonReminders.leadOptions.forEach { minutes ->
                        TimoraChip("$minutes мин", settings.reminderMinutes == minutes, { update(settings.copy(reminderMinutes = minutes)) })
                    }
                }
            }
            item { ToggleRow("Уведомлять, когда справка готова", "Бот напишет в Telegram и ВК, когда справку из ЭИОС можно забирать", settings.certNotify,
                Icons.Outlined.Description) { update(settings.copy(certNotify = it)) } }
            item { ToggleRow("Изменения в расписании", "Уведомление, когда пару перенесли или заменили", settings.scheduleChanges,
                Icons.Outlined.NotificationImportant) { enabled ->
                if (enabled) withNotifications(settings.copy(scheduleChanges = true)) else update(settings.copy(scheduleChanges = false))
            } }
            item { Footer("Напоминания ставятся на телефоне и приходят даже без интернета. Изменения телефон проверяет сам несколько раз в день.") }
        }
        SettingsTopic.WIDGETS -> {
            item { Spacer(Modifier.height(8.dp)); TimoraSectionLabel("Календарь и виджет") }
            item { ToggleRow("Пары в Календаре", "Добавлять занятия в календарь телефона", settings.calendarSync, Icons.Outlined.EventAvailable) { enabled ->
                if (!enabled) update(settings.copy(calendarSync = false))
                else calendarPermission.launch(arrayOf(android.Manifest.permission.READ_CALENDAR, android.Manifest.permission.WRITE_CALENDAR))
            } }
            item { ToggleRow("Виджет", "Пары на сегодня на экране «Домой»", settings.widgetEnabled,
                Icons.Outlined.Widgets) { update(settings.copy(widgetEnabled = it)) } }
        }
        SettingsTopic.APPEARANCE -> {
            item { Spacer(Modifier.height(8.dp)); TimoraSectionLabel("Внешний вид") }
            item { Row(horizontalArrangement = Arrangement.spacedBy(8.dp)) {
                listOf("system" to "Системная", "light" to "Светлая", "dark" to "Тёмная").forEach { (code, title) ->
                    TimoraChip(title, settings.theme == code, { update(settings.copy(theme = code)) })
                }
            } }
            item {
                var holidayMenu by remember { mutableStateOf(false) }
                Box {
                    TimoraRow("Праздничное оформление", subtitle = when (settings.holiday) {
                        "auto" -> "Автоматически, по календарю"
                        "off" -> "Выключено"
                        else -> Holiday.entries.firstOrNull { it.name == settings.holiday }?.title ?: "Автоматически"
                    }, icon = Icons.Outlined.AutoAwesome, showsChevron = true, onTap = { holidayMenu = true })
                    androidx.compose.material3.DropdownMenu(expanded = holidayMenu, onDismissRequest = { holidayMenu = false }) {
                        val choices = listOf("off" to "Выключено", "auto" to "Автоматически") + Holiday.entries.map { it.name to it.title }
                        choices.forEach { (value, title) ->
                            androidx.compose.material3.DropdownMenuItem(text = { Text(title) }, onClick = {
                                holidayMenu = false
                                update(settings.copy(holiday = value))
                            })
                        }
                    }
                }
            }
            item { OptionRow("Обычная панель", "Классическая нижняя панель", !settings.glass, Icons.Outlined.ViewAgenda) { update(settings.copy(glass = false)) } }
            item { OptionRow("Liquid Glass", "Плавающая панель со скользящим выделением", settings.glass, Icons.Outlined.BlurOn) { update(settings.copy(glass = true)) } }
            item { Footer("«Системная» меняется вместе с телефоном: днём светлая, ночью тёмная, если так настроено.") }


            item { Spacer(Modifier.height(8.dp)); TimoraSectionLabel("Язык") }
            item { LanguagePicker(vm) }
            item { Footer("Язык интерфейса. «Как на телефоне» — язык из настроек Android; если его нет в списке, будет русский.") }
        }
        SettingsTopic.PRIVACY -> {
            item { Spacer(Modifier.height(8.dp)); TimoraSectionLabel("Офлайн и память") }
            items(PreloadRange.entries) { range -> OptionRow(range.title, range.subtitle, settings.preload == range, Icons.Outlined.Download) {
                update(settings.copy(preload = range)) } }
            item { TimoraRow("Очистить кэш", subtitle = "Расписание, оценки и временные файлы", icon = Icons.Outlined.DeleteOutline,
                trailingTint = TimoraColors.critical, onTap = { confirmClear = true }) }
            item { Footer("Предзагрузка ускоряет листание недель и позволяет смотреть расписание без сети.") }

            if (state.authenticated && state.eiosLinked) {
                item { Spacer(Modifier.height(8.dp)); TimoraSectionLabel("Аккаунт") }
                item { ToggleRow("Пароль ЭИОС на сервере", if (settings.passwordOnServer) "Пароль синхронизирован (хранится зашифрованным)"
                    else "Оценки открываются в Telegram и ВК без ввода", settings.passwordOnServer, Icons.Outlined.Key) { vm.setPasswordOnServer(it) } }
                item { Footer("Выключено — пароль ЭИОС остаётся только в защищённом хранилище этого телефона, а в мини-аппах его придётся вводить вручную. " +
                    "Включено — сервер хранит пароль в зашифрованном виде.") }
            }

            item { Spacer(Modifier.height(8.dp)); TimoraSectionLabel("Защита данных") }
            item {
                // Блокировка опирается на экран блокировки телефона: без него включить её нельзя (нечем разблокироваться).
                val secure = remember { context.getSystemService(android.app.KeyguardManager::class.java)?.isDeviceSecure == true }
                ToggleRow("Блокировка приложения", when {
                    !secure -> "Сначала задайте код, шаблон или отпечаток в настройках телефона"
                    settings.appLock -> "Откроется по коду, шаблону или отпечатку телефона"
                    else -> "Спрашивать код телефона при запуске и после минуты в фоне"
                }, settings.appLock && secure, Icons.Outlined.Lock) { enabled ->
                    if (enabled && !secure) vm.showNotice("Сначала задайте код, шаблон или отпечаток в настройках телефона")
                    else update(settings.copy(appLock = enabled))
                }
            }
            item { ToggleRow("Скрывать экран", "Без скриншотов и превью в списке приложений, когда вы вошли в аккаунт",
                settings.screenProtection, Icons.Outlined.VisibilityOff) { update(settings.copy(screenProtection = it)) } }
            item { Footer("Оценки, справки и журнал посещаемости нельзя случайно показать или сфотографировать экраном. Блокировка работает без своего пароля — " +
                "её снимает только владелец телефона.") }

            item { Spacer(Modifier.height(8.dp)); TimoraSectionLabel("Конфиденциальность") }
            item { TimoraRow("Правила пользования", subtitle = "Что даёт сервис и как им пользоваться", icon = Icons.Outlined.Gavel,
                showsChevron = true, onTap = { openExternal(context, PrivacyLinks.TERMS, vm::showError) }) }
            item { TimoraRow("Политика конфиденциальности и обработки данных", subtitle = "Какие данные и зачем обрабатываются, как защищены",
                icon = Icons.Outlined.Description, showsChevron = true, onTap = { openExternal(context, PrivacyLinks.POLICY, vm::showError) }) }
            item { TimoraRow("Управление данными", subtitle = "Согласия, доступы, запрос копии данных", icon = Icons.Outlined.PanTool,
                showsChevron = true, onTap = { openExternal(context, PrivacyLinks.CHOICES, vm::showError) }) }
            item { TimoraRow("Удалить аккаунт", subtitle = "Стереть профиль и данные с сервера и телефона", icon = Icons.Outlined.PersonRemove,
                trailingTint = TimoraColors.critical, showsChevron = true, onTap = { navigate("deleteAccount") }) }
            item { Footer("ФИО, почта и логин ЭИОС хранятся на сервере зашифрованными, пароли и токены на телефоне — в хранилище, закрытом ключом Android Keystore. " +
                "Рекламу не подбирают по вашим данным, данные не продаются.") }
        }
        }
    }
    if (confirmClear) AlertDialog(onDismissRequest = { confirmClear = false }, title = { Text("Очистить кэш?") },
        text = { Text("Сохранённое расписание и оценки удалятся с телефона и загрузятся заново. Настройки, заметки и вход останутся.") },
        confirmButton = { TextButton(onClick = { confirmClear = false; vm.clearCache() }) { Text("Очистить", color = TimoraColors.critical) } },
        dismissButton = { TextButton(onClick = { confirmClear = false }) { Text("Отмена") } })
    if (confirmAdsOff) AlertDialog(onDismissRequest = { confirmAdsOff = false }, title = { Text("Отключить рекламу?") },
        text = { Text("Благодаря рекламе Timora работает бесплатно: она оплачивает серверы и обновление расписания. Мы показываем её аккуратно, без всплывающих окон.") },
        confirmButton = { TextButton(onClick = { confirmAdsOff = false }) { Text("Оставить рекламу") } },
        dismissButton = { TextButton(onClick = { confirmAdsOff = false; vm.setAdsEnabled(false) }) { Text("Всё равно отключить", color = TimoraColors.inkSecondary) } })
}

/**
 * «Удалить аккаунт»: что именно удалится — до нажатия, подтверждение — отдельным шагом,
 * итог — сообщением. Работает и для гостя: у него на сервере есть привязка устройства и группа.
 */
@Composable
fun DeleteAccountScreen(vm: TimoraViewModel, state: TimoraUiState, onBack: () -> Unit) {
    val context = LocalContext.current
    var confirm by remember { mutableStateOf(false) }
    val server = listOf("Профиль: имя, фамилия, почта, фото", "Привязки Telegram, ВКонтакте и ЭИОС", "Пароль ЭИОС, если он хранился на сервере",
        "Заметки к парам и заметки старосты", "Роль, ФИО и история в учёте посещаемости", "Настройки и регистрация устройства")
    val device = listOf("Пароль ЭИОС и токен входа", "Сохранённые оценки, расписание и справки", "Фото профиля и настройки аккаунта")
    ScreenPage("Удаление аккаунта", onBack = onBack) {
        item { Text("Удаление аккаунта — это и отзыв согласия на обработку персональных данных: после него Timora перестаёт обрабатывать ваши данные.",
            style = TimoraText.callout, color = TimoraColors.ink) }
        item { Text("Аккаунт и связанные с ним данные будут удалены безвозвратно. Восстановить их не получится — только войти заново и начать с нуля.",
            style = TimoraText.body, color = TimoraColors.inkSecondary) }
        item { TimoraSectionLabel("С сервера Timora") }
        items(server) { DeletionItem(it) }
        item { TimoraSectionLabel("С этого телефона") }
        items(device) { DeletionItem(it) }
        item { Text("Из резервных копий сервера данные исчезнут в течение 30 дней. Отметки посещаемости, которые староста уже поставил в журнал группы, удаляются по запросу в поддержку.",
            style = TimoraText.caption, color = TimoraColors.inkTertiary) }
        item { TimoraPrimaryButton("Удалить аккаунт", { confirm = true }, icon = Icons.Outlined.DeleteOutline, isLoading = state.isBusy("delete")) }
        item { TimoraSecondaryButton("Как ещё управлять данными", { openExternal(context, PrivacyLinks.CHOICES, vm::showError) }, icon = Icons.Outlined.PanTool) }
    }
    if (confirm) AlertDialog(onDismissRequest = { confirm = false }, title = { Text("Удалить аккаунт навсегда?") },
        text = { Text("Профиль, привязки, заметки и данные посещаемости сотрутся с сервера и телефона.") },
        confirmButton = { TextButton(onClick = { confirm = false; vm.deleteAccount() }) { Text("Удалить", color = TimoraColors.critical) } },
        dismissButton = { TextButton(onClick = { confirm = false }) { Text("Отмена") } })
}

@Composable
private fun DeletionItem(text: String) = TimoraCard(Modifier.fillMaxWidth(), radius = TimoraRadius.medium,
    padding = PaddingValues(horizontal = 14.dp, vertical = 12.dp)) {
    Row(verticalAlignment = Alignment.CenterVertically) {
        Icon(Icons.Outlined.HighlightOff, null, Modifier.size(18.dp), tint = TimoraColors.critical)
        Spacer(Modifier.width(10.dp))
        Text(text, style = TimoraText.callout)
    }
}

private fun reminderWord(n: Int): String {
    val mod100 = n % 100; val mod10 = n % 10
    return when { mod100 in 11..14 -> "напоминаний"; mod10 == 1 -> "напоминание"; mod10 in 2..4 -> "напоминания"; else -> "напоминаний" }
}

@Composable
private fun Footer(text: String) = Text(text, style = TimoraText.caption, color = TimoraColors.inkTertiary)

/**
 * Обновление приложения: проверить → скачать → установить (data/AppUpdate.kt). Установщик открывает система,
 * она же спрашивает разрешение на установку не из маркета; данные и настройки при этом остаются на месте.
 */
@Composable
private fun AppUpdateCard(updates: AppUpdates) {
    val state by updates.state.collectAsState()
    val scope = rememberCoroutineScope()
    val release = state.release
    TimoraCard(Modifier.fillMaxWidth(), padding = PaddingValues(horizontal = 14.dp, vertical = 12.dp)) {
        Column(verticalArrangement = Arrangement.spacedBy(8.dp)) {
            Text(when {
                release != null && state.required -> "Нужно обновить Timora до версии ${release.version}"
                release != null -> "Доступна версия ${release.version}"
                state.required -> "Нужно обновить Timora"
                state.upToDate -> "Установлена последняя версия"
                else -> "Обновление приложения"
            }, style = TimoraText.headline, color = TimoraColors.ink)
            // Что нового — до установки; когда файл уже скачан, важнее что с ним будет.
            if (release?.notes?.isNotBlank() == true && !state.downloaded) {
                Text(release.notes, style = TimoraText.callout, color = TimoraColors.inkSecondary)
            }
            if (state.downloading) {
                val progress = state.progress
                if (progress == null) LinearProgressIndicator(Modifier.fillMaxWidth())
                else LinearProgressIndicator(progress = { progress }, modifier = Modifier.fillMaxWidth())
            }
            if (state.checking) LinearProgressIndicator(Modifier.fillMaxWidth())
            state.error?.let { Text(it, style = TimoraText.callout, color = TimoraColors.critical) }
            if (state.downloaded) Text("Скачано и проверено. Установщик спросит подтверждение — данные и настройки останутся.",
                style = TimoraText.caption, color = TimoraColors.inkTertiary)
            when (actionFor(state)) {
                AppUpdateAction.INSTALL -> TimoraPrimaryButton("Установить", { updates.install() }, icon = Icons.Outlined.SystemUpdate)
                AppUpdateAction.DOWNLOAD -> TimoraPrimaryButton("Скачать (${sizeText(release!!.bytes)})", { updates.download() }, icon = Icons.Outlined.Download)
                AppUpdateAction.CHECK -> TimoraSecondaryButton(if (state.upToDate) "Проверить ещё раз" else "Проверить обновления",
                    { scope.launch { updates.check() } }, icon = Icons.Outlined.Refresh)
                AppUpdateAction.NONE -> Unit
            }
        }
    }
}

/** Выбор языка интерфейса: названия языков — на самих языках, их не переводим. Меняется сразу, без перезапуска. */
@OptIn(androidx.compose.foundation.layout.ExperimentalLayoutApi::class)
@Composable
private fun LanguagePicker(vm: TimoraViewModel) {
    val context = androidx.compose.ui.platform.LocalContext.current
    var choice by remember { mutableStateOf(Tr.savedChoice(context)) }
    FlowRow(horizontalArrangement = Arrangement.spacedBy(8.dp), verticalArrangement = Arrangement.spacedBy(8.dp)) {
        fun pick(code: String) { Tr.choose(context, code); choice = code; vm.languageChanged() }
        TimoraChip("Как на телефоне", choice.isEmpty(), { pick("") })
        AppLanguage.entries.forEach { language -> TimoraChip(language.title, choice == language.code, { pick(language.code) }) }
    }
}


