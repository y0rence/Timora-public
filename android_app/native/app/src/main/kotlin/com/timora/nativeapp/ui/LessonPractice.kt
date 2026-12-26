package com.timora.nativeapp.ui

import android.util.Base64
import androidx.activity.compose.rememberLauncherForActivityResult
import androidx.activity.result.contract.ActivityResultContracts
import androidx.compose.animation.core.Animatable
import androidx.compose.animation.core.spring
import androidx.compose.animation.core.tween
import androidx.compose.foundation.border
import androidx.compose.foundation.gestures.detectHorizontalDragGestures
import androidx.compose.foundation.layout.*
import androidx.compose.foundation.lazy.items
import androidx.compose.foundation.rememberScrollState
import androidx.compose.foundation.shape.RoundedCornerShape
import androidx.compose.foundation.verticalScroll
import androidx.compose.material.icons.Icons
import androidx.compose.material.icons.outlined.Add
import androidx.compose.material.icons.outlined.Close
import androidx.compose.material.icons.outlined.Style
import androidx.compose.material3.*
import androidx.compose.runtime.*
import androidx.compose.ui.Alignment
import androidx.compose.ui.Modifier
import androidx.compose.ui.graphics.Color
import androidx.compose.ui.graphics.graphicsLayer
import androidx.compose.ui.input.pointer.pointerInput
import androidx.compose.ui.platform.LocalContext
import androidx.compose.ui.platform.LocalDensity
import androidx.compose.ui.platform.LocalFocusManager
import androidx.compose.ui.platform.testTag
import androidx.compose.ui.unit.dp
import androidx.compose.ui.window.Dialog
import androidx.compose.ui.window.DialogProperties
import com.timora.nativeapp.data.Lesson
import com.timora.nativeapp.data.TimoraApi
import com.timora.nativeapp.data.ApiException
import com.timora.nativeapp.data.KeystoreStore
import com.timora.nativeapp.data.text
import kotlinx.coroutines.CancellationException
import kotlinx.coroutines.Dispatchers
import kotlinx.coroutines.launch
import kotlinx.coroutines.withContext
import org.json.JSONArray
import org.json.JSONObject
import java.time.LocalDate
import kotlin.math.ceil
import java.util.UUID

private data class StudyCard(val word: String, val translation: String) {
    fun json() = JSONObject().put("word", word).put("translation", translation)
    val reviewKey: String by lazy {
        java.security.MessageDigest.getInstance("SHA-256").digest("${word.length}:$word$translation".toByteArray())
            .joinToString("") { "%02x".format(it) }
    }
}

private data class StudyDeck(val id: String, val cards: List<StudyCard>, val canDelete: Boolean)

private data class PracticeLesson(val lesson: String, val institution: String, val group: String, val personal: Boolean = false) {
    val draftKey = "$institution|$group|$lesson"

    fun request(): JSONObject = JSONObject().put("lesson", lesson).apply {
        if (personal) put("personal", true)
        else put("expectedInstitution", institution).put("expectedGroup", group)
    }
}

private fun JSONArray?.objects(): List<JSONObject> =
    if (this == null) emptyList() else (0 until length()).mapNotNull(::optJSONObject)

private fun JSONArray?.cards(): List<StudyCard> =
    objects().map { StudyCard(it.getString("word"), it.getString("translation")) }

