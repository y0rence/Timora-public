package com.timora.nativeapp.ui

import com.timora.nativeapp.i18n.Tr
import android.Manifest
import android.content.ClipData
import android.content.Context
import android.content.Intent
import androidx.activity.compose.rememberLauncherForActivityResult
import androidx.activity.result.contract.ActivityResultContracts
import androidx.compose.foundation.background
import androidx.compose.foundation.border
import androidx.compose.foundation.clickable
import androidx.compose.foundation.horizontalScroll
import androidx.compose.foundation.layout.*
import androidx.compose.foundation.lazy.items
import androidx.compose.foundation.rememberScrollState
import androidx.compose.foundation.shape.RoundedCornerShape
import androidx.compose.material.icons.Icons
import androidx.compose.material.icons.outlined.*
import androidx.compose.material3.*
import androidx.compose.runtime.*
import androidx.compose.runtime.saveable.rememberSaveable
import androidx.compose.ui.Alignment
import androidx.compose.ui.Modifier
import androidx.compose.ui.draw.clip
import androidx.compose.ui.platform.LocalContext
import androidx.compose.ui.text.font.FontWeight
import androidx.compose.ui.text.style.TextAlign
import androidx.compose.ui.text.style.TextOverflow
import androidx.compose.ui.unit.dp
import androidx.compose.ui.unit.sp
import androidx.compose.ui.window.Dialog
import androidx.compose.ui.window.DialogProperties
import androidx.core.content.FileProvider
import com.timora.nativeapp.data.*
import com.timora.nativeapp.state.*
import kotlinx.coroutines.delay
import kotlinx.coroutines.isActive
import org.json.JSONObject
import java.io.File
import java.time.LocalDateTime
import java.time.format.DateTimeFormatter

/**
 * Кабинет старосты, как в iOS (StarostaCabinetView): журнал по предметам и «Сегодня» с кодом,
 * список группы, заявки и заместители, настройки отметки. Данные — те же запросы att и roles, что у мини-аппа.
 */
private enum class CabinetTab(val title: String) { JOURNAL("Журнал"), ROSTER("Список"), REQUESTS("Заявки"), SETTINGS("Настройки") }

@Composable
fun StarostaCabinetScreen(vm: TimoraViewModel, state: TimoraUiState, onBack: () -> Unit, onOpenTextbooks: () -> Unit = {}, onOpenJournal: (Int) -> Unit) {
    val cabinet = state.cabinet
    var tab by rememberSaveable { mutableStateOf(CabinetTab.JOURNAL) }
    var codeFor by remember { mutableStateOf<TodayClass?>(null) }
    val context = LocalContext.current
    LaunchedEffect(Unit) { vm.loadCabinet() }
    val subtitle = listOfNotNull(cabinet.overview?.group?.ifBlank { null } ?: state.group.ifBlank { null },
        if (cabinet.isStarosta) "староста" else "заместитель").joinToString(" · ")
    ScreenPage("Кабинет старосты", subtitle = subtitle, onBack = onBack, onRefresh = vm::loadCabinet,
        refreshing = state.isBusy("cabinet")) {
        item {
            Row(Modifier.fillMaxWidth().horizontalScroll(rememberScrollState()), horizontalArrangement = Arrangement.spacedBy(8.dp)) {
                CabinetTab.entries.forEach { item ->
                    val count = if (item == CabinetTab.REQUESTS && cabinet.requestsCount > 0) " · ${cabinet.requestsCount}" else ""
                    TimoraChip(item.title + count, tab == item, { tab = item })
                }
            }
        }
        val overview = cabinet.overview
        if (overview == null) {
            item {
                if (cabinet.error != null && !state.isBusy("cabinet")) TimoraErrorState(cabinet.error, vm::loadCabinet)
                else TimoraSkeletonList(count = 3)
            }
            return@ScreenPage
        }
        if (overview.isStarosta) {
            item { Button(onClick = onOpenTextbooks) { Text("Учебники группы") } }
        }
        when (tab) {
            CabinetTab.JOURNAL -> journalTab(vm, state, overview, { tab = CabinetTab.ROSTER }, { codeFor = it }, onOpenJournal) { shareFile(context, it) }
            CabinetTab.ROSTER -> rosterTab(vm, state, overview)
            CabinetTab.REQUESTS -> requestsTab(vm, state, cabinet)
            CabinetTab.SETTINGS -> settingsTab(vm, state, overview)
        }
    }
    codeFor?.let { entry -> CodeScreenDialog(vm, entry) { codeFor = null } }
}

// ── Журнал ─────────────────────────────────────────────────────────────────

