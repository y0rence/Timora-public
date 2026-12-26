package com.timora.nativeapp.ui

import com.timora.nativeapp.ui.map.icon
import androidx.compose.animation.animateContentSize
import androidx.compose.foundation.layout.*
import androidx.compose.foundation.lazy.items
import androidx.compose.material.icons.Icons
import androidx.compose.material.icons.outlined.ExpandLess
import androidx.compose.material.icons.outlined.ExpandMore
import androidx.compose.material.icons.outlined.HelpOutline
import androidx.compose.material.icons.outlined.Map
import androidx.compose.runtime.*
import androidx.compose.runtime.saveable.rememberSaveable
import androidx.compose.ui.Alignment
import androidx.compose.ui.Modifier
import androidx.compose.ui.unit.dp
import com.timora.nativeapp.data.russian

/** Частый вопрос студента. Источника FAQ на сервере нет — как и в iOS, вопросы заведены в коде. */
data class FaqItem(val id: String, val question: String, val answer: String, val tags: List<String>) {
    val searchText get() = (listOf(question, answer) + tags).joinToString(" ").lowercase(russian)
}

object FaqContent {
    val items = listOf(
        FaqItem("schedule-changes", "Что делать, если расписание изменилось?",
            "Потяните экран расписания вниз — приложение перезапросит день. Последние загруженные дни доступны без интернета.",
            listOf("расписание", "замены", "офлайн")),
        FaqItem("reminders", "Как получать напоминания о парах?",
            "Профиль → Настройки → «Напоминать о парах» и выберите, за сколько минут. Напоминания ставятся на телефоне по расписанию на сегодня и завтра и приходят даже без интернета.",
            listOf("уведомления", "напоминания", "будильник")),
        FaqItem("group", "Как сменить группу?",
            "Профиль → Настройки → «Учебная группа». После смены расписание и сессия загрузятся для новой группы.",
            listOf("группа", "настройки")),
        FaqItem("grades", "Почему не видно оценок?",
            "Оценки приходят из ЭИОС. Подключите ЭИОС в профиле: логин и пароль — те же, что на сайте вуза. На телефоне они хранятся в защищённом хранилище Android Keystore.",
            listOf("оценки", "эиос", "успеваемость")),
        FaqItem("certificate", "Как заказать справку?",
            "Профиль → «Заказать справку». Выберите вид документа и количество — заявка уйдёт в ЭИОС от вашего имени. Статус заявки виден в том же разделе.",
            listOf("справка", "документы", "военкомат", "соцзащита")),
        FaqItem("retakes", "Где посмотреть пересдачи и экзамены?",
            "Вкладка «Учёба» → «Пересдачи и экзамены». Там дата, вид работы, аудитория и сколько дней осталось.",
            listOf("пересдачи", "сессия", "экзамены")),
        FaqItem("attendance", "Как отмечаться на парах?",
            "Профиль → «Посещаемость»: включите её и отправьте заявку старосте. С кодом группы от старосты подтверждение сразу. Отметка — в карточке текущей пары на главной: кнопкой, кодом с экрана старосты или по геолокации.",
            listOf("посещаемость", "отметка", "код", "староста")),
        FaqItem("starosta", "Я староста — где журнал?",
            "Профиль → «Посещаемость» → «Кабинет старосты». Там журнал по предметам, код для пары, список группы, заявки одногруппников и выгрузка в Excel.",
            listOf("староста", "журнал", "excel", "заявки")),
        FaqItem("widget", "Как добавить виджет с расписанием?",
            "Профиль → Настройки → «Виджет на экране «Домой»» — или зажмите пустое место на рабочем столе → «Виджеты» → Timora. Виджет показывает следующую пару и пары на сегодня.",
            listOf("виджет", "рабочий стол")),
        FaqItem("delete", "Как удалить аккаунт и данные?",
            "Профиль → Настройки → «Удалить аккаунт». Профиль, заметки, роль и отметки удаляются с сервера, а данные — с телефона.",
            listOf("удалить", "данные", "приватность")),
    )