@Composable
internal fun LessonPracticeActions(api: TimoraApi, lesson: Lesson, day: LocalDate, institution: String, group: String,
                                   compact: Boolean = false, onHero: Boolean = false) {
    val target = PracticeLesson("$day|${lesson.start}|${lesson.name.take(350)}", institution, group)
    val context = LocalContext.current
    val scope = rememberCoroutineScope()
    var decks by remember(target) { mutableStateOf(emptyList<StudyDeck>()) }
    var open by remember(target) { mutableStateOf("") }
    var selected by remember(target) { mutableStateOf<StudyDeck?>(null) }
    var removal by remember(target) { mutableStateOf<StudyDeck?>(null) }
    var error by remember(target) { mutableStateOf("") }
    var addMenu by remember(target) { mutableStateOf(false) }
    var deckMenu by remember(target) { mutableStateOf(false) }
    val tint = if (onHero) Color.White else TimoraColors.ink
    suspend fun refresh() {
        try {
            decks = api.app("study-practice/list", target.request().put("metadata", true), readOnly = true)
                .optJSONArray("items").objects().map {
                    StudyDeck(it.getString("id"), it.optJSONArray("cards").cards(), it.optBoolean("canDelete"))
                }
        } catch (cancelled: CancellationException) { throw cancelled }
        catch (_: Exception) { }
    }
    LaunchedEffect(target) { refresh() }
    Row(verticalAlignment = Alignment.CenterVertically) {
        Box {
            if (compact) {
                IconButton(onClick = { addMenu = true }) { Icon(Icons.Outlined.Add, "Карточки и тест", tint = tint) }
            } else {
                TextButton(onClick = { addMenu = true }) {
                    Icon(Icons.Outlined.Add, null, tint = tint)
                    Text("Карточки и тест", color = tint)
                }
            }
            DropdownMenu(expanded = addMenu, onDismissRequest = { addMenu = false }) {
                DropdownMenuItem(text = { Text("Карточки для заучивания") }, onClick = { addMenu = false; open = "cards" })
                DropdownMenuItem(text = { Text("Подготовка к тесту") }, onClick = { addMenu = false; open = "quiz" })
            }
        }
        if (decks.isNotEmpty()) Box {
            IconButton(onClick = { deckMenu = true }) { Icon(Icons.Outlined.Style, "Карточки группы", tint = tint) }
            DropdownMenu(expanded = deckMenu, onDismissRequest = { deckMenu = false }) {
                decks.forEachIndexed { index, deck ->
                    DropdownMenuItem(text = { Text("Открыть набор ${index + 1}") }, onClick = {
                        deckMenu = false
                        scope.launch {
                            try {
                                val response = api.app("study-practice/get",
                                    target.request().put("id", deck.id), readOnly = true)
                                val cards = response.optJSONArray("cards").cards()
                                if (cards.isNotEmpty()) { selected = deck.copy(cards = cards); open = "cards" }
                            } catch (cancelled: CancellationException) { throw cancelled }
                            catch (e: Exception) { error = e.message ?: "Не удалось открыть набор." }
                        }
                    })
                    if (deck.canDelete) DropdownMenuItem(text = { Text("Удалить набор ${index + 1}") }, onClick = {
                        deckMenu = false; removal = deck
                    })
                }
            }
        }
    }
    val close = { open = ""; selected = null; scope.launch { refresh() }; Unit }
    if (open == "cards") {
        val prefs = remember(context) { context.getSharedPreferences("practice-cards", 0) }
        CardPractice(api, target, prefs, selected, close)
    }
    if (open == "quiz") QuizPractice(api, close)
    removal?.let { deck ->
        AlertDialog(onDismissRequest = { removal = null }, title = { Text("Удалить набор у всей группы?") },
            confirmButton = { TextButton(onClick = {
                removal = null
                scope.launch {
                    try {
                        api.app("study-practice/remove", target.request().put("id", deck.id))
                        refresh()
                    } catch (cancelled: CancellationException) { throw cancelled }
                    catch (e: Exception) { error = e.message ?: "Не удалось удалить набор." }
                }
            }) { Text("Удалить", color = TimoraColors.critical) } },
            dismissButton = { TextButton(onClick = { removal = null }) { Text("Отмена") } })
    }
    if (error.isNotBlank()) AlertDialog(onDismissRequest = { error = "" }, title = { Text("Карточки") },
        text = { Text(error) }, confirmButton = { TextButton(onClick = { error = "" }) { Text("Закрыть") } })
}

private data class LibraryDeck(
    val id: String, val title: String, val lesson: String, val lessonName: String,
    val count: Int, val personal: Boolean, val canDelete: Boolean,
) {
    val name get() = title.ifBlank { lessonName.ifBlank { "Карточки" } }
    fun target(institution: String, group: String) =
        if (personal) PracticeLesson("personal", "", "", personal = true) else PracticeLesson(lesson, institution, group)

    companion object {
        fun from(item: JSONObject) = LibraryDeck(item.text("id"), item.text("title"), item.text("lesson"),
            item.text("lessonName"), item.optInt("count"), item.optBoolean("personal"), item.optBoolean("canDelete"))
    }
}