private fun androidx.compose.foundation.lazy.LazyListScope.journalTab(
    vm: TimoraViewModel, state: TimoraUiState, overview: AttOverview, toRoster: () -> Unit,
    openCode: (TodayClass) -> Unit, openJournal: (Int) -> Unit, share: (File) -> Unit,
) {
    if (overview.roster.isEmpty()) {
        item { TimoraEmptyState("Сначала загрузите список группы", message = "Журналы появятся, когда в Timora будет список группы.",
            icon = Icons.Outlined.Checklist, actionTitle = "Загрузить список", onAction = toRoster) }
        return
    }
    if (overview.today.isNotEmpty()) {
        item { TimoraSectionTitle("Сегодня") }
        items(overview.today, key = { "today:" + it.id }) { today -> TodayRow(today) { openCode(today) } }
    }
    val tracked = overview.subjects.filter { it.tracked }
    item { TimoraSectionTitle("Предметы", Modifier.padding(top = if (overview.today.isEmpty()) 0.dp else 8.dp)) }
    if (tracked.isEmpty()) {
        item { TimoraEmptyState("Предметов нет", message = "В расписании группы на семестр нет пар или все предметы скрыты в «Настройках».",
            icon = Icons.Outlined.CalendarToday) }
    } else {
        items(tracked, key = { "subject:" + it.id }) { subject ->
            TimoraRow(Tr.subject(subject.discipline), subtitle = subject.label, icon = Icons.Outlined.Checklist,
                trailingText = "${subject.held} из ${subject.total}", trailingTint = TimoraColors.inkSecondary, showsChevron = true,
                onTap = { openJournal(subject.id) })
        }
        item {
            TimoraSecondaryButton(if (state.isBusy("cabinetAction")) "Готовим файл…" else "Скачать все журналы (.xlsx)",
                { vm.exportJournal(0, share) }, Modifier.padding(top = 4.dp), icon = Icons.Outlined.Download)
        }
    }
}

@Composable
private fun TodayRow(today: TodayClass, onCode: () -> Unit) = TimoraCard(Modifier.fillMaxWidth(), radius = TimoraRadius.medium,
    padding = PaddingValues(16.dp)) {
    Row(verticalAlignment = Alignment.CenterVertically) {
        Column(Modifier.weight(1f)) {
            Text("${today.start} · ${Tr.subject(today.discipline)}", style = TimoraText.headline, maxLines = 2, overflow = TextOverflow.Ellipsis)
            Spacer(Modifier.height(3.dp))
            Text(todayText(today), style = TimoraText.caption, color = TimoraColors.inkSecondary)
        }
        Spacer(Modifier.width(8.dp))
        if (today.checkinMode.needsCode) {
            Box(Modifier.clip(RoundedCornerShape(16.dp)).background(TimoraColors.ink).clickable(onClick = onCode)
                .padding(horizontal = 14.dp, vertical = 8.dp)) {
                Text("Показать код", style = TimoraText.captionStrong, color = TimoraColors.onInk)
            }
        } else TimoraBadge(today.checkinMode.short.uppercase(russian))
    }
}

private fun todayText(today: TodayClass): String {
    var text = listOf(AttText.subjectLabel(today.type, today.subgroup), "отметились ${today.present} из ${today.total}")
        .filter(String::isNotBlank).joinToString(" · ")
    if (!today.open) {
        val now = nskStamp()
        text += if (now < today.opens) " · с ${AttText.time(today.opens)}" else " · отметка закрыта"
    }
    return text
}

/** Текущее время по Новосибирску в формате сервера: «2026-09-26T10:05». */
private fun nskStamp(): String = LocalDateTime.now(java.time.ZoneId.of("Asia/Novosibirsk"))
    .format(DateTimeFormatter.ofPattern("yyyy-MM-dd'T'HH:mm"))

/** Журнал предмета: клетка — следующая отметка по кругу, дата — «отметить всех «был»». */
@Composable
fun JournalScreen(vm: TimoraViewModel, state: TimoraUiState, subjectId: Int, onBack: () -> Unit) {
    val context = LocalContext.current
    val journal = state.cabinet.journal?.takeIf { it.subject.id == subjectId }
    var columnToFill by remember { mutableStateOf<Int?>(null) }
    LaunchedEffect(subjectId) { vm.openJournal(subjectId) }
    DisposableEffect(Unit) { onDispose { vm.closeJournal() } }
    val subject = journal?.subject ?: state.cabinet.overview?.subjects?.firstOrNull { it.id == subjectId }
    // Название предмета бывает длинным — в крупный заголовок не влезает, поэтому оно в подзаголовке.
    val subtitle = listOfNotNull(subject?.discipline?.let(Tr::subject), subject?.label?.ifBlank { null }).joinToString(" · ").ifBlank { null }
    ScreenPage("Журнал", subtitle = subtitle, onBack = onBack,
        onRefresh = { vm.openJournal(subjectId) }, refreshing = state.isBusy("journal")) {
        if (journal == null) {
            item {
                val error = state.cabinet.journalError
                if (error != null && !state.isBusy("journal")) TimoraErrorState(error, { vm.openJournal(subjectId) })
                else TimoraSkeletonList(count = 3)
            }
            return@ScreenPage
        }
        item {
            Column(verticalArrangement = Arrangement.spacedBy(8.dp)) {
                TimoraSectionLabel("Как отмечаются на этом предмете")
                Row(Modifier.horizontalScroll(rememberScrollState()), horizontalArrangement = Arrangement.spacedBy(8.dp)) {
                    TimoraChip("Как у группы", journal.subject.mode.isBlank(), { vm.setSubjectMode("") })
                    CheckinMode.entries.forEach { mode ->
                        TimoraChip(mode.short, journal.subject.mode == mode.code, { vm.setSubjectMode(mode.code) })
                    }
                }
            }
        }
        when {
            journal.students.isEmpty() -> item { TimoraEmptyState("В журнале никого", icon = Icons.Outlined.Group,
                message = if (journal.subject.subgroup.isBlank()) "Загрузите список группы во вкладке «Список»."
                    else "В подгруппе «${journal.subject.subgroup}» никого нет — укажите подгруппы в списке группы.") }
            journal.columns.isEmpty() -> item { TimoraEmptyState("Пар ещё не было", message = "Столбцы появятся в день занятия.",
                icon = Icons.Outlined.CalendarToday) }
            else -> {
                item {
                    Text("Нажмите на клетку, чтобы поставить отметку; на дату — чтобы отметить всех." +
                        if (journal.upcoming > 0) " Впереди ещё ${journal.upcoming} ${plural(journal.upcoming, "пара", "пары", "пар")}." else "",
                        style = TimoraText.caption, color = TimoraColors.inkSecondary)
                }
                item { JournalGrid(journal, onCell = vm::cycleMark, onColumn = { columnToFill = it }) }
                item { JournalLegend(journal.journalScheme) }
            }
        }
        item {
            TimoraSecondaryButton("Скачать журнал (.xlsx)", { vm.exportJournal(subjectId) { shareFile(context, it) } },
                icon = Icons.Outlined.Download)
        }
    }
    columnToFill?.let { column ->
        val col = journal?.columns?.getOrNull(column)
        AlertDialog(onDismissRequest = { columnToFill = null },
            title = { Text("Отметить всех «был»?") },
            text = { Text("Пара ${col?.let { AttText.shortDate(it.date) + " в " + it.start } ?: ""}. Заполнятся только пустые клетки — поставленные отметки не изменятся.") },
            confirmButton = { TextButton(onClick = { columnToFill = null; vm.markColumn(column) }) { Text("Отметить") } },
            dismissButton = { TextButton(onClick = { columnToFill = null }) { Text("Отмена") } })
    }
}

