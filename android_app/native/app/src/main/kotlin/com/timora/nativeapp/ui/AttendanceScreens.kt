package com.timora.nativeapp.ui

import com.timora.nativeapp.i18n.Tr
import android.content.ClipData
import android.content.ClipboardManager
import android.content.Context
import androidx.compose.animation.animateContentSize
import androidx.compose.foundation.background
import androidx.compose.foundation.clickable
import androidx.compose.foundation.layout.*
import androidx.compose.foundation.lazy.items
import androidx.compose.foundation.shape.CircleShape
import androidx.compose.foundation.shape.RoundedCornerShape
import androidx.compose.foundation.text.KeyboardOptions
import androidx.compose.material.icons.Icons
import androidx.compose.material.icons.automirrored.outlined.Send
import androidx.compose.material.icons.filled.Verified
import androidx.compose.material.icons.outlined.*
import androidx.compose.material3.*
import androidx.compose.runtime.*
import androidx.compose.runtime.saveable.rememberSaveable
import androidx.compose.ui.Alignment
import androidx.compose.ui.Modifier
import androidx.compose.ui.draw.clip
import androidx.compose.ui.graphics.Color
import androidx.compose.ui.graphics.vector.ImageVector
import androidx.compose.ui.platform.LocalContext
import androidx.compose.ui.text.font.FontWeight
import androidx.compose.ui.text.input.KeyboardCapitalization
import androidx.compose.ui.text.input.KeyboardType
import androidx.compose.ui.text.style.TextAlign
import androidx.compose.ui.unit.Dp
import androidx.compose.ui.unit.dp
import com.timora.nativeapp.data.*
import com.timora.nativeapp.state.*

/**
 * Посещаемость в профиле, как AttendanceProfileSection в iOS: переключатель с согласием (152-ФЗ),
 * статус заявки, галочка подтверждения, вход в «Мою посещаемость» и кабинет старосты.
 * Отметка на паре — на главной, в карточке текущей пары.
 */
@Composable
fun AttendanceScreen(vm: TimoraViewModel, state: TimoraUiState, onBack: () -> Unit, navigate: (String) -> Unit) {
    val roles = state.roles
    LaunchedEffect(Unit) { vm.loadRoles() }
    ScreenPage("Посещаемость", subtitle = state.group.ifBlank { null }, onBack = onBack,
        onRefresh = vm::loadRoles, refreshing = state.isBusy("roles")) {
        when {
            roles == null -> item { if (state.isBusy("roles")) TimoraSkeletonList(count = 2) else TimoraEmptyState("Не удалось загрузить",
                message = "Проверьте соединение и потяните экран вниз.", actionTitle = "Повторить", onAction = vm::loadRoles) }
            !roles.available || state.institution != AcademicInstitution.SIBSUTIS -> item {
                TimoraEmptyState("Пока только в СибГУТИ", message = "Учёт посещаемости работает для групп СибГУТИ. Для других вузов он появится позже.",
                    icon = Icons.Outlined.HowToReg)
            }
            else -> item { AttendanceSection(vm, state, roles, navigate) }
        }
    }
}

/** Карточка посещаемости — та же в профиле и на отдельном экране, как раздел профиля в iOS. */
@Composable
fun AttendanceSection(vm: TimoraViewModel, state: TimoraUiState, roles: RolesState, navigate: (String) -> Unit) {
    var consentSheet by remember { mutableStateOf(false) }
    Column(verticalArrangement = Arrangement.spacedBy(8.dp)) {
        TimoraCard(Modifier.fillMaxWidth(), radius = TimoraRadius.large) {
            Column {
                Row(Modifier.fillMaxWidth().padding(16.dp), verticalAlignment = Alignment.CenterVertically) {
                    Icon(Icons.Outlined.HowToReg, null, Modifier.size(20.dp), tint = TimoraColors.ink)
                    Spacer(Modifier.width(12.dp))
                    Column(Modifier.weight(1f)) {
                        Text("Отмечаться на парах", style = TimoraText.headline)
                        Text("Роль студента или старосты и журнал группы", style = TimoraText.caption, color = TimoraColors.inkSecondary)
                    }
                    Switch(roles.enabled, { on -> if (on && !roles.consent) consentSheet = true else vm.setAttendanceEnabled(on) },
                        enabled = !state.isBusy("rolesSettings"),
                        colors = SwitchDefaults.colors(checkedTrackColor = TimoraColors.ink, checkedThumbColor = TimoraColors.onInk))
                }
                if (roles.enabled) {
                    HorizontalDivider(color = TimoraColors.border)
                    StatusCard(vm, roles, navigate)
                }
            }
        }
        if (!roles.enabled) Text("ФИО и группу видит только староста вашей группы. Геолокация нужна лишь в момент отметки — координаты не сохраняются.",
            style = TimoraText.caption, color = TimoraColors.inkTertiary)
    }
    if (consentSheet) ConsentDialog(onAgree = { consentSheet = false; vm.setAttendanceEnabled(true, consent = true) },
        onCancel = { consentSheet = false })
}