@Composable
internal fun PracticeLibraryScreen(api: TimoraApi, institution: String, group: String, back: () -> Unit) {
    val context = LocalContext.current
    val scope = rememberCoroutineScope()
    val prefs = remember(context) { context.getSharedPreferences("practice-cards", 0) }
    var owner by remember { mutableStateOf("") }
    var search by remember { mutableStateOf("") }
    val cache = remember(context) { KeystoreStore(context) }
    var decks by remember(institution, group) { mutableStateOf<List<LibraryDeck>?>(null) }
    var current by remember(institution, group) { mutableStateOf<Pair<LibraryDeck, StudyDeck>?>(null) }
    var remove by remember(institution, group) { mutableStateOf<LibraryDeck?>(null) }
    var create by remember { mutableStateOf(false) }
    var busy by remember { mutableStateOf(false) }
    var error by remember { mutableStateOf<String?>(null) }
    fun decode(raw: JSONArray?) = raw.objects().map(LibraryDeck::from).filter { it.id.matches(Regex("[a-f0-9]{32}")) }
    suspend fun refresh() {
        owner = api.session.deviceId()
        val key = "practice.feed:$owner:$institution:$group"
        if (decks == null) decks = withContext(Dispatchers.IO) {
            runCatching { cache.get(key)?.let { decode(JSONArray(it)) } }.getOrNull()
        }
        val fresh = api.app("study-practice/all", readOnly = true).optJSONArray("items")
            ?: throw ApiException("Не удалось прочитать список наборов")
        decks = decode(fresh)
        withContext(Dispatchers.IO) { runCatching { cache.put(key, fresh.toString()) } }
    }
    suspend fun task(block: suspend () -> Unit) {
        if (busy) return
        busy = true
        error = null
        try { block() }
        catch (failure: ApiException) { error = failure.message }
        finally { busy = false }
    }
    LaunchedEffect(institution, group) { task { refresh() } }
    ScreenPage("Карточки", onBack = back) {
        item { TimoraPrimaryButton("Новый личный набор", { create = true }, icon = Icons.Outlined.Add, isDisabled = owner.isEmpty()) }
        if (decks.orEmpty().isNotEmpty()) item {
            TimoraTextField(search, { search = it.take(100) }, "Набор или пара")
        }
        error?.let { failure -> item { TimoraEmptyState("Не удалось обновить карточки", message = failure,
            actionTitle = "Повторить", onAction = { scope.launch { task { refresh() } } }) } }
        if (decks == null && busy) item { TimoraSkeletonList(count = 2) }
        val visible = decks.orEmpty().filter {
            search.isBlank() || it.name.contains(search.trim(), ignoreCase = true) || it.lessonName.contains(search.trim(), ignoreCase = true)
        }
        if (!busy && error == null && visible.isEmpty()) item { TimoraEmptyState(if (search.isBlank()) "Наборов пока нет" else "Наборы не найдены") }
        items(visible, key = { it.id }) { row ->
            Column {
                TimoraRow(row.name, subtitle = if (row.personal) "Личный набор" else row.lessonName,
                    icon = Icons.Outlined.Style, trailingText = row.count.toString(), showsChevron = true, onTap = {
                        scope.launch { task {
                            val target = row.target(institution, group)
                            val key = "practice.deck:$owner:$institution:$group:${row.id}"
                            val cards = try {
                                val reply = api.app("study-practice/get", target.request().put("id", row.id), readOnly = true)
                                val fresh = reply.optJSONArray("cards") ?: throw ApiException("В наборе нет карточек")
                                withContext(Dispatchers.IO) { runCatching { cache.put(key, fresh.toString()) } }
                                fresh.cards()
                            } catch (failure: ApiException) {
                                if (!failure.offline) throw failure
                                withContext(Dispatchers.IO) {
                                    runCatching { cache.get(key)?.let { JSONArray(it).cards() } }.getOrNull()
                                } ?: throw failure
                            }
                            if (cards.isEmpty()) throw ApiException("В наборе нет карточек")
                            current = row to StudyDeck(row.id, cards, row.canDelete)
                        } }
                    })
                if (row.canDelete) TextButton(onClick = { remove = row }, enabled = !busy) {
                    Text("Удалить набор", color = TimoraColors.critical)
                }
            }
        }
        if (decks != null) item { TimoraSecondaryButton("Обновить", { scope.launch { task { refresh() } } }) }
    }
    current?.let { (meta, deck) ->
        CardPractice(api, meta.target(institution, group), prefs, deck, { current = null }, owner = owner)
    }
    if (create) PersonalDeckEditor(api, close = { create = false }) {
        create = false
        scope.launch { task { refresh() } }
    }
    remove?.let { row ->
        AlertDialog(onDismissRequest = { remove = null }, title = { Text("Удалить набор «${row.name}»?") },
            text = { Text(if (row.personal) "Карточки будут удалены из вашего аккаунта." else "Карточки будут удалены у всей группы.") },
            confirmButton = { TextButton(onClick = {
                remove = null
                scope.launch { task {
                    api.app("study-practice/remove", row.target(institution, group).request().put("id", row.id))
                    prefs.edit().remove("progress.$owner.${row.id}").apply()
                    decks = decks.orEmpty().filterNot { it.id == row.id }
                    withContext(Dispatchers.IO) {
                        runCatching {
                            cache.remove("practice.deck:$owner:$institution:$group:${row.id}")
                            cache.remove("practice.feed:$owner:$institution:$group")
                        }
                    }
                    refresh()
                } }
            }, enabled = !busy) { Text("Удалить", color = TimoraColors.critical) } },
            dismissButton = { TextButton(onClick = { remove = null }) { Text("Отмена") } })
    }
}