@Composable
private fun JournalGrid(journal: Journal, onCell: (Int, Int) -> Unit, onColumn: (Int) -> Unit) {
    val scheme = journal.journalScheme
    val cell = 44.dp
    val nameWidth = 150.dp
    TimoraCard(Modifier.fillMaxWidth(), radius = TimoraRadius.medium) {
        Row {
            Column(Modifier.width(nameWidth)) {
                Box(Modifier.height(cell).fillMaxWidth().padding(horizontal = 12.dp), contentAlignment = Alignment.CenterStart) {
                    Text("Студент", style = TimoraText.captionStrong, color = TimoraColors.inkSecondary)
                }
                journal.students.forEach { student ->
                    HorizontalDivider(color = TimoraColors.border)
                    Box(Modifier.height(cell).fillMaxWidth().padding(horizontal = 12.dp), contentAlignment = Alignment.CenterStart) {
                        Text(shortName(student.fullName), style = TimoraText.caption, maxLines = 1, overflow = TextOverflow.Ellipsis)
                    }
                }
            }
            Row(Modifier.horizontalScroll(rememberScrollState())) {
                journal.columns.forEachIndexed { column, col ->
                    Column(Modifier.width(cell)) {
                        Box(Modifier.height(cell).fillMaxWidth().clickable { onColumn(column) }, contentAlignment = Alignment.Center) {
                            Column(horizontalAlignment = Alignment.CenterHorizontally) {
                                Text(AttText.shortDate(col.date), style = TimoraText.custom(10, FontWeight.SemiBold))
                                Text(col.start, style = TimoraText.custom(9), color = TimoraColors.inkTertiary)
                            }
                        }
                        journal.students.forEachIndexed { row, student ->
                            HorizontalDivider(color = TimoraColors.border)
                            val mark = student.marks.getOrElse(column) { "" }
                            val self = student.via.getOrElse(column) { "" }.isNotBlank()
                            Box(Modifier.height(cell).fillMaxWidth().clickable { onCell(row, column) }, contentAlignment = Alignment.Center) {
                                Text(scheme.symbol(mark), style = TimoraText.custom(16, FontWeight.Bold), color = when (mark) {
                                    "absent" -> TimoraColors.critical; "excused" -> TimoraColors.warning; else -> TimoraColors.ink })
                                if (self) Box(Modifier.align(Alignment.TopEnd).padding(6.dp).size(5.dp).clip(RoundedCornerShape(3.dp))
                                    .background(TimoraColors.positive))
                            }
                        }
                    }
                }
                Column(Modifier.width(52.dp)) {
                    Box(Modifier.height(cell).fillMaxWidth(), contentAlignment = Alignment.Center) {
                        Text("%", style = TimoraText.captionStrong, color = TimoraColors.inkSecondary)
                    }
                    journal.students.forEach { student ->
                        HorizontalDivider(color = TimoraColors.border)
                        Box(Modifier.height(cell).fillMaxWidth(), contentAlignment = Alignment.Center) {
                            val percent = student.percent
                            Text(percent?.let { "$it" } ?: "—", style = TimoraText.captionStrong,
                                color = when { percent == null -> TimoraColors.inkTertiary; percent < 60 -> TimoraColors.critical; else -> TimoraColors.ink })
                        }
                    }
                }
            }
        }
    }
}

@Composable
private fun JournalLegend(scheme: JournalScheme) {
    val items = scheme.cycle.map { status ->
        val symbol = scheme.symbol(status).ifBlank { "пусто" }
        "$symbol — ${if (status.isBlank()) "нет отметки" else AttText.statusWord(status)}"
    }
    Column(verticalArrangement = Arrangement.spacedBy(3.dp)) {
        items.forEach { Text(it, style = TimoraText.caption, color = TimoraColors.inkSecondary) }
        Row(verticalAlignment = Alignment.CenterVertically) {
            Box(Modifier.size(6.dp).clip(RoundedCornerShape(3.dp)).background(TimoraColors.positive))
            Spacer(Modifier.width(6.dp))
            Text("студент отметился сам", style = TimoraText.caption, color = TimoraColors.inkSecondary)
        }
    }
}

