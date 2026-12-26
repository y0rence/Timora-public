package com.timora.nativeapp.ui

import androidx.compose.foundation.ExperimentalFoundationApi
import androidx.compose.foundation.background
import androidx.compose.foundation.border
import androidx.compose.foundation.horizontalScroll
import androidx.compose.foundation.layout.*
import androidx.compose.foundation.lazy.LazyColumn
import androidx.compose.foundation.lazy.itemsIndexed
import androidx.compose.foundation.lazy.rememberLazyListState
import androidx.compose.foundation.rememberScrollState
import androidx.compose.foundation.shape.RoundedCornerShape
import androidx.compose.foundation.text.KeyboardOptions
import androidx.compose.material.icons.Icons
import androidx.compose.material.icons.outlined.*
import androidx.compose.material3.HorizontalDivider
import androidx.compose.runtime.*
import androidx.compose.material3.TextButton
import androidx.compose.ui.Alignment
import androidx.compose.ui.Modifier
import androidx.compose.ui.text.font.FontWeight
import androidx.compose.ui.text.input.KeyboardType
import androidx.compose.ui.text.style.TextAlign
import androidx.compose.ui.unit.dp
import androidx.compose.ui.platform.LocalContext
import com.timora.nativeapp.data.ApiException
import com.timora.nativeapp.data.TimoraApi
import kotlinx.coroutines.CancellationException
import kotlinx.coroutines.Dispatchers
import kotlinx.coroutines.Job
import kotlinx.coroutines.launch
import kotlinx.coroutines.withContext
import org.json.JSONArray
import org.json.JSONObject

/**
 * Свои Google-таблицы в «Учёбе» (22.10.2026) — как в мини-аппе (miniapp/sheets.js) и iOS (StudySheetsView.swift).
 * Список, добавление, вся таблица с закреплённой строкой заголовков и выделенной своей строкой, режим «Моя строка».
 */
data class StudySheet(val id: String, val title: String, val match: String,
                      /** Таблицу группы добавил староста (11.11); needsName — студент ещё не ввёл своё ФИО для неё (жёлтый «!»). */
                      val shared: Boolean = false, val needsName: Boolean = false)

data class SheetsScope(val institution: String, val group: String) {
    fun body() = JSONObject().put("institution", institution).put("group", group)

    fun cacheKey(owner: String): String = JSONArray(listOf(owner, institution, group)).toString()
}

/** Лист таблицы (вкладка Google Таблиц). Старый сервер листов не присылает — тогда переключателя нет. */
data class StudySheetTab(val gid: String, val name: String, val current: Boolean)

data class StudySheetData(val title: String, val preamble: List<String>, val header: List<String>,
                          val rows: List<List<String>>, val mine: List<Int>, val matchedBy: String, val fetchedAt: Double,
                          val tabs: List<StudySheetTab> = emptyList(), val gid: String = "")

private fun JSONArray.strings() = (0 until length()).map { optString(it) }

private fun sheetOf(j: JSONObject) = StudySheet(j.optString("id"), j.optString("title"), j.optString("match"),
    j.optBoolean("shared"), j.optBoolean("needsName"))

/** Таблицы, которым нужно ФИО, — первыми: так «!» виден сразу. */
private suspend fun loadSheets(api: TimoraApi, selection: SheetsScope): JSONArray {
    return api.app("sheets/list", selection.body(), readOnly = true).getJSONArray("sheets")
}

private fun JSONArray.sheets(): List<StudySheet> =
    (0 until length()).map { sheetOf(getJSONObject(it)) }.sortedByDescending { it.needsName }

private suspend fun loadSheet(api: TimoraApi, selection: SheetsScope, id: String, force: Boolean, gid: String): StudySheetData {
    val j = api.app("sheets/view", selection.body().put("id", id).put("force", force).put("gid", gid), timeout = 40, readOnly = !force)
    val rows = j.optJSONArray("rows") ?: JSONArray()
    val mine = j.optJSONArray("mine") ?: JSONArray()
    val tabs = j.optJSONArray("tabs") ?: JSONArray()
    return StudySheetData(j.optString("title"), (j.optJSONArray("preamble") ?: JSONArray()).strings(),
        (j.optJSONArray("header") ?: JSONArray()).strings(), (0 until rows.length()).map { rows.getJSONArray(it).strings() },
        (0 until mine.length()).map { mine.optInt(it, -1) }.filter { it in 0 until rows.length() }, j.optString("matchedBy"), j.optDouble("fetchedAt"),
        (0 until tabs.length()).map { tabs.getJSONObject(it).let { t -> StudySheetTab(t.optString("gid"), t.optString("name"), t.optBoolean("current")) } },
        j.optString("gid"))
}

