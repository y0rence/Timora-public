package com.timora.nativeapp.ui

import com.timora.nativeapp.i18n.Tr
import android.Manifest
import android.annotation.SuppressLint
import android.content.Context
import android.content.pm.PackageManager
import android.location.Location
import android.location.LocationManager
import androidx.activity.compose.rememberLauncherForActivityResult
import androidx.activity.result.contract.ActivityResultContracts
import androidx.compose.animation.AnimatedContent
import androidx.compose.animation.fadeIn
import androidx.compose.animation.fadeOut
import androidx.compose.animation.slideInHorizontally
import androidx.compose.animation.slideOutHorizontally
import androidx.compose.animation.togetherWith
import androidx.compose.foundation.background
import androidx.compose.ui.layout.onVisibilityChanged
import androidx.compose.ui.platform.LocalWindowInfo
import androidx.compose.ui.draw.drawBehind
import androidx.compose.ui.graphics.Color
import androidx.compose.foundation.clickable
import androidx.compose.ui.draw.alpha
import androidx.compose.foundation.layout.*
import androidx.compose.foundation.lazy.items
import androidx.compose.foundation.pager.HorizontalPager
import androidx.compose.foundation.pager.rememberPagerState
import androidx.compose.foundation.shape.CircleShape
import androidx.compose.foundation.shape.RoundedCornerShape
import androidx.compose.material.icons.Icons
import androidx.compose.material.icons.outlined.*
import androidx.compose.material3.*
import androidx.compose.runtime.*
import androidx.compose.runtime.saveable.rememberSaveable
import androidx.compose.ui.Alignment
import androidx.compose.ui.Modifier
import androidx.compose.ui.draw.clip
import androidx.compose.ui.layout.ContentScale
import androidx.compose.ui.platform.LocalContext
import androidx.compose.ui.text.font.FontWeight
import androidx.compose.ui.text.input.KeyboardType
import androidx.compose.foundation.text.KeyboardOptions
import androidx.compose.ui.text.style.TextAlign
import androidx.compose.ui.unit.dp
import androidx.core.content.ContextCompat
import androidx.core.location.LocationManagerCompat
import com.timora.nativeapp.data.*
import com.timora.nativeapp.state.TimoraUiState
import com.timora.nativeapp.state.TimoraViewModel
import kotlinx.coroutines.delay
import kotlinx.coroutines.launch
import kotlin.math.roundToInt
import java.time.LocalDate
import java.time.LocalTime
import java.time.temporal.ChronoUnit
import java.util.Locale
import java.util.concurrent.Executors

@Composable
fun currentMinute(): LocalTime {
    val focused = LocalWindowInfo.current.isWindowFocused
    var now by remember { mutableStateOf(LocalTime.now().truncatedTo(ChronoUnit.MINUTES)) }
    LaunchedEffect(focused) {
        if (!focused) return@LaunchedEffect
        while (true) {
            now = LocalTime.now().truncatedTo(ChronoUnit.MINUTES)
            delay(60_000 - Math.floorMod(System.currentTimeMillis(), 60_000L))
        }
    }
    return now
}

/**
 * Главная как в iOS 6.6: тёмная карточка пары, которая идёт сейчас или будет следующей (статус, время, аудитория,
 * быстрые действия «Заметка» и «Карта»), друзья, реклама и «Сегодня». Плитки сессии и среднего балла и карточка
 * дедлайна с главной убраны (решение владельца 11.11): всё это — в «Учёбе».
 */