/** Галочка подтверждения: синяя — студент, жёлтая — староста или заместитель. */
@Composable
fun VerifyBadge(badge: AttendanceBadge, size: Dp = 17.dp) {
    if (badge == AttendanceBadge.NONE) return
    Box(Modifier.size(size).clip(CircleShape).background(Color.White), contentAlignment = Alignment.Center) {
        Icon(Icons.Filled.Verified, if (badge == AttendanceBadge.GOLD) "Староста, подтверждён" else "Студент, подтверждён",
            Modifier.size(size), tint = if (badge == AttendanceBadge.GOLD) BadgeColors.gold else BadgeColors.blue)
    }
}

object BadgeColors {
    val blue = Color(0xFF2F80ED)
    val gold = Color(0xFFD4A017)
}

@Composable
private fun StatusCard(vm: TimoraViewModel, roles: RolesState, navigate: (String) -> Unit) {
    val context = LocalContext.current
    Column(Modifier.fillMaxWidth().padding(16.dp), verticalArrangement = Arrangement.spacedBy(12.dp)) {
        when {
            roles.blocked -> {
                StatusHeader(Icons.Outlined.Block, "Отметки отключены", "Администратор запретил отмечаться. Вопросы — в поддержку.")
                SupportButton(roles)
            }
            roles.verified -> {
                Row(verticalAlignment = Alignment.Top) {
                    VerifyBadge(roles.badge, 22.dp)
                    Spacer(Modifier.width(12.dp))
                    Column {
                        Text(if (roles.badge == AttendanceBadge.GOLD) "${roles.roleTitle} группы ${roles.group}" else "Студент группы ${roles.group}",
                            style = TimoraText.headline)
                        Text("${roles.fullName} · подтверждено", style = TimoraText.caption, color = TimoraColors.inkSecondary)
                    }
                }
                if (roles.isLeader) ActionButton("Кабинет старосты", Icons.Outlined.Checklist, primary = true) { navigate("cabinet") }
                ActionButton("Моя посещаемость", Icons.Outlined.BarChart) { navigate("myAttendance") }
                if (roles.request == "starosta") {
                    Text("Заявка на роль старосты ждёт администратора. Напишите в поддержку:", style = TimoraText.caption,
                        color = TimoraColors.inkSecondary)
                    CopyBlock(vm, roles, context)
                    SupportButton(roles)
                } else if (roles.role == "student") {
                    ActionButton("Я староста группы", Icons.Outlined.StarOutline) { navigate("apply:starosta") }
                }
            }
            roles.request == "starosta" -> {
                StatusHeader(Icons.Outlined.HourglassTop, "Заявка на роль старосты",
                    "${roles.fullName} · ${roles.group}. Чтобы администратор подтвердил роль, напишите в поддержку:")
                CopyBlock(vm, roles, context)
                SupportButton(roles)
            }
            roles.request == "student" -> StatusHeader(Icons.Outlined.HourglassTop, "Заявка в группу ${roles.group}",
                "${roles.fullName}. " + if (roles.approvers > 0)
                    "Заявку подтвердит староста вашей группы — ему уже пришло сообщение. Быстрее — попросите у него код группы и введите его в «Изменить данные»."
                else "В вашей группе пока нет старосты в Timora. Заявку подтвердит староста, когда подключится, или администратор.")
            else -> StatusHeader(Icons.Outlined.Badge, "Кто вы в группе?",
                "Введите код группы от старосты — и вы подтверждены сразу. Без кода заявку подтвердит староста.")
        }
        if (!roles.verified && roles.note.isNotBlank()) Text(roles.note, style = TimoraText.caption, color = TimoraColors.warning)
        val editing = roles.verified || roles.request.isNotBlank()
        ActionButton(if (editing) "Изменить данные" else "Отправить заявку", Icons.Outlined.EditNote, primary = !editing) {
            navigate(if (roles.request == "starosta") "apply:starosta" else "apply:student")
        }
    }
}