@Composable
private fun PersonalDeckEditor(api: TimoraApi, close: () -> Unit, saved: () -> Unit) {
    val scope = rememberCoroutineScope()
    var name by remember { mutableStateOf("") }
    var front by remember { mutableStateOf("") }
    var reverse by remember { mutableStateOf("") }
    var bulk by remember { mutableStateOf("") }
    var source by remember { mutableStateOf("") }
    var cards by remember { mutableStateOf<List<StudyCard>>(emptyList()) }
    var busy by remember { mutableStateOf(false) }
    var error by remember { mutableStateOf<String?>(null) }
    val id = remember { UUID.randomUUID().toString().replace("-", "") }

    fun run(block: suspend () -> Unit) {
        if (busy) return
        busy = true
        error = null
        scope.launch {
            try { block() }
            catch (failure: ApiException) { error = failure.message }
            finally { busy = false }
        }
    }
    PracticeDialog("Личный набор", { if (!busy) close() }) {
        Column(Modifier.weight(1f).verticalScroll(rememberScrollState()), verticalArrangement = Arrangement.spacedBy(10.dp)) {
            OutlinedTextField(name, { name = it.take(80) }, Modifier.fillMaxWidth(), label = { Text("Название набора") }, singleLine = true)
            OutlinedTextField(front, { front = it.take(500) }, Modifier.fillMaxWidth(), label = { Text("Слово") })
            OutlinedTextField(reverse, { reverse = it.take(500) }, Modifier.fillMaxWidth(), label = { Text("Перевод") })
            TextButton(onClick = { cards += StudyCard(front.trim(), reverse.trim()); front = ""; reverse = "" },
                enabled = front.isNotBlank() && reverse.isNotBlank() && cards.size < 100 && !busy) { Text("Добавить пару") }
            OutlinedTextField(bulk, { bulk = it.take(105_000) }, Modifier.fillMaxWidth(), label = { Text("Список: слово — перевод") }, minLines = 2)
            TextButton(onClick = {
                val rows = bulk.lineSequence().filter(String::isNotBlank).toList()
                val parsed = rows.mapNotNull { line ->
                    val pair = line.split(if ('\t' in line) "\t" else " — ", limit = 2).map(String::trim)
                    pair.takeIf { it.size == 2 && it.all { text -> text.length in 1..500 } }?.let { StudyCard(it[0], it[1]) }
                }
                if (parsed.size == rows.size && parsed.size + cards.size <= 100) { cards += parsed; bulk = ""; error = null }
                else error = "Проверьте список. Максимум 100 пар в наборе."
            }, enabled = bulk.isNotBlank() && !busy) { Text("Добавить список") }
            OutlinedTextField(source, { source = it.take(24_000) }, Modifier.fillMaxWidth(), label = { Text("Текст для генерации карточек") }, minLines = 2)
            TextButton(onClick = { run {
                val reply = api.app("study-practice/cards", JSONObject().put("text", source.trim()).put("count", minOf(10, 100 - cards.size))
                    .put("topic", name.trim()), timeout = 100)
                cards += reply.optJSONArray("cards").cards().take(100 - cards.size)
            } }, enabled = source.trim().length >= 30 && cards.size <= 95 && !busy) { Text("Сгенерировать карточки") }
            cards.forEachIndexed { index, card ->
                Row(verticalAlignment = Alignment.CenterVertically) {
                    TimoraRow(card.word, modifier = Modifier.weight(1f), subtitle = card.translation)
                    IconButton(onClick = { cards = cards.filterIndexed { i, _ -> i != index } }, enabled = !busy) {
                        Icon(Icons.Outlined.Close, "Удалить пару")
                    }
                }
            }
        }
        error?.let { Text(it, color = TimoraColors.critical) }
        TimoraPrimaryButton("Сохранить набор", {
            run {
                val body = PracticeLesson("personal", "", "", personal = true).request().put("id", id)
                    .put("title", name.trim()).put("cards", JSONArray(cards.map(StudyCard::json)))
                api.app("study-practice/publish", body)
                saved()
            }
        }, isLoading = busy, isDisabled = name.isBlank() || cards.isEmpty())
    }
}

@Composable
private fun PracticeDialog(title: String, close: () -> Unit, action: @Composable () -> Unit = {},
                           content: @Composable ColumnScope.() -> Unit) {
    Dialog(onDismissRequest = close, properties = DialogProperties(usePlatformDefaultWidth = false)) {
        Surface(Modifier.fillMaxSize(), color = TimoraColors.background) {
            Column(Modifier.fillMaxSize().safeDrawingPadding().padding(16.dp), verticalArrangement = Arrangement.spacedBy(12.dp)) {
                Row(Modifier.fillMaxWidth(), verticalAlignment = Alignment.CenterVertically) {
                    IconButton(onClick = close) { Icon(Icons.Outlined.Close, "Закрыть") }
                    Text(title, modifier = Modifier.weight(1f), style = TimoraText.title)
                    action()
                }
                content()
            }
        }
    }
}