/** «Иванов Иван Иванович» → «Иванов И. И.» — чтобы колонка ФИО была узкой. */
private fun shortName(full: String): String {
    val parts = full.split(" ").filter(String::isNotBlank)
    if (parts.size < 2) return full
    return parts.first() + " " + parts.drop(1).joinToString(" ") { it.take(1) + "." }
}

private fun plural(n: Int, one: String, few: String, many: String): String {
    val mod100 = n % 100; val mod10 = n % 10
    return when { mod100 in 11..14 -> many; mod10 == 1 -> one; mod10 in 2..4 -> few; else -> many }
}

/** Код для пары на весь экран: меняется каждые 30 секунд, счётчик «отметились» — раз в 5 секунд. */
@Composable
private fun CodeScreenDialog(vm: TimoraViewModel, entry: TodayClass, onClose: () -> Unit) {
    var screen by remember { mutableStateOf<CodeScreen?>(null) }
    var error by remember { mutableStateOf<String?>(null) }
    var secondsLeft by remember { mutableIntStateOf(0) }
    LaunchedEffect(entry.id) {
        var fetchedAt = 0L
        while (isActive) {
            if (secondsLeft <= 0 || System.currentTimeMillis() - fetchedAt >= 5_000) {
                try {
                    val fresh = vm.codeScreen(entry)
                    screen = fresh; secondsLeft = fresh.secondsLeft; error = null
                } catch (e: kotlinx.coroutines.CancellationException) { throw e } catch (e: Exception) {
                    error = (e as? ApiException)?.message ?: "Не удалось получить код"
                }
                fetchedAt = System.currentTimeMillis()
            }
            delay(1_000)
            if (secondsLeft > 0) secondsLeft -= 1
        }
    }
    Dialog(onDismissRequest = onClose, properties = DialogProperties(usePlatformDefaultWidth = false)) {
        Box(Modifier.fillMaxSize().background(TimoraColors.background).padding(24.dp)) {
            TimoraIconButton(Icons.Outlined.Close, "Закрыть", onClose, Modifier.align(Alignment.TopEnd))
            Column(Modifier.align(Alignment.Center).fillMaxWidth(), horizontalAlignment = Alignment.CenterHorizontally,
                verticalArrangement = Arrangement.spacedBy(12.dp)) {
                Text("${entry.start} · ${Tr.subject(entry.discipline)}", style = TimoraText.headline, textAlign = TextAlign.Center)
                val code = screen?.code.orEmpty()
                Text(if (code.isBlank()) "····" else code.chunked(1).joinToString(" "),
                    style = TimoraText.custom(64, FontWeight.Bold).copy(letterSpacing = 4.sp), textAlign = TextAlign.Center)
                screen?.let { current ->
                    Text(if (current.open) "Сменится через $secondsLeft с" else "Отметка закрыта", style = TimoraText.callout,
                        color = TimoraColors.inkSecondary)
                    Text("Отметились ${current.present} из ${current.total}", style = TimoraText.calloutStrong)
                }
                error?.let { Text(it, style = TimoraText.caption, color = TimoraColors.critical, textAlign = TextAlign.Center) }
                Text("Покажите экран в аудитории: одногруппники вводят код в Timora, в карточке пары на главной.",
                    style = TimoraText.caption, color = TimoraColors.inkTertiary, textAlign = TextAlign.Center)
            }
        }
    }
}

// ── Список группы ──────────────────────────────────────────────────────────

private enum class RosterSource(val code: String, val title: String) { GOOGLE("google", "Google Таблица"), FILE("file", "Файл Excel"), TEXT("text", "Текстом") }

private fun androidx.compose.foundation.lazy.LazyListScope.rosterTab(vm: TimoraViewModel, state: TimoraUiState, overview: AttOverview) {
    val preview = state.cabinet.preview
    item {
        if (preview != null) PreviewCard(vm, state, preview, overview.roster.isNotEmpty())
        else RosterImporter(vm, state, overview.roster.isNotEmpty())
    }
    if (overview.roster.isNotEmpty()) {
        item { TimoraSectionTitle("В списке — ${overview.roster.size}", Modifier.padding(top = 8.dp)) }
        items(overview.roster, key = { "roster:" + it.id }) { person -> RosterRow(vm, person, overview.subgroups) }
    }
}