@Composable
private fun StatusHeader(icon: ImageVector, title: String, text: String) = Row(verticalAlignment = Alignment.Top) {
    Icon(icon, null, Modifier.size(20.dp), tint = TimoraColors.ink)
    Spacer(Modifier.width(12.dp))
    Column {
        Text(title, style = TimoraText.headline)
        Spacer(Modifier.height(2.dp))
        Text(text, style = TimoraText.caption, color = TimoraColors.inkSecondary)
    }
}

@Composable
private fun ActionButton(title: String, icon: ImageVector, primary: Boolean = false, onTap: () -> Unit) =
    Row(Modifier.fillMaxWidth().height(46.dp).clip(RoundedCornerShape(TimoraRadius.control))
        .background(if (primary) TimoraColors.ink else TimoraColors.surfaceMuted).clickable(onClick = onTap),
        horizontalArrangement = Arrangement.Center, verticalAlignment = Alignment.CenterVertically) {
        val tint = if (primary) TimoraColors.onInk else TimoraColors.ink
        Icon(icon, null, Modifier.size(16.dp), tint = tint)
        Spacer(Modifier.width(8.dp))
        Text(title, style = TimoraText.headline, color = tint)
    }

/** Текст для поддержки: администратор находит заявку старосты по ID. */
@Composable
private fun CopyBlock(vm: TimoraViewModel, roles: RolesState, context: Context) =
    Row(Modifier.fillMaxWidth().clip(RoundedCornerShape(TimoraRadius.small)).background(TimoraColors.surfaceMuted)
        .clickable {
            (context.getSystemService(Context.CLIPBOARD_SERVICE) as ClipboardManager)
                .setPrimaryClip(ClipData.newPlainText("Timora", roles.supportText))
            vm.showNotice("Текст скопирован")
        }.padding(12.dp), verticalAlignment = Alignment.CenterVertically) {
        Text(roles.supportText, Modifier.weight(1f), style = TimoraText.calloutStrong)
        Icon(Icons.Outlined.ContentCopy, "Скопировать текст для поддержки", Modifier.size(18.dp), tint = TimoraColors.inkSecondary)
    }

@Composable
private fun SupportButton(roles: RolesState) {
    val context = LocalContext.current
    ActionButton("Написать в поддержку", Icons.AutoMirrored.Outlined.Send) {
        openExternal(context, SUPPORT_URL) {}
    }
}

/** Согласие перед первым включением — те же слова, что в iOS и мини-аппе. */
@Composable
private fun ConsentDialog(onAgree: () -> Unit, onCancel: () -> Unit) = AlertDialog(onDismissRequest = onCancel,
    icon = { Icon(Icons.Outlined.HowToReg, null, Modifier.size(34.dp)) },
    title = { Text("Включить посещаемость?", textAlign = TextAlign.Center) },
    text = { Text("Timora сохранит ваши ФИО и группу. Их увидит староста вашей группы — чтобы подтвердить, что вы учитесь вместе, " +
        "и вести журнал. Геолокация, если староста её включит, нужна только в момент отметки: сохраняется лишь расстояние до корпуса, " +
        "сами координаты — нет. Выключить можно в любой момент, а данные удаляются вместе с аккаунтом.", textAlign = TextAlign.Center) },
    confirmButton = { TextButton(onClick = onAgree) { Text("Согласен, включить") } },
    dismissButton = { TextButton(onClick = onCancel) { Text("Не сейчас") } })

