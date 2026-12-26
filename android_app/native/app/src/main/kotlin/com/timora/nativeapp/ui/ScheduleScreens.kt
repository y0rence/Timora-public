package com.timora.nativeapp.ui

import com.timora.nativeapp.i18n.Tr
import androidx.compose.foundation.BorderStroke
import androidx.compose.foundation.clickable
import androidx.compose.foundation.layout.*
import androidx.compose.foundation.lazy.LazyColumn
import androidx.compose.foundation.lazy.LazyListScope
import androidx.compose.foundation.lazy.items
import androidx.compose.foundation.border
import androidx.compose.foundation.shape.RoundedCornerShape
import androidx.compose.material.icons.Icons
import androidx.compose.material.icons.outlined.*
import androidx.compose.material3.*
import androidx.compose.material3.pulltorefresh.PullToRefreshBox
import androidx.compose.runtime.*
import androidx.compose.ui.Alignment
import androidx.compose.ui.Modifier
import androidx.compose.ui.graphics.Color
import androidx.compose.ui.graphics.vector.ImageVector
import androidx.compose.ui.text.font.FontWeight
import androidx.compose.ui.text.style.TextOverflow
import androidx.compose.ui.unit.Dp
import androidx.compose.ui.unit.dp
import com.timora.nativeapp.data.*
import com.timora.nativeapp.state.TimoraUiState
import kotlinx.coroutines.delay
import java.time.LocalDate
import java.time.LocalTime
import java.util.Locale

@OptIn(ExperimentalMaterial3Api::class)
@Composable
fun ScreenPage(
    title: String, modifier: Modifier = Modifier, subtitle: String? = null,
    wordmark: Boolean = false, onBack: (() -> Unit)? = null,
    onRefresh: (() -> Unit)? = null, refreshing: Boolean = false,
    actions: (@Composable RowScope.() -> Unit)? = null,
    header: (@Composable () -> Unit)? = null,
    /** Фон за надписью и заголовком (праздничная анимация на главной) и строка под заголовком. */
    titleBackground: (@Composable () -> Unit)? = null,
    belowTitle: (@Composable () -> Unit)? = null,
    content: LazyListScope.() -> Unit,
) {
    val body: @Composable () -> Unit = {
        Box(Modifier.fillMaxSize()) {
            val accent = LocalHolidayAccent.current
            if (accent?.tab == 1 && accent.holiday == Holiday.NEW_YEAR) {
                HolidaySnowfall(Modifier.fillMaxWidth().height(225.dp))
            }
            LazyColumn(Modifier.fillMaxSize(), contentPadding = PaddingValues(
                start = TimoraSpacing.screen, end = TimoraSpacing.screen, top = 8.dp, bottom = 24.dp),
                verticalArrangement = Arrangement.spacedBy(TimoraSpacing.m)) {
                item {
                    Column {
                        if (header != null) { header(); Spacer(Modifier.height(10.dp)) }
                        Box {
                            if (titleBackground != null) Box(Modifier.matchParentSize()) { titleBackground() }
                            Column {
                                if (wordmark) {
                                    Box(Modifier.fillMaxWidth()) {
                                        TimoraWordmark()
                                        if (accent?.tab == 0 && accent.holiday == Holiday.EASTER) {
                                            Box(Modifier.matchParentSize(), contentAlignment = Alignment.CenterEnd) { HolidayHeader() }
                                        }
                                    }
                                    Spacer(Modifier.height(16.dp))
                                }
                                Row(verticalAlignment = Alignment.CenterVertically) {
                                    if (onBack != null) TimoraIconButton(Icons.Outlined.ArrowBack, "Назад", onBack)
                                    Box(Modifier.weight(1f)) {
                                        TimoraScreenTitle(title, subtitle = subtitle)
                                        if (accent != null && accent.tab in 1..2) {
                                            BoxWithConstraints(Modifier.matchParentSize(), contentAlignment = Alignment.CenterEnd) {
                                                if (maxWidth >= 220.dp) HolidayHeader()
                                            }
                                        }
                                    }
                                    if (actions != null) actions()
                                }
                                if (belowTitle != null) { Spacer(Modifier.height(8.dp)); belowTitle() }
                                Spacer(Modifier.height(8.dp))
                            }
                        }
                    }
                }
                content()
            }
        }
    }
    if (onRefresh != null) PullToRefreshBox(isRefreshing = refreshing,
        onRefresh = onRefresh, modifier = modifier.fillMaxSize()) { body() }
    else Box(modifier.fillMaxSize()) { body() }
}