/** Раздел «Мои таблицы» на экране «Учёба». */
@Composable
fun StudySheetsSection(api: TimoraApi, navigate: (String) -> Unit, institution: String = "", group: String = "", canAddForGroup: Boolean = false) {
    val context = LocalContext.current
    val selection = remember(institution, group) { SheetsScope(institution, group) }
    var sheets by remember(api, selection) { mutableStateOf<List<StudySheet>?>(null) }
    var error by remember(api, selection) { mutableStateOf("") }
    var retry by remember { mutableIntStateOf(0) }
    LaunchedEffect(api, selection, retry) {
        val key = selection.cacheKey(api.session.deviceId())
        val prefs = context.getSharedPreferences("study-sheet-list", 0)
        if (sheets == null) {
            sheets = withContext(Dispatchers.IO) {
                prefs.getString(key, null)?.let { cached -> runCatching { JSONArray(cached).sheets() }.getOrNull() }
            }
        }
        try {
            val response = loadSheets(api, selection)
            sheets = response.sheets()
            error = ""
            prefs.edit().putString(key, response.toString()).apply()
        } catch (e: CancellationException) {
            throw e
        } catch (e: Exception) {
            error = (e as? ApiException)?.message ?: "Не удалось обновить таблицы"
        }
    }
    Column(verticalArrangement = Arrangement.spacedBy(TimoraSpacing.m)) {
        Spacer(Modifier.height(12.dp))
        Row(verticalAlignment = Alignment.CenterVertically, horizontalArrangement = Arrangement.spacedBy(8.dp)) {
            TimoraSectionTitle("Мои таблицы", Modifier.weight(1f))
            // Староста или заместитель добавляет таблицу один раз — она появляется у всей группы.
            if (canAddForGroup) TimoraChip("＋ Для группы", false, { navigate("groupSheets") })
            TimoraChip("＋ Добавить", false, { navigate("sheetAdd") })
        }
        val list = sheets.orEmpty()
        if (error.isNotBlank()) {
            Text(error, style = TimoraText.caption, color = TimoraColors.inkSecondary)
            TextButton(onClick = { retry++ }) { Text("Повторить") }
        } else if (sheets == null) {
            TimoraSkeletonList(count = 1)
        } else if (list.isEmpty()) Text(
            "Ведомость, рейтинг или график отработок из Google Таблиц: вся таблица, а ваша строка — выделена.",
            style = TimoraText.callout, color = TimoraColors.inkSecondary)
        list.forEach { sheet ->
            // Жёлтый «!»: староста добавил таблицу, а своё ФИО студент ещё не ввёл — строку не найти.
            TimoraRow(sheet.title, subtitle = when {
                    sheet.needsName -> "От старосты · введите своё ФИО"
                    sheet.shared -> "От старосты · ищем: ${sheet.match}"
                    sheet.match.isBlank() -> "Ищем по ФИО из профиля"
                    else -> "Ищем: ${sheet.match}"
                }, icon = Icons.Outlined.TableChart, showsChevron = true,
                trailingText = if (sheet.needsName) "!" else null, trailingTint = TimoraColors.bookmark,
                onTap = { navigate(if (sheet.needsName) "sheetEdit:${sheet.id}" else "sheet:${sheet.id}") })
        }
    }
}