/** Заявка: роль, ФИО и группа. Студента подтверждает староста (или сразу код группы), старосту — администратор. */
@Composable
fun AttendanceApplyScreen(vm: TimoraViewModel, state: TimoraUiState, startAs: String, onDone: () -> Unit) {
    val roles = state.roles ?: RolesState()
    var role by rememberSaveable { mutableStateOf(if (startAs == "starosta") "starosta" else "student") }
    var last by rememberSaveable { mutableStateOf(roles.lastName.ifBlank { state.account?.lastName.orEmpty() }) }
    var first by rememberSaveable { mutableStateOf(roles.firstName.ifBlank { state.account?.firstName.orEmpty() }) }
    var middle by rememberSaveable { mutableStateOf(roles.middleName) }
    var group by rememberSaveable { mutableStateOf(roles.group.ifBlank { state.group }) }
    var code by rememberSaveable { mutableStateOf("") }
    val digits = code.filter(Char::isDigit)
    ScreenPage("Заявка", subtitle = if (role == "student") "С кодом группы от старосты вы подтверждены сразу. Без кода заявку подтвердит староста."
        else "Старосту подтверждает администратор после сообщения в поддержку.", onBack = onDone) {
        item {
            Row(horizontalArrangement = Arrangement.spacedBy(8.dp)) {
                TimoraChip("Студент", role == "student", { role = "student" })
                TimoraChip("Староста", role == "starosta", { role = "starosta" })
            }
        }
        item { TimoraTextField(last, { last = it.take(40) }, "Иванов", label = "Фамилия") }
        item { TimoraTextField(first, { first = it.take(40) }, "Иван", label = "Имя") }
        item { TimoraTextField(middle, { middle = it.take(40) }, "Иванович", label = "Отчество (если есть)") }
        item { TimoraTextField(group, { group = it.take(30).uppercase(russian) },
            if (digits.isNotEmpty() && role == "student") "Подставится по коду" else "Например, ИП-514", label = "Группа",
            keyboardOptions = KeyboardOptions(capitalization = KeyboardCapitalization.Characters)) }
        if (role == "student") item {
            Column(verticalArrangement = Arrangement.spacedBy(4.dp)) {
                TimoraTextField(code, { code = it.filter(Char::isDigit).take(6) }, "6 цифр — если есть", label = "Код группы от старосты",
                    keyboardOptions = KeyboardOptions(keyboardType = KeyboardType.NumberPassword))
                Text(if (digits.isEmpty()) "Нет кода — заявку подтвердит староста. С кодом — сразу."
                    else "С кодом вы подтверждены сразу — ждать старосту не нужно.", style = TimoraText.caption, color = TimoraColors.inkSecondary)
            }
        }
        if (roles.verified) item {
            Text("Новые ФИО или группа снимут текущую галочку — их заново подтвердит староста.", style = TimoraText.caption,
                color = TimoraColors.inkSecondary)
        }
        item {
            TimoraPrimaryButton(when { role == "starosta" -> "Отправить заявку старосты"; digits.isEmpty() -> "Отправить заявку"; else -> "Вступить в группу" }, {
                val joinCode = if (role == "student") digits else ""
                when {
                    last.isBlank() || first.isBlank() -> vm.showError("Укажите фамилию и имя")
                    joinCode.isNotEmpty() && joinCode.length != 6 -> vm.showError("Код группы — 6 цифр")
                    group.isBlank() && joinCode.isEmpty() -> vm.showError("Укажите группу")
                    else -> vm.applyRole(role, last, first, middle, group, joinCode, onDone)
                }
            }, isLoading = state.isBusy("rolesApply"))
        }
    }
}

/** «Моя посещаемость»: процент и отметки по каждому предмету; даты — по нажатию на предмет. */
@Composable
fun MyAttendanceScreen(vm: TimoraViewModel, state: TimoraUiState, onBack: () -> Unit) {
    val stats = state.myStats
    var expanded by rememberSaveable { mutableStateOf(setOf<Int>()) }
    LaunchedEffect(Unit) { vm.loadMyStats() }
    ScreenPage("Моя посещаемость", subtitle = stats?.group?.ifBlank { null }?.let { "Группа $it" }, onBack = onBack,
        onRefresh = vm::loadMyStats, refreshing = state.isBusy("attMy")) {
        when {
            stats == null -> item { if (state.isBusy("attMy")) TimoraSkeletonList(count = 3)
                else TimoraErrorState("Не удалось загрузить посещаемость", vm::loadMyStats) }
            stats.state != "ok" -> item {
                val text = attendanceStates[stats.state] ?: Triple(Icons.Outlined.WarningAmber, "Недоступно", "")
                TimoraEmptyState(text.second, message = text.third, icon = text.first)
            }
            stats.subjects.isEmpty() -> item { TimoraEmptyState("Журналов пока нет", message = "Староста ещё не выбрал предметы.",
                icon = Icons.Outlined.CalendarToday) }
            else -> items(stats.subjects, key = { it.subjectId }) { subject ->
                SubjectAttendanceCard(subject, JournalScheme.from(stats.scheme), subject.subjectId in expanded) {
                    expanded = if (subject.subjectId in expanded) expanded - subject.subjectId else expanded + subject.subjectId
                }
            }
        }
    }
}

