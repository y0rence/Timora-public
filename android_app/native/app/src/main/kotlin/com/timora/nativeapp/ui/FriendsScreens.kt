package com.timora.nativeapp.ui

import android.content.Intent
import androidx.compose.foundation.Image
import androidx.compose.foundation.background
import androidx.compose.foundation.horizontalScroll
import androidx.compose.foundation.layout.*
import androidx.compose.foundation.rememberScrollState
import androidx.compose.foundation.shape.CircleShape
import androidx.compose.foundation.text.KeyboardOptions
import androidx.compose.material.icons.Icons
import androidx.compose.material.icons.filled.Star
import androidx.compose.material.icons.outlined.*
import androidx.compose.material3.AlertDialog
import androidx.compose.material3.TextButton
import androidx.compose.runtime.*
import androidx.compose.ui.Alignment
import androidx.compose.ui.Modifier
import androidx.compose.ui.draw.clip
import androidx.compose.ui.layout.ContentScale
import androidx.compose.ui.platform.LocalContext
import androidx.compose.ui.text.font.FontWeight
import androidx.compose.ui.text.input.KeyboardType
import androidx.compose.ui.unit.Dp
import androidx.compose.ui.unit.dp
import androidx.compose.ui.unit.sp
import com.timora.nativeapp.data.*
import com.timora.nativeapp.state.TimoraUiState
import com.timora.nativeapp.state.TimoraViewModel
import kotlinx.coroutines.launch
import java.time.LocalDate

/**
 * Друзья (28.10.2026) — как в iOS (Features/Friends): ваш ID, входящие запросы, друзья с текущей парой (звёздочка —
 * на главную), свои неотвеченные запросы; добавление по ID или вручную; расписание друга по дням.
 */
private fun institutionTitle(state: TimoraUiState, id: String) =
    state.institutions.firstOrNull { it.id == id }?.let { it.short.ifBlank { it.name } } ?: id

@Composable
fun FriendAvatar(store: FriendsStore, friend: Friend, size: Dp) {
    val image = store.avatar(friend)
    Box(Modifier.size(size).clip(CircleShape).background(if (friend.isManual) TimoraColors.inkTertiary else TimoraColors.ink),
        contentAlignment = Alignment.Center) {
        if (image != null) Image(image, null, Modifier.fillMaxSize(), contentScale = ContentScale.Crop)
        else Text(friend.initials, color = TimoraColors.onInk, fontSize = (size.value * 0.38f).sp, fontWeight = FontWeight.Bold)
    }
}

/** Друг: фото или инициалы, имя, вуз и группа, что делает сейчас; звёздочка — показывать на главной. */
@Composable
private fun FriendRow(store: FriendsStore, state: TimoraUiState, friend: Friend, onTap: () -> Unit, onRemove: () -> Unit) =
    TimoraCard(Modifier.fillMaxWidth(), radius = TimoraRadius.medium, onTap = onTap,
        padding = PaddingValues(horizontal = 14.dp, vertical = 12.dp)) {
        val status = store.status(friend)
        Row(verticalAlignment = Alignment.CenterVertically) {
            FriendAvatar(store, friend, 44.dp)
            Spacer(Modifier.width(12.dp))
            Column(Modifier.weight(1f)) {
                Text(friend.name.ifBlank { "Без имени" }, style = TimoraText.headline, maxLines = 1)
                Text(listOf(friend.group, institutionTitle(state, friend.institution)).filter(String::isNotBlank).joinToString(" · "),
                    style = TimoraText.caption, color = TimoraColors.inkTertiary, maxLines = 1)
                Text(status.text, style = TimoraText.caption, color = if (status.isBusy) TimoraColors.positive else TimoraColors.inkSecondary,
                    maxLines = 2)
            }
            val favorite = store.isFavorite(friend)
            TimoraIconButton(if (favorite) Icons.Filled.Star else Icons.Outlined.StarBorder,
                if (favorite) "Убрать с главной" else "Показывать на главной", { store.toggleFavorite(friend) })
            TimoraIconButton(Icons.Outlined.PersonRemove, "Удалить из друзей", onRemove)
        }
    }

