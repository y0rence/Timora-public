package com.timora.nativeapp.ui

import android.content.BroadcastReceiver
import android.content.Context
import android.content.Intent
import android.content.IntentFilter
import androidx.activity.compose.BackHandler
import androidx.compose.animation.AnimatedContent
import androidx.compose.animation.fadeIn
import androidx.compose.animation.fadeOut
import androidx.compose.animation.togetherWith
import androidx.compose.animation.core.tween
import androidx.compose.animation.core.animateDpAsState
import androidx.compose.animation.core.spring
import androidx.compose.foundation.BorderStroke
import androidx.compose.foundation.background
import androidx.compose.foundation.clickable
import androidx.compose.foundation.layout.*
import androidx.compose.foundation.shape.RoundedCornerShape
import androidx.compose.material.icons.Icons
import androidx.compose.material.icons.outlined.*
import androidx.compose.material.icons.filled.*
import androidx.compose.material3.*
import androidx.compose.runtime.*
import androidx.compose.runtime.saveable.rememberSaveable
import androidx.compose.runtime.saveable.rememberSaveableStateHolder
import androidx.compose.ui.Alignment
import androidx.compose.ui.Modifier
import androidx.compose.ui.graphics.Color
import androidx.compose.ui.graphics.Brush
import androidx.compose.ui.draw.shadow
import androidx.compose.foundation.selection.selectable
import androidx.compose.ui.platform.LocalContext
import androidx.compose.ui.platform.LocalSoftwareKeyboardController
import androidx.compose.ui.platform.LocalWindowInfo
import androidx.core.content.ContextCompat
import androidx.compose.ui.platform.testTag
import androidx.compose.ui.text.font.FontWeight
import androidx.compose.ui.semantics.Role
import androidx.compose.ui.unit.IntOffset
import androidx.compose.ui.unit.dp
import androidx.lifecycle.compose.collectAsStateWithLifecycle
import com.timora.nativeapp.data.*
import com.timora.nativeapp.state.*
import com.timora.nativeapp.ui.map.CampusMapScreen
import java.time.Duration
import java.time.LocalDate
import java.time.ZonedDateTime
import kotlinx.coroutines.delay
import kotlinx.coroutines.isActive

