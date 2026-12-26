package com.timora.nativeapp.ui

import androidx.compose.foundation.layout.*
import androidx.compose.runtime.*
import androidx.compose.ui.Modifier
import androidx.compose.ui.unit.dp
import com.timora.nativeapp.data.AcademicInstitution
import com.timora.nativeapp.state.TimoraUiState
import com.timora.nativeapp.state.TimoraViewModel
import com.timora.nativeapp.state.sameGroupName

/**
 * Староста вне СибГУТИ. Посещаемости там нет, но расписание меняется и у них, а сайт вуза обновляется позже.
 * Староста подаёт заявку, команда Timora подтверждает — после этого в «Расписании» появляется ✏️ (пары группы).
 * В СибГУТИ роль подаётся в разделе «Посещаемость», поэтому здесь карточка не показывается.
 */
@Composable
fun StarostaApplyCard(vm: TimoraViewModel, state: TimoraUiState) {
    if (state.institution == AcademicInstitution.SIBSUTIS || state.group.isBlank()) return
    val roles = state.roles
    val mine = roles != null && roles.institution == state.institution && sameGroupName(roles.group, state.group)
    var open by remember { mutableStateOf(false) }
    var student by remember { mutableStateOf(false) }
    var code by remember { mutableStateOf("") }
    var last by remember(roles?.lastName) { mutableStateOf(roles?.lastName.orEmpty().ifBlank { state.account?.lastName.orEmpty() }) }
    var first by remember(roles?.firstName) { mutableStateOf(roles?.firstName.orEmpty().ifBlank { state.account?.firstName.orEmpty() }) }
    var middle by remember(roles?.middleName) { mutableStateOf(roles?.middleName.orEmpty()) }
    TimoraCard(Modifier.fillMaxWidth(), radius = TimoraRadius.medium, padding = PaddingValues(16.dp)) {
        Column(verticalArrangement = Arrangement.spacedBy(10.dp)) {
            when {
                mine && roles!!.isLeader -> {
                    Text("Вы староста группы ${roles.group.ifBlank { state.group }}", style = TimoraText.calloutStrong)
                    Text("Нажмите ✏️ в «Расписании», чтобы добавить пару, которой ещё нет на сайте вуза",
                        style = TimoraText.caption, color = TimoraColors.inkSecondary)
                }
                mine && roles!!.request == "starosta" -> {
                    Text("Заявка старосты отправлена", style = TimoraText.calloutStrong)
                    Text("Команда Timora проверит её и подтвердит. Когда это случится, в «Расписании» появится ✏️.",
                        style = TimoraText.caption, color = TimoraColors.inkSecondary)
                }
                mine && roles!!.request == "student" -> Text("Заявка отправлена старосте.")
                mine && roles!!.verified -> Text("Участие в группе подтверждено")
                !open -> {
                    Text("Вы староста группы ${state.group}?", style = TimoraText.calloutStrong)
                    Text("Расписание меняется, а сайт вуза обновляется позже. Добавляйте пары сами — их увидит вся группа, с подписью «добавил староста».",
                        style = TimoraText.caption, color = TimoraColors.inkSecondary)
                    TimoraSecondaryButton("Я староста", { student = false; open = true })
                    TimoraSecondaryButton("Подтвердить участие в группе", { student = true; open = true })
                }
                else -> {
                    Text(if (student) "Участие в группе ${state.group}" else "Заявка старосты · ${state.group}", style = TimoraText.calloutStrong)
                    TimoraTextField(last, { last = it.take(60) }, "Иванов", label = "Фамилия")
                    TimoraTextField(first, { first = it.take(60) }, "Иван", label = "Имя")
                    TimoraTextField(middle, { middle = it.take(60) }, "Иванович", label = "Отчество")
                    if (student) TimoraTextField(code, { code = it.filter(Char::isDigit).take(6) }, "Код от старосты", label = "Код группы (необязательно)")
                    Text(if (student) "Староста увидит ваше ФИО и группу, чтобы подтвердить участие."
                        else "Команда Timora увидит ваше ФИО и группу, чтобы проверить заявку старосты.",
                        style = TimoraText.caption, color = TimoraColors.inkTertiary)
                    TimoraPrimaryButton("Отправить заявку", { vm.applyStarostaElsewhere(last, first, middle, if (student) "student" else "starosta", code) { open = false } },
                        isLoading = state.isBusy("rolesApply"), isDisabled = last.isBlank() || first.isBlank())
                    TimoraSecondaryButton("Отмена", { open = false })
                }
            }
        }
    }
}
