package com.timora.nativeapp.ui

import androidx.compose.foundation.layout.*
import androidx.compose.material.icons.Icons
import androidx.compose.material.icons.outlined.*
import androidx.compose.runtime.*
import androidx.compose.ui.Modifier
import androidx.compose.ui.unit.dp
import com.timora.nativeapp.data.TeacherMode
import com.timora.nativeapp.data.TeacherName
import com.timora.nativeapp.state.TimoraUiState
import com.timora.nativeapp.state.TimoraViewModel

/**
 * «Расписание преподавателя» (Настройки → Расписание) — как TeacherScheduleSettingsView в iOS: выбрать себя из
 * преподавателей вуза по ФИО (можно сокращённо) и, если ещё учитесь, свою группу — её пары будут в красной рамке.
 */
@Composable
fun TeacherModeScreen(vm: TimoraViewModel, state: TimoraUiState, onBack: () -> Unit) {
    val current = state.teacherMode
    var enabled by remember { mutableStateOf(current.enabled) }
    var name by remember { mutableStateOf(current.name) }
    var query by remember { mutableStateOf(current.name) }
    var group by remember { mutableStateOf(current.studentGroup.ifBlank { state.group }) }
    LaunchedEffect(Unit) { if (state.teachers.isEmpty()) vm.loadTeachers() }
    val matches = remember(query, state.teachers, name) {
        if (query == name && name.isNotBlank()) emptyList() else TeacherName.search(query, state.teachers, limit = 8)
    }
    ScreenPage("Расписание преподавателя", onBack = onBack) {
        item {
            ToggleRow("Я преподаватель", "Главная, расписание, неделя, виджет и напоминания — по вашим парам", enabled,
                Icons.Outlined.School) { enabled = it }
        }
        if (enabled) {
            item {
                TimoraTextField(query, { query = it.take(80); if (it != name) name = "" }, "Иванов Иван Иванович или Иванов И. И.",
                    label = "Ваше ФИО", icon = Icons.Outlined.Search)
            }
            if (state.isBusy("teachers") && state.teachers.isEmpty()) item { TimoraSkeletonList(count = 2) }
            matches.forEach { teacher ->
                item(key = "t-${teacher.name}") {
                    TimoraRow(teacher.name, subtitle = teacher.subjects.take(2).joinToString(", "), icon = Icons.Outlined.Person,
                        onTap = { name = teacher.name; query = teacher.name })
                }
            }
            if (query.length >= 2 && matches.isEmpty() && name.isBlank() && state.teachers.isNotEmpty()) item {
                Text("В расписании вуза такого преподавателя нет. Проверьте фамилию — достаточно фамилии и инициалов.",
                    style = TimoraText.caption, color = TimoraColors.inkSecondary)
            }
            if (name.isNotBlank()) item {
                TimoraRow(name, subtitle = "Выбрано — пары берутся из расписания вуза", icon = Icons.Outlined.CheckCircle)
            }
            item {
                TimoraTextField(group, { group = it.take(40) }, "Например: ИП-514", label = "Своя группа, если учитесь (необязательно)",
                    icon = Icons.Outlined.Groups)
            }
            item {
                Text("Пары вашей группы, где вы студент, обведены красным. Пары группы, которые ведёте вы сами, не повторяются. " +
                    "Оценки, сессия, посещаемость и заметки старосты по-прежнему идут по учебной группе из настроек «Учёба».",
                    style = TimoraText.caption, color = TimoraColors.inkSecondary)
            }
        }
        item {
            Spacer(Modifier.height(8.dp))
            TimoraPrimaryButton("Сохранить", {
                vm.updateTeacherMode(TeacherMode(enabled, if (enabled) name else current.name, group.trim()))
                onBack()
            }, isDisabled = enabled && name.isBlank())
        }
    }
}
