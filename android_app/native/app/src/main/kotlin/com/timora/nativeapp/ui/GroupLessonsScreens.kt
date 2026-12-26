package com.timora.nativeapp.ui

import androidx.compose.foundation.layout.*
import androidx.compose.foundation.rememberScrollState
import androidx.compose.foundation.verticalScroll
import androidx.compose.material.icons.Icons
import androidx.compose.material.icons.outlined.Add
import androidx.compose.material.icons.outlined.CalendarToday
import androidx.compose.material.icons.outlined.ChevronRight
import androidx.compose.material.icons.outlined.Schedule
import androidx.compose.material3.*
import androidx.compose.runtime.*
import androidx.compose.ui.Alignment
import androidx.compose.ui.Modifier
import androidx.compose.ui.unit.dp
import com.timora.nativeapp.data.*
import com.timora.nativeapp.i18n.Tr
import com.timora.nativeapp.state.TimoraUiState
import com.timora.nativeapp.state.TimoraViewModel
import java.time.Instant
import java.time.LocalDate
import java.time.LocalTime
import java.time.ZoneOffset

/** «Когда бывает» — строка для списка: «вт, 13 октября» или «Каждую неделю · вт · до 1 декабря». */
fun groupLessonWhen(entry: GroupLessonEntry): String {
    val first = runCatching { LocalDate.parse(entry.date) }.getOrNull()
    if (!entry.recurring) return first?.ru("EE, d MMMM").orEmpty()
    val weekday = (runCatching { LocalDate.parse(entry.next) }.getOrNull() ?: first)?.ru("EE").orEmpty()
    val until = runCatching { LocalDate.parse(entry.until) }.getOrNull()?.let { " · до ${it.ru("d MMMM")}" }.orEmpty()
    return "${repeatTitle(entry.repeat)} · $weekday$until"
}

fun repeatTitle(repeat: String) = when (repeat) { "weekly" -> "Каждую неделю"; "biweekly" -> "Раз в 2 недели"; else -> "Один раз" }

/**
 * Редактор «пар старосты». Расписание вуза меняется, а сайт обновляется позже: староста или заместитель добавляет пару,
 * и она появляется у всей группы с подписью «добавил староста». [focusId] — открыть сразу эту пару (из карточки),
 * [focusDay] — день, который смотрит человек: «Убрать только этот день» относится к нему.
 */
