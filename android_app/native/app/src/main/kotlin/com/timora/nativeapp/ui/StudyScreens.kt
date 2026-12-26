package com.timora.nativeapp.ui

import com.timora.nativeapp.i18n.Tr
import androidx.compose.foundation.background
import androidx.compose.foundation.clickable
import androidx.compose.foundation.layout.*
import androidx.compose.foundation.shape.RoundedCornerShape
import androidx.compose.ui.draw.clip
import androidx.compose.ui.graphics.Color
import androidx.compose.ui.graphics.vector.ImageVector
import androidx.compose.ui.text.font.FontWeight
import androidx.compose.foundation.lazy.items
import androidx.compose.material.icons.Icons
import androidx.compose.material.icons.outlined.*
import androidx.compose.material.icons.filled.Star
import androidx.compose.material.icons.filled.NotificationsActive
import androidx.compose.material3.*
import androidx.compose.runtime.*
import androidx.compose.foundation.horizontalScroll
import androidx.compose.foundation.rememberScrollState
import androidx.compose.runtime.saveable.rememberSaveable
import androidx.compose.ui.Alignment
import androidx.compose.ui.Modifier
import androidx.compose.ui.draw.alpha
import androidx.compose.ui.platform.LocalContext
import androidx.compose.ui.unit.dp
import com.timora.nativeapp.data.*
import com.timora.nativeapp.state.*
import java.time.LocalDate
import java.util.Locale
import kotlinx.coroutines.launch

/**
 * «Учёба» как в iOS 6.6: живой средний балл (нажатие — оценки по предметам и периодам), «Мои таблицы» первыми,
 * компактный блок «Полезное», долги и ближайшие дедлайны. График семестров и список предметов с экрана убраны
 * (решение владельца 11.11): оценки открываются по карточке среднего балла.
 */
@Composable
fun StudyScreen(vm: TimoraViewModel, state: TimoraUiState, navigate: (String) -> Unit) {
    val summary = remember(state.grades, state.institution) { GradeRules.summarize(state.grades, state.gradeScale) }
    // «В этом семестре» — предметы из самого свежего периода контроля, как в iOS.
    val subjects = remember(state.grades, state.institution) { GradeRules.currentSubjects(state.grades, state.gradeScale) }
    val upcoming = state.upcomingExams
    var selectedExam by remember(state.institution, state.group) { mutableStateOf<Exam?>(null) }
    selectedExam?.let { exam ->
        AlertDialog(onDismissRequest = { selectedExam = null }, title = { Text(Tr.subject(exam.discipline)) },
            text = { RetakeCard(exam) },
            confirmButton = { TextButton({ selectedExam = null }) { Text("Закрыть") } })
    }
    LaunchedEffect(state.institution, state.group) { vm.loadExams(); if (state.eiosLinked) vm.loadGrades(); vm.loadCourseTasks() }
    ScreenPage("Учёба", subtitle = "Оценки, предметы и сессия", wordmark = true,
        onRefresh = { vm.loadExams(); if (state.eiosLinked) vm.loadGrades(); vm.loadCourseTasks(force = true) },
        refreshing = state.isBusy("exams") || state.isBusy("grades")) {
        item {
            if (state.isBusy("grades") && state.grades.isEmpty()) TimoraSkeletonRow()
            else LiveAverageCard(summary.average, summary.scale.maximum.toDouble(), state.institution, summary.count, subjects.size) {
                navigate(if (state.grades.isEmpty() && !state.eiosLinked) "eios" else "grades")
            }
        }
        // «Мои таблицы» — первыми после среднего балла (решение владельца 11.11).
        item { StudySheetsSection(vm.api, navigate, state.institution, state.group, canAddForGroup = state.canEditLessons) }
        item { TimoraRow("Мои учебники", icon = Icons.Outlined.MenuBook, showsChevron = true, onTap = { navigate("textbooks") }) }
        item { Spacer(Modifier.height(4.dp)); TimoraSectionTitle("Полезное") }
        item {
            val rows = buildList {
                add(UsefulRow("Пересдачи и экзамены", Icons.Outlined.Event, if (upcoming.isEmpty()) null else "${upcoming.size}") { navigate("exams") })
                add(UsefulRow("Карточки", Icons.Outlined.Style, null) { navigate("practice-library") })
                add(UsefulRow("Подготовка к тесту", Icons.Outlined.Quiz, null) { navigate("practice-quiz") })
                add(UsefulRow("Преподаватели", Icons.Outlined.People, null) { navigate("teachers") })
                val favorites = state.favoriteLessons.size + state.favoriteTeachers.size
                add(UsefulRow("Избранное", Icons.Outlined.BookmarkBorder, if (favorites == 0) null else "$favorites") { navigate("favorites") })
                if (state.roles?.isActive == true && state.institution == AcademicInstitution.SIBSUTIS)
                    add(UsefulRow("Моя посещаемость", Icons.Outlined.BarChart, null) { navigate("myAttendance") })
                if (state.courseTasksAvailable) add(UsefulRow("Задания и тесты ЭИОС", Icons.Outlined.School,
                    state.courseTasks.size.takeIf { it > 0 }?.toString()) { navigate("courseTasks") })
            }
            UsefulGroup(rows)
        }
        if (summary.debts.isNotEmpty()) {
            item { Spacer(Modifier.height(12.dp)); TimoraSectionTitle("Долги") }
            items(summary.debts) { grade ->
                TimoraRow(Tr.subject(grade.discipline), subtitle = grade.controlType, icon = Icons.Outlined.WarningAmber,
                    trailingText = grade.failureTitle(summary.scale), trailingTint = TimoraColors.critical)
            }
        }
        item { Spacer(Modifier.height(12.dp)); TimoraSectionTitle("Предстоящие экзамены") }
        when {
            upcoming.isNotEmpty() -> {
                items(upcoming.take(4)) { exam -> DeadlineEntryRow(DeadlineEntry.Session(exam)) { selectedExam = exam } }
                if (upcoming.size > 4) item {
                    TimoraRow("Все экзамены и пересдачи", icon = Icons.Outlined.Event, trailingText = upcoming.size.toString(),
                        showsChevron = true, onTap = { navigate("exams") })
                }
            }
            state.isBusy("exams") -> item { TimoraSkeletonList(count = 2) }
            else -> item { TimoraEmptyState("Предстоящих экзаменов пока нет", message = "Экзамены и консультации появятся после публикации вузом.") }
        }
        if (state.courseTasksAvailable) {
            item { TimoraSectionTitle("Дедлайны ЭИОС") }
            val tasks = state.deadlines.filterIsInstance<DeadlineEntry.Task>()
            if (tasks.isEmpty()) item {
                if (state.isBusy("courseTasks")) TimoraSkeletonList(count = 2)
                else TimoraEmptyState(if (state.courseTasksError == null) "Заданий со сроком сдачи нет" else "Дедлайны ЭИОС недоступны")
            }
            items(tasks.take(4), key = { it.key }) { entry -> DeadlineEntryRow(entry) { navigate("courseTasks") } }
        }
    }
}