@Composable
private fun CardPractice(api: TimoraApi, target: PracticeLesson, prefs: android.content.SharedPreferences,
                         shared: StudyDeck?, close: () -> Unit, owner: String = "") {
    val storageKey = target.draftKey
    val scope = rememberCoroutineScope()
    val draft = remember(storageKey) { runCatching { JSONObject(prefs.getString(storageKey, "{}").orEmpty()) }.getOrElse { JSONObject() } }
    val id = remember { shared?.id ?: draft.optString("id").ifBlank { UUID.randomUUID().toString().replace("-", "") } }
    val progressKey = "progress.${owner.ifEmpty { storageKey }}.$id"
    val reviews = remember(progressKey) {
        runCatching { JSONObject(prefs.getString(progressKey, "{}").orEmpty()) }.getOrElse { JSONObject() }
    }
    fun reviewOrder(deck: List<StudyCard>) = deck.shuffled().sortedBy { card -> reviews.optLong(card.reviewKey) }
    var cards by remember { mutableStateOf(shared?.cards ?: draft.optJSONArray("cards").cards()) }
    var round by remember { mutableStateOf(reviewOrder(cards)) }
    var position by remember { mutableIntStateOf(0) }
    var missed by remember { mutableStateOf(emptyList<StudyCard>()) }
    var memory by remember { mutableStateOf(false) }
    var flipped by remember { mutableStateOf(false) }
    var front by remember { mutableStateOf("") }
    var back by remember { mutableStateOf("") }
    var bulk by remember { mutableStateOf("") }
    var error by remember { mutableStateOf("") }
    var busy by remember { mutableStateOf(false) }
    var published by remember { mutableStateOf(false) }
    var moving by remember { mutableStateOf(false) }
    var practice by remember { mutableStateOf(false) }

    if (practice) {
        DeckPractice(cards) { practice = false }
        return
    }

    fun restart(next: List<StudyCard>) {
        round = next
        position = 0
        flipped = false
        missed = emptyList()
    }
    PracticeDialog("Карточки", close, action = {
        if (round.isNotEmpty()) TextButton(enabled = !moving, onClick = {
            memory = !memory
            restart(if (memory && missed.isNotEmpty()) missed else if (memory) reviewOrder(cards) else cards.shuffled())
        }) { Text(if (memory) "Обычный режим" else "Запоминание") }
    }) {
        if (round.isEmpty()) {
            Column(Modifier.weight(1f).verticalScroll(rememberScrollState()), verticalArrangement = Arrangement.spacedBy(10.dp)) {
                OutlinedTextField(front, { front = it }, Modifier.fillMaxWidth(), label = { Text("Слово") })
                OutlinedTextField(back, { back = it }, Modifier.fillMaxWidth(), label = { Text("Перевод") })
                val manual = StudyCard(front.trim(), back.trim())
                TextButton(onClick = {
                    cards = cards + manual; front = ""; back = ""
                }, enabled = manual.word.length in 1..500 && manual.translation.length in 1..500 && cards.size < 100) {
                    Text("Добавить пару · ${cards.size}")
                }
                OutlinedTextField(bulk, { bulk = it }, Modifier.fillMaxWidth(), label = { Text("Список: слово — перевод") }, minLines = 4)
                Button(onClick = {
                    val lines = bulk.lineSequence().filter { it.isNotBlank() }.toList()
                    val parsed = lines.mapNotNull { line ->
                        val parts = line.split(if ('\t' in line) "\t" else " — ", limit = 2).map(String::trim)
                        if (parts.size == 2 && parts.all { it.length in 1..500 }) StudyCard(parts[0], parts[1]) else null
                    }
                    val next = cards + listOfNotNull(manual.takeIf { front.isNotBlank() || back.isNotBlank() }) + parsed
                    if (parsed.size != lines.size || next.size !in 1..100 ||
                        next.any { it.word.length !in 1..500 || it.translation.length !in 1..500 }) {
                        error = "Проверьте слова, переводы и формат списка. Максимум 100 пар."
                    } else {
                        cards = next
                        prefs.edit().putString(storageKey, JSONObject().put("id", id)
                            .put("cards", JSONArray(next.map { it.json() })).toString()).apply()
                        error = ""; restart(cards)
                    }
                }) { Text("Сделать карточки") }
            }
        } else {
            LinearProgressIndicator(progress = { position.toFloat() / round.size }, modifier = Modifier.fillMaxWidth())
            Text("$position из ${round.size}")
            if (position >= round.size) {
                Spacer(Modifier.weight(1f))
                Text("Раунд завершён", style = TimoraText.title)
                Text("На повторение: ${missed.size}")
                Button(onClick = { restart(if (memory && missed.isNotEmpty()) missed else cards) }) { Text("Начать ещё раз") }
                Spacer(Modifier.weight(1f))
            } else {
                val card = round[position]
                SwipeStudyCard(card, flipped, position, { flipped = !flipped }, { moving = it }, Modifier.weight(1f)) { known ->
                    if (!known) missed = missed + card
                    reviews.put(card.reviewKey, System.currentTimeMillis() + if (known) 86_400_000 else 600_000)
                    prefs.edit().putString(progressKey, reviews.toString()).apply()
                    flipped = false
                    position++
                }
            }
            OutlinedButton(enabled = !moving, onClick = { practice = true }) { Text("Проверить себя") }
            if (shared == null) Button(enabled = !busy && !published, onClick = {
                busy = true
                scope.launch {
                    try {
                        api.app("study-practice/publish", target.request().put("id", id)
                            .put("cards", JSONArray(cards.map { it.json() })))
                        published = true
                    } catch (cancelled: CancellationException) { throw cancelled }
                    catch (e: Exception) { error = e.message ?: "Не удалось опубликовать карточки." }
                    finally { busy = false }
                }
            }) { Text(if (published) "Доступно группе" else "Показать всей группе") }
        }
        if (error.isNotBlank()) Text(error, color = TimoraColors.critical)
    }
}