/** Карточка на главной вместо «Ближайшего дедлайна»: избранные друзья — кто на паре, кто отдыхает. */
@Composable
fun FriendsHomeCard(store: FriendsStore, onOpen: () -> Unit) {
    val favorites = store.favoriteFriends.take(3)
    LaunchedEffect(favorites.map(Friend::id)) { store.refresh(); store.loadToday(store.favoriteFriends) }
    TimoraCard(Modifier.fillMaxWidth(), shadow = true, onTap = onOpen, padding = PaddingValues(16.dp)) { Column {
        Row(verticalAlignment = Alignment.CenterVertically) {
            Text("ДРУЗЬЯ", style = TimoraText.overline, modifier = Modifier.weight(1f))
            if (store.incoming.isNotEmpty()) TimoraBadge("ЗАПРОСЫ: ${store.incoming.size}", style = TimoraBadgeStyle.Ink)
            Icon(Icons.Outlined.ChevronRight, null, Modifier.size(18.dp), tint = TimoraColors.inkTertiary)
        }
        Spacer(Modifier.height(8.dp))
        if (favorites.isEmpty()) {
            Text(if (store.all.isEmpty()) "Добавьте друзей" else "Отметьте друзей звёздочкой", style = TimoraText.headline)
            Text(if (store.all.isEmpty()) "По ID из профиля Timora или вручную — здесь будет видно, кто из них сейчас на паре"
                 else "Избранные появятся здесь: кто на паре, а кто сегодня отдыхает",
                style = TimoraText.caption, color = TimoraColors.inkSecondary)
        } else favorites.forEach { friend ->
            val status = store.status(friend)
            Row(Modifier.padding(vertical = 5.dp), verticalAlignment = Alignment.CenterVertically) {
                FriendAvatar(store, friend, 34.dp)
                Spacer(Modifier.width(10.dp))
                Column(Modifier.weight(1f)) {
                    Text(friend.name.ifBlank { "Без имени" }, style = TimoraText.calloutStrong, maxLines = 1)
                    Text(status.text, style = TimoraText.caption, maxLines = 1,
                        color = if (status.isBusy) TimoraColors.positive else TimoraColors.inkSecondary)
                }
            }
        }
    } }
}