@Composable
private fun RosterImporter(vm: TimoraViewModel, state: TimoraUiState, hasRoster: Boolean) {
    var source by rememberSaveable { mutableStateOf(RosterSource.GOOGLE) }
    var url by rememberSaveable { mutableStateOf("") }
    var text by rememberSaveable { mutableStateOf("") }
    val picker = rememberLauncherForActivityResult(ActivityResultContracts.OpenDocument()) { uri -> uri?.let(vm::previewRosterFile) }
    val busy = state.isBusy("cabinetAction")
    TimoraCard(Modifier.fillMaxWidth(), radius = TimoraRadius.large, padding = PaddingValues(16.dp)) {
        Column(verticalArrangement = Arrangement.spacedBy(10.dp)) {
            Text(if (hasRoster) "Обновить список группы" else "Список группы", style = TimoraText.headline)
            Text("ФИО и, если есть, подгруппа. Отметки уже внесённых студентов сохранятся.", style = TimoraText.caption,
                color = TimoraColors.inkSecondary)
            Row(Modifier.horizontalScroll(rememberScrollState()), horizontalArrangement = Arrangement.spacedBy(8.dp)) {
                RosterSource.entries.forEach { TimoraChip(it.title, source == it, { source = it }) }
            }
            when (source) {
                RosterSource.GOOGLE -> {
                    TimoraTextField(url, { url = it.take(500) }, "https://docs.google.com/spreadsheets/…", label = "Ссылка на таблицу")
                    Text("Доступ к таблице: «Все, у кого есть ссылка» — просмотр.", style = TimoraText.caption, color = TimoraColors.inkTertiary)
                    TimoraPrimaryButton("Загрузить", { vm.previewRoster("google", url = url) }, isLoading = busy,
                        isDisabled = !url.trim().startsWith("http"))
                }
                RosterSource.FILE -> {
                    Text("Файл .xlsx, .xls или .csv — первый лист, ФИО в одном столбце.", style = TimoraText.caption,
                        color = TimoraColors.inkTertiary)
                    TimoraPrimaryButton("Выбрать файл", { picker.launch(arrayOf(
                        "application/vnd.openxmlformats-officedocument.spreadsheetml.sheet", "application/vnd.ms-excel",
                        "text/csv", "text/comma-separated-values", "text/plain")) }, isLoading = busy, icon = Icons.Outlined.UploadFile)
                }
                RosterSource.TEXT -> {
                    OutlinedTextField(text, { text = it.take(20000) }, Modifier.fillMaxWidth().heightIn(min = 140.dp),
                        placeholder = { Text("Иванов Иван Иванович 1\nПетрова Анна Сергеевна 2", color = TimoraColors.inkTertiary) },
                        textStyle = TimoraText.callout, shape = RoundedCornerShape(TimoraRadius.medium))
                    Text("По человеку в строке. Подгруппу можно указать цифрой в конце строки.", style = TimoraText.caption,
                        color = TimoraColors.inkTertiary)
                    TimoraPrimaryButton("Разобрать список", { vm.previewRoster("text", text = text) }, isLoading = busy,
                        isDisabled = text.isBlank())
                }
            }
        }
    }
}

@Composable
private fun PreviewCard(vm: TimoraViewModel, state: TimoraUiState, preview: RosterPreview, hasRoster: Boolean) =
    TimoraCard(Modifier.fillMaxWidth(), radius = TimoraRadius.large, padding = PaddingValues(16.dp)) {
        Column(verticalArrangement = Arrangement.spacedBy(8.dp)) {
            Text("Нашли ${preview.rows.size} ${plural(preview.rows.size, "человека", "человека", "человек")}", style = TimoraText.headline)
            if (preview.subgroups.isNotEmpty()) Text(preview.subgroups.entries.joinToString(" · ") { "подгруппа ${it.key}: ${it.value}" },
                style = TimoraText.caption, color = TimoraColors.inkSecondary)
            if (preview.skipped.isNotEmpty()) Text("Не похоже на ФИО, пропущено: " + preview.skipped.take(5).joinToString("; ") +
                if (preview.skipped.size > 5) "…" else "", style = TimoraText.caption, color = TimoraColors.warning)
            if (hasRoster) Text("Кого нет в новом списке, пропадут из журналов — их отметки сохранятся.", style = TimoraText.caption,
                color = TimoraColors.inkSecondary)
            preview.rows.take(40).forEach { row ->
                Row(Modifier.fillMaxWidth()) {
                    Text(row.fullName, Modifier.weight(1f), style = TimoraText.callout, maxLines = 1, overflow = TextOverflow.Ellipsis)
                    if (row.subgroup.isNotBlank()) Text(row.subgroup, style = TimoraText.captionStrong, color = TimoraColors.inkSecondary)
                }
            }
            if (preview.rows.size > 40) Text("… и ещё ${preview.rows.size - 40}", style = TimoraText.caption, color = TimoraColors.inkTertiary)
            TimoraPrimaryButton("Сохранить список", vm::saveRoster, isLoading = state.isBusy("cabinetAction"), isDisabled = preview.rows.isEmpty())
            TimoraSecondaryButton("Отмена", vm::cancelRosterPreview)
        }
    }

@Composable
private fun RosterRow(vm: TimoraViewModel, person: RosterPerson, subgroups: List<String>) {
    var menu by remember { mutableStateOf(false) }
    var confirm by remember { mutableStateOf(false) }
    TimoraCard(Modifier.fillMaxWidth(), radius = TimoraRadius.medium, padding = PaddingValues(horizontal = 14.dp, vertical = 10.dp)) {
        Row(verticalAlignment = Alignment.CenterVertically) {
            Column(Modifier.weight(1f)) {
                Text(person.fullName, style = TimoraText.calloutStrong, maxLines = 1, overflow = TextOverflow.Ellipsis)
                Text(if (person.linked) "есть в Timora" else "ещё не в Timora", style = TimoraText.caption,
                    color = if (person.linked) TimoraColors.positive else TimoraColors.inkTertiary)
            }
            Box {
                Box(Modifier.clip(RoundedCornerShape(12.dp)).border(1.dp, TimoraColors.border, RoundedCornerShape(12.dp))
                    .clickable { menu = true }.padding(horizontal = 10.dp, vertical = 6.dp)) {
                    Text(person.subgroup.ifBlank { "без подгр." }, style = TimoraText.captionStrong)
                }
                DropdownMenu(menu, { menu = false }) {
                    DropdownMenuItem({ Text("Без подгруппы") }, { menu = false; vm.setSubgroup(person, "") })
                    (subgroups.ifEmpty { listOf("1", "2") }).forEach { sub ->
                        DropdownMenuItem({ Text("Подгруппа $sub") }, { menu = false; vm.setSubgroup(person, sub) })
                    }
                }
            }
            IconButton({ confirm = true }) { Icon(Icons.Outlined.PersonRemove, "Убрать из списка", tint = TimoraColors.inkTertiary) }
        }
    }
    if (confirm) AlertDialog(onDismissRequest = { confirm = false }, title = { Text("Убрать ${person.fullName}?") },
        text = { Text("Из журналов человек пропадёт, а его отметки сохранятся.") },
        confirmButton = { TextButton(onClick = { confirm = false; vm.removeFromRoster(person) }) { Text("Убрать", color = TimoraColors.critical) } },
        dismissButton = { TextButton(onClick = { confirm = false }) { Text("Отмена") } })
}