@Composable
fun TimoraApp(vm: TimoraViewModel, pendingRoute: String? = null, onRouteConsumed: () -> Unit = {}) {
    val state by vm.state.collectAsStateWithLifecycle()
    val uriHandler = androidx.compose.ui.platform.LocalUriHandler.current
    var authRoute by rememberSaveable { mutableStateOf("") }
    // Порядок шагов как в iOS: вход → вуз → имя → группа. Сначала вуз — группы зависят от него.
    val stage = when {
        !state.ready -> "loading"
        state.signInRequested || (!state.authenticated && !state.guest) -> "auth"
        // Первый вход в аккаунт: сначала принимаем документы (сервер помнит их за аккаунтом — повторно не спросит).
        state.authenticated && state.consentRequired -> "consent"
        state.needsInstitutionSetup -> "institution"
        state.needsProfileSetup -> "profile"
        !state.onboardingComplete || state.group.isBlank() -> "group"
        else -> "main"
    }
    val keyboard = LocalSoftwareKeyboardController.current
    LaunchedEffect(stage) { if (stage == "main") keyboard?.hide() }
    LaunchedEffect(state.authenticated) { if (state.authenticated) authRoute = "" }
    LaunchedEffect(state.notice) { if (state.notice != null) { delay(4000); vm.clearFeedback() } }
    Box(Modifier.fillMaxSize().background(TimoraColors.background).statusBarsPadding().imePadding()
        .then(if (stage != "main") Modifier.navigationBarsPadding() else Modifier)) {
      // Баннер — часть раскладки, а не наложение: иначе он закрывал бы шапку экрана (как в iOS).
      Column(Modifier.fillMaxSize()) {
        androidx.compose.animation.AnimatedVisibility(state.visibleMaintenance != null && stage != "loading",
            enter = androidx.compose.animation.expandVertically() + fadeIn(), exit = androidx.compose.animation.shrinkVertically() + fadeOut()) {
            state.visibleMaintenance?.let { MaintenanceBanner(it, vm::dismissMaintenance) }
        }
        AnimatedContent(stage, Modifier.weight(1f), transitionSpec = { fadeIn(tween(220)) togetherWith fadeOut(tween(160)) }, label = "stage") { current ->
            when (current) {
                "loading" -> Box(Modifier.fillMaxSize(), contentAlignment = Alignment.Center) { CircularProgressIndicator(color = TimoraColors.ink) }
                "auth" -> {
                    BackHandler(authRoute.isNotEmpty() || state.guest) {
                        if (authRoute.isNotEmpty()) authRoute = "" else vm.returnToGuest()
                    }
                    when (authRoute) {
                        "eios" -> EiosScreen(vm, state) { authRoute = "" }
                        "telegram" -> SocialScreen(vm, state, AuthProvider.TELEGRAM) { authRoute = "" }
                        "vk" -> SocialScreen(vm, state, AuthProvider.VK) { authRoute = "" }
                        else -> AuthScreen(vm, state, { authRoute = "eios" },
                            {
                                // Telegram и ВКонтакте — кодом в боте / сообществе (как раньше, просьба владельца 29.09);
                                // Google и Яндекс ID — страницей входа сервиса в браузере, как в iOS.
                                when (it) {
                                    AuthProvider.TELEGRAM -> authRoute = "telegram"
                                    AuthProvider.VK -> authRoute = "vk"
                                    else -> vm.startWebSignIn(it) { url -> if (runCatching { uriHandler.openUri(url) }.isFailure) vm.showError("Не удалось открыть браузер") }
                                }
                            },
                            { if (state.guest) vm.returnToGuest() else vm.continueAsGuest() },
                            if (state.guest) vm::returnToGuest else null)
                    }
                }
                "consent" -> ConsentScreen(vm, state)
                "institution" -> InstitutionSelectionScreen(vm, state, onboarding = true)
                "profile" -> ProfileSetupScreen(vm, state)
                "group" -> {
                    // «Назад» со шага группы возвращает к выбору вуза — он идёт первым.
                    BackHandler { vm.resetInstitutionChoice() }
                    GroupSelectionScreen(vm, state, onboarding = true)
                }
                "main" -> MainTabs(vm, state, pendingRoute, onRouteConsumed)
            }
        }
      }
        val message = state.error ?: state.notice
        if (message != null) TimoraToast(message, Modifier.align(Alignment.BottomCenter).navigationBarsPadding().padding(horizontal = 20.dp, vertical = 84.dp).clickable { vm.clearFeedback() })
    }
}

/**
 * Технические работы — в языке карточек Timora: та же подложка и радиус, приглушённый значок вместо
 * тревожного цвета. Крестик скрывает сообщение, пока сервер не пришлёт другое.
 */
@Composable
private fun MaintenanceBanner(notice: MaintenanceNotice, onDismiss: () -> Unit) {
    TimoraCard(Modifier.fillMaxWidth().padding(start = TimoraSpacing.screen, end = TimoraSpacing.screen, top = TimoraSpacing.xs, bottom = TimoraSpacing.s)
        .testTag("maintenance"), radius = TimoraRadius.medium) {
        Row(Modifier.padding(TimoraSpacing.m), horizontalArrangement = Arrangement.spacedBy(TimoraSpacing.m), verticalAlignment = Alignment.Top) {
            Box(Modifier.size(25.dp).background(TimoraColors.surfaceMuted, RoundedCornerShape(TimoraRadius.small / 2)), contentAlignment = Alignment.Center) {
                Icon(Icons.Outlined.Build, null, Modifier.size(13.dp), tint = TimoraColors.ink)
            }
            Column(Modifier.weight(1f), verticalArrangement = Arrangement.spacedBy(2.dp)) {
                Text(notice.title, style = TimoraText.calloutStrong)
                Text(notice.message, style = TimoraText.caption.copy(color = TimoraColors.inkSecondary))
            }
            Box(Modifier.size(25.dp).clickable(role = Role.Button, onClick = onDismiss), contentAlignment = Alignment.Center) {
                Icon(Icons.Filled.Close, "Скрыть сообщение", Modifier.size(14.dp), tint = TimoraColors.inkTertiary)
            }
        }
    }
}