@Composable
fun HomeScreen(vm: TimoraViewModel, state: TimoraUiState, onFriends: () -> Unit = {}, onStudy: () -> Unit) {
    val now = currentMinute()
    val today = LocalDate.now()
    val lessons = state.todayLessons
    val loading = state.isBusy("home")
    val next = lessons.firstOrNull { !it.isFinished(now) }
    val isNow = next?.isNow(now) == true
    var noteLesson by remember { mutableStateOf<Lesson?>(null) }
    var planLesson by remember { mutableStateOf<Lesson?>(null) }
    val context = LocalContext.current
    val plans = remember { CampusPlans.get(context) }
    // Идущая пара закончилась — на несколько секунд карточка остаётся с «Завершено», потом уступает следующей.
    var live by remember { mutableStateOf<Lesson?>(null) }
    var finished by remember { mutableStateOf<Lesson?>(null) }
    val heroKey = next?.let { "${it.start}|${it.name}|$isNow" } ?: "none"
    LaunchedEffect(heroKey) {
        val previous = live
        live = if (isNow) next else null
        if (previous != null && (next == null || next.start != previous.start || next.name != previous.name || !isNow)) {
            finished = previous
            try { delay(8_000) } finally { if (finished === previous) finished = null }
        }
    }
    // Отметка открывается за 10 минут до пары: раз в пару минут сверяемся с сервером.
    val focused = LocalWindowInfo.current.isWindowFocused
    LaunchedEffect(focused, state.roles?.isActive, state.group, today) {
        if (!focused || state.roles?.isActive != true) return@LaunchedEffect
        while (true) {
            vm.loadMyClasses()
            delay(120_000)
        }
    }
    val name = state.account?.firstName?.takeIf(String::isNotBlank)
    val greeting = when (now.hour) { in 5..11 -> "Доброе утро"; in 12..17 -> "Добрый день"; in 18..22 -> "Добрый вечер"; else -> "Доброй ночи" }
    ScreenPage(if (name != null) "$greeting, $name" else greeting,
        subtitle = today.ru("EEEE, d MMMM").replaceFirstChar { it.titlecase(russian) }, wordmark = true,
        onRefresh = vm::refreshHome, refreshing = loading && lessons.isNotEmpty(),
        header = state.topPromo?.let { banner -> { PromoTopBanner(banner, vm) } }) {
        item {
            val hero = finished?.let { it to true } ?: next?.let { it to false }
            when {
                loading && lessons.isEmpty() -> TimoraSkeletonRow()
                hero == null -> TimoraEmptyState(
                    if (lessons.isEmpty()) "Сегодня пар нет" else "Учебный день завершён",
                    message = if (lessons.isEmpty()) "Можно выдохнуть. Расписание на другие дни — во вкладке «Расписание»." else "Все пары на сегодня уже прошли.",
                    icon = Icons.Outlined.EventAvailable)
                else -> AnimatedContent(hero, label = "hero", contentKey = { (lesson, done) -> "${lesson.start}|${lesson.name}|$done|${lesson.isNow(now)}" },
                    transitionSpec = { (slideInHorizontally { it / 3 } + fadeIn()) togetherWith (slideOutHorizontally { -it / 3 } + fadeOut()) }) { (lesson, done) ->
                    HeroLessonCard(state, lesson, today, now, isNow = !done && lesson.isNow(now), finished = done,
                        hasPlan = lessonHasPlan(lesson, state.institution, plans),
                        onNotes = { noteLesson = lesson }, onMap = { planLesson = lesson },
                        practice = { LessonPracticeActions(vm.api, lesson, today, state.institution, state.group, compact = true, onHero = true) })
                }
            }
        }
        // Отметка на паре — студенческая, на светлой карточке под героем: на своей паре преподавателю она не нужна.
        if (finished == null && next != null && next.origin != TeacherSchedule.TEACHING) {
            state.myClasses.firstOrNull { it.start == next.start && it.name == next.name && it.date == today.toString() }?.let { target ->
                item { TimoraCard(Modifier.fillMaxWidth(), radius = TimoraRadius.large, padding = PaddingValues(16.dp)) { CheckinPanel(vm, state, target) } }
            }
        }
        // Друзья включены в настройках — карточка друзей под парой (как в iOS).
        if (vm.friends.isEnabled) item { FriendsHomeCard(vm.friends, onFriends) }
        if (state.mainPromos.isNotEmpty()) item { PromoCarousel(state.mainPromos, state.ads?.rotateSeconds ?: 10, vm) }
        item { Spacer(Modifier.height(12.dp)); TimoraSectionTitle("Сегодня", trailing = state.group.ifBlank { null }) }
        item { ScheduleFreshness(vm, state) }
        if (lessons.isEmpty()) item {
            if (loading) TimoraSkeletonList() else TimoraEmptyState("Пар на сегодня нет",
                message = "Проверьте другой день во вкладке «Расписание».", actionTitle = "Обновить", onAction = vm::refreshHome)
        } else lessons.forEachIndexed { index, lesson ->
            item(key = lessonRowKey(index, lesson)) {
                LessonCompactRow(lesson, next === lesson && lesson.isNow(now), notes = state.notesFor(lesson, today, state.todayLessons).size) {
                    if (state.settings.lessonNotes) noteLesson = lesson
                }
            }
            // Окна на главной включаются отдельным переключателем: список за день короткий.
            if (state.settings.windowsOnHome) ScheduleWindow.after(lesson, lessons)?.let { window ->
                item(key = windowRowKey(index, lesson)) { WindowCard(window) }
            }
        }
    }
    noteLesson?.let { lesson -> LessonNotesSheet(vm, state, lesson, today, state.todayLessons) { noteLesson = null } }
    planLesson?.let { lesson -> RoomPlanDialog(lesson) { planLesson = null } }
    state.codeTarget?.let { target -> CheckinCodeDialog(vm, state, target) }
}

/**
 * Ключ строки пары в LazyColumn («Главная» и «Расписание»). В ключе позиция строки: подпись пары не уникальна —
 * две пары дня могут совпадать по началу, концу, предмету, аудитории и преподавателям (разные типы занятий или
 * продублированная строка с сайта вуза), а повтор ключа в LazyColumn роняет весь экран.
 */