// ── Заявки и заместители ───────────────────────────────────────────────────

private fun androidx.compose.foundation.lazy.LazyListScope.requestsTab(vm: TimoraViewModel, state: TimoraUiState, cabinet: CabinetUi) {
    val data = cabinet.requests
    if (data == null) {
        item { if (cabinet.requestsError != null) TimoraErrorState(cabinet.requestsError, vm::loadCabinet) else TimoraSkeletonList(count = 2) }
        return
    }
    data.invite?.takeIf { it.code.isNotBlank() }?.let { invite -> item { InviteCard(vm, invite) } }
    item { TimoraSectionTitle("Заявки", Modifier.padding(top = 8.dp)) }
    if (data.requests.isEmpty()) {
        item { TimoraEmptyState("Новых заявок нет", message = "Когда одногруппник отправит заявку, она появится здесь.", icon = Icons.Outlined.Spa) }
    } else {
        if (data.rosterMatches > 0) item {
            TimoraPrimaryButton("Подтвердить всех из списка группы (${data.rosterMatches})", vm::approveRoster,
                isLoading = state.isBusy("cabinetAction"))
        }
        items(data.requests, key = { "request:" + it.userId }) { person ->
            PersonCard(person) {
                SmallAction("Подтвердить", primary = true) { vm.decide(person, true) }
                SmallAction("Нет") { vm.decide(person, false) }
            }
        }
    }
    item { TimoraSectionTitle("Подтверждённые", Modifier.padding(top = 8.dp)) }
    if (cabinet.isStarosta) item {
        Text("Заместители (до двух) ведут журнал вместе с вами и подтверждают заявки.", style = TimoraText.caption,
            color = TimoraColors.inkSecondary)
    }
    if (data.members.isEmpty()) {
        item { TimoraEmptyState("Пока никого", message = "Подтверждённые одногруппники появятся здесь.", icon = Icons.Outlined.Group) }
    } else items(data.members, key = { "member:" + it.userId }) { person -> MemberCard(vm, person, cabinet.isStarosta) }
}

@Composable
private fun InviteCard(vm: TimoraViewModel, invite: GroupInvite) {
    val context = LocalContext.current
    var confirmReset by remember { mutableStateOf(false) }
    TimoraInkCard(Modifier.fillMaxWidth(), padding = PaddingValues(20.dp)) {
        Column(verticalArrangement = Arrangement.spacedBy(8.dp)) {
            Text("КОД ГРУППЫ ${invite.group}", style = TimoraText.overline.copy(color = TimoraColors.onInk.copy(alpha = .7f)))
            Text(invite.pretty, style = TimoraText.custom(40, FontWeight.Bold, TimoraColors.onInk).copy(letterSpacing = 3.sp))
            Text("Одногруппник вводит код в «Профиль → Посещаемость» и подтверждается сразу — без заявки. Если загружен список группы, " +
                "по коду проходят только те, кто в нём есть; остальные попадут в заявки.", style = TimoraText.caption,
                color = TimoraColors.onInk.copy(alpha = .75f))
            Row(horizontalArrangement = Arrangement.spacedBy(8.dp)) {
                InkAction("Поделиться") {
                    context.startActivity(Intent.createChooser(Intent(Intent.ACTION_SEND).setType("text/plain")
                        .putExtra(Intent.EXTRA_TEXT, invite.shareText), "Код группы"))
                }
                InkAction("Скопировать") {
                    val clipboard = context.getSystemService(Context.CLIPBOARD_SERVICE) as android.content.ClipboardManager
                    // Как в iOS: копируется всё приглашение со ссылками, а не голый код.
                    clipboard.setPrimaryClip(ClipData.newPlainText("Приглашение в группу", invite.shareText))
                    vm.showNotice("Приглашение скопировано — отправьте его в чат группы")
                }
                InkAction("Сменить код") { confirmReset = true }
            }
        }
    }
    if (confirmReset) AlertDialog(onDismissRequest = { confirmReset = false }, title = { Text("Сменить код группы?") },
        text = { Text("Старый код перестанет работать. Уже вступившие останутся в группе.") },
        confirmButton = { TextButton(onClick = { confirmReset = false; vm.resetInvite() }) { Text("Сменить", color = TimoraColors.critical) } },
        dismissButton = { TextButton(onClick = { confirmReset = false }) { Text("Отмена") } })
}

@Composable
private fun InkAction(title: String, onTap: () -> Unit) = Box(Modifier.clip(RoundedCornerShape(16.dp))
    .background(TimoraColors.onInk.copy(alpha = .14f)).clickable(onClick = onTap).padding(horizontal = 12.dp, vertical = 8.dp)) {
    Text(title, style = TimoraText.captionStrong, color = TimoraColors.onInk)
}