@Composable
private fun rememberHolidayCalendar(): HolidayCalendar {
    val context = LocalContext.current
    val focused = LocalWindowInfo.current.isWindowFocused
    val zone by TimoraZone.deviceTimeZone.collectAsStateWithLifecycle()
    var revision by remember { mutableIntStateOf(0) }
    var calendar by remember(zone) { mutableStateOf(Holiday.calendar(LocalDate.now(zone))) }
    DisposableEffect(context, focused) {
        if (!focused) return@DisposableEffect onDispose {}
        val observer = object : BroadcastReceiver() {
            override fun onReceive(context: Context, intent: Intent) { revision++ }
        }
        val filter = IntentFilter(Intent.ACTION_TIME_CHANGED)
        ContextCompat.registerReceiver(context, observer, filter, ContextCompat.RECEIVER_NOT_EXPORTED)
        onDispose { context.unregisterReceiver(observer) }
    }
    LaunchedEffect(focused, revision, zone) {
        if (!focused) return@LaunchedEffect
        while (isActive) {
            val now = ZonedDateTime.now(zone)
            val updated = Holiday.calendar(now.toLocalDate())
            calendar = updated
            val boundary = updated.nextTransition?.atStartOfDay(now.zone) ?: return@LaunchedEffect
            delay(Duration.between(now, boundary).toMillis().coerceAtLeast(1))
        }
    }
    return calendar
}