/** Строка блока «Полезное»: значок, название, число (если есть) и стрелка. */
data class UsefulRow(val title: String, val icon: ImageVector, val count: String?, val onTap: () -> Unit)

@Composable
fun UsefulGroup(rows: List<UsefulRow>) = TimoraCard(Modifier.fillMaxWidth(), radius = TimoraRadius.large) {
    Column {
        rows.forEachIndexed { index, row ->
            Row(Modifier.fillMaxWidth().clickable(onClick = row.onTap).padding(horizontal = 16.dp, vertical = 13.dp),
                verticalAlignment = Alignment.CenterVertically) {
                Box(Modifier.size(32.dp).clip(RoundedCornerShape(10.dp)).background(TimoraColors.surfaceMuted), contentAlignment = Alignment.Center) {
                    Icon(row.icon, null, Modifier.size(17.dp), tint = TimoraColors.ink)
                }
                Spacer(Modifier.width(12.dp))
                Text(row.title, Modifier.weight(1f), style = TimoraText.calloutStrong)
                row.count?.let { Text(it, style = TimoraText.callout, color = TimoraColors.inkSecondary); Spacer(Modifier.width(6.dp)) }
                Icon(Icons.Outlined.ChevronRight, null, Modifier.size(18.dp), tint = TimoraColors.inkTertiary)
            }
            if (index < rows.lastIndex) HorizontalDivider(Modifier.padding(start = 60.dp), color = TimoraColors.border)
        }
    }
}

@Composable
fun AverageCard(summary: GradesSummary, onTap: (() -> Unit)? = null) = TimoraInkCard(Modifier.fillMaxWidth(),
    padding = PaddingValues(20.dp), onTap = onTap) {
    Column {
        Text("Средний балл", style = TimoraText.caption, color = TimoraColors.onInk.copy(alpha = .7f))
        Spacer(Modifier.height(12.dp))
        Row(verticalAlignment = Alignment.Bottom) {
            Text(summary.average?.let { String.format(Locale.US, "%.1f", it) } ?: "—",
                style = TimoraText.metricLarge, color = TimoraColors.onInk)
            Spacer(Modifier.width(12.dp))
            Text(if (summary.count == 0) "нет данных" else "из ${summary.scale.maximum} · ${summary.count} ${plural(summary.count, "оценка", "оценки", "оценок")}",
                Modifier.weight(1f).padding(bottom = 6.dp), style = TimoraText.callout, color = TimoraColors.onInk.copy(alpha = .7f))
            if (onTap != null) Icon(Icons.Outlined.ChevronRight, null, tint = TimoraColors.onInk)
        }
    }
}