/** Добавление (id пустой) и правка таблицы. */
@Composable
fun StudySheetFormScreen(api: TimoraApi, selection: SheetsScope, id: String, onBack: () -> Unit,
                         profileName: String = "", onSaved: (String) -> Unit) {
    val scope = rememberCoroutineScope()
    var url by remember { mutableStateOf("") }
    var title by remember { mutableStateOf("") }
    var match by remember { mutableStateOf("") }
    var error by remember { mutableStateOf("") }
    var saving by remember { mutableStateOf(false) }
    var shared by remember { mutableStateOf(false) }
    var loaded by remember(id, selection) { mutableStateOf(id.isEmpty()) }
    LaunchedEffect(id, selection) {
        if (id.isEmpty()) return@LaunchedEffect
        try {
            val sheet = loadSheets(api, selection).sheets().firstOrNull { it.id == id }
                ?: throw ApiException("Таблица недоступна")
            title = sheet.title
            match = if (sheet.needsName && sheet.match.isBlank()) profileName else sheet.match
            shared = sheet.shared
            loaded = true
        } catch (e: CancellationException) {
            throw e
        } catch (e: Exception) {
            error = (e as? ApiException)?.message ?: "Не удалось загрузить таблицу"
        }
    }
    ScreenPage(if (id.isEmpty()) "Добавить таблицу" else "Таблица", onBack = onBack) {
        if (id.isEmpty()) {
            item { TimoraTextField(url, { url = it }, "https://docs.google.com/spreadsheets/d/…", label = "Ссылка на Google Таблицу",
                keyboardOptions = KeyboardOptions(keyboardType = KeyboardType.Uri)) }
            item { Text("Откройте нужный лист и скопируйте адрес. Доступ — «Всем, у кого есть ссылка» (просмотр) или «Опубликовать в интернете».",
                style = TimoraText.caption, color = TimoraColors.inkTertiary) }
        }
        // У таблицы группы название задаёт староста; студент меняет только своё ФИО для поиска строки.
        if (shared) item { Text("Таблицу добавил староста для всей группы. Введите своё ФИО так, как оно записано в таблице.",
            style = TimoraText.callout, color = TimoraColors.inkSecondary) }
        else item { TimoraTextField(title, { title = it.take(80) }, "Например: Физика — лабораторные", label = "Предмет или подпись") }
        item { TimoraTextField(match, { match = it.take(80) }, "Если записано не как в профиле: «Иванов И.»", label = "ФИО в таблице (необязательно)") }
        item { Text("🔒 Ссылку видите только вы. Таблицу Timora не сохраняет — только показывает.",
            style = TimoraText.caption, color = TimoraColors.inkTertiary) }
        if (error.isNotEmpty()) item { Text(error, style = TimoraText.callout, color = TimoraColors.critical) }
        item {
            TimoraPrimaryButton("Сохранить", onTap = {
                saving = true; error = ""
                scope.launch {
                    try {
                        if (id.isEmpty()) {
                            val added = api.app("sheets/add", JSONObject().put("url", url.trim()).put("title", title.trim()).put("match", match.trim()))
                            onSaved(added.getJSONObject("sheet").optString("id"))
                        } else {
                            api.app("sheets/update", selection.body().put("id", id).put("title", title.trim()).put("match", match.trim()))
                            onSaved(id)
                        }
                    } catch (e: ApiException) { error = e.message } finally { saving = false }
                }
            }, isLoading = saving, isDisabled = !loaded || (id.isEmpty() && url.isBlank()))
        }
        if (id.isNotEmpty()) item {
            TimoraSecondaryButton(if (shared) "Скрыть у себя" else "Убрать таблицу", onTap = {
                scope.launch {
                    try { api.app("sheets/remove", selection.body().put("id", id)); onSaved("") } catch (e: ApiException) { error = e.message }
                }
            }, tint = TimoraColors.critical)
        }
    }
}