@OptIn(ExperimentalMaterial3Api::class)
@Composable
fun GroupLessonsSheet(vm: TimoraViewModel, state: TimoraUiState, focusId: Int, focusDay: LocalDate, onDismiss: () -> Unit) {
    var draft by remember { mutableStateOf<GroupLessonDraft?>(null) }
    var askRemove by remember { mutableStateOf(false) }
    var opened by remember { mutableStateOf(false) }
    val items = state.groupLessons
    LaunchedEffect(Unit) { vm.loadGroupLessons() }
    // Открыли из карточки пары — сразу её форма, как только список загрузится.
    LaunchedEffect(items) {
        if (!opened && focusId > 0 && items != null) { opened = true; items.firstOrNull { it.id == focusId }?.let { draft = GroupLessonDraft.of(it) } }
    }
    val busy = state.isBusy("groupLessonSave")
    ModalBottomSheet(onDismissRequest = onDismiss, containerColor = TimoraColors.elevatedBackground, sheetState = rememberModalBottomSheetState(skipPartiallyExpanded = true)) {
        Column(Modifier.verticalScroll(rememberScrollState()).padding(horizontal = TimoraSpacing.screen).padding(bottom = 24.dp),
            verticalArrangement = Arrangement.spacedBy(12.dp)) {
            val form = draft
            Text(if (form == null) "Пары, добавленные старостой" else if (form.id == 0) "Новая пара" else "Изменить пару", style = TimoraText.cardTitle)
            Text(if (form == null) "Расписание вуза обновляется позже — добавьте пару сами, её увидит вся группа."
                else "Пару увидит вся группа — в приложении, мини-аппе и боте, с подписью «добавил староста».",
                style = TimoraText.caption, color = TimoraColors.inkSecondary)
            if (form == null) {
                when {
                    items == null -> TimoraSkeletonList(count = 2)
                    items.isEmpty() -> Text("Пока ничего не добавлено.", style = TimoraText.callout, color = TimoraColors.inkSecondary)
                    else -> items.forEach { entry ->
                        TimoraCard(Modifier.fillMaxWidth(), radius = TimoraRadius.medium, padding = PaddingValues(14.dp),
                            onTap = { draft = GroupLessonDraft.of(entry) }) {
                            Row(verticalAlignment = Alignment.CenterVertically) {
                                Column(Modifier.weight(1f)) {
                                    Text(Tr.subject(entry.name), style = TimoraText.calloutStrong)
                                    Text("${entry.start}–${entry.end}" + entry.room.takeIf(String::isNotBlank)?.let { " · ауд. $it" }.orEmpty(),
                                        style = TimoraText.caption, color = TimoraColors.inkSecondary)
                                    Text(groupLessonWhen(entry), style = TimoraText.caption, color = TimoraColors.inkTertiary)
                                }
                                Icon(Icons.Outlined.ChevronRight, null, tint = TimoraColors.inkTertiary)
                            }
                        }
                    }
                }
                TimoraPrimaryButton("Добавить пару", { draft = GroupLessonDraft(date = state.date.toString()) }, icon = Icons.Outlined.Add)
                TimoraSecondaryButton("Закрыть", onDismiss)
            } else {
                GroupLessonForm(form, { draft = it })
                TimoraPrimaryButton("Сохранить", { vm.saveGroupLesson(form) { draft = null } }, isLoading = busy,
                    isDisabled = form.name.isBlank() || form.start.isBlank() || form.end.isBlank() || form.date.isBlank())
                if (form.id > 0) TimoraSecondaryButton("Убрать пару", {
                    if (form.repeat != "once") askRemove = true else vm.deleteGroupLesson(form.id) { draft = null }
                }, tint = TimoraColors.critical)
                TimoraSecondaryButton("Назад", { draft = null })
            }
        }
    }
    val removing = draft
    if (askRemove && removing != null) {
        val day = focusDay.takeIf { focusId > 0 } ?: items?.firstOrNull { it.id == removing.id }?.next?.let { runCatching { LocalDate.parse(it) }.getOrNull() } ?: focusDay
        AlertDialog(onDismissRequest = { askRemove = false },
            title = { Text("Убрать «${Tr.subject(removing.name)}» только ${day.ru("d MMMM")} или совсем?") },
            confirmButton = { TextButton(onClick = { askRemove = false; vm.deleteGroupLesson(removing.id, day.toString()) { draft = null } }) { Text("Только этот день") } },
            dismissButton = {
                Row {
                    TextButton(onClick = { askRemove = false }) { Text("Отмена") }
                    TextButton(onClick = { askRemove = false; vm.deleteGroupLesson(removing.id) { draft = null } }) { Text("Убрать совсем", color = TimoraColors.critical) }
                }
            })
    }
}

