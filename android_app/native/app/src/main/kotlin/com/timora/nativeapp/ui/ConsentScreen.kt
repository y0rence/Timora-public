package com.timora.nativeapp.ui

import androidx.compose.foundation.layout.*
import androidx.compose.foundation.lazy.LazyColumn
import androidx.compose.foundation.shape.RoundedCornerShape
import androidx.compose.material3.Checkbox
import androidx.compose.material3.CheckboxDefaults
import androidx.compose.material3.TextButton
import androidx.compose.runtime.*
import androidx.compose.runtime.saveable.rememberSaveable
import androidx.compose.ui.Alignment
import androidx.compose.ui.Modifier
import androidx.compose.ui.platform.LocalContext
import androidx.compose.ui.semantics.Role
import androidx.compose.ui.text.style.TextAlign
import androidx.compose.ui.unit.dp
import androidx.compose.foundation.clickable
import androidx.compose.foundation.selection.toggleable
import com.timora.nativeapp.state.TimoraUiState
import com.timora.nativeapp.state.TimoraViewModel

/**
 * Первое подтверждение документов после входа. Показывается один раз на АККАУНТ: сервер хранит принятые документы,
 * поэтому вышедший из всех привязанных аккаунтов и вошедший снова в знакомый аккаунт этот экран не видит.
 */
@Composable
fun ConsentScreen(vm: TimoraViewModel, state: TimoraUiState) {
    val context = LocalContext.current
    var terms by rememberSaveable { mutableStateOf(false) }
    var privacy by rememberSaveable { mutableStateOf(false) }
    var personal by rememberSaveable { mutableStateOf(false) }
    val all = terms && privacy && personal
    val busy = state.isBusy("consent")
    LazyColumn(Modifier.fillMaxSize(), contentPadding = PaddingValues(horizontal = TimoraSpacing.screen, vertical = 24.dp),
        verticalArrangement = Arrangement.spacedBy(14.dp)) {
        item { TimoraBrandMark(size = 52.dp) }
        item {
            TimoraScreenTitle("Прежде чем начать", subtitle = "Чтобы пользоваться аккаунтом Timora, примите документы. " +
                "Это нужно один раз: на других устройствах и при повторном входе в этот аккаунт спрашивать не будем.")
        }
        item { ConsentRow(terms, { terms = it }, "Принимаю правила пользования сервисом", "Что даёт Timora и как им пользоваться",
            "Читать правила") { openExternal(context, PrivacyLinks.TERMS, vm::showError) } }
        item { ConsentRow(privacy, { privacy = it }, "Ознакомлен с политикой конфиденциальности",
            "Какие данные обрабатываются, зачем, как хранятся и защищены", "Читать политику") { openExternal(context, PrivacyLinks.POLICY, vm::showError) } }
        item { ConsentRow(personal, { personal = it }, "Даю согласие на обработку персональных данных",
            "ФИО, почта, логин ЭИОС, данные входа через выбранный сервис, группа и устройство — для расписания, оценок, справок и " +
                "посещаемости. Основной сервер находится в Нидерландах (подробнее в политике).", "Условия обработки") {
            openExternal(context, PrivacyLinks.POLICY, vm::showError) } }
        item {
            TextButton(onClick = { terms = true; privacy = true; personal = true }, enabled = !all && !busy) {
                Text("Отметить всё", style = TimoraText.captionStrong)
            }
        }
        item { TimoraPrimaryButton("Принять и продолжить", vm::acceptConsent, isDisabled = !all, isLoading = busy) }
        item {
            TextButton(onClick = vm::declineConsent, enabled = !busy, modifier = Modifier.fillMaxWidth()) {
                Text("Не принимаю — выйти из аккаунта", color = TimoraColors.inkSecondary)
            }
        }
        item {
            Text("Согласие можно отозвать в любой момент: Профиль → Настройки → Удалить аккаунт. " +
                "Расписание, окна и карта доступны и без аккаунта.", Modifier.fillMaxWidth(), style = TimoraText.caption,
                color = TimoraColors.inkTertiary, textAlign = TextAlign.Center)
        }
    }
}

@Composable
private fun ConsentRow(checked: Boolean, onChange: (Boolean) -> Unit, title: String, text: String, linkTitle: String, onLink: () -> Unit) =
    TimoraCard(Modifier.fillMaxWidth(), radius = TimoraRadius.large, padding = PaddingValues(14.dp)) {
        Row(verticalAlignment = Alignment.Top) {
            Checkbox(checked, null, Modifier.padding(end = 10.dp).toggleable(checked, role = Role.Checkbox, onValueChange = onChange),
                colors = CheckboxDefaults.colors(checkedColor = TimoraColors.ink, checkmarkColor = TimoraColors.onInk))
            Column(Modifier.weight(1f).clickable(role = Role.Checkbox) { onChange(!checked) }, verticalArrangement = Arrangement.spacedBy(4.dp)) {
                Text(title, style = TimoraText.headline)
                Text(text, style = TimoraText.caption, color = TimoraColors.inkSecondary)
                Text(linkTitle, Modifier.clickable(onClick = onLink).padding(top = 2.dp), style = TimoraText.captionStrong, color = TimoraColors.ink)
            }
        }
    }