internal fun lessonRowKey(index: Int, lesson: Lesson) = "l$index-" + lesson.signature

/** Ключ карточки окна между парами — привязана к паре, после которой идёт. */
internal fun windowRowKey(index: Int, lesson: Lesson) = "w$index-" + lesson.signature

/** Доля прошедшего времени пары (0…1) — пересчитывается раз в секунду, поэтому полоска движется плавно. */
@Composable
private fun HeroLessonTimer(lesson: Lesson, finished: Boolean, holiday: Holiday?) {
    val focused = LocalWindowInfo.current.isWindowFocused
    val start = minutes(lesson.start)
    val end = minutes(lesson.end)
    var progress by remember(lesson.signature) { mutableFloatStateOf(lessonProgress(start, end)) }
    LaunchedEffect(lesson.signature, finished, focused) {
        if (finished || !focused || start == null || end == null || end <= start) return@LaunchedEffect
        do {
            progress = lessonProgress(start, end)
            delay(1_000)
        } while (progress < 1f)
    }
    val shown = if (finished) 1f else progress
    Box(Modifier.fillMaxWidth()) {
        HeroProgressBar(shown)
        if (holiday != null) HolidayLessonMarker(shown, holiday, finished, Modifier.matchParentSize())
    }
}

private fun lessonProgress(start: Int?, end: Int?): Float {
    if (start == null || end == null || end <= start) return 0f
    return ((LocalTime.now().toSecondOfDay() / 60f - start) / (end - start)).coerceIn(0f, 1f)
}

/**
 * Главное на экране: пара, которая идёт сейчас или будет следующей. Тёмная карточка с крупным названием, временем,
 * аудиторией и быстрыми действиями — за пару секунд видно, где быть и что делать.
 */
@Composable
private fun HeroLessonCard(state: TimoraUiState, lesson: Lesson, date: LocalDate, now: LocalTime, isNow: Boolean, finished: Boolean,
                           hasPlan: Boolean, onNotes: () -> Unit, onMap: () -> Unit, practice: @Composable () -> Unit) {
    val notes = state.notesFor(lesson, date, state.todayLessons)
    val kind = lesson.kind
    val holiday = LocalHolidayAccent.current?.holiday?.takeUnless { it == Holiday.EASTER }
    TimoraDarkCard(Modifier.fillMaxWidth().then(lessonOriginFrame(lesson, TimoraRadius.hero)), decoration = {
        if (holiday == Holiday.NEW_YEAR) HolidayBaubles(Modifier.align(Alignment.TopEnd).padding(end = 9.dp))
    }) {
        Row(verticalAlignment = Alignment.CenterVertically) {
            // Спокойный статус: зелёная точка — идёт, серая — закончилась, цвет типа занятия — следующая.
            StatusDot(if (isNow) TimoraColors.heroHigh else if (finished) Color.White.copy(alpha = .4f) else kind.tint, pulsing = isNow)
            Spacer(Modifier.width(8.dp))
            Text(if (finished) "ЗАВЕРШЕНО" else if (isNow) "ИДЁТ СЕЙЧАС" else "СЛЕДУЮЩАЯ ПАРА",
                style = TimoraText.custom(11, FontWeight.Bold, if (isNow) TimoraColors.heroHigh else Color.White.copy(alpha = .72f)))
            Spacer(Modifier.weight(1f))
            val pill = when {
                finished -> null
                isNow -> if (state.settings.countdown) "ещё ${lesson.minutesLeft(now)} мин" else null
                else -> countdown(lesson.start, now)
            }
            if (pill != null) Text(pill, Modifier.clip(RoundedCornerShape(50)).background(Color.White.copy(alpha = .16f))
                .padding(horizontal = 12.dp, vertical = 5.dp), style = TimoraText.custom(12, FontWeight.SemiBold, Color.White))
        }
        Spacer(Modifier.height(13.dp))
        Text(Tr.subject(lesson.name), style = TimoraText.custom(22, FontWeight.Bold, Color.White), maxLines = 3)
        Spacer(Modifier.height(12.dp))
        Row(horizontalArrangement = Arrangement.spacedBy(16.dp), verticalAlignment = Alignment.CenterVertically) {
            HeroLabel(Icons.Outlined.Schedule, "${lesson.start} — ${lesson.end}")
            if (lesson.room.isNotBlank() && lesson.subgroups.isEmpty()) HeroLabel(Icons.Outlined.LocationOn, "ауд. ${lesson.room}")
        }
        if (isNow || finished) {
            Spacer(Modifier.height(13.dp))
            HeroLessonTimer(lesson, finished, holiday)
        }
        val quiet = Color.White.copy(alpha = .7f)
        when {
            lesson.origin == TeacherSchedule.TEACHING && lesson.groups.any(String::isNotBlank) -> {
                Spacer(Modifier.height(12.dp))
                Text("Группы: " + lesson.groups.filter(String::isNotBlank).joinToString(", "), style = TimoraText.custom(12, color = quiet))
            }
            lesson.subgroups.isNotEmpty() -> {
                Spacer(Modifier.height(12.dp))
                Column(verticalArrangement = Arrangement.spacedBy(3.dp)) {
                    lesson.subgroups.forEach { part ->
                        Text(listOfNotNull(part.subgroup.takeIf(String::isNotBlank), part.room.takeIf(String::isNotBlank)?.let { "ауд. $it" },
                            part.teacherText.takeIf(String::isNotBlank)?.let(Tr::person)).joinToString(" · "),
                            style = TimoraText.custom(12, color = Color.White.copy(alpha = .78f)), maxLines = 2)
                    }
                }
            }
            else -> {
                // «Лекция · Иванов И. И.» — тип занятия и преподаватель тихой строкой.
                val meta = listOfNotNull(lesson.type.trim().takeIf(String::isNotBlank), lesson.teacherText.takeIf(String::isNotBlank)?.let(Tr::person)).joinToString(" · ")
                if (meta.isNotBlank()) { Spacer(Modifier.height(12.dp)); Text(meta, style = TimoraText.custom(12, color = quiet), maxLines = 2) }
            }
        }
        if (lesson.origin == TeacherSchedule.STUDYING) {
            Spacer(Modifier.height(8.dp))
            Text("Вы студент" + lesson.groups.firstOrNull()?.let { " · $it" }.orEmpty(), style = TimoraText.custom(12, FontWeight.SemiBold, TimoraColors.heroLow))
        }
        lesson.custom?.let { Spacer(Modifier.height(8.dp)); Text(it.signed, style = TimoraText.custom(12, color = quiet)) }
        val canNote = state.settings.lessonNotes || notes.isNotEmpty()
        if (!finished) {
            Spacer(Modifier.height(16.dp))
            Row(horizontalArrangement = Arrangement.spacedBy(8.dp)) {
                // Как в iOS: «Заметка», если заметки включены; уже есть — «Заметки · N».
                if (canNote) HeroActionButton(if (notes.isEmpty()) "Заметка" else "Заметки · ${notes.size}", Icons.Outlined.StickyNote2, onNotes)
                // «Карта»: план этажа с аудиторией; у пары по подгруппам внутри переключатель подгрупп.
                if (hasPlan) HeroActionButton("Карта", Icons.Outlined.Map, onMap)
                practice()
            }
        }
    }
}