@Composable
private fun SmallAction(title: String, primary: Boolean = false, tint: androidx.compose.ui.graphics.Color = TimoraColors.ink, onTap: () -> Unit) =
    Box(Modifier.clip(RoundedCornerShape(14.dp)).background(if (primary) TimoraColors.ink else TimoraColors.surfaceMuted)
        .clickable(onClick = onTap).padding(horizontal = 12.dp, vertical = 7.dp)) {
        Text(title, style = TimoraText.captionStrong, color = if (primary) TimoraColors.onInk else tint)
    }

@Composable
private fun PersonCard(person: GroupPerson, actions: @Composable RowScope.() -> Unit) =
    TimoraCard(Modifier.fillMaxWidth(), radius = TimoraRadius.medium, padding = PaddingValues(14.dp)) {
        Column(verticalArrangement = Arrangement.spacedBy(6.dp)) {
            Row(verticalAlignment = Alignment.CenterVertically) {
                Text(person.fullName.ifBlank { "Без имени" }, Modifier.weight(1f), style = TimoraText.calloutStrong)
                if (person.number > 0) Text("ID ${person.number}", style = TimoraText.caption, color = TimoraColors.inkTertiary)
            }
            val details = listOfNotNull(
                person.roleTitle.takeIf { person.role != "student" || person.request == "starosta" },
                "вступил по коду группы".takeIf { person.method == "code" },
            )
            if (details.isNotEmpty()) Text(details.joinToString(" · "), style = TimoraText.caption, color = TimoraColors.inkSecondary)
            // Сверка со списком группы — для заявок студентов: «нет в списке» подсвечено, чтобы староста проверил ФИО.
            if (person.request == "student") person.inRoster?.let { inRoster ->
                Text(if (inRoster) "✓ есть в списке группы" else "нет в списке группы", style = TimoraText.caption,
                    color = if (inRoster) TimoraColors.inkTertiary else TimoraColors.warning)
            }
            if (person.duplicate) Text("Такое ФИО уже подтверждено у другого аккаунта", style = TimoraText.caption, color = TimoraColors.warning)
            Row(horizontalArrangement = Arrangement.spacedBy(8.dp), content = actions)
        }
    }

@Composable
private fun MemberCard(vm: TimoraViewModel, person: GroupPerson, isStarosta: Boolean) {
    var confirm by remember { mutableStateOf(false) }
    PersonCard(person) {
        if (person.isSelf) {
            Text("это вы", style = TimoraText.caption, color = TimoraColors.inkTertiary)
        } else {
            if (isStarosta && person.role != "starosta") {
                if (person.role == "deputy") SmallAction("Снять заместителя") { vm.setDeputy(person, false) }
                else SmallAction("Сделать заместителем") { vm.setDeputy(person, true) }
            }
            if (person.role != "starosta") SmallAction("Убрать", tint = TimoraColors.critical) { confirm = true }
        }
    }
    if (confirm) AlertDialog(onDismissRequest = { confirm = false }, title = { Text("Убрать ${person.fullName}?") },
        text = { Text("Галочка подтверждения снимется, отмечаться он больше не сможет. Вернуть — только новой заявкой.") },
        confirmButton = { TextButton(onClick = { confirm = false; vm.revoke(person) }) { Text("Убрать", color = TimoraColors.critical) } },
        dismissButton = { TextButton(onClick = { confirm = false }) { Text("Отмена") } })
}

// ── Настройки ──────────────────────────────────────────────────────────────

private fun androidx.compose.foundation.lazy.LazyListScope.settingsTab(vm: TimoraViewModel, state: TimoraUiState, overview: AttOverview) {
    item {
        Column(verticalArrangement = Arrangement.spacedBy(6.dp)) {
            TimoraSectionTitle("Как отмечаются студенты")
            Text("Для всех предметов; у отдельного предмета можно выбрать своё — в его журнале. Отметка открыта от 10 минут до начала пары до 20 минут после.",
                style = TimoraText.caption, color = TimoraColors.inkSecondary)
        }
    }
    items(CheckinMode.entries, key = { "mode:" + it.code }) { mode ->
        CabinetOption(overview.modes[mode.code]?.ifBlank { null } ?: mode.title, mode.hint, overview.mode == mode.code) {
            vm.saveCabinetSettings(JSONObject().put("mode", mode.code))
        }
    }
    if (overview.checkinMode.needsLocation || overview.points.isNotEmpty()) {
        item {
            Column(verticalArrangement = Arrangement.spacedBy(8.dp), modifier = Modifier.padding(top = 8.dp)) {
                TimoraSectionTitle("Радиус геолокации")
                Text("Считаем от ${if (overview.points.isEmpty()) "корпуса, где идёт пара (по номеру аудитории)" else "ближайшего из выбранных вами мест"}. " +
                    "У студентов сохраняется только расстояние, координаты — нет.", style = TimoraText.caption, color = TimoraColors.inkSecondary)
                Row(horizontalArrangement = Arrangement.spacedBy(8.dp)) {
                    overview.radii.ifEmpty { listOf(50, 75, 100) }.forEach { radius ->
                        TimoraChip("$radius м", overview.radius == radius, { vm.saveCabinetSettings(JSONObject().put("radius", radius)) })
                    }
                }
            }
        }
        item { PointsCard(vm, state, overview) }
    }
    item {
        Column(verticalArrangement = Arrangement.spacedBy(6.dp), modifier = Modifier.padding(top = 8.dp)) {
            TimoraSectionTitle("Вид таблицы")
            Text("Отметки не теряются: при смене вида меняются только значки.", style = TimoraText.caption, color = TimoraColors.inkSecondary)
        }
    }
    items(JournalScheme.entries, key = { "scheme:" + it.code }) { scheme ->
        CabinetOption(overview.schemes[scheme.code]?.ifBlank { null } ?: scheme.sample, "", overview.scheme == scheme.code, sample = scheme.sample) {
            vm.saveCabinetSettings(JSONObject().put("scheme", scheme.code))
        }
    }
    item { TimoraSectionTitle("Предметы в журнале", Modifier.padding(top = 8.dp)) }
    if (overview.subjects.isEmpty()) item {
        Text("В расписании группы пока нет пар.", style = TimoraText.caption, color = TimoraColors.inkSecondary)
    }
    items(overview.subjects, key = { "tracked:" + it.id }) { subject ->
        TimoraCard(Modifier.fillMaxWidth(), radius = TimoraRadius.medium, padding = PaddingValues(horizontal = 16.dp, vertical = 10.dp)) {
            Row(verticalAlignment = Alignment.CenterVertically) {
                Column(Modifier.weight(1f)) {
                    Text(Tr.subject(subject.discipline), style = TimoraText.calloutStrong)
                    if (subject.label.isNotBlank()) Text(subject.label, style = TimoraText.caption, color = TimoraColors.inkSecondary)
                }
                Switch(subject.tracked, { value -> vm.saveCabinetSettings(JSONObject().put("subjectId", subject.id).put("tracked", value)) },
                    colors = SwitchDefaults.colors(checkedTrackColor = TimoraColors.ink, checkedThumbColor = TimoraColors.onInk))
            }
        }
    }
}