@Composable
fun FriendsScreen(vm: TimoraViewModel, state: TimoraUiState, onBack: () -> Unit, navigate: (String) -> Unit) {
    val store = vm.friends
    val scope = rememberCoroutineScope()
    val context = LocalContext.current
    var removing by remember { mutableStateOf<Friend?>(null) }
    LaunchedEffect(Unit) { store.refresh(); store.loadToday(store.all) }
    ScreenPage("Друзья", onBack = onBack, refreshing = store.isRefreshing,
        onRefresh = { scope.launch { store.refresh(); store.loadToday(store.all, force = true) } },
        actions = { TimoraIconButton(Icons.Outlined.PersonAdd, "Добавить друга", { navigate("friendAdd") }) }) {
        store.myNumber?.let { number ->
            item {
                TimoraCard(Modifier.fillMaxWidth(), radius = TimoraRadius.medium, padding = PaddingValues(start = 16.dp, top = 8.dp, bottom = 8.dp, end = 4.dp)) {
                    Row(verticalAlignment = Alignment.CenterVertically) {
                        Column(Modifier.weight(1f)) {
                            Text("Ваш ID: $number", style = TimoraText.headline)
                            Text("Сообщите его другу — он добавит вас, а вы подтвердите запрос здесь",
                                style = TimoraText.caption, color = TimoraColors.inkSecondary)
                        }
                        TimoraIconButton(Icons.Outlined.Share, "Поделиться ID", {
                            val send = Intent(Intent.ACTION_SEND).setType("text/plain")
                                .putExtra(Intent.EXTRA_TEXT, "Добавь меня в друзья в Timora: мой ID $number")
                            context.startActivity(Intent.createChooser(send, "Поделиться ID"))
                        })
                    }
                }
            }
        }
        if (store.incoming.isNotEmpty()) {
            item { TimoraSectionTitle("Хотят добавить вас") }
            store.incoming.forEach { request ->
                item(key = "in-${request.number}") {
                    TimoraCard(Modifier.fillMaxWidth(), radius = TimoraRadius.medium, padding = PaddingValues(16.dp)) { Column {
                        Text(request.name.ifBlank { "ID ${request.number}" }, style = TimoraText.headline)
                        Text("ID ${request.number}", style = TimoraText.caption, color = TimoraColors.inkTertiary)
                        Spacer(Modifier.height(10.dp))
                        Row(horizontalArrangement = Arrangement.spacedBy(8.dp)) {
                            TimoraChip("Принять", true, { scope.launch { store.answer(request, true) } })
                            TimoraChip("Отклонить", false, { scope.launch { store.answer(request, false) } })
                        }
                    } }
                }
            }
        }
        item { TimoraSectionTitle(if (store.all.isEmpty()) "Друзья" else "Друзья · ${store.all.size}") }
        if (store.all.isEmpty()) item {
            TimoraEmptyState("Пока никого", icon = Icons.Outlined.Groups,
                message = "Добавьте друга по его ID из профиля Timora — после подтверждения подтянутся ФИО, фото и расписание. Или вручную: имя, вуз и группа.")
        } else store.all.forEach { friend ->
            item(key = friend.id) {
                FriendRow(store, state, friend, onTap = { navigate("friend:${friend.id}") }, onRemove = { removing = friend })
            }
        }
        if (store.outgoing.isNotEmpty()) {
            item { TimoraSectionTitle("Ждут подтверждения") }
            store.outgoing.forEach { number ->
                item(key = "out-$number") {
                    TimoraRow("ID $number", icon = Icons.Outlined.HourglassEmpty, trailingText = "Отменить",
                        trailingTint = TimoraColors.inkSecondary, onTap = { scope.launch { store.cancelRequest(number) } })
                }
            }
        }
        store.errorText?.let { error -> item { Text(error, style = TimoraText.caption, color = TimoraColors.inkTertiary) } }
        item { Spacer(Modifier.height(8.dp)); TimoraPrimaryButton("Добавить друга", { navigate("friendAdd") }, icon = Icons.Outlined.PersonAdd) }
    }
    removing?.let { friend ->
        AlertDialog(onDismissRequest = { removing = null },
            title = { Text("Удалить ${friend.name.ifBlank { "друга" }} из друзей?") },
            confirmButton = { TextButton({ scope.launch { store.remove(friend) }; removing = null }) { Text("Удалить", color = TimoraColors.critical) } },
            dismissButton = { TextButton({ removing = null }) { Text("Отмена") } })
    }
}

/** Добавить друга: по ID (запрос с подтверждением) или вручную — имя, вуз и группа, только на этом телефоне. */
@Composable
fun AddFriendScreen(vm: TimoraViewModel, state: TimoraUiState, onBack: () -> Unit) {
    val store = vm.friends
    val scope = rememberCoroutineScope()
    var manual by remember { mutableStateOf(false) }
    var number by remember { mutableStateOf("") }
    var name by remember { mutableStateOf("") }
    var group by remember { mutableStateOf("") }
    var institution by remember { mutableStateOf(state.institution) }
    var sending by remember { mutableStateOf(false) }
    var result by remember { mutableStateOf("") }
    ScreenPage("Добавить друга", onBack = onBack) {
        item {
            Row(horizontalArrangement = Arrangement.spacedBy(8.dp)) {
                TimoraChip("По ID", !manual, { manual = false; result = "" })
                TimoraChip("Вручную", manual, { manual = true; result = "" })
            }
        }
        if (!manual) {
            item {
                TimoraTextField(number, { number = it.filter(Char::isDigit).take(9) }, "Например: 1234", label = "ID друга в Timora",
                    keyboardOptions = KeyboardOptions(keyboardType = KeyboardType.Number))
            }
            item {
                Text("ID есть в профиле Timora у каждого. Когда друг подтвердит запрос, появятся его ФИО, фото и расписание.",
                    style = TimoraText.caption, color = TimoraColors.inkSecondary)
            }
            item {
                TimoraPrimaryButton("Отправить запрос", {
                    val id = number.toIntOrNull() ?: return@TimoraPrimaryButton
                    sending = true
                    scope.launch { result = store.request(id); sending = false; if (result.startsWith("Готово") || result.startsWith("Запрос")) number = "" }
                }, isLoading = sending, isDisabled = number.toIntOrNull() == null)
            }
        } else {
            item { TimoraTextField(name, { name = it.take(80) }, "Имя и фамилия", label = "Как зовут") }
            item {
                Column {
                    Text("Вуз", style = TimoraText.captionStrong, color = TimoraColors.inkSecondary)
                    Spacer(Modifier.height(7.dp))
                    Row(Modifier.horizontalScroll(rememberScrollState()), horizontalArrangement = Arrangement.spacedBy(8.dp)) {
                        state.institutions.ifEmpty { listOf(Institution(state.institution, state.institution, state.institution, emptyList())) }
                            .forEach { item -> TimoraChip(item.short.ifBlank { item.name }, item.id == institution, { institution = item.id }) }
                    }
                }
            }
            item { TimoraTextField(group, { group = it.take(40) }, "Например: ИП-514", label = "Группа") }
            item {
                Text("Хранится только на этом телефоне. Расписание — по группе, без ФИО и фото.",
                    style = TimoraText.caption, color = TimoraColors.inkSecondary)
            }
            item {
                TimoraPrimaryButton("Добавить", {
                    store.addManual(name, institution, group)
                    onBack()
                }, isDisabled = name.isBlank() || group.isBlank())
            }
        }
        if (result.isNotEmpty()) item { Text(result, style = TimoraText.callout) }
    }
}