@Composable
private fun HeroLabel(icon: androidx.compose.ui.graphics.vector.ImageVector, text: String) = Row(verticalAlignment = Alignment.CenterVertically) {
    Icon(icon, null, Modifier.size(15.dp), tint = Color.White.copy(alpha = .9f))
    Spacer(Modifier.width(5.dp))
    Text(text, style = TimoraText.custom(14, FontWeight.SemiBold, Color.White.copy(alpha = .9f)))
}

/** У подгрупп свои кабинеты и преподаватели — показываем каждую. */
@Composable
fun SubgroupList(subgroups: List<LessonSubgroup>) = Column(verticalArrangement = Arrangement.spacedBy(6.dp)) {
    subgroups.forEach { part ->
        Row(verticalAlignment = Alignment.Top) {
            TimoraBadge(part.subgroup.ifBlank { "подгр." }.uppercase(russian))
            Spacer(Modifier.width(8.dp))
            Text(listOf(part.room.takeIf(String::isNotBlank)?.let { "ауд. $it" }, part.teacherText.takeIf(String::isNotBlank)?.let(Tr::person))
                .filterNotNull().joinToString(" · ").ifBlank { "—" }, style = TimoraText.caption, color = TimoraColors.inkSecondary)
        }
    }
}

/** Карточка «окна» — свободного промежутка между парами: тёплая подложка, пунктир, крупная длительность и время. */
@Composable
fun WindowCard(window: ScheduleWindow) {
    val tint = TimoraColors.windowTint
    Row(Modifier.fillMaxWidth().clip(RoundedCornerShape(TimoraRadius.medium)).background(tint.copy(alpha = .08f))
        .drawBehind {
            drawRoundRect(tint.copy(alpha = .45f), cornerRadius = androidx.compose.ui.geometry.CornerRadius(TimoraRadius.medium.toPx()),
                style = androidx.compose.ui.graphics.drawscope.Stroke(1.2.dp.toPx(),
                    pathEffect = androidx.compose.ui.graphics.PathEffect.dashPathEffect(floatArrayOf(7.dp.toPx(), 5.dp.toPx()))))
        }.padding(horizontal = 14.dp, vertical = 10.dp), verticalAlignment = Alignment.CenterVertically) {
        Box(Modifier.size(34.dp).clip(CircleShape).background(tint.copy(alpha = .16f)), contentAlignment = Alignment.Center) {
            Icon(Icons.Outlined.Coffee, null, Modifier.size(17.dp), tint = tint)
        }
        Spacer(Modifier.width(12.dp))
        Column {
            Text(window.title, style = TimoraText.headline)
            Text("${window.start} — ${window.end}", style = TimoraText.caption, color = TimoraColors.inkSecondary)
        }
    }
}