/** Просмотр таблицы. */
@OptIn(ExperimentalFoundationApi::class)
@Composable
fun StudySheetScreen(api: TimoraApi, selection: SheetsScope, id: String, onBack: () -> Unit, onEdit: () -> Unit) {
    val scope = rememberCoroutineScope()
    var data by remember(id, selection) { mutableStateOf<StudySheetData?>(null) }
    var error by remember(id, selection) { mutableStateOf("") }
    var mineOnly by remember(id, selection) { mutableStateOf(false) }
    var gid by remember(id, selection) { mutableStateOf("") }
    var loading by remember(id, selection) { mutableStateOf<Job?>(null) }
    fun load(force: Boolean, tab: String? = null) {
        loading?.cancel()
        val requested = tab ?: gid
        loading = scope.launch {
            try {
                val fresh = loadSheet(api, selection, id, force, requested)
                data = fresh
                gid = fresh.gid.ifBlank { requested }
                error = ""
            } catch (e: CancellationException) {
                throw e
            } catch (e: Exception) {
                error = (e as? ApiException)?.message ?: "Не удалось обновить таблицу"
            }
        }
    }
    LaunchedEffect(id, selection) { load(false) }
    val sheet = data
    Column(Modifier.fillMaxSize().background(TimoraColors.background).padding(horizontal = TimoraSpacing.screen)) {
        Row(verticalAlignment = Alignment.CenterVertically, modifier = Modifier.padding(top = 8.dp)) {
            TimoraIconButton(Icons.Outlined.ArrowBack, "Назад", onBack)
            Text(sheet?.title ?: "Таблица", style = TimoraText.title, modifier = Modifier.weight(1f))
            TimoraIconButton(Icons.Outlined.Refresh, "Обновить", { load(true) })
            TimoraIconButton(Icons.Outlined.MoreHoriz, "Настроить", onEdit)
        }
        when {
            sheet != null -> {
                if (error.isNotEmpty()) Text(error, style = TimoraText.caption, color = TimoraColors.inkSecondary)
                val time = java.time.Instant.ofEpochMilli((sheet.fetchedAt * 1000).toLong()).atZone(java.time.ZoneId.systemDefault())
                    .toLocalTime().withNano(0).toString().take(5)
                Text(if (sheet.mine.isEmpty()) "«${sheet.matchedBy.ifBlank { "ФИО" }}» в таблице не нашли — укажите ФИО, как в таблице · $time"
                     else "${sheet.matchedBy}: ${if (sheet.mine.size == 1) "строка выделена" else "строк: ${sheet.mine.size}"} · $time",
                    style = TimoraText.caption, color = TimoraColors.inkSecondary)
                if (sheet.mine.isNotEmpty()) Row(Modifier.padding(vertical = 8.dp), horizontalArrangement = Arrangement.spacedBy(8.dp)) {
                    TimoraChip("Вся таблица", !mineOnly, { mineOnly = false })
                    TimoraChip("Моя строка", mineOnly, { mineOnly = true })
                }
                if (sheet.tabs.size > 1) Row(Modifier.padding(bottom = 8.dp).horizontalScroll(rememberScrollState()),
                    horizontalArrangement = Arrangement.spacedBy(8.dp)) {
                    sheet.tabs.forEach { tab -> TimoraChip(tab.name, tab.current, { if (!tab.current) load(false, tab.gid) }) }
                }
                sheet.preamble.forEach { Text(it, style = TimoraText.caption, color = TimoraColors.inkSecondary) }
                Spacer(Modifier.height(6.dp))
                if (mineOnly && sheet.mine.isNotEmpty()) LazyColumn(verticalArrangement = Arrangement.spacedBy(10.dp)) {
                    sheet.mine.forEach { index -> item { MineCard(sheet, sheet.rows[index]) } }
                } else SheetTable(sheet)
            }
            error.isNotEmpty() -> TimoraEmptyState("Таблица не открылась", message = error, icon = Icons.Outlined.TableChart)
            else -> TimoraSkeletonList()
        }
    }
}

@Composable
private fun MineCard(sheet: StudySheetData, row: List<String>) = TimoraCard(Modifier.fillMaxWidth(), padding = PaddingValues(16.dp)) {
    Column {
        row.forEachIndexed { column, value ->
            val label = sheet.header.getOrNull(column).orEmpty()
            if (value.isBlank() && label.isBlank()) return@forEachIndexed
            Row(Modifier.padding(vertical = 8.dp)) {
                Text(label.ifBlank { "Колонка ${column + 1}" }, style = TimoraText.callout, color = TimoraColors.inkSecondary,
                    modifier = Modifier.weight(1f))
                Spacer(Modifier.width(12.dp))
                Text(value.ifBlank { "—" }, style = TimoraText.calloutStrong, textAlign = TextAlign.End, modifier = Modifier.weight(1f))
            }
            if (column < row.size - 1) HorizontalDivider(color = TimoraColors.border)
        }
    }
}

/** Таблица: строка заголовков закреплена сверху, своя строка выделена; листается в обе стороны. */
@OptIn(ExperimentalFoundationApi::class)
@Composable
private fun SheetTable(sheet: StudySheetData) {
    val columns = maxOf(sheet.header.size, sheet.rows.firstOrNull()?.size ?: 0)
    val widths = remember(sheet) {
        (0 until columns).map { c ->
            val longest = (listOf(sheet.header.getOrNull(c).orEmpty()) + sheet.rows.take(200).map { it.getOrNull(c).orEmpty() })
                .maxOf { it.length }
            (longest * 7.2f + 18f).coerceIn(58f, 220f).dp
        }
    }
    val mine = sheet.mine.toSet()
    val listState = rememberLazyListState()
    LaunchedEffect(sheet) { sheet.mine.firstOrNull()?.let { listState.scrollToItem(maxOf(0, it - 3)) } }
    val shape = RoundedCornerShape(14.dp)
    Box(Modifier.fillMaxSize().padding(bottom = 12.dp).border(1.dp, TimoraColors.border, shape)
        .background(TimoraColors.surface, shape).horizontalScroll(rememberScrollState())) {
        LazyColumn(state = listState, modifier = Modifier.width(34.dp + widths.fold(0.dp) { a, b -> a + b + 16.dp })) {
            stickyHeader { SheetLine("#", sheet.header, widths, bold = true, Modifier.background(TimoraColors.surfaceMuted)) }
            itemsIndexed(sheet.rows) { index, row ->
                if (row.any { it.isNotBlank() }) SheetLine("${index + 1}", row, widths, bold = index in mine,
                    if (index in mine) Modifier.background(TimoraColors.positive.copy(alpha = .16f)) else Modifier)
            }
        }
    }
}