    fun search(query: String): List<FaqItem> {
        val words = query.lowercase(russian).split(" ").filter(String::isNotBlank)
        return if (words.isEmpty()) items else items.filter { item -> words.all { it in item.searchText } }
    }
}

/** «FAQ и полезное», как в iOS: карта студента, места университета и частые вопросы — с общим поиском. */
@Composable
fun FaqScreen(api: com.timora.nativeapp.data.TimoraApi? = null, onBack: () -> Unit, onMap: () -> Unit = {}) {
    var query by rememberSaveable { mutableStateOf("") }
    var open by rememberSaveable { mutableStateOf("") }
    var detail by remember { mutableStateOf<com.timora.nativeapp.data.CampusPlace?>(null) }
    val found = remember(query) { FaqContent.search(query) }
    val places by produceState<List<com.timora.nativeapp.data.CampusPlace>>(emptyList(), api) {
        value = runCatching { api?.places()?.items }.getOrNull().orEmpty()
    }
    val shownPlaces = remember(query, places) {
        val q = query.lowercase(russian).trim()
        places.filter { q.isEmpty() || "${it.name} ${it.shortName} ${it.address} ${it.type.title}".lowercase(russian).contains(q) }
    }
    ScreenPage("FAQ и полезное", subtitle = "Корпуса, службы и ответы на частые вопросы", onBack = onBack) {
        item { TimoraSearchField(query, { query = it.take(60) }, "Поиск по разделу") }
        if (query.isBlank()) {
            item { TimoraSectionTitle("Карта студента", Modifier.padding(top = 8.dp)) }
            item {
                if (api != null) com.timora.nativeapp.ui.map.CampusMapScreen(api, preview = true, onExpand = onMap)
                else TimoraRow("Карта студента", subtitle = "Корпуса СибГУТИ, службы и маршруты по городу", icon = Icons.Outlined.Map,
                    showsChevron = true, onTap = onMap)
            }
        }
        if (shownPlaces.isNotEmpty()) {
            item { TimoraSectionTitle("Места университета", Modifier.padding(top = 8.dp), trailing = "${shownPlaces.size}") }
            items(shownPlaces, key = { "p" + it.id }) { place ->
                TimoraRow(place.name, subtitle = listOf(place.type.title, place.address).filter(String::isNotBlank).joinToString(" · "),
                    icon = place.type.icon,
                    trailingText = if (place.isDemo) "демо" else null, trailingTint = TimoraColors.warning,
                    showsChevron = true, onTap = { detail = place })
            }
        }
        item { TimoraSectionTitle("Частые вопросы", Modifier.padding(top = 8.dp)) }
        if (found.isEmpty()) item {
            TimoraEmptyState("Ничего не нашли", message = "Попробуйте другое слово или напишите в поддержку — ответим лично.",
                icon = Icons.Outlined.HelpOutline)
        }
        items(found, key = { it.id }) { item ->
            val expanded = open == item.id
            TimoraCard(Modifier.fillMaxWidth().animateContentSize(), radius = TimoraRadius.medium,
                onTap = { open = if (expanded) "" else item.id }, padding = PaddingValues(16.dp)) {
                Column(verticalArrangement = Arrangement.spacedBy(8.dp)) {
                    Row(verticalAlignment = Alignment.CenterVertically) {
                        Text(item.question, Modifier.weight(1f), style = TimoraText.headline)
                        Icon(if (expanded) Icons.Outlined.ExpandLess else Icons.Outlined.ExpandMore,
                            if (expanded) "Свернуть ответ" else "Показать ответ", tint = TimoraColors.inkTertiary)
                    }
                    if (expanded) Text(item.answer, style = TimoraText.callout, color = TimoraColors.inkSecondary)
                }
            }
        }
    }
    detail?.let { place ->
        com.timora.nativeapp.ui.map.PlaceDetailSheet(place, onDismiss = { detail = null }, onShowMap = { detail = null; onMap() })
    }
}