@Composable
fun DeadlineRow(exam: Exam) = TimoraCard(Modifier.fillMaxWidth(), radius = TimoraRadius.medium, padding = PaddingValues(16.dp)) {
    Row(verticalAlignment = Alignment.CenterVertically) {
        Column(Modifier.weight(1f)) {
            Text(Tr.subject(exam.discipline), style = TimoraText.calloutStrong)
            Text("${exam.kindTitle} · ${exam.date}${if (exam.time.isBlank()) "" else " в ${exam.time}"}", style = TimoraText.caption, color = TimoraColors.inkSecondary)
            if (exam.room.isNotBlank() || exam.teacher.isNotBlank()) Text(listOf(exam.room.takeIf(String::isNotBlank)?.let { "ауд. $it" }.orEmpty(), Tr.person(exam.teacher)).filter(String::isNotBlank).joinToString(" · "),
                style = TimoraText.caption, color = TimoraColors.inkTertiary)
        }
        exam.daysRemainingText?.let { Spacer(Modifier.width(8.dp)); TimoraBadge(it.uppercase(russian), style = TimoraBadgeStyle.Ink) }
    }
}

/** Сколько полных дней до события (по календарным суткам); null — срока нет. */
private fun DeadlineEntry.daysLeft(today: LocalDate = LocalDate.now()): Int? =
    moment?.toLocalDate()?.let { (it.toEpochDay() - today.toEpochDay()).toInt() }

/** «через 85 дней» → «85 дн.»; «сегодня», «завтра», «просрочено» — как есть. */
private fun shortDays(days: Int?, overdue: Boolean): String? = when {
    overdue || (days != null && days < 0) -> "просрочено"
    days == null -> null
    days == 0 -> "сегодня"
    days == 1 -> "завтра"
    else -> "$days дн."
}

/** Цвет акцента по виду события: экзамен — красноватый, зачёт — синий, задание ЭИОС — оранжевый. */
private fun DeadlineEntry.accent(): Color = when (this) {
    is DeadlineEntry.Task -> TimoraColors.warning
    is DeadlineEntry.Session -> when {
        exam.kind.lowercase().let { "зач" in it || "credit" in it || "test" in it } -> TimoraColors.lessonLecture
        else -> TimoraColors.lessonExam
    }
}

/**
 * Строка «Ближайших дедлайнов» (iOS 6.6): слева дата и время, в центре название (до двух строк) и вид события с цветной
 * чертой, справа компактный счётчик дней: больше 30 — серый, 7–30 — жёлтый, меньше 7 — красный.
 */
@Composable
fun DeadlineEntryRow(entry: DeadlineEntry, onTap: () -> Unit) = TimoraCard(Modifier.fillMaxWidth(), radius = TimoraRadius.medium,
    padding = PaddingValues(horizontal = 14.dp, vertical = 12.dp), onTap = onTap) {
    val days = entry.daysLeft()
    val counter = shortDays(days, entry.isOverdue)
    val counterColor = when {
        entry.isOverdue || (days != null && days < 7) -> TimoraColors.critical
        days != null && days <= 30 -> TimoraColors.warning
        else -> TimoraColors.inkTertiary
    }
    Row(Modifier.height(IntrinsicSize.Min), verticalAlignment = Alignment.CenterVertically) {
        val moment = entry.moment
        Column(Modifier.width(50.dp)) {
            Text(moment?.toLocalDate()?.let { String.format(Locale.US, "%02d.%02d", it.dayOfMonth, it.monthValue) } ?: "—", style = TimoraText.calloutStrong)
            if (moment != null && (moment.hour != 0 || moment.minute != 0))
                Text(String.format(Locale.US, "%02d:%02d", moment.hour, moment.minute), style = TimoraText.caption, color = TimoraColors.inkTertiary)
        }
        Box(Modifier.width(3.dp).fillMaxHeight().clip(RoundedCornerShape(50)).background(entry.accent()))
        Spacer(Modifier.width(10.dp))
        Column(Modifier.weight(1f)) {
            Text(Tr.subject(entry.title), style = TimoraText.calloutStrong, maxLines = 2)
            Text(when (entry) { is DeadlineEntry.Session -> entry.exam.kindTitle; is DeadlineEntry.Task -> entry.task.kindTitle },
                style = TimoraText.caption, color = TimoraColors.inkSecondary, maxLines = 1)
        }
        counter?.let {
            Spacer(Modifier.width(8.dp))
            Text(it, Modifier.clip(RoundedCornerShape(50)).background(counterColor.copy(alpha = .12f)).padding(horizontal = 9.dp, vertical = 4.dp),
                style = TimoraText.custom(11, FontWeight.Bold, counterColor))
        }
    }
}