private data class DeckPrompt(val card: StudyCard, val proposed: String? = null) {
    val isTrue: Boolean get() = proposed == card.translation
}

private fun studyAnswer(text: String): String = text.trim().lowercase()
    .replace(Regex("\\s+"), " ")
    .trimEnd('.', '!', '?')
    .trimEnd()

@Composable
private fun DeckPractice(cards: List<StudyCard>, close: () -> Unit) {
    var round by remember { mutableStateOf(emptyList<DeckPrompt>()) }
    var position by remember { mutableIntStateOf(0) }
    var score by remember { mutableIntStateOf(0) }
    var answer by remember { mutableStateOf("") }
    var correct by remember { mutableStateOf<Boolean?>(null) }
    val scroll = rememberScrollState()
    val focus = LocalFocusManager.current
    LaunchedEffect(position) { scroll.scrollTo(0) }

    fun start(withStatements: Boolean) {
        round = cards.shuffled().mapIndexed { index, card ->
            if (!withStatements) return@mapIndexed DeckPrompt(card)
            val actual = cards.filter { it.word.equals(card.word, ignoreCase = true) }
                .map { studyAnswer(it.translation) }.toSet()
            val alternate = cards.filter { studyAnswer(it.translation) !in actual }.randomOrNull()
            DeckPrompt(card, if (index % 2 == 0) card.translation else alternate?.translation ?: card.translation)
        }
        position = 0
        score = 0
        answer = ""
        correct = null
    }
    fun grade(right: Boolean) {
        correct = right
        if (right) score++
    }

    PracticeDialog("Проверка по карточкам", close) {
        Column(Modifier.weight(1f).verticalScroll(scroll), verticalArrangement = Arrangement.spacedBy(12.dp)) {
            val current = round.getOrNull(position)
            if (round.isEmpty()) {
                Button(onClick = { start(false) }) { Text("Ввести перевод") }
                OutlinedButton(onClick = { start(true) }) { Text("Верно или неверно") }
            } else if (current == null) {
                Text("Верных ответов: $score из ${round.size}", style = TimoraText.title)
                Button(onClick = { round = emptyList() }) { Text("Выбрать режим") }
            } else {
                LinearProgressIndicator(progress = { position.toFloat() / round.size }, modifier = Modifier.fillMaxWidth())
                Text("Вопрос ${position + 1} из ${round.size}", style = TimoraText.caption)
                Text(current.card.word, style = TimoraText.title)
                if (current.proposed == null) {
                    OutlinedTextField(answer, { answer = it }, Modifier.fillMaxWidth(), label = { Text("Перевод") },
                        readOnly = correct != null, singleLine = true)
                    if (correct == null) Button(enabled = answer.isNotBlank(), onClick = {
                        val normalized = studyAnswer(answer)
                        val accepted = cards.any { it.word.equals(current.card.word, ignoreCase = true) &&
                            studyAnswer(it.translation) == normalized }
                        focus.clearFocus()
                        grade(accepted)
                    }) { Text("Проверить ответ") }
                } else {
                    Text(current.proposed)
                    if (correct == null) Row(horizontalArrangement = Arrangement.spacedBy(8.dp)) {
                        OutlinedButton(onClick = { grade(current.isTrue) }) { Text("Верно") }
                        OutlinedButton(onClick = { grade(!current.isTrue) }) { Text("Неверно") }
                    }
                }
                correct?.let { right ->
                    Text(if (right) "Верно" else "Неверно", color = if (right) TimoraColors.positive else TimoraColors.critical)
                    Text("Перевод: ${current.card.translation}", color = TimoraColors.positive)
                    Button(onClick = { position++; answer = ""; correct = null }) { Text("Далее") }
                }
            }
        }
    }
}