@Composable
fun SmallIconLabel(icon: ImageVector, text: String, tertiary: Boolean = false) {
    Row(verticalAlignment = Alignment.CenterVertically) {
        val color = if (tertiary) TimoraColors.inkTertiary else TimoraColors.inkSecondary
        Icon(icon, null, Modifier.size(14.dp), tint = color)
        Spacer(Modifier.width(5.dp))
        Text(text, style = if (tertiary) TimoraText.caption else TimoraText.callout, color = color)
    }
}

/**
 * Карточка пары в расписании, как в iOS 6.6: слева время и цветная черта типа занятия, справа закладка. Подробности —
 * по нажатию (LessonDetailSheet); в карточке остаётся главное — предмет, тип и аудитория, преподаватель тише.
 */
@Composable
fun LessonCard(lesson: Lesson, modifier: Modifier = Modifier, isNow: Boolean = false, isChanged: Boolean = false,
               notes: List<LessonNote> = emptyList(), onEditCustom: (() -> Unit)? = null, onTap: (() -> Unit)? = null,
               isFavorite: Boolean = false, onBookmark: (() -> Unit)? = null) =
    TimoraCard(modifier.fillMaxWidth().then(lessonOriginFrame(lesson, TimoraRadius.large)), radius = TimoraRadius.large, shadow = true, onTap = onTap,
        padding = PaddingValues(start = TimoraSpacing.l, top = TimoraSpacing.l, bottom = TimoraSpacing.l, end = if (onBookmark != null) 6.dp else TimoraSpacing.l)) {
        Row(Modifier.height(IntrinsicSize.Min)) {
            Column(Modifier.width(48.dp)) {
                Text(lesson.start, style = TimoraText.calloutStrong)
                Spacer(Modifier.height(4.dp))
                Text(lesson.end, style = TimoraText.caption, color = TimoraColors.inkTertiary)
            }
            LessonKindMarker(lesson.kind, Modifier.fillMaxHeight())
            Spacer(Modifier.width(12.dp))
            Column(Modifier.weight(1f)) {
                Text(Tr.subject(lesson.name), style = TimoraText.headline)
                if (isChanged || isNow) {
                    Spacer(Modifier.height(4.dp))
                    Row(horizontalArrangement = Arrangement.spacedBy(8.dp)) {
                        if (isChanged) TimoraBadge("ЗАМЕНА", style = TimoraBadgeStyle.Warning)
                        if (isNow) TimoraBadge("СЕЙЧАС", style = TimoraBadgeStyle.Ink)
                    }
                }
                if (lesson.typeText.isNotEmpty()) {
                    Spacer(Modifier.height(6.dp))
                    Text(lesson.typeText, style = TimoraText.caption, color = TimoraColors.inkSecondary)
                }
                LessonOriginNote(lesson)
                if (lesson.subgroups.isNotEmpty()) {
                    Spacer(Modifier.height(8.dp)); SubgroupList(lesson.subgroups)
                } else if (lesson.teacherText.isNotEmpty()) {
                    Spacer(Modifier.height(4.dp))
                    Text(Tr.person(lesson.teacherText), style = TimoraText.caption, color = TimoraColors.inkTertiary,
                        maxLines = 2, overflow = TextOverflow.Ellipsis)
                }
                // Пара, которую добавил староста, подписана; старосте рядом — «Изменить».
                lesson.custom?.let { custom ->
                    Spacer(Modifier.height(6.dp))
                    Row(verticalAlignment = Alignment.CenterVertically, horizontalArrangement = Arrangement.spacedBy(8.dp)) {
                        Text(custom.signed, style = TimoraText.caption, color = TimoraColors.inkTertiary)
                        if (onEditCustom != null) Text("Изменить", style = TimoraText.captionStrong, color = TimoraColors.inkSecondary,
                            modifier = Modifier.clickable(onClick = onEditCustom).padding(vertical = 2.dp))
                    }
                }
                notes.firstOrNull()?.let { note ->
                    Spacer(Modifier.height(8.dp))
                    Row(verticalAlignment = Alignment.Top) {
                        Icon(Icons.Outlined.StickyNote2, null, Modifier.size(14.dp), tint = TimoraColors.inkSecondary)
                        Spacer(Modifier.width(6.dp))
                        Text((if (note.shared) "Староста: " else "") + note.text + if (notes.size > 1) "  +${notes.size - 1}" else "",
                            style = TimoraText.caption, color = TimoraColors.ink, maxLines = 2, overflow = TextOverflow.Ellipsis)
                    }
                }
            }
            if (onBookmark != null) BookmarkButton(isFavorite, onBookmark, Modifier.offset(y = (-6).dp))
        }
    }