/** Несданные задания и тесты из всех курсов ЭИОС: просроченные, со сроком и без срока. Нажатие открывает работу на сайте. */
@Composable
fun CourseTasksScreen(vm: TimoraViewModel, state: TimoraUiState, onBack: () -> Unit) {
    val context = LocalContext.current
    LaunchedEffect(Unit) { vm.loadCourseTasks() }
    val tasks = state.courseTasks
    val overdue = tasks.filter { it.due > 0 && it.isOverdue() }
    val upcoming = tasks.filter { it.due > 0 && !it.isOverdue() }
    val undated = tasks.filter { it.due == 0L }
    ScreenPage("Задания ЭИОС", subtitle = "Задания без отправленного ответа и тесты без завершённой попытки из всех курсов eios.sibsutis.ru",
        onBack = onBack, onRefresh = { vm.loadCourseTasks(force = true) }, refreshing = state.isBusy("courseTasks")) {
        state.courseTasksError?.takeIf { tasks.isNotEmpty() }?.let { error ->
            item { Text("$error Показан сохранённый список.", style = TimoraText.caption, color = TimoraColors.warning) }
        }
        when {
            !state.courseTasksAvailable -> item { TimoraEmptyState("ЭИОС не подключён",
                message = "Подключите ЭИОС в профиле — тогда здесь появятся несданные задания и тесты из ваших курсов.", icon = Icons.Outlined.School) }
            tasks.isEmpty() && state.isBusy("courseTasks") -> item {
                Column(verticalArrangement = Arrangement.spacedBy(8.dp)) {
                    Text("Проверяем курсы — это может занять до минуты.", style = TimoraText.caption, color = TimoraColors.inkTertiary)
                    TimoraSkeletonList()
                }
            }
            tasks.isEmpty() && state.courseTasksError != null -> item { TimoraEmptyState("Не удалось загрузить", message = state.courseTasksError.orEmpty(),
                icon = Icons.Outlined.WarningAmber, actionTitle = "Повторить", onAction = { vm.loadCourseTasks(force = true) }) }
            tasks.isEmpty() -> item { TimoraEmptyState("Всё сдано", message = "Во всех курсах ЭИОС нет несданных заданий и открытых тестов.",
                icon = Icons.Outlined.CheckCircle) }
        }
        listOf("Просрочено" to overdue, "Сдать" to upcoming, "Без срока" to undated).forEach { (title, group) ->
            if (group.isNotEmpty()) {
                item(key = "h$title") { TimoraSectionTitle(title, Modifier.padding(top = 12.dp), trailing = "${group.size}") }
                items(group, key = { it.id }) { task -> CourseTaskRow(task) { task.link?.let { openExternal(context, it) { error -> vm.showError(error) } } } }
            }
        }
    }
}

@Composable
fun CourseTaskRow(task: CourseTask, onTap: () -> Unit) = TimoraCard(Modifier.fillMaxWidth(), radius = TimoraRadius.medium,
    padding = PaddingValues(horizontal = 16.dp, vertical = 12.dp), onTap = onTap) {
    val overdue = task.isOverdue()
    Row(verticalAlignment = Alignment.Top) {
        Icon(if (task.isQuiz) Icons.Outlined.Checklist else Icons.Outlined.Description, null, Modifier.size(18.dp).padding(top = 2.dp),
            tint = if (overdue) TimoraColors.critical else TimoraColors.inkSecondary)
        Spacer(Modifier.width(12.dp))
        Column(Modifier.weight(1f)) {
            Text(task.title, style = TimoraText.calloutStrong, maxLines = 2)
            if (task.course.isNotBlank()) Text(task.course, style = TimoraText.caption, color = TimoraColors.inkSecondary, maxLines = 1)
            Text(if (task.due > 0) "${task.statusLine()} · до ${task.dateText} ${task.timeText}" else task.statusLine(),
                style = TimoraText.caption, color = if (overdue) TimoraColors.critical else TimoraColors.inkTertiary, maxLines = 2)
        }
        task.daysRemainingText()?.let {
            Spacer(Modifier.width(8.dp))
            TimoraBadge(it.uppercase(russian), style = if (overdue) TimoraBadgeStyle.Critical else TimoraBadgeStyle.Neutral)
        }
    }
}

@Composable
fun SubjectRow(subject: SubjectSummary, onTap: () -> Unit) = TimoraCard(Modifier.fillMaxWidth(),
    radius = TimoraRadius.medium, onTap = onTap, padding = PaddingValues(16.dp)) {
    Row(verticalAlignment = Alignment.CenterVertically) {
        Column(Modifier.weight(1f)) {
            Text(Tr.subject(subject.name), style = TimoraText.headline)
            Text("${subject.count} ${plural(subject.count, "оценка", "оценки", "оценок")}", style = TimoraText.caption, color = TimoraColors.inkSecondary)
        }
        Spacer(Modifier.width(8.dp))
        Text(subject.averageText, style = TimoraText.cardTitle, color = if (subject.hasDebt) TimoraColors.critical else TimoraColors.ink)
        Icon(Icons.Outlined.ChevronRight, null, tint = TimoraColors.inkTertiary)
    }
}