@OptIn(ExperimentalMaterial3Api::class, ExperimentalLayoutApi::class)
@Composable
private fun GroupLessonForm(draft: GroupLessonDraft, onChange: (GroupLessonDraft) -> Unit) {
    var picking by remember { mutableStateOf("") }
    TimoraTextField(draft.name, { onChange(draft.copy(name = it.take(120))) }, "Например: Базы данных", label = "Название")
    TimoraTextField(draft.type, { onChange(draft.copy(type = it.take(40))) }, "Лекция, практика…", label = "Тип")
    FlowRow(horizontalArrangement = Arrangement.spacedBy(8.dp), verticalArrangement = Arrangement.spacedBy(8.dp)) {
        listOf("Лекция", "Практика", "Лабораторная работа").forEach { type -> TimoraChip(type, draft.type == type, { onChange(draft.copy(type = type)) }) }
    }
    TimoraTextField(draft.teacher, { onChange(draft.copy(teacher = it.take(120))) }, "Иванов И. И.", label = "Преподаватель")
    TimoraTextField(draft.room, { onChange(draft.copy(room = it.take(40))) }, "а.422", label = "Аудитория")
    Row(horizontalArrangement = Arrangement.spacedBy(10.dp)) {
        PickerField("Начало", draft.start, Icons.Outlined.Schedule, Modifier.weight(1f)) { picking = "start" }
        PickerField("Конец", draft.end, Icons.Outlined.Schedule, Modifier.weight(1f)) { picking = "end" }
    }
    PickerField("Дата", draft.date.takeIf(String::isNotBlank)?.let { runCatching { LocalDate.parse(it).ru("EE, d MMMM yyyy") }.getOrNull() }.orEmpty(),
        Icons.Outlined.CalendarToday) { picking = "date" }
    TimoraOverline("Как часто")
    FlowRow(horizontalArrangement = Arrangement.spacedBy(8.dp), verticalArrangement = Arrangement.spacedBy(8.dp)) {
        listOf("once", "weekly", "biweekly").forEach { code -> TimoraChip(repeatTitle(code), draft.repeat == code, { onChange(draft.copy(repeat = code)) }) }
    }
    val weekday = runCatching { LocalDate.parse(draft.date).ru("EEEE") }.getOrNull()
    if (draft.repeat != "once" && weekday != null) Text(
        if (draft.repeat == "weekly") "Каждую неделю, $weekday" else "Раз в две недели, $weekday", style = TimoraText.caption, color = TimoraColors.inkSecondary)
    if (draft.repeat != "once") {
        PickerField("Повторять до", draft.until.takeIf(String::isNotBlank)?.let { runCatching { LocalDate.parse(it).ru("d MMMM yyyy") }.getOrNull() }.orEmpty(),
            Icons.Outlined.CalendarToday) { picking = "until" }
        Text("Не обязательно — без даты пара повторяется, пока вы её не уберёте.", style = TimoraText.caption, color = TimoraColors.inkTertiary)
    }
    when (picking) {
        "start", "end" -> {
            val current = (if (picking == "start") draft.start else draft.end).let { runCatching { LocalTime.parse(it) }.getOrNull() } ?: LocalTime.of(9, 50)
            val state = rememberTimePickerState(current.hour, current.minute, is24Hour = true)
            AlertDialog(onDismissRequest = { picking = "" }, text = { TimePicker(state) },
                confirmButton = { TextButton(onClick = {
                    val time = "%02d:%02d".format(state.hour, state.minute)
                    onChange(if (picking == "start") draft.copy(start = time) else draft.copy(end = time)); picking = ""
                }) { Text("Сохранить") } },
                dismissButton = { TextButton(onClick = { picking = "" }) { Text("Отмена") } })
        }
        "date", "until" -> {
            val initial = (if (picking == "date") draft.date else draft.until).let { runCatching { LocalDate.parse(it) }.getOrNull() } ?: LocalDate.now()
            val state = rememberDatePickerState(initialSelectedDateMillis = initial.atStartOfDay().toInstant(ZoneOffset.UTC).toEpochMilli())
            DatePickerDialog(onDismissRequest = { picking = "" },
                confirmButton = { TextButton(onClick = {
                    val picked = state.selectedDateMillis?.let { Instant.ofEpochMilli(it).atZone(ZoneOffset.UTC).toLocalDate().toString() }
                    if (picked != null) onChange(if (picking == "date") draft.copy(date = picked) else draft.copy(until = picked)); picking = ""
                }) { Text("Сохранить") } },
                dismissButton = { TextButton(onClick = { picking = "" }) { Text("Отмена") } }) { DatePicker(state) }
        }
    }
}

@Composable
private fun PickerField(label: String, value: String, icon: androidx.compose.ui.graphics.vector.ImageVector, modifier: Modifier = Modifier, onTap: () -> Unit) =
    Column(modifier) {
        TimoraOverline(label)
        Spacer(Modifier.height(4.dp))
        TimoraCard(Modifier.fillMaxWidth(), radius = TimoraRadius.control, onTap = onTap, padding = PaddingValues(horizontal = 14.dp, vertical = 14.dp)) {
            Row(verticalAlignment = Alignment.CenterVertically) {
                Icon(icon, null, Modifier.size(16.dp), tint = TimoraColors.inkSecondary)
                Spacer(Modifier.width(8.dp))
                Text(value.ifBlank { "—" }, style = TimoraText.callout, color = if (value.isBlank()) TimoraColors.inkTertiary else TimoraColors.ink)
            }
        }
    }