// ── Реклама ─────────────────────────────────────────────────────────────────

/** Верхняя рекламная полоска 6:1 (как в мини-аппе). Нет рекламы — места не занимает. */
@Composable
fun PromoTopBanner(banner: PromoBanner, vm: TimoraViewModel) {
    val context = LocalContext.current
    TimoraCard(Modifier.fillMaxWidth().aspectRatio(6f), radius = TimoraRadius.medium, stroke = false, onTap = {
        vm.promoTapped(banner); openExternal(context, banner.link, vm::showError)
    }) {
        // У рекламы картинка для светлой и для тёмной темы (с 29.09); у старых баннеров — только светлая.
        PromoArtwork(banner, vm)
    }
}

/**
 * Слоты центрального баннера 2:1 — листаются и сами сменяются, как в iOS и мини-аппе, всегда вперёд по кругу:
 * 1 → 2 → 1 → 2… (просьба владельца 29.09). Лента «бесконечная»: страница N показывает слот N % число слотов,
 * поэтому после последнего снова едет первый, а назад лента не прокручивается никогда.
 */
@Composable
fun PromoCarousel(banners: List<PromoBanner>, rotateSeconds: Int, vm: TimoraViewModel) {
    val context = LocalContext.current
    val count = banners.size
    val loops = if (count > 1) 10_000 else 1
    val pager = rememberPagerState(initialPage = if (count > 1) loops / 2 - (loops / 2) % count else 0) { if (count > 1) loops else count }
    LaunchedEffect(count, rotateSeconds) {
        while (count > 1) {
            delay(rotateSeconds.coerceAtLeast(2) * 1000L)
            if (!pager.isScrollInProgress && pager.currentPage + 1 < pager.pageCount) pager.animateScrollToPage(pager.currentPage + 1)
        }
    }
    Column {
        HorizontalPager(pager, Modifier.fillMaxWidth(), pageSpacing = 12.dp) { page ->
            val banner = banners[page % count]
            TimoraCard(Modifier.fillMaxWidth().aspectRatio(2f), radius = TimoraRadius.large, onTap = {
                vm.promoTapped(banner); openExternal(context, banner.link, vm::showError)
            }) {
                PromoArtwork(banner, vm, track = page == pager.settledPage && !pager.isScrollInProgress)
                Text("Реклама", Modifier.align(Alignment.TopEnd).padding(8.dp)
                    .background(TimoraColors.surface.copy(alpha = .85f), RoundedCornerShape(8.dp)).padding(horizontal = 6.dp, vertical = 2.dp),
                    style = TimoraText.custom(10, color = TimoraColors.inkSecondary))
            }
        }
        if (banners.size > 1) Row(Modifier.fillMaxWidth().padding(top = 8.dp), horizontalArrangement = Arrangement.Center) {
            repeat(count) { index ->
                Box(Modifier.padding(horizontal = 3.dp).size(6.dp).clip(CircleShape)
                    .background(if (index == pager.currentPage % count) TimoraColors.ink else TimoraColors.border))
            }
        }
    }
}

@Composable
private fun PromoArtwork(banner: PromoBanner, vm: TimoraViewModel, track: Boolean = true) {
    val active = track && LocalWindowInfo.current.isWindowFocused
    val modifier = Modifier.fillMaxSize().then(if (active) {
        Modifier.onVisibilityChanged(minDurationMs = 1000, minFractionVisible = .5f) { visible ->
            if (visible) vm.promoShown(banner)
        }
    } else Modifier)
    // The visibility modifier is attached only to the actual bitmap; the loading tile has no modifier.
    RemoteImage(banner.imageFor(TimoraColors.dark), modifier, contentScale = ContentScale.Crop,
        placeholder = { Box(Modifier.fillMaxSize().background(TimoraColors.surfaceMuted)) })
}

// ── Отметка на паре ─────────────────────────────────────────────────────────