@Composable
private fun SheetLine(number: String, cells: List<String>, widths: List<androidx.compose.ui.unit.Dp>, bold: Boolean, modifier: Modifier) {
    Column(modifier) {
        Row {
            Text(number, style = TimoraText.caption, color = TimoraColors.inkTertiary, textAlign = TextAlign.End,
                modifier = Modifier.width(34.dp).padding(vertical = 7.dp))
            widths.forEachIndexed { column, width ->
                Text(cells.getOrNull(column).orEmpty(),
                    style = if (bold) TimoraText.caption.copy(fontWeight = FontWeight.SemiBold) else TimoraText.caption,
                    modifier = Modifier.width(width + 16.dp).padding(horizontal = 8.dp, vertical = 7.dp))
            }
        }
        HorizontalDivider(color = TimoraColors.border, thickness = 0.5.dp)
    }
}

/**
 * Таблицы группы (староста и заместитель, 11.11): добавленная здесь Google Таблица появляется в «Моих таблицах» у всей
 * группы с пометкой «от старосты». Пока студент не введёт своё ФИО именно для неё, у него горит жёлтый «!».
 */
@Composable
fun GroupSheetsScreen(api: TimoraApi, institution: String, group: String, onBack: () -> Unit) {
    val scope = rememberCoroutineScope()
    var items by remember { mutableStateOf<List<StudySheet>?>(null) }
    var url by remember { mutableStateOf("") }
    var title by remember { mutableStateOf("") }
    var error by remember { mutableStateOf("") }
    var saving by remember { mutableStateOf(false) }
    val scopeBody = { JSONObject().put("institution", institution).put("group", group) }
    suspend fun reload() {
        val list = api.app("sheets/group/list", scopeBody(), readOnly = true).optJSONArray("items") ?: JSONArray()
        items = (0 until list.length()).map { sheetOf(list.getJSONObject(it)) }
    }
    LaunchedEffect(institution, group) { runCatching { reload() }.onFailure { error = (it as? ApiException)?.message ?: "Не удалось загрузить" } }
    ScreenPage("Таблицы группы", subtitle = group, onBack = onBack) {
        item { Text("Таблица появится в «Моих таблицах» у всех студентов группы. Каждый вводит своё ФИО — так находится его строка.",
            style = TimoraText.callout, color = TimoraColors.inkSecondary) }
        val list = items
        if (list == null) item { TimoraSkeletonList(count = 2) }
        else if (list.isEmpty()) item { TimoraEmptyState("Пока нет таблиц", message = "Добавьте ведомость, рейтинг или график отработок.",
            icon = Icons.Outlined.TableChart) }
        else list.forEach { sheet ->
            item(key = sheet.id) {
                TimoraRow(sheet.title, subtitle = "Видят все студенты группы", icon = Icons.Outlined.TableChart,
                    trailingText = "Убрать", trailingTint = TimoraColors.critical, onTap = {
                        scope.launch {
                            try { api.app("sheets/group/remove", scopeBody().put("id", sheet.id)); reload() }
                            catch (e: ApiException) { error = e.message }
                        }
                    })
            }
        }
        item { Spacer(Modifier.height(8.dp)); TimoraSectionTitle("Добавить для группы") }
        item { TimoraTextField(url, { url = it }, "https://docs.google.com/spreadsheets/d/…", label = "Ссылка на Google Таблицу",
            keyboardOptions = KeyboardOptions(keyboardType = KeyboardType.Uri)) }
        item { TimoraTextField(title, { title = it.take(80) }, "Например: Физика — лабораторные", label = "Предмет или подпись") }
        if (error.isNotEmpty()) item { Text(error, style = TimoraText.callout, color = TimoraColors.critical) }
        item {
            TimoraPrimaryButton("Добавить для группы", onTap = {
                saving = true; error = ""
                scope.launch {
                    try {
                        api.app("sheets/group/add", scopeBody().put("url", url.trim()).put("title", title.trim()))
                        url = ""; title = ""; reload()
                    } catch (e: ApiException) { error = e.message } finally { saving = false }
                }
            }, isLoading = saving, isDisabled = url.isBlank())
        }
    }
}