@Composable
private fun SwipeStudyCard(card: StudyCard, flipped: Boolean, index: Int, flip: () -> Unit, onMoving: (Boolean) -> Unit,
                           modifier: Modifier, answer: (Boolean) -> Unit) {
    val scope = rememberCoroutineScope()
    val latestAnswer by rememberUpdatedState(answer)
    var offset by remember(index) { mutableFloatStateOf(0f) }
    var animating by remember(index) { mutableStateOf(false) }
    val flipAngle by androidx.compose.animation.core.animateFloatAsState(if (flipped) 180f else 0f, label = "card flip")
    Column(modifier.fillMaxWidth(), verticalArrangement = Arrangement.spacedBy(12.dp)) {
        BoxWithConstraints(Modifier.fillMaxWidth().weight(1f)) {
            val width = with(LocalDensity.current) { maxWidth.toPx() }
            val threshold = (width * .23f).coerceIn(55f, 130f)
            fun settle(known: Boolean?) {
                if (animating) return
                animating = true
                onMoving(true)
                scope.launch {
                    try {
                        val target = known?.let { if (it) width * 1.35f else -width * 1.35f } ?: 0f
                        val animation = Animatable(offset)
                        animation.animateTo(target, if (known == null) spring() else tween(240)) { offset = value }
                        if (known != null) latestAnswer(known)
                    } finally {
                        offset = 0f
                        animating = false
                        onMoving(false)
                    }
                }
            }
            val shape = RoundedCornerShape(24.dp)
            val outline = when {
                offset > 0 -> TimoraColors.positive
                offset < 0 -> TimoraColors.critical
                else -> TimoraColors.border
            }
            Surface(Modifier.fillMaxSize().graphicsLayer {
                val progress = (kotlin.math.abs(offset) / width.coerceAtLeast(1f)).coerceIn(0f, 1f)
                scaleX = .95f + progress * .05f
                scaleY = scaleX
                translationY = 10.dp.toPx() * (1 - progress)
            }, shape = shape, color = TimoraColors.surfaceMuted) {}
            Surface(
                onClick = { if (!animating && offset == 0f) flip() },
                modifier = Modifier.fillMaxSize().testTag("study-card")
                    .graphicsLayer { translationX = offset; rotationZ = (offset / 18).coerceIn(-15f, 15f) }
                    .border(if (offset == 0f) 1.dp else 3.dp, outline, shape)
                    .pointerInput(index, width) {
                        detectHorizontalDragGestures(
                            onDragEnd = { settle(offset.takeIf { kotlin.math.abs(it) >= threshold }?.let { it > 0 }) },
                            onDragCancel = { settle(null) },
                        ) { change, delta ->
                            if (!animating) { change.consume(); offset += delta }
                        }
                    }, shape = shape, color = TimoraColors.surface,
            ) {
                Box(Modifier.fillMaxSize().padding(16.dp)) {
                    if (offset != 0f) Text(if (offset > 0) "Знаю" else "Не знаю",
                        Modifier.align(if (offset > 0) Alignment.TopStart else Alignment.TopEnd), color = outline)
                    Box(Modifier.align(Alignment.Center).graphicsLayer {
                        rotationY = if (flipAngle < 90f) flipAngle else flipAngle - 180f
                        cameraDistance = 14 * density
                    }) {
                        Text(if (flipAngle < 90f) card.word else card.translation, style = TimoraText.title)
                    }
                }
            }
            // Тап остаётся доступным для тех, кто пользуется TalkBack.
            Row(Modifier.align(Alignment.BottomCenter).padding(bottom = 8.dp), horizontalArrangement = Arrangement.spacedBy(12.dp)) {
                OutlinedButton(onClick = { settle(false) }, enabled = !animating) { Text("Не знаю") }
                OutlinedButton(onClick = { settle(true) }, enabled = !animating) { Text("Знаю") }
            }
        }
    }
}

private data class StudyQuestion(val prompt: String, val options: List<String>, val correct: Int)