@OptIn(ExperimentalLayoutApi::class)
@Composable
private fun SubjectAttendanceCard(subject: MySubjectStats, scheme: JournalScheme, isExpanded: Boolean, onTap: () -> Unit) {
    val low = (subject.percent ?: 100) < 70
    TimoraCard(Modifier.fillMaxWidth().animateContentSize(), radius = TimoraRadius.large, onTap = onTap, padding = PaddingValues(16.dp)) {
        Column(verticalArrangement = Arrangement.spacedBy(8.dp)) {
            Row(verticalAlignment = Alignment.Top) {
                Column(Modifier.weight(1f)) {
                    Text(Tr.subject(subject.discipline), style = TimoraText.headline)
                    if (subject.label.isNotBlank()) Text(subject.label, style = TimoraText.caption, color = TimoraColors.inkSecondary)
                }
                Text(subject.percent?.let { "$it%" } ?: "—", style = TimoraText.custom(20, FontWeight.Bold),
                    color = if (low) TimoraColors.critical else TimoraColors.ink)
            }
            Box(Modifier.fillMaxWidth().height(5.dp).clip(CircleShape).background(TimoraColors.surfaceMuted)) {
                Box(Modifier.fillMaxWidth((subject.percent ?: 0) / 100f).fillMaxHeight().clip(CircleShape)
                    .background(if (low) TimoraColors.critical else TimoraColors.ink))
            }
            val counts = buildList {
                add("был ${subject.present}"); add("не был ${subject.absent}")
                if (subject.excused > 0) add("уважительная ${subject.excused}")
            }.joinToString(" · ") + " · прошло ${subject.held} из ${subject.total}"
            Text(counts, style = TimoraText.caption, color = TimoraColors.inkTertiary)
            if (isExpanded) {
                if (subject.classes.isEmpty()) Text("Пар ещё не было", style = TimoraText.caption, color = TimoraColors.inkSecondary)
                else FlowRow(horizontalArrangement = Arrangement.spacedBy(5.dp), verticalArrangement = Arrangement.spacedBy(5.dp)) {
                    subject.classes.forEach { mark ->
                        val tint = when (mark.status) { "present" -> TimoraColors.positive; "absent" -> TimoraColors.critical
                            "excused" -> TimoraColors.warning; else -> TimoraColors.inkSecondary }
                        val symbol = scheme.symbol(mark.status).ifBlank { if (mark.status.isBlank()) "·" else AttText.statusWord(mark.status) }
                        Text("${AttText.shortDate(mark.date)} $symbol", Modifier.clip(CircleShape).background(tint.copy(alpha = .1f))
                            .padding(horizontal = 8.dp, vertical = 3.dp), style = TimoraText.captionStrong, color = tint)
                    }
                }
            }
        }
    }
}

/** Почему посещаемость недоступна — те же тексты, что в iOS (AttText.states). */
internal val attendanceStates: Map<String, Triple<ImageVector, String, String>> = mapOf(
    "not_verified" to Triple(Icons.Outlined.PersonSearch, "Нужно подтверждение",
        "Посещаемость видят подтверждённые студенты: отправьте заявку в профиле."),
    "blocked" to Triple(Icons.Outlined.Block, "Отметки отключены", "Администратор отключил вам посещаемость. Вопросы — в поддержку."),
    "no_roster" to Triple(Icons.Outlined.Checklist, "Журнала пока нет", "Староста ещё не загрузил список группы в Timora."),
    "not_in_roster" to Triple(Icons.Outlined.Search, "Вас нет в списке группы",
        "У старосты в списке нет вашего ФИО — проверьте, как вы его указали, или скажите старосте."),
)