@Composable
private fun CheckinPanel(vm: TimoraViewModel, state: TimoraUiState, target: MyClass) {
    val context = LocalContext.current
    val scope = rememberCoroutineScope()
    val busy = state.isBusy("checkin:${target.id}")
    var locating by remember { mutableStateOf(false) }
    var accuracy by remember { mutableStateOf<Int?>(null) }
    var failure by remember { mutableStateOf<LocationOutcome.Failed?>(null) }
    val mode = target.checkinMode
    // Окно отметки сверяем в поясе вуза раз в минуту: кнопка появится сама, когда откроется.
    var now by remember { mutableStateOf(nskStampNow()) }
    LaunchedEffect(target.id) { while (true) { kotlinx.coroutines.delay(30_000); now = nskStampNow() } }
    // Определение: до 10 секунд, лучшая точка из нескольких источников (как в iOS); ушли с экрана — оно отменяется.
    fun locate() {
        if (locating) return
        failure = null; accuracy = null; locating = true
        scope.launch {
            val outcome = AndroidCheckinLocation.current(context) { accuracy = it.roundToInt() }
            locating = false
            when (outcome) {
                is LocationOutcome.Failed -> failure = outcome
                is LocationOutcome.Found -> if (mode.needsCode) { vm.holdFix(outcome.fix); vm.requestCode(target) }
                    else vm.checkin(target, fix = outcome.fix)
            }
        }
    }
    val permission = rememberLauncherForActivityResult(ActivityResultContracts.RequestMultiplePermissions()) { granted ->
        // Ничего не разрешили — объясняем и ведём в настройки; разрешили (даже приблизительно) — current() сам скажет, хватает ли точности.
        if (granted.values.any { it }) locate() else failure = LocationOutcome.Failed(LocationFailure.DENIED)
    }
    Column(verticalArrangement = Arrangement.spacedBy(8.dp)) {
        HorizontalDivider(color = TimoraColors.border)
        when {
            target.status == "present" -> SmallIconLabel(Icons.Outlined.CheckCircle, "Вы отмечены на этой паре")
            target.status.isNotBlank() -> SmallIconLabel(Icons.Outlined.Info, "Староста отметил: ${AttText.statusWord(target.status)}", true)
            mode == CheckinMode.STAROSTA -> SmallIconLabel(Icons.Outlined.Checklist, "На этой паре посещаемость отмечает староста", true)
            target.opens.isNotBlank() && now < target.opens -> SmallIconLabel(Icons.Outlined.Schedule, "Отметиться можно с ${target.opensAt}", true)
            target.closes.isNotBlank() && now > target.closes -> SmallIconLabel(Icons.Outlined.Lock, "Отметка закрыта — если вы были, скажите старосте", true)
            else -> {
                TimoraPrimaryButton(when {
                    locating -> "Определяем, где вы…" + (accuracy?.let { " ±$it м" } ?: "")
                    mode == CheckinMode.CODE -> "Ввести код старосты"
                    mode == CheckinMode.GEO_CODE -> "Отметиться с кодом"
                    else -> "Отметиться"
                }, {
                    when {
                        mode.needsLocation -> if (hasLocationPermission(context)) locate()
                            else permission.launch(arrayOf(Manifest.permission.ACCESS_FINE_LOCATION, Manifest.permission.ACCESS_COARSE_LOCATION))
                        mode.needsCode -> vm.requestCode(target)
                        else -> vm.checkin(target)
                    }
                }, icon = when { mode.needsLocation -> Icons.Outlined.MyLocation; mode == CheckinMode.CODE -> Icons.Outlined.Pin
                    else -> Icons.Outlined.PanTool }, isLoading = busy || locating)
                val problem = failure
                if (problem != null) {
                    Text(problem.message, style = TimoraText.caption, color = TimoraColors.critical)
                    // Что можно сделать сразу: открыть нужные настройки или просто повторить (кнопка выше).
                    when {
                        problem.reason.opensAppSettings -> Text("Открыть настройки приложения", Modifier.clickable {
                            context.startActivity(android.content.Intent(android.provider.Settings.ACTION_APPLICATION_DETAILS_SETTINGS,
                                android.net.Uri.fromParts("package", context.packageName, null)).addFlags(android.content.Intent.FLAG_ACTIVITY_NEW_TASK))
                        }, style = TimoraText.captionStrong)
                        problem.reason.opensLocationSettings -> Text("Включить геолокацию", Modifier.clickable {
                            context.startActivity(android.content.Intent(android.provider.Settings.ACTION_LOCATION_SOURCE_SETTINGS)
                                .addFlags(android.content.Intent.FLAG_ACTIVITY_NEW_TASK))
                        }, style = TimoraText.captionStrong)
                    }
                } else if (mode.needsLocation) Text("Нужно быть у ${target.place.ifBlank { "корпуса" }}, не дальше ${target.radius ?: 75} м. " +
                    "Сохраним только расстояние, не координаты.", style = TimoraText.caption, color = TimoraColors.inkSecondary)
            }
        }
    }
}