@Composable
fun GradesScreen(vm: TimoraViewModel, state: TimoraUiState, onBack: () -> Unit, navigate: (String) -> Unit) {
    // Фильтр по учебному году и семестру («Период контроля» из зачётки), как в iOS.
    var year by rememberSaveable { mutableStateOf<String?>(null) }
    var period by rememberSaveable { mutableStateOf<String?>(null) }
    val periods = remember(state.grades) { GradeRules.periods(state.grades) }
    val years = remember(periods) { GradeRules.years(periods) }
    val filtered = remember(state.grades, year, period) { GradeRules.filter(state.grades, period, year) }
    val summary = remember(filtered, state.institution) { GradeRules.summarize(filtered, state.gradeScale) }
    val subjects = summary.subjects
    LaunchedEffect(state.eiosLinked) { if (state.eiosLinked) vm.loadGrades() }
    ScreenPage("Оценки", onBack = onBack, onRefresh = vm::loadGrades, refreshing = state.isBusy("grades")) {
        if (state.grades.any { it.status == "cached" }) item {
            Text("Показаны сохранённые оценки", style = TimoraText.caption, color = TimoraColors.inkSecondary)
        }
        if (years.isNotEmpty()) item {
            androidx.compose.foundation.lazy.LazyRow(horizontalArrangement = Arrangement.spacedBy(8.dp)) {
                item { TimoraChip("Все", year == null && period == null, { year = null; period = null }) }
                items(years) { y -> TimoraChip(y, year == y && period == null, { year = y; period = null }) }
            }
        }
        val yearPeriods = periods.filter { year != null && GradeRules.academicYear(it) == year }
        if (yearPeriods.size > 1) item {
            androidx.compose.foundation.lazy.LazyRow(horizontalArrangement = Arrangement.spacedBy(8.dp)) {
                items(yearPeriods) { p -> TimoraChip(p.replace(year.orEmpty(), "").trim(' ', ',', '-', '·').ifBlank { p }, period == p, { period = if (period == p) null else p }) }
            }
        }
        item { TimoraRow("Частные таблицы", subtitle = if (state.privateSheets.isEmpty()) "Оценки из Google-таблиц преподавателей"
            else "${state.privateSheets.size} ${plural(state.privateSheets.size, "таблица", "таблицы", "таблиц")}", icon = Icons.Outlined.TableChart,
            showsChevron = true, onTap = { navigate("privateGrades") }) }
        if (subjects.isEmpty()) item {
            if (state.isBusy("grades")) TimoraSkeletonList()
            else TimoraEmptyState("Оценок пока нет", message = if (state.eiosLinked) "Синхронизация с ЭИОС ещё не принесла оценок."
                else "Подключите ЭИОС в профиле, чтобы увидеть оценки.", icon = Icons.Outlined.Grade,
                actionTitle = if (state.eiosLinked) "Обновить" else "Подключить ЭИОС",
                onAction = if (state.eiosLinked) vm::loadGrades else { { navigate("eios") } })
        } else {
            item { AverageCard(summary) }
            if (period == null && year == null) item { SemesterTrend(state.grades, summary.scale) }
            items(subjects, key = { it.name }) { SubjectRow(it) { navigate("subject:${it.name}") } }
        }
    }
}

@Composable
fun SubjectScreen(subject: SubjectSummary?, title: String, onBack: () -> Unit, scale: GradeScale = GradeScale.SIBSUTIS) {
    ScreenPage(title, onBack = onBack) {
        item { TimoraInkCard(Modifier.fillMaxWidth(), padding = PaddingValues(20.dp)) {
            Column {
                Text("Средняя по предмету", style = TimoraText.caption, color = TimoraColors.onInk.copy(alpha = .7f))
                Text(subject?.averageText ?: "—", style = TimoraText.metric, color = TimoraColors.onInk)
            }
        } }
        items(subject?.grades.orEmpty()) { grade ->
            TimoraCard(Modifier.fillMaxWidth(), radius = TimoraRadius.medium, padding = PaddingValues(16.dp)) {
                Row(verticalAlignment = Alignment.CenterVertically) {
                    Column(Modifier.weight(1f)) {
                        Text(grade.controlType.ifBlank { "Контроль" }, style = TimoraText.calloutStrong)
                        if (grade.date.isNotBlank()) Text(grade.date, style = TimoraText.caption, color = TimoraColors.inkSecondary)
                        if (grade.teacher.isNotBlank()) Text(grade.teacher, style = TimoraText.caption, color = TimoraColors.inkTertiary)
                    }
                    if (grade.mark != null) TimoraBadge(grade.mark!!.shortTitle,
                        style = if (grade.isFailing(scale)) TimoraBadgeStyle.Critical else TimoraBadgeStyle.Positive)
                    else Text(grade.value.ifBlank { "—" }, style = TimoraText.cardTitle,
                        color = if (grade.isFailing(scale)) TimoraColors.critical else TimoraColors.ink)
                }
            }
        }
    }
}