@OptIn(ExperimentalLayoutApi::class)
@Composable
private fun MainTabs(vm: TimoraViewModel, state: TimoraUiState, pendingRoute: String?, onRouteConsumed: () -> Unit) {
    val cache = LocalContext.current.cacheDir
    LaunchedEffect(cache) { BookDownloads.prune(cache) }
    val seasonalCalendar = rememberHolidayCalendar()
    var savedTab by rememberSaveable { mutableIntStateOf(0) }
    val mindEnabled = state.settings.mindEnabled
    val selected = savedTab.takeIf { it in 0..3 || it == 4 && mindEnabled } ?: 0
    var stacks by rememberSaveable { mutableStateOf(List(4) { "" }) }
    if (stacks.size < 5) SideEffect { stacks = ArrayList(stacks + "") }
    val routes = stacks.getOrNull(selected).orEmpty()
    LaunchedEffect(mindEnabled) { if (!mindEnabled && savedTab == 4) savedTab = 0 }
    val holder = rememberSaveableStateHolder()
    val route = routes.substringAfterLast('\n')
    val scheduleVisible = LocalWindowInfo.current.isWindowFocused && route.isEmpty() && selected in 0..1
    LaunchedEffect(scheduleVisible) {
        if (!scheduleVisible) return@LaunchedEffect
        while (isActive) {
            vm.tickSchedule()
            delay(60_000 - Math.floorMod(System.currentTimeMillis(), 60_000L))
        }
    }
    fun navigate(destination: String) {
        if (state.guest && destination in setOf("editProfile", "certificates", "privateGrades")) {
            vm.enterSignIn(); return
        }
        val encoded = destination.replace("\n", " ")
        stacks = ArrayList(stacks).also { it[selected] = if (it[selected].isEmpty()) encoded else it[selected] + "\n" + encoded }
    }
    fun back() { stacks = ArrayList(stacks).also { it[selected] = it[selected].substringBeforeLast('\n', "") } }
    LaunchedEffect(pendingRoute) {
        when (pendingRoute) {
            "home" -> savedTab = 0
            "ai", "mind" -> savedTab = if (mindEnabled) 4 else 0
            "schedule" -> savedTab = 1
            "study" -> savedTab = 2
            "profile" -> savedTab = 3
            "map" -> navigate("map")
            else -> if (pendingRoute?.startsWith("connect:") == true) { savedTab = 3; navigate(pendingRoute) }
        }
        if (pendingRoute != null) onRouteConsumed()
    }
    BackHandler(route.isNotEmpty()) { back() }
    // Статистика экранов: код вкладки или маршрута (без аргументов — имя преподавателя или предмета не уходит).
    LaunchedEffect(selected, route) {
        vm.trackScreen(if (route.isEmpty()) listOf("home", "schedule", "study", "profile", "mind").getOrElse(selected) { "home" } else route.substringBefore(':'))
    }
    // С открытой клавиатурой панель вкладок прячем: иначе поле ввода висит над ней, а не над клавиатурой.
    val keyboardOpen = WindowInsets.isImeVisible
    val barHeight = if (keyboardOpen) 0.dp else if (state.settings.glass) 84.dp else 60.dp
    Box(Modifier.fillMaxSize()) {
        Box(Modifier.fillMaxSize().padding(bottom = barHeight).navigationBarsPadding()) {
            val holiday = seasonalCalendar.select(state.settings.holiday)
            val accent = holiday?.takeIf { route.isEmpty() }?.let { HolidayAccent(it, selected) }
            CompositionLocalProvider(LocalHolidayAccent provides accent) {
                holder.SaveableStateProvider("$selected:$route") {
                    when {
                        route == "group" -> GroupSelectionScreen(vm, state, onBack = ::back)
                        route == "institution" -> InstitutionSelectionScreen(vm, state, onBack = ::back)
                        route == "editProfile" -> EditProfileScreen(vm, state, onBack = ::back, navigate = ::navigate)
                        route == "email" -> EmailBindingScreen(vm, state, ::back)
                        route == "settings" -> SettingsIndex(::back, ::navigate)
                        route.startsWith("settings:") -> {
                            val topic = SettingsTopic.entries.firstOrNull { it.route == route }
                            if (topic != null) SettingsScreen(vm, state, topic, ::back, ::navigate)
                        }
                        route == "deleteAccount" -> DeleteAccountScreen(vm, state, ::back)
                        route == "attendance" -> AttendanceScreen(vm, state, ::back, ::navigate)
                        route.startsWith("apply:") -> AttendanceApplyScreen(vm, state, route.removePrefix("apply:"), ::back)
                        route == "myAttendance" -> MyAttendanceScreen(vm, state, ::back)
                        route == "cabinet" -> StarostaCabinetScreen(vm, state, ::back, { navigate("group-textbooks") }) { navigate("journal:$it") }
                        route.startsWith("journal:") -> JournalScreen(vm, state, route.removePrefix("journal:").toIntOrNull() ?: 0, ::back)
                        route == "eios" -> EiosScreen(vm, state, ::back)
                        route == "telegram" -> SocialScreen(vm, state, AuthProvider.TELEGRAM, ::back)
                        route == "vk" -> SocialScreen(vm, state, AuthProvider.VK, ::back)
                        route == "map" -> CampusMapScreen(vm.api, onBack = ::back)
                        route == "certificates" -> CertificatesScreen(vm, state, ::back, { navigate("eios") }, ::navigate)
                        route.startsWith("certificate:") -> CertificateStatusScreen(vm, state, route.removePrefix("certificate:"), ::back)
                        route == "report" -> ReportScreen(vm, state, ::back)
                        route == "faq" -> FaqScreen(vm.api, ::back) { navigate("map") }
                        route == "privateGrades" -> PrivateGradesScreen(vm, state, ::back)
                        route == "grades" -> GradesScreen(vm, state, ::back, ::navigate)
                        route == "exams" -> ExamsScreen(vm, state, ::back)
                        route.startsWith("connect:") -> ConnectConsentScreen(vm, route.removePrefix("connect:"), ::back)
                        route == "connectedApps" -> ConnectedAppsScreen(vm, ::back)
                        route == "practice-library" -> PracticeLibraryScreen(vm.api, state.institution, state.group, ::back)
                        route == "practice-quiz" -> QuizPractice(vm.api, ::back)
                        route == "courseTasks" -> EiosCoursesScreen(vm, ::back, ::navigate)
                        route.startsWith("eios-course:") -> {
                            val course = route.substringAfter(':').toIntOrNull()
                            if (course != null) EiosCourseScreen(vm, course, ::back, ::navigate)
                        }
                        route.startsWith("eios-module:") -> {
                            val parts = route.split(':', limit = 4)
                            val course = parts.getOrNull(1)?.toIntOrNull()
                            val module = parts.getOrNull(2)?.toIntOrNull()
                            if (course != null && module != null)
                                EiosModuleScreen(vm, course, module, parts.getOrNull(3).orEmpty(), state.settings.mindTutor, ::back)
                        }
                        route == "teachers" -> TeachersScreen(vm, state, ::back, ::navigate)
                        // Друзья (FriendsScreens.kt): список, добавление и расписание друга.
                        route == "teacherMode" -> TeacherModeScreen(vm, state, ::back)
                        route == "friends" -> FriendsScreen(vm, state, ::back, ::navigate)
                        route == "friendAdd" -> AddFriendScreen(vm, state, ::back)
                        route.startsWith("friend:") -> FriendScheduleScreen(vm, state, route.removePrefix("friend:"), ::back)
                        // Свои Google-таблицы (StudySheetsScreens.kt): добавление, правка и просмотр.
                        route == "textbooks" -> TextbooksScreen(vm.api, state.institution, state.group, back = ::back)
                        route == "group-textbooks" -> TextbooksScreen(vm.api, state.institution, state.group, groupOnly = true, back = ::back)
                        route == "sheetAdd" -> StudySheetFormScreen(vm.api, SheetsScope(state.institution, state.group), "", ::back) { id -> back(); if (id.isNotEmpty()) navigate("sheet:$id") }
                        route == "groupSheets" -> GroupSheetsScreen(vm.api, state.institution, state.group, ::back)
                        route == "favorites" -> FavoritesScreen(vm, state, ::back, ::navigate)
                        route.startsWith("sheetEdit:") -> StudySheetFormScreen(vm.api, SheetsScope(state.institution, state.group), route.removePrefix("sheetEdit:"), ::back,
                            profileName = state.account?.let { "${it.lastName} ${it.firstName}".trim() }.orEmpty()) { id ->
                            back(); if (id.isEmpty()) back() }
                        route.startsWith("sheet:") -> StudySheetScreen(vm.api, SheetsScope(state.institution, state.group), route.removePrefix("sheet:"), ::back) {
                            navigate("sheetEdit:" + route.removePrefix("sheet:")) }
                        route.startsWith("teacher:") -> TeacherScreen(vm, state, route.removePrefix("teacher:"), ::back)
                        route.startsWith("subject:") -> {
                            val name = route.removePrefix("subject:")
                            SubjectScreen(GradeRules.summarize(state.grades, state.gradeScale).subjects.firstOrNull { it.name == name }, name, ::back, state.gradeScale)
                        }
                        selected == 0 -> HomeScreen(vm, state, onFriends = { navigate("friends") }) { savedTab = 2 }
                        selected == 1 -> ScheduleScreen(vm, state)
                        selected == 2 -> StudyScreen(vm, state, ::navigate)
                        selected == 4 -> MindScreen(vm.mind)
                        else -> ProfileScreen(vm, state, ::navigate)
                    }
                }
            }
        }
        if (!keyboardOpen) TimoraTabBar(selected, state.settings.glass, mindEnabled, Modifier.align(Alignment.BottomCenter)) { tab ->
            if (selected == tab) stacks = ArrayList(stacks).also { it[tab] = "" } else savedTab = tab
        }
    }
}