/**
 * Текущее время в формате сервера: «2026-09-26T10:05». Окно отметки приходит от сервера в поясе вуза — сверяем в нём
 * (для СибГУТИ это и есть Новосибирск), как и все части приложения (TimoraZone).
 */
internal fun nskStampNow(at: java.time.Instant = java.time.Instant.now()): String =
    at.atZone(java.time.ZoneId.systemDefault()).toLocalDateTime().format(java.time.format.DateTimeFormatter.ofPattern("yyyy-MM-dd'T'HH:mm"))

/** «Код с экрана старосты»: четыре цифры отправляются сами. */
@Composable
private fun CheckinCodeDialog(vm: TimoraViewModel, state: TimoraUiState, target: MyClass) {
    var code by rememberSaveable(target.id) { mutableStateOf("") }
    val busy = state.isBusy("checkin:${target.id}")
    fun submit(value: String) {
        if (value.length != 4 || busy) return
        vm.checkin(target, value)
    }
    AlertDialog(onDismissRequest = { vm.requestCode(null) },
        icon = { Icon(Icons.Outlined.Pin, null, Modifier.size(32.dp)) },
        title = { Text("Код с экрана старосты") },
        text = { Column(verticalArrangement = Arrangement.spacedBy(12.dp)) {
            Text("${target.name} · ${target.start}. Четыре цифры с экрана старосты, код меняется каждые 30 секунд.",
                style = TimoraText.callout, color = TimoraColors.inkSecondary, textAlign = TextAlign.Center)
            TimoraTextField(code, { value -> code = value.filter(Char::isDigit).take(4); if (code.length == 4) submit(code) }, "••••",
                keyboardOptions = KeyboardOptions(keyboardType = KeyboardType.NumberPassword))
        } },
        confirmButton = { TextButton(enabled = code.length == 4 && !busy, onClick = { submit(code) }) { Text("Отметиться") } },
        dismissButton = { TextButton(onClick = { vm.requestCode(null) }) { Text("Отмена") } })
}

internal fun hasLocationPermission(context: Context) = listOf(Manifest.permission.ACCESS_FINE_LOCATION, Manifest.permission.ACCESS_COARSE_LOCATION)
    .any { ContextCompat.checkSelfPermission(context, it) == PackageManager.PERMISSION_GRANTED }

/** Одно свежее определение местоположения, без фонового слежения. */
@SuppressLint("MissingPermission")
internal fun currentLocation(context: Context, done: (Location?) -> Unit) {
    val manager = context.getSystemService(Context.LOCATION_SERVICE) as LocationManager
    val provider = listOf(LocationManager.GPS_PROVIDER, LocationManager.NETWORK_PROVIDER).firstOrNull {
        runCatching { manager.isProviderEnabled(it) }.getOrDefault(false) } ?: return done(null)
    val main = ContextCompat.getMainExecutor(context)
    val consumer = androidx.core.util.Consumer<Location?> { location -> main.execute { done(location) } }
    runCatching {
        LocationManagerCompat.getCurrentLocation(manager, provider, null as android.os.CancellationSignal?,
            Executors.newSingleThreadExecutor(), consumer)
    }.onFailure { done(null) }
}

// ── Заметки к паре ──────────────────────────────────────────────────────────