/** Режим преподавателя: пара, где он студент, обведена красным (как lessonOriginFrame в iOS). */
fun lessonOriginFrame(lesson: Lesson, radius: Dp): Modifier =
    if (lesson.origin == TeacherSchedule.STUDYING) Modifier.border(1.5.dp, TimoraColors.critical, RoundedCornerShape(radius)) else Modifier

/** Подпись режима преподавателя: у каких групп его пара или что здесь он студент. */
@Composable
fun LessonOriginNote(lesson: Lesson) {
    val text = when (lesson.origin) {
        TeacherSchedule.TEACHING -> lesson.groups.filter(String::isNotBlank).joinToString(", ").takeIf(String::isNotBlank)?.let { "Ведёте: $it" }
        TeacherSchedule.STUDYING -> "Вы студент" + lesson.groups.firstOrNull()?.let { " · $it" }.orEmpty()
        else -> null
    } ?: return
    Spacer(Modifier.height(4.dp))
    Text(text, style = TimoraText.captionStrong,
        color = if (lesson.origin == TeacherSchedule.STUDYING) TimoraColors.critical else TimoraColors.inkSecondary)
}

@Composable
fun LessonCompactRow(lesson: Lesson, isNow: Boolean = false, notes: Int = 0, onTap: (() -> Unit)? = null) = TimoraCard(
    Modifier.fillMaxWidth().then(lessonOriginFrame(lesson, TimoraRadius.medium)), radius = TimoraRadius.medium, onTap = onTap,
    padding = PaddingValues(horizontal = 16.dp, vertical = 12.dp)) {
    Row(Modifier.heightIn(min = 40.dp).height(IntrinsicSize.Min), verticalAlignment = Alignment.CenterVertically) {
        Text(lesson.start, Modifier.width(46.dp), style = TimoraText.captionStrong,
            color = if (isNow) TimoraColors.ink else TimoraColors.inkSecondary)
        LessonKindMarker(lesson.kind, Modifier.fillMaxHeight().padding(vertical = 2.dp), width = 3.dp)
        Spacer(Modifier.width(10.dp))
        Column(Modifier.weight(1f)) {
            Text(Tr.subject(lesson.name), style = TimoraText.calloutStrong, maxLines = 1, overflow = TextOverflow.Ellipsis)
            if (lesson.detailText.isNotEmpty()) {
                Spacer(Modifier.height(3.dp))
                Text(lesson.detailText, style = TimoraText.caption, color = TimoraColors.inkSecondary,
                    maxLines = 1, overflow = TextOverflow.Ellipsis)
            }
        }
        if (notes > 0) { Spacer(Modifier.width(8.dp)); Icon(Icons.Outlined.StickyNote2, "Заметки: $notes", Modifier.size(16.dp), tint = TimoraColors.inkSecondary) }
        if (isNow) { Spacer(Modifier.width(8.dp)); TimoraBadge("СЕЙЧАС", style = TimoraBadgeStyle.Ink) }
    }
}

@Composable
fun StatCard(value: String, title: String, footer: String, modifier: Modifier = Modifier,
             onTap: (() -> Unit)? = null) = TimoraCard(modifier, shadow = true,
    padding = PaddingValues(18.dp), onTap = onTap) {
    Column(Modifier.heightIn(min = 90.dp)) {
        Text(value, style = TimoraText.metric)
        Text(title, style = TimoraText.callout, color = TimoraColors.inkSecondary)
        Spacer(Modifier.height(8.dp))
        Text(footer, style = TimoraText.custom(11, color = TimoraColors.inkTertiary),
            maxLines = 1, overflow = TextOverflow.Ellipsis)
    }
}

/** Возраст данных под расписанием; пока открыт экран, раз в несколько минут тихо проверяет, не устарел ли кэш. */
@Composable
fun ScheduleFreshness(vm: com.timora.nativeapp.state.TimoraViewModel, state: TimoraUiState) {
    // Подпись обновляется сама: «5 мин назад» не должно застыть, пока человек читает расписание.
    var tick by remember { mutableLongStateOf(System.currentTimeMillis()) }
    LaunchedEffect(Unit) { while (true) { delay(30_000); tick = System.currentTimeMillis() } }
    val text = FreshnessLabel.text(state.scheduleSyncedAt, state.scheduleStale, tick) ?: return
    Text(text, Modifier.fillMaxWidth(), style = TimoraText.caption,
        color = if (state.scheduleStale) TimoraColors.warning else TimoraColors.inkTertiary)
}