/** «Пересдачи»: предстоящие события сессии, пересдачи группы из таблицы вуза и прошедшие — как RetakesView в iOS. */
@Composable
fun ExamsScreen(vm: TimoraViewModel, state: TimoraUiState, onBack: () -> Unit) {
    LaunchedEffect(Unit) { vm.loadExams(); vm.loadRetakes() }
    LaunchedEffect(state.group) { vm.retakeBells.load(state.group) }
    val bellScope = rememberCoroutineScope()
    val upcoming = state.upcomingExams
    val today = LocalDate.now()
    val past = remember(state.exams) { state.exams.filter { exam -> exam.parsedDate?.let { it < today } ?: (exam.status == "past") }
        .sortedByDescending { it.parsedDate } }
    // Листы таблицы пересдач: «Летняя сессия 2025/2026», «Зимняя…» — переключатель, свежая сессия первой.
    val sessions = remember(state.retakes) { state.retakes.map { it.session }.filter(String::isNotBlank).distinct() }
    var session by rememberSaveable { mutableStateOf("") }
    val currentSession = if (session in sessions) session else sessions.firstOrNull().orEmpty()
    ScreenPage("Пересдачи", subtitle = "${upcoming.size} ${plural(upcoming.size, "предстоящее событие", "предстоящих события", "предстоящих событий")}",
        onBack = onBack, onRefresh = { vm.loadExams(); vm.loadRetakes() }, refreshing = state.isBusy("exams") || state.isBusy("retakes")) {
        when {
            upcoming.isEmpty() && state.isBusy("exams") -> item { TimoraSkeletonList() }
            upcoming.isEmpty() -> item { TimoraEmptyState("Активных пересдач нет", message = "Экзамены, зачёты и пересдачи появятся здесь из расписания сессии.",
                icon = Icons.Outlined.CheckCircle) }
            else -> items(upcoming, key = { "u" + it.discipline + it.date + it.time }) { RetakeCard(it) }
        }
        if (state.retakes.isNotEmpty()) {
            item { TimoraSectionTitle("Пересдачи по вашей группе", Modifier.padding(top = 12.dp), trailing = "${state.retakes.count { !it.past }}") }
            item { Text("Из общей таблицы вуза — все сессии: у каждой свой лист.", style = TimoraText.caption, color = TimoraColors.inkSecondary) }
            if (sessions.size > 1) item {
                Row(Modifier.horizontalScroll(rememberScrollState()), horizontalArrangement = Arrangement.spacedBy(8.dp)) {
                    sessions.forEach { title -> TimoraChip(title.replace(" сессия", ""), title == currentSession, { session = title }) }
                }
            }
            items(state.retakes.filter { currentSession.isEmpty() || it.session == currentSession }, key = { "r" + it.id }) { retake ->
                RetakeRow(retake, vm.retakeBells.isOn(retake)) { bellScope.launch { vm.showNotice(vm.retakeBells.toggle(retake, state.group)) } }
            }
        }
        if (past.isNotEmpty()) {
            item { TimoraSectionTitle("Прошедшие", Modifier.padding(top = 12.dp)) }
            items(past.take(10), key = { "p" + it.discipline + it.date + it.time }) { Box(Modifier.alpha(.6f)) { DeadlineRow(it) } }
        }
    }
}

@Composable
private fun RetakeCard(exam: Exam) = TimoraCard(Modifier.fillMaxWidth(), radius = TimoraRadius.card, shadow = true, padding = PaddingValues(18.dp)) {
    Column {
        Row(verticalAlignment = Alignment.CenterVertically) {
            TimoraOverline(exam.kindTitle, Modifier.weight(1f))
            exam.daysRemainingText?.let { TimoraBadge(it.uppercase(russian), style = TimoraBadgeStyle.Ink) }
        }
        Spacer(Modifier.height(12.dp))
        Text(Tr.subject(exam.discipline), style = TimoraText.cardTitle)
        Spacer(Modifier.height(12.dp))
        Row(horizontalArrangement = Arrangement.spacedBy(16.dp)) {
            SmallIconLabel(Icons.Outlined.CalendarToday, exam.date, true)
            if (exam.time.isNotBlank()) SmallIconLabel(Icons.Outlined.Schedule, exam.time, true)
            if (exam.room.isNotBlank()) SmallIconLabel(Icons.Outlined.LocationOn, "ауд. ${exam.room}", true)
        }
        if (exam.teacher.isNotBlank()) { Spacer(Modifier.height(8.dp)); SmallIconLabel(Icons.Outlined.Person, Tr.person(exam.teacher), true) }
    }
}