@Composable
private fun TimoraTabBar(selected: Int, glass: Boolean, mindEnabled: Boolean, modifier: Modifier, onSelect: (Int) -> Unit) {
    val titles = listOf("Главная", "Расписание", "Учёба", "Профиль", "Mind")
    val tabIds = if (mindEnabled) listOf(0, 1, 2, 4, 3) else listOf(0, 1, 2, 3)
    val icons = listOf(Icons.Outlined.Home, Icons.Outlined.CalendarToday, Icons.Outlined.MenuBook, Icons.Outlined.Person)
    val selectedIcons = listOf(Icons.Filled.Home, Icons.Filled.CalendarToday, Icons.Filled.MenuBook, Icons.Filled.Person)
    val shape = RoundedCornerShape(if (glass) 30.dp else 0.dp)
    Box(modifier.fillMaxWidth().navigationBarsPadding().padding(horizontal = if (glass) 16.dp else 0.dp, vertical = if (glass) 12.dp else 0.dp)) {
        Surface(Modifier.fillMaxWidth(), shape = shape, color = if (glass) TimoraColors.surface.copy(alpha = .94f) else TimoraColors.surface,
            border = BorderStroke(1.dp, TimoraColors.border), shadowElevation = if (glass) 10.dp else 0.dp) {
            BoxWithConstraints(Modifier.height(60.dp).padding(horizontal = if (glass) 6.dp else 0.dp)) {
                if (glass) {
                    val slot = maxWidth / tabIds.size
                    val offset by animateDpAsState(slot * tabIds.indexOf(selected).coerceAtLeast(0) + 4.dp, spring(dampingRatio = .8f, stiffness = 280f), label = "tabSelection")
                    // Лямбда-вариант offset: сдвиг меняется в фазе размещения, без перерисовки панели на каждом кадре.
                    Box(Modifier.offset { IntOffset(offset.roundToPx(), 7.dp.roundToPx()) }.width(slot - 8.dp).height(46.dp)
                        .shadow(4.dp, RoundedCornerShape(19.dp))
                        .background(Brush.verticalGradient(if (TimoraColors.dark) listOf(Color(0xFF2C2C33), Color(0xFF232329)) else listOf(Color.White, Color(0xFFF2F2F5))), RoundedCornerShape(19.dp)))
                }
            Row(Modifier.fillMaxSize(), verticalAlignment = Alignment.CenterVertically) {
                tabIds.forEach { index ->
                    val active = selected == index
                    Column(Modifier.weight(1f).height(60.dp).testTag("tab-${index}")
                        .selectable(selected = active, role = Role.Tab, onClick = { onSelect(index) }).padding(vertical = 6.dp),
                        horizontalAlignment = Alignment.CenterHorizontally, verticalArrangement = Arrangement.Center) {
                        if (index == 4) MindMark(Modifier.size(24.dp), active)
                        else Icon(if (active) selectedIcons[index] else icons[index], null, Modifier.size(24.dp),
                            tint = if (active) TimoraColors.ink else TimoraColors.inkTertiary)
                        Spacer(Modifier.height(3.dp))
                        Text(titles[index], style = TimoraText.custom(10, if (active) FontWeight.SemiBold else FontWeight.Normal), color = if (active) TimoraColors.ink else TimoraColors.inkTertiary, maxLines = 1)
                    }
                }
            }
            }
        }
    }
}