/** Расписание друга по дням — по его вузу и группе. */
@Composable
fun FriendScheduleScreen(vm: TimoraViewModel, state: TimoraUiState, id: String, onBack: () -> Unit) {
    val friend = vm.friends.friend(id)
    if (friend == null) { ScreenPage("Друг", onBack = onBack) { item { TimoraEmptyState("Друг не найден", icon = Icons.Outlined.Groups) } }; return }
    var day by remember { mutableStateOf(LocalDate.now()) }
    var lessons by remember { mutableStateOf<List<Lesson>?>(null) }
    var error by remember { mutableStateOf("") }
    LaunchedEffect(day) {
        lessons = null; error = ""
        try { lessons = vm.api.lessons(friend.institution, friend.group, day) } catch (e: ApiException) { error = e.message }
    }
    ScreenPage(friend.name.ifBlank { "Друг" }, onBack = onBack,
        subtitle = listOf(friend.group, institutionTitle(state, friend.institution)).filter(String::isNotBlank).joinToString(" · ")) {
        item {
            Row(verticalAlignment = Alignment.CenterVertically) {
                TimoraIconButton(Icons.Outlined.ChevronLeft, "Предыдущий день", { day = day.minusDays(1) })
                Text(day.ru("EEEE, d MMMM").replaceFirstChar { it.titlecase(russian) }, style = TimoraText.headline,
                    modifier = Modifier.weight(1f))
                if (day != LocalDate.now()) TimoraChip("Сегодня", false, { day = LocalDate.now() })
                TimoraIconButton(Icons.Outlined.ChevronRight, "Следующий день", { day = day.plusDays(1) })
            }
        }
        if (day == LocalDate.now()) lessons?.let { item { Text(FriendStatus.of(it).text, style = TimoraText.callout, color = TimoraColors.inkSecondary) } }
        when {
            error.isNotEmpty() -> item { TimoraEmptyState("Расписание не загрузилось", message = error, icon = Icons.Outlined.CloudOff) }
            lessons == null -> item { TimoraSkeletonList() }
            lessons!!.isEmpty() -> item { TimoraEmptyState("Пар нет", message = "В этот день у группы ${friend.group} занятий нет", icon = Icons.Outlined.EventAvailable) }
            else -> lessons!!.forEach { lesson ->
                item {
                    TimoraCard(Modifier.fillMaxWidth(), radius = TimoraRadius.medium, padding = PaddingValues(14.dp)) {
                        Row {
                            Column(Modifier.width(56.dp)) {
                                Text(lesson.start, style = TimoraText.calloutStrong)
                                Text(lesson.end, style = TimoraText.caption, color = TimoraColors.inkTertiary)
                            }
                            Column(Modifier.weight(1f)) {
                                Text(lesson.name, style = TimoraText.calloutStrong)
                                if (lesson.typeText.isNotBlank()) Text(lesson.typeText, style = TimoraText.caption, color = TimoraColors.inkSecondary)
                                if (lesson.teacherText.isNotBlank()) Text(lesson.teacherText, style = TimoraText.caption, color = TimoraColors.inkTertiary)
                            }
                        }
                    }
                }
            }
        }
    }
}