@Composable
private fun RetakeRow(retake: Retake, bellOn: Boolean = false, onBell: (() -> Unit)? = null) = TimoraCard(Modifier.fillMaxWidth().alpha(if (retake.past) .6f else 1f), radius = TimoraRadius.medium, padding = PaddingValues(14.dp)) {
    Row(verticalAlignment = Alignment.CenterVertically) {
        Column(Modifier.weight(1f)) {
            Text(Tr.subject(retake.discipline), style = TimoraText.calloutStrong, maxLines = 2)
            val kind = listOf(retake.control, retake.semester).filter(String::isNotBlank).joinToString(" · ")
            val subtitle = listOf(Tr.person(retake.teacher), retake.placeText).filter(String::isNotBlank).joinToString(" · ")
            if (kind.isNotBlank()) Text(kind, style = TimoraText.caption, color = TimoraColors.inkSecondary, maxLines = 1)
            if (subtitle.isNotBlank()) Text(subtitle, style = TimoraText.caption, color = TimoraColors.inkSecondary, maxLines = 2)
            if (retake.note.isNotBlank()) Text(retake.note, style = TimoraText.caption, color = TimoraColors.critical, maxLines = 2)
        }
        Spacer(Modifier.width(8.dp))
        TimoraBadge(if (retake.past) "ПРОШЛА" else if (retake.isScheduled) retake.date else "ДАТА ПОЗЖЕ",
            style = if (retake.isScheduled && !retake.past) TimoraBadgeStyle.Ink else TimoraBadgeStyle.Neutral)
        // Колокольчик: бот напомнит накануне вечером и за пару часов, телефон — тоже (как в iOS).
        if (!retake.past && retake.key.isNotEmpty() && onBell != null)
            TimoraIconButton(if (bellOn) Icons.Filled.NotificationsActive else Icons.Outlined.NotificationsNone,
                if (bellOn) "Выключить напоминание" else "Напомнить о пересдаче", onBell)
    }
}

@Composable
fun TeachersScreen(vm: TimoraViewModel, state: TimoraUiState, onBack: () -> Unit, navigate: (String) -> Unit) {
    var query by rememberSaveable { mutableStateOf("") }
    // Поиск по фамилии, избранные — наверху (как orderedTeachers в iOS).
    val teachers = remember(query, state.teachers, state.favoriteTeachers) {
        val words = query.lowercase(russian).split(" ").filter(String::isNotBlank)
        state.teachers.filter { t -> words.all { w -> t.name.lowercase(russian).contains(w) || t.subjects.any { it.lowercase(russian).contains(w) } } }
            .sortedWith(compareByDescending<Teacher> { it.name in state.favoriteTeachers }.thenBy { it.name })
    }
    LaunchedEffect(state.institution) { if (state.teachers.isEmpty()) vm.loadTeachers() }
    ScreenPage("Преподаватели", onBack = onBack, onRefresh = vm::loadTeachers, refreshing = state.isBusy("teachers")) {
        item { TimoraSearchField(query, { query = it }, "Поиск по фамилии") }
        when {
            state.teachers.isEmpty() -> item {
                if (state.isBusy("teachers")) TimoraSkeletonList(count = 4)
                else TimoraEmptyState("Список пуст", message = "Не удалось загрузить преподавателей. Проверьте соединение.",
                    icon = Icons.Outlined.People, actionTitle = "Повторить", onAction = vm::loadTeachers)
            }
            teachers.isEmpty() -> item { TimoraEmptyState("Никого не найдено", message = "Попробуйте другую фамилию.", icon = Icons.Outlined.Search) }
            else -> items(teachers, key = { it.name }) { teacher ->
                val favorite = teacher.name in state.favoriteTeachers
                TimoraCard(Modifier.fillMaxWidth(), radius = TimoraRadius.medium, onTap = { navigate("teacher:${teacher.name}") },
                    padding = PaddingValues(start = 16.dp, end = 8.dp, top = 10.dp, bottom = 10.dp)) {
                    Row(verticalAlignment = Alignment.CenterVertically) {
                        Column(Modifier.weight(1f)) {
                            Text(Tr.person(teacher.name), style = TimoraText.headline)
                            if (teacher.subjects.isNotEmpty()) Text(teacher.subjects.take(2).joinToString(" · "), style = TimoraText.caption,
                                color = TimoraColors.inkSecondary, maxLines = 2)
                        }
                        IconButton({ vm.toggleFavoriteTeacher(teacher.name) }) {
                            Icon(if (favorite) Icons.Filled.Star else Icons.Outlined.StarOutline,
                                if (favorite) "Убрать из избранного" else "В избранное", tint = if (favorite) TimoraColors.warning else TimoraColors.inkTertiary)
                        }
                        Icon(Icons.Outlined.ChevronRight, null, Modifier.size(18.dp), tint = TimoraColors.inkTertiary)
                    }
                }
            }
        }
    }
}