@OptIn(ExperimentalMaterial3Api::class, ExperimentalLayoutApi::class)
@Composable
fun LessonNotesSheet(vm: TimoraViewModel, state: TimoraUiState, lesson: Lesson, date: LocalDate, day: List<Lesson> = emptyList(),
                     onDismiss: () -> Unit) {
    val notes = state.notesFor(lesson, date, day)
    var editing by remember { mutableStateOf<LessonNote?>(null) }
    var text by rememberSaveable(lesson.signature) { mutableStateOf("") }
    var shared by rememberSaveable(lesson.signature) { mutableStateOf(false) }
    var choice by rememberSaveable(lesson.signature) { mutableIntStateOf(0) }
    var confirmDelete by remember { mutableStateOf<LessonNote?>(null) }
    // «Эта пара / Следующая / Через одну»: ближайшие дни, когда снова этот предмет того же типа.
    val here = NoteTarget(date.toString(), lesson.start, lesson.name, lesson.type)
    var targets by remember(lesson.signature, date) { mutableStateOf<List<NoteTarget?>>(listOf(here, null, null)) }
    var searching by remember(lesson.signature, date) { mutableStateOf(true) }
    LaunchedEffect(lesson.signature, date) {
        val found = vm.nextNoteTargets(lesson, date)
        targets = listOf(here, found.getOrNull(0), found.getOrNull(1)); searching = false
    }
    val canWrite = state.settings.lessonNotes || (state.settings.groupNotes && state.canShareNotes)
    ModalBottomSheet(onDismissRequest = onDismiss, containerColor = TimoraColors.elevatedBackground) {
        Column(Modifier.padding(horizontal = TimoraSpacing.screen).padding(bottom = 24.dp), verticalArrangement = Arrangement.spacedBy(12.dp)) {
            Text(Tr.subject(lesson.name), style = TimoraText.cardTitle)
            Text("${date.ru("d MMMM")} · ${lesson.start}", style = TimoraText.caption, color = TimoraColors.inkSecondary)
            notes.forEach { note ->
                val mine = !note.shared || state.canShareNotes
                TimoraCard(Modifier.fillMaxWidth(), radius = TimoraRadius.medium, padding = PaddingValues(12.dp),
                    onTap = if (!mine) null else { { editing = note; text = note.text; shared = note.shared; choice = 0 } }) {
                    Column(verticalArrangement = Arrangement.spacedBy(3.dp)) {
                        if (note.shared) Text("📌 Староста${note.author.takeIf(String::isNotBlank)?.let { " · $it" }.orEmpty()}",
                            style = TimoraText.custom(10, FontWeight.SemiBold, TimoraColors.inkTertiary))
                        Text(note.text, style = TimoraText.body)
                        if (note.start != lesson.start) Text("Писали к паре в ${note.start}, её перенесли", style = TimoraText.caption,
                            color = TimoraColors.warning)
                        if (mine) Text("Изменить или удалить", style = TimoraText.custom(10, color = TimoraColors.inkTertiary))
                    }
                }
            }
            if (canWrite) {
                TimoraTextField(text, { text = it.take(500) }, "Например: принести отчёт по лабе №3",
                    label = if (editing == null) (if (notes.isEmpty()) "Заметка к паре" else "Ещё заметка") else "Редактирование")
                if (editing == null) {
                    TimoraOverline("Показать у пары")
                    FlowRow(horizontalArrangement = Arrangement.spacedBy(8.dp), verticalArrangement = Arrangement.spacedBy(8.dp)) {
                        listOf("Эта пара", "Следующая", "Через одну").forEachIndexed { index, title ->
                            val target = targets.getOrNull(index)
                            val hint = target?.label ?: if (index > 0 && searching) "ищем…" else "нет в расписании"
                            Column(Modifier.clip(RoundedCornerShape(14.dp)).background(if (choice == index) TimoraColors.ink else TimoraColors.surface)
                                .clickable(enabled = target != null) { choice = index }.alpha(if (target == null) .45f else 1f)
                                .padding(horizontal = 12.dp, vertical = 8.dp)) {
                                Text(title, style = TimoraText.captionStrong, color = if (choice == index) TimoraColors.onInk else TimoraColors.ink)
                                Text(hint, style = TimoraText.custom(10), color = if (choice == index) TimoraColors.onInk.copy(alpha = .7f) else TimoraColors.inkTertiary)
                            }
                        }
                    }
                }
                if (state.canShareNotes && state.settings.groupNotes && editing == null) Row(verticalAlignment = Alignment.CenterVertically) {
                    Checkbox(shared, { shared = it }); Text("Для всей группы — увидят одногруппники с включёнными «Заметками старосты»",
                        style = TimoraText.caption)
                }
                Text("${text.length}/500 · " + if (shared || editing?.shared == true)
                    "👥 Заметку увидят подтверждённые студенты группы, у которых включены «Заметки старосты»."
                    else "🔒 Заметки видите только вы — ни староста, ни одногруппники их не видят.",
                    style = TimoraText.custom(10, color = TimoraColors.inkTertiary))
                TimoraPrimaryButton(if (editing == null) "Сохранить заметку" else "Сохранить изменения", {
                    val target = editing?.let { NoteTarget(it.date, it.start, it.name, it.type) } ?: targets.getOrNull(choice) ?: here
                    vm.saveNote(target, text, shared = editing?.shared ?: shared, id = editing?.id ?: 0)
                    editing = null; text = ""; shared = false; choice = 0
                }, isLoading = state.isBusy("noteSave"), isDisabled = text.isBlank())
                editing?.let { note ->
                    TimoraSecondaryButton("Удалить заметку", { confirmDelete = note }, tint = TimoraColors.critical)
                }
            }
        }
    }
    confirmDelete?.let { note ->
        AlertDialog(onDismissRequest = { confirmDelete = null }, title = { Text("Точно удалить?") },
            text = { Text(if (note.shared) "Заметку перестанут видеть одногруппники." else "Заметку нельзя будет вернуть.") },
            confirmButton = { TextButton(onClick = { confirmDelete = null; vm.deleteNote(note); editing = null; text = "" }) {
                Text("Удалить", color = TimoraColors.critical) } },
            dismissButton = { TextButton(onClick = { confirmDelete = null }) { Text("Отмена") } })
    }
}