@Composable
fun ScheduleScreen(vm: com.timora.nativeapp.state.TimoraViewModel, state: TimoraUiState) {
    val onDate: (LocalDate) -> Unit = vm::selectDate
    val onRefresh: () -> Unit = { vm.refreshSchedule(); vm.loadNotes() }
    var noteLesson by remember { mutableStateOf<Lesson?>(null) }
    var detailLesson by remember { mutableStateOf<Lesson?>(null) }
    var planLesson by remember { mutableStateOf<Lesson?>(null) }
    var openSwipe by remember { mutableStateOf<String?>(null) }
    val context = androidx.compose.ui.platform.LocalContext.current
    val plans = remember { CampusPlans.get(context) }
    var orphanNote by remember { mutableStateOf<LessonNote?>(null) }
    val now = currentMinute()
    val monday = state.date.minusDays((state.date.dayOfWeek.value - 1).toLong())
    val week = (0L..6L).map(monday::plusDays)
    var menu by remember { mutableStateOf(false) }
    // Редактор пар старосты: null — закрыт, 0 — список, иначе — id пары, открытой из её карточки.
    var editor by remember { mutableStateOf<Int?>(null) }
    val canEdit = state.canEditLessons
    // Свайп справа налево — следующий день, слева направо — предыдущий (неделя в полосе дней переключается сама).
    val swipe = rememberSwipePaging(enabled = state.settings.swipeDays, onPrev = { onDate(state.date.minusDays(1)) }, onNext = { onDate(state.date.plusDays(1)) })
    ScreenPage("Расписание", modifier = swipe.gesture(), subtitle = "${week.first().dayOfMonth}–${week.last().ru("d MMMM")}",
        wordmark = true, onRefresh = onRefresh,
        refreshing = "schedule" in state.busy && state.lessons.isNotEmpty(), actions = {
            if (canEdit) TimoraIconButton(Icons.Outlined.Edit, "Изменить расписание группы", { editor = 0 })
            Box {
                TimoraIconButton(Icons.Outlined.MoreHoriz, "Действия", { menu = true })
                DropdownMenu(menu, { menu = false }) {
                    DropdownMenuItem(text = { Text("Сегодня") }, onClick = { menu = false; onDate(LocalDate.now()) })
                    DropdownMenuItem(text = { Text("Обновить") }, onClick = { menu = false; onRefresh() })
                }
            }
        }) {
        item {
            Row(horizontalArrangement = Arrangement.spacedBy(6.dp)) {
                week.forEach { day ->
                    val selected = day == state.date
                    // Подложка выбранного дня перетекает плавно, а не перескакивает.
                    val fill by androidx.compose.animation.animateColorAsState(if (selected) TimoraColors.ink else TimoraColors.surface, label = "day")
                    Surface(Modifier.weight(1f).heightIn(min = 64.dp), shape = RoundedCornerShape(18.dp),
                        color = fill,
                        border = if (selected) null else BorderStroke(1.dp,
                            if (day == LocalDate.now()) TimoraColors.ink.copy(alpha = .35f) else TimoraColors.border)) {
                        Column(Modifier.clickable { onDate(day) }.padding(vertical = 10.dp),
                            horizontalAlignment = Alignment.CenterHorizontally) {
                            Text(day.ru("EE").uppercase(russian), style = TimoraText.custom(10, FontWeight.SemiBold,
                                if (selected) Color.White.copy(alpha = .75f) else TimoraColors.inkSecondary))
                            Spacer(Modifier.height(8.dp))
                            Text("${day.dayOfMonth}", style = TimoraText.cardTitle,
                                color = if (selected) Color.White else TimoraColors.ink)
                        }
                    }
                }
            }
        }
        item {
            Row(Modifier.fillMaxWidth(), horizontalArrangement = Arrangement.SpaceBetween) {
                TextButton(onClick = { onDate(state.date.minusWeeks(1)) }, contentPadding = PaddingValues(0.dp)) {
                    Icon(Icons.Outlined.ChevronLeft, null, Modifier.size(16.dp)); Text("Прошлая неделя", style = TimoraText.captionStrong)
                }
                TextButton(onClick = { onDate(LocalDate.now()) }, contentPadding = PaddingValues(0.dp)) { Text("Сегодня", style = TimoraText.captionStrong) }
                TextButton(onClick = { onDate(state.date.plusWeeks(1)) }, contentPadding = PaddingValues(0.dp)) {
                    Text("Следующая неделя", style = TimoraText.captionStrong); Icon(Icons.Outlined.ChevronRight, null, Modifier.size(16.dp))
                }
            }
        }
        item { ScheduleFreshness(vm, state) }
        if (state.lessons.isEmpty()) item {
            Box(swipe.content(Modifier.fillMaxWidth())) {
                if ("schedule" in state.busy) TimoraSkeletonList(count = 4)
                else TimoraEmptyState("Пар нет", message = "На ${state.date.ru("d MMMM")} занятий не найдено.",
                    icon = Icons.Outlined.EventAvailable, actionTitle = "Обновить", onAction = onRefresh)
            }
        } else state.lessons.forEachIndexed { index, lesson ->
            // Ключ строки — с позицией (lessonRowKey): подписи двух пар дня могут совпасть, а повтор ключа роняет экран.
            item(key = lessonRowKey(index, lesson)) {
                val canNote = state.settings.lessonNotes || (state.settings.groupNotes && state.canShareNotes)
                val hasPlan = lessonHasPlan(lesson, state.institution, plans)
                // Свайп влево — «Заметка» и «Аудитория», вправо — в избранное; ничего, что удаляет данные.
                // Когда включён свайп по дням, горизонталь занята им — тогда только закладка на карточке.
                SwipeActionsBox(lessonRowKey(index, lesson), enabled = !state.settings.swipeDays, openKey = openSwipe, onOpen = { openSwipe = it },
                    onRight = { vm.toggleFavoriteLesson(lesson) }, actions = listOfNotNull(
                        if (canNote) SwipeAction("Заметка", Icons.Outlined.StickyNote2) { noteLesson = lesson } else null,
                        if (hasPlan) SwipeAction("Аудитория", Icons.Outlined.Map) { planLesson = lesson } else null),
                    modifier = swipe.content()) {
                    LessonCard(lesson, isNow = state.date == LocalDate.now() && lesson.isNow(now), isChanged = state.isChanged(lesson),
                        notes = state.notesFor(lesson, state.date, state.lessons),
                        onEditCustom = if (canEdit) lesson.custom?.let { custom -> { editor = custom.id } } else null,
                        onTap = { detailLesson = lesson }, isFavorite = state.isFavorite(lesson), onBookmark = { vm.toggleFavoriteLesson(lesson) })
                }
            }
            if (state.settings.windows) ScheduleWindow.after(lesson, state.lessons)?.let { window ->
                item(key = windowRowKey(index, lesson)) { Box(swipe.content()) { WindowCard(window) } }
            }
        }
        // Пару отменили, а заметка к ней осталась — показываем отдельно, её можно удалить.
        val orphans = state.orphanNotes(state.date, state.lessons)
        if (orphans.isNotEmpty() && "schedule" !in state.busy) {
            item { TimoraOverline("Заметки к парам, которых в этот день уже нет", Modifier.padding(top = 8.dp)) }
            items(orphans, key = { "o" + it.key }) { note ->
                TimoraCard(Modifier.fillMaxWidth(), radius = TimoraRadius.medium, padding = PaddingValues(12.dp),
                    onTap = if (!note.shared || state.canShareNotes) { { orphanNote = note } } else null) {
                    Column {
                        Text("${note.start} · ${note.name}", style = TimoraText.captionStrong, color = TimoraColors.inkSecondary)
                        Text(note.text, style = TimoraText.body)
                    }
                }
            }
        }
    }
    noteLesson?.let { lesson -> LessonNotesSheet(vm, state, lesson, state.date, state.lessons) { noteLesson = null } }
    detailLesson?.let { lesson ->
        val canNote = state.settings.lessonNotes || (state.settings.groupNotes && state.canShareNotes)
        LessonDetailSheet(state, lesson, state.date, hasPlan = lessonHasPlan(lesson, state.institution, plans),
            onBookmark = { vm.toggleFavoriteLesson(lesson) },
            onNotes = if (canNote) { { detailLesson = null; noteLesson = lesson } } else null,
            onMap = { detailLesson = null; planLesson = lesson }, onDismiss = { detailLesson = null },
            practice = { LessonPracticeActions(vm.api, lesson, state.date, state.institution, state.group) })
    }
    planLesson?.let { lesson -> RoomPlanDialog(lesson) { planLesson = null } }
    editor?.let { id -> GroupLessonsSheet(vm, state, id, state.date) { editor = null } }
    orphanNote?.let { note -> AlertDialog(onDismissRequest = { orphanNote = null }, title = { Text("Пары уже нет") },
        text = { Text("«${note.name}» в ${note.start} больше нет в расписании этого дня. Удалить заметку?\n\n${note.text}") },
        confirmButton = { TextButton(onClick = { orphanNote = null; vm.deleteNote(note) }) { Text("Удалить", color = TimoraColors.critical) } },
        dismissButton = { TextButton(onClick = { orphanNote = null }) { Text("Оставить") } }) }
}