@Composable
fun TeacherScreen(vm: TimoraViewModel, state: TimoraUiState, name: String, onBack: () -> Unit) {
    var date by remember(name) { mutableStateOf(LocalDate.now()) }
    val context = LocalContext.current
    val teacher = state.teachers.firstOrNull { it.name == name }
    LaunchedEffect(name, date, state.institution) { vm.loadTeacher(name, date) }
    // Неделю преподавателя листаем свайпом так же, как день в «Расписании».
    val swipe = rememberSwipePaging(enabled = state.settings.swipeDays, onPrev = { date = date.minusWeeks(1) }, onNext = { date = date.plusWeeks(1) })
    ScreenPage(name, modifier = swipe.gesture(), onBack = onBack, onRefresh = { vm.loadTeacher(name, date) }, refreshing = state.isBusy("teacher")) {
        if (!teacher?.email.isNullOrBlank()) item { TimoraRow("Написать преподавателю", subtitle = teacher!!.email,
            icon = Icons.Outlined.Email, onTap = { openExternal(context, "mailto:${teacher.email}", vm::showError) }) }
        item {
            val monday = date.with(java.time.temporal.TemporalAdjusters.previousOrSame(java.time.DayOfWeek.MONDAY))
            Row(verticalAlignment = Alignment.CenterVertically) {
                TimoraIconButton(Icons.Outlined.ChevronLeft, "Прошлая неделя", { date = date.minusWeeks(1) })
                Text("${monday.ru("d MMM")} – ${monday.plusDays(6).ru("d MMM")}", Modifier.weight(1f), style = TimoraText.calloutStrong,
                    textAlign = androidx.compose.ui.text.style.TextAlign.Center)
                TimoraIconButton(Icons.Outlined.ChevronRight, "Следующая неделя", { date = date.plusWeeks(1) })
            }
        }
        if (state.teacherDays.all { it.lessons.isEmpty() }) item {
            if (state.isBusy("teacher")) TimoraSkeletonList()
            else TimoraEmptyState("Пар на этой неделе нет", message = "Попробуйте другую неделю.", icon = Icons.Outlined.CalendarToday)
        } else state.teacherDays.forEach { day ->
            item { TimoraSectionTitle(day.title.ifBlank { day.date }, trailing = day.date) }
            if (day.lessons.isEmpty()) item { Text("Нет занятий", style = TimoraText.caption, color = TimoraColors.inkSecondary) }
            else items(day.lessons) { LessonCard(it, modifier = swipe.content()) }
        }
    }
}

/**
 * «Избранное» (iOS 6.6): пары и преподаватели, отмеченные закладкой. Пара в избранном — повторяющееся занятие
 * (предмет и тип), поэтому здесь без дат. «Убрать» безопасно: закладку всегда можно поставить снова.
 */
@Composable
fun FavoritesScreen(vm: TimoraViewModel, state: TimoraUiState, onBack: () -> Unit, navigate: (String) -> Unit) {
    val lessons = state.favoriteLessons.sorted()
    val teachers = state.favoriteTeachers.sorted()
    ScreenPage("Избранное", subtitle = "Пары и преподаватели с закладкой", onBack = onBack) {
        if (lessons.isEmpty() && teachers.isEmpty()) item {
            TimoraEmptyState("Пока пусто", message = "Отмечайте пары закладкой в расписании, а преподавателей — звёздочкой в их списке.",
                icon = Icons.Outlined.BookmarkBorder)
        }
        if (lessons.isNotEmpty()) {
            item { TimoraSectionTitle("Пары", trailing = "${lessons.size}") }
            items(lessons, key = { "l$it" }) { key ->
                val name = key.substringBefore('|'); val type = key.substringAfter('|', "")
                val kind = LessonKind.of(type)
                TimoraCard(Modifier.fillMaxWidth(), radius = TimoraRadius.medium, padding = PaddingValues(horizontal = 14.dp, vertical = 12.dp)) {
                    Row(Modifier.height(IntrinsicSize.Min), verticalAlignment = Alignment.CenterVertically) {
                        LessonKindMarker(kind, Modifier.fillMaxHeight())
                        Spacer(Modifier.width(12.dp))
                        Column(Modifier.weight(1f)) {
                            Text(Tr.subject(name.replaceFirstChar { it.titlecase(russian) }), style = TimoraText.calloutStrong)
                            if (type.isNotBlank()) Text(type.replaceFirstChar { it.titlecase(russian) }, style = TimoraText.caption, color = TimoraColors.inkSecondary)
                        }
                        BookmarkButton(true, { vm.removeFavoriteLesson(key) })
                    }
                }
            }
        }
        if (teachers.isNotEmpty()) {
            item { Spacer(Modifier.height(8.dp)); TimoraSectionTitle("Преподаватели", trailing = "${teachers.size}") }
            items(teachers, key = { "t$it" }) { name ->
                TimoraRow(Tr.person(name), icon = Icons.Outlined.Person, showsChevron = true, onTap = { navigate("teacher:$name") })
            }
        }
    }
}