@Composable
internal fun QuizPractice(api: TimoraApi, close: () -> Unit) {
    val context = LocalContext.current
    val scope = rememberCoroutineScope()
    var source by remember { mutableStateOf("") }
    var file by remember { mutableStateOf<android.net.Uri?>(null) }
    var questions by remember { mutableStateOf(emptyList<StudyQuestion>()) }
    var position by remember { mutableIntStateOf(0) }
    var correct by remember { mutableIntStateOf(0) }
    var selected by remember { mutableIntStateOf(-1) }
    var busy by remember { mutableStateOf(false) }
    var error by remember { mutableStateOf("") }
    val picker = rememberLauncherForActivityResult(ActivityResultContracts.OpenDocument()) {
        if (it != null) { file = it; error = "" }
    }
    fun reset() { position = 0; correct = 0; selected = -1 }
    val scroll = rememberScrollState()
    LaunchedEffect(position) { scroll.scrollTo(0) }
    PracticeDialog("Подготовка к тесту", close) {
        Column(Modifier.weight(1f).verticalScroll(scroll), verticalArrangement = Arrangement.spacedBy(10.dp)) {
            if (questions.isEmpty()) {
                OutlinedTextField(source, { source = it }, Modifier.fillMaxWidth(), label = { Text("Тема, вопросы или конспект") }, minLines = 4)
                OutlinedButton(enabled = !busy, onClick = { picker.launch(arrayOf("application/pdf")) }) {
                    Text(if (file == null) "Загрузить PDF" else "Заменить PDF")
                }
                if (file != null) TextButton(enabled = !busy, onClick = { file = null }) { Text("Убрать PDF") }
                Text("ИИ составит тренировочный тест. Ответы могут содержать ошибки.", style = TimoraText.caption)
                if (source.length > 18000) Text("Сократите материал до 18 000 символов.", color = TimoraColors.critical)
                Button(enabled = !busy && (source.isNotBlank() || file != null) && source.length <= 18000, onClick = {
                    val material = source.trim()
                    val document = file
                    busy = true
                    error = ""
                    scope.launch {
                        try {
                            val body = withContext(Dispatchers.IO) {
                                JSONObject().put("text", material).apply {
                                    if (document != null) put("pdf", context.contentResolver.openInputStream(document)?.use { input ->
                                        val limit = 6 * 1024 * 1024
                                        val output = java.io.ByteArrayOutputStream()
                                        val buffer = ByteArray(8192)
                                        while (true) {
                                            val count = input.read(buffer)
                                            if (count < 0) break
                                            require(output.size() + count <= limit) { "Выберите PDF до 6 МБ." }
                                            output.write(buffer, 0, count)
                                        }
                                        Base64.encodeToString(output.toByteArray(), Base64.NO_WRAP)
                                    } ?: error("Не удалось открыть PDF."))
                                }
                            }
                            questions = api.app("study-practice/quiz", body, timeout = 90).optJSONArray("questions").objects().map {
                                val options = it.getJSONArray("options")
                                StudyQuestion(it.getString("prompt"), (0 until options.length()).map(options::getString), it.getInt("correct"))
                            }
                            if (questions.isEmpty()) error = "Сервер не вернул вопросы."
                            reset()
                        } catch (cancelled: CancellationException) { throw cancelled }
                        catch (e: Exception) { error = e.message ?: "Не удалось составить тест." }
                        finally { busy = false }
                    }
                }) { Text("Составить тест") }
                if (busy) LinearProgressIndicator(Modifier.fillMaxWidth())
            } else {
                LinearProgressIndicator(progress = { correct.toFloat() / questions.size }, modifier = Modifier.fillMaxWidth())
                val readiness = ceil(correct * 5.0 / questions.size).toInt().coerceIn(1, 5)
                Text(if (position == 0 && selected < 0) "Готовность: —" else "Готовность: $readiness/5")
                Text("Верных ответов: $correct из ${questions.size}", color = TimoraColors.inkSecondary)
                val question = questions.getOrNull(position)
                if (question == null) {
                    Text("Тест завершён", style = TimoraText.title)
                    Button(onClick = ::reset) { Text("Пройти снова") }
                    TextButton(onClick = { questions = emptyList(); reset() }) { Text("Задать новую тему") }
                } else {
                    Text("Вопрос ${position + 1} из ${questions.size}", style = TimoraText.caption)
                    Text(question.prompt, style = TimoraText.title)
                    question.options.forEachIndexed { index, option ->
                        val status = when {
                            selected >= 0 && index == question.correct -> "Верный ответ"
                            selected == index -> "Неверный ответ"
                            else -> ""
                        }
                        val outline = when (status) {
                            "Верный ответ" -> TimoraColors.positive
                            "Неверный ответ" -> TimoraColors.critical
                            else -> TimoraColors.border
                        }
                        Surface(onClick = { if (selected < 0) { selected = index; if (index == question.correct) correct++ } },
                            modifier = Modifier.fillMaxWidth().heightIn(min = 48.dp)
                                .border(if (status.isEmpty()) 1.dp else 2.dp, outline, RoundedCornerShape(14.dp)),
                            color = TimoraColors.surface, shape = RoundedCornerShape(14.dp)) {
                            Column(Modifier.padding(12.dp)) {
                                Text(option, color = TimoraColors.ink)
                                if (status.isNotEmpty()) Text(status, color = outline, style = TimoraText.caption)
                            }
                        }
                    }
                    if (selected >= 0) Button(onClick = { position++; selected = -1 }) {
                        Text(if (position + 1 == questions.size) "Показать результат" else "Следующий вопрос")
                    }
                }
            }
            if (error.isNotBlank()) Text(error, color = TimoraColors.critical)
        }
    }
}