@Composable
private fun CabinetOption(title: String, hint: String, selected: Boolean, sample: String? = null, onTap: () -> Unit) =
    TimoraCard(Modifier.fillMaxWidth(), radius = TimoraRadius.medium, stroke = !selected,
        fill = if (selected) TimoraColors.ink else TimoraColors.surface, onTap = onTap, padding = PaddingValues(horizontal = 16.dp, vertical = 12.dp)) {
        val tint = if (selected) TimoraColors.onInk else TimoraColors.ink
        Row(verticalAlignment = Alignment.CenterVertically) {
            Column(Modifier.weight(1f)) {
                Text(title, style = TimoraText.calloutStrong, color = tint)
                if (hint.isNotBlank()) Text(hint, style = TimoraText.caption, color = tint.copy(alpha = .7f))
            }
            if (sample != null && sample != title) Text(sample, style = TimoraText.captionStrong, color = tint.copy(alpha = .7f))
            if (selected) { Spacer(Modifier.width(8.dp)); Icon(Icons.Outlined.Check, null, Modifier.size(18.dp), tint = tint) }
        }
    }

/**
 * Места отметки, как в iOS: список выбранных мест с номерами и выбор на карте Timora — нажатием по карте
 * или «Где я сейчас», стоя в аудитории (до [AttOverview.maxPoints] мест).
 */
@Composable
private fun PointsCard(vm: TimoraViewModel, state: TimoraUiState, overview: AttOverview) {
    var editing by rememberSaveable { mutableStateOf(false) }
    TimoraCard(Modifier.fillMaxWidth(), radius = TimoraRadius.medium, padding = PaddingValues(16.dp)) {
        Column(verticalArrangement = Arrangement.spacedBy(8.dp)) {
            Text("Где можно отметиться", style = TimoraText.headline)
            Text("До ${overview.maxPoints} мест на карте для всех пар группы — например, ваш корпус и соседний. Проще всего — нажать «Где я сейчас», стоя в аудитории.",
                style = TimoraText.caption, color = TimoraColors.inkSecondary)
            if (overview.points.isEmpty()) Text("Сейчас — у корпуса, где идёт пара (по номеру аудитории).", style = TimoraText.callout,
                color = TimoraColors.inkSecondary)
            overview.points.forEachIndexed { index, point ->
                Row(verticalAlignment = Alignment.CenterVertically, horizontalArrangement = Arrangement.spacedBy(TimoraSpacing.m)) {
                    com.timora.nativeapp.ui.map.PointNumber(index + 1)
                    Column {
                        Text(point.title.ifBlank { "Точка ${index + 1}" }, style = TimoraText.calloutStrong)
                        Text("%.5f, %.5f".format(java.util.Locale.US, point.lat, point.lon), style = TimoraText.caption, color = TimoraColors.inkTertiary)
                    }
                }
            }
            TimoraSecondaryButton(if (overview.points.isEmpty()) "Выбрать места на карте" else "Изменить на карте", { editing = true },
                Modifier.padding(top = 4.dp), icon = Icons.Outlined.Map)
        }
    }
    if (editing) com.timora.nativeapp.ui.map.GeoPointsPicker(vm.api, overview.points, overview.maxPoints, overview.radius,
        saving = state.isBusy("cabinetAction"), onSave = { list -> vm.savePoints(list) { editing = false } }, onDismiss = { editing = false })
}

/** Выгрузка — в системное «Поделиться» (Telegram, почта, Файлы). Файл отдаётся через FileProvider. */
fun shareFile(context: Context, file: File) {
    val uri = FileProvider.getUriForFile(context, context.packageName + ".files", file)
    val intent = Intent(Intent.ACTION_SEND).setType("application/vnd.openxmlformats-officedocument.spreadsheetml.sheet")
        .putExtra(Intent.EXTRA_STREAM, uri).addFlags(Intent.FLAG_GRANT_READ_URI_PERMISSION)
    context.startActivity(Intent.createChooser(intent, file.nameWithoutExtension))
}
