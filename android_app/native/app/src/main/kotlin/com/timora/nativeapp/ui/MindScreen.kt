package com.timora.nativeapp.ui

import android.app.Activity
import android.content.ClipData
import android.content.ClipboardManager
import android.content.ContentResolver
import android.content.Context
import android.content.Intent
import android.net.Uri
import android.provider.OpenableColumns
import android.speech.RecognizerIntent
import android.util.Base64
import androidx.activity.compose.rememberLauncherForActivityResult
import androidx.activity.result.contract.ActivityResultContracts
import androidx.compose.foundation.layout.*
import androidx.compose.foundation.lazy.LazyColumn
import androidx.compose.foundation.lazy.items
import androidx.compose.foundation.lazy.rememberLazyListState
import androidx.compose.foundation.rememberScrollState
import androidx.compose.foundation.horizontalScroll
import androidx.compose.foundation.shape.CircleShape
import androidx.compose.foundation.shape.RoundedCornerShape
import androidx.compose.foundation.text.selection.SelectionContainer
import androidx.compose.material.icons.Icons
import androidx.compose.material.icons.automirrored.outlined.Send
import androidx.compose.material.icons.outlined.*
import androidx.compose.material3.*
import androidx.compose.runtime.*
import androidx.compose.runtime.saveable.rememberSaveable
import androidx.compose.ui.Alignment
import androidx.compose.ui.Modifier
import androidx.compose.ui.geometry.Offset
import androidx.compose.ui.graphics.Path
import androidx.compose.foundation.Canvas
import androidx.compose.ui.input.nestedscroll.NestedScrollConnection
import androidx.compose.ui.input.nestedscroll.NestedScrollSource
import androidx.compose.ui.input.nestedscroll.nestedScroll
import androidx.compose.ui.platform.LocalContext
import androidx.compose.ui.text.SpanStyle
import androidx.compose.ui.text.buildAnnotatedString
import androidx.compose.ui.text.font.FontFamily
import androidx.compose.ui.text.font.FontWeight
import androidx.compose.ui.text.withStyle
import androidx.compose.ui.unit.dp
import androidx.lifecycle.compose.collectAsStateWithLifecycle
import com.timora.nativeapp.data.*
import com.timora.nativeapp.state.*
import kotlinx.coroutines.CancellationException
import kotlinx.coroutines.Dispatchers
import kotlinx.coroutines.launch
import kotlinx.coroutines.withContext
import java.io.ByteArrayOutputStream
import java.time.Instant
import java.time.ZoneId
import java.time.format.DateTimeFormatter
import java.util.Locale

@Composable
internal fun MindMark(modifier: Modifier = Modifier, active: Boolean = true) {
    val tint = if (active) TimoraColors.positive else TimoraColors.inkSecondary
    Canvas(modifier) {
        val width = size.width
        val height = size.height
        val mark = Path().apply {
            moveTo(width * .12f, height * .77f)
            lineTo(width * .12f, height * .35f)
            cubicTo(width * .12f, height * .15f, width * .50f, height * .13f, width * .50f, height * .37f)
            cubicTo(width * .50f, height * .13f, width * .88f, height * .15f, width * .88f, height * .35f)
            lineTo(width * .88f, height * .77f)
            lineTo(width * .73f, height * .77f)
            lineTo(width * .73f, height * .41f)
            cubicTo(width * .73f, height * .28f, width * .57f, height * .28f, width * .57f, height * .41f)
            lineTo(width * .57f, height * .77f)
            lineTo(width * .43f, height * .77f)
            lineTo(width * .43f, height * .41f)
            cubicTo(width * .43f, height * .28f, width * .27f, height * .28f, width * .27f, height * .41f)
            lineTo(width * .27f, height * .77f)
            close()
        }
        drawPath(mark, tint)
    }
}

@Composable
internal fun MindScreen(store: MindStore) {
    val state by store.state.collectAsStateWithLifecycle()
    val context = LocalContext.current
    val scope = rememberCoroutineScope()
    var draft by rememberSaveable { mutableStateOf("") }
    var voiceDraft by rememberSaveable { mutableStateOf(false) }
    var files by remember { mutableStateOf<List<MindAttachment>>(emptyList()) }
    var loadingFiles by remember { mutableStateOf(false) }
    var localError by remember { mutableStateOf<String?>(null) }
    var modelsOpen by remember { mutableStateOf(false) }
    var clearOpen by remember { mutableStateOf(false) }
    var follow by remember { mutableStateOf(true) }
    val list = rememberLazyListState()
    val scroll = remember {
        object : NestedScrollConnection {
            override fun onPreScroll(available: Offset, source: NestedScrollSource): Offset {
                if (source == NestedScrollSource.UserInput && available.y > 0) follow = false
                return Offset.Zero
            }
        }
    }

    val picker = rememberLauncherForActivityResult(ActivityResultContracts.OpenMultipleDocuments()) { uris ->
        if (uris.isEmpty()) return@rememberLauncherForActivityResult
        val before = files
        if (before.size + uris.distinct().size > MindAttachmentCount) {
            localError = "Можно прикрепить до четырёх файлов"
            return@rememberLauncherForActivityResult
        }
        loadingFiles = true
        localError = null
        scope.launch {
            try {
                files = withContext(Dispatchers.IO) {
                    var bytesLeft = MindEncodedBytes - before.sumOf { it.encoded.length }
                    before + uris.distinct().map { uri ->
                        readMindAttachment(context.contentResolver, uri, bytesLeft).also { bytesLeft -= it.encoded.length }
                    }
                }
            } catch (error: CancellationException) {
                throw error
            } catch (error: ApiException) {
                localError = error.message
            } catch (_: Exception) {
                localError = "Не удалось открыть вложение"
            } finally {
                loadingFiles = false
            }
        }
    }

    val speech = rememberLauncherForActivityResult(ActivityResultContracts.StartActivityForResult()) { result ->
        if (result.resultCode == Activity.RESULT_OK) {
            result.data?.getStringArrayListExtra(RecognizerIntent.EXTRA_RESULTS)?.firstOrNull()
                ?.takeIf(String::isNotBlank)?.let {
                    draft = listOf(draft.trim(), it.trim()).filter(String::isNotBlank).joinToString(" ").take(12_000)
                    voiceDraft = true
                    localError = null
                }
        }
    }

    LaunchedEffect(store) { store.refresh() }
    LaunchedEffect(state.messages.lastOrNull()?.id, state.messages.lastOrNull()?.text, follow) {
        if (follow && state.messages.isNotEmpty()) list.scrollToItem(state.messages.size)
    }
    fun send() {
        if (store.send(draft, files, voiceDraft)) {
            draft = ""
            files = emptyList()
            voiceDraft = false
            localError = null
            follow = true
        }
    }

    if (clearOpen) {
        AlertDialog(onDismissRequest = { clearOpen = false }, title = { Text("Начать новый диалог?") },
            text = { Text("История этого диалога будет удалена с устройства.") },
            confirmButton = { TextButton(onClick = { store.clear(); localError = null; clearOpen = false }) { Text("Удалить историю") } },
            dismissButton = { TextButton(onClick = { clearOpen = false }) { Text("Отмена") } })
    }

    Box(Modifier.fillMaxSize(), contentAlignment = Alignment.TopCenter) {
        Column(Modifier.widthIn(max = 760.dp).fillMaxSize()) {
            Row(Modifier.fillMaxWidth().padding(horizontal = 16.dp, vertical = 6.dp),
                verticalAlignment = Alignment.CenterVertically) {
                MindMark(Modifier.size(32.dp))
                Column(Modifier.weight(1f).padding(start = 10.dp)) {
                    Text("Timora Mind", style = TimoraText.headline, color = TimoraColors.ink)
                    val status = when {
                        state.loading -> "Подключаемся"
                        state.capabilities?.enabled != true -> "Помощник недоступен"
                        state.remaining != null -> "Доступно запросов: ${state.remaining}"
                        else -> "Помощник для учёбы"
                    }
                    Text(status, style = TimoraText.caption, color = TimoraColors.inkSecondary)
                }
                IconButton(onClick = { clearOpen = true }, enabled = state.messages.isNotEmpty()) {
                    Icon(Icons.Outlined.EditNote, "Новый диалог", tint = TimoraColors.inkSecondary)
                }
            }
            HorizontalDivider(color = TimoraColors.border)
            Box(Modifier.weight(1f)) {
                if (state.messages.isEmpty()) {
                    LazyColumn(Modifier.fillMaxSize(), contentPadding = PaddingValues(20.dp),
                        verticalArrangement = Arrangement.spacedBy(12.dp)) {
                        item {
                            MindMark(Modifier.padding(top = 24.dp).size(64.dp))
                            Text("С чего начнём?", style = TimoraText.display, color = TimoraColors.ink,
                                modifier = Modifier.padding(vertical = 12.dp))
                        }
                        item { TimoraRow("Найти идею", icon = Icons.Outlined.Lightbulb, onTap = { draft = "Помоги найти идеи для " }) }
                        item { TimoraRow("Составить план", icon = Icons.Outlined.FormatListNumbered, onTap = { draft = "Составь план по теме " }) }
                        item { TimoraRow("Разобраться в теме", icon = Icons.Outlined.MenuBook, onTap = { draft = "Объясни простыми словами, как " }) }
                    }
                } else {
                    LazyColumn(Modifier.fillMaxSize().nestedScroll(scroll), list, contentPadding = PaddingValues(16.dp),
                        verticalArrangement = Arrangement.spacedBy(12.dp)) {
                        items(state.messages, key = { it.id }) { message ->
                            MindMessageCard(message, state.streaming && message.id == state.messages.lastOrNull()?.id)
                        }
                        item { Spacer(Modifier.height(2.dp)) }
                    }
                    if (!follow && list.canScrollForward) Box(Modifier.align(Alignment.BottomEnd).padding(12.dp)) {
                        FilledTonalIconButton(onClick = { follow = true }) { Icon(Icons.Outlined.ArrowDownward, "К последнему ответу") }
                    }
                }
            }
            val error = localError ?: state.error
            if (error != null) {
                Row(Modifier.fillMaxWidth().padding(horizontal = 16.dp), verticalAlignment = Alignment.CenterVertically) {
                    Text(error, style = TimoraText.caption, color = TimoraColors.critical, modifier = Modifier.weight(1f))
                    if (state.capabilities?.enabled != true && !state.loading) TextButton(onClick = store::refresh) { Text("Обновить") }
                }
            } else if (state.capabilities?.enabled == false) {
                TextButton(onClick = store::refresh, modifier = Modifier.padding(start = 10.dp)) { Text("Проверить подключение") }
            }
            Column(Modifier.fillMaxWidth().padding(horizontal = 12.dp)) {
                Row(verticalAlignment = Alignment.CenterVertically) {
                    Box {
                        TextButton(onClick = { modelsOpen = true }, enabled = !state.streaming && state.selectedModel != null) {
                            Text(state.selectedModel?.title ?: "Модель")
                            Icon(Icons.Outlined.ExpandMore, null, Modifier.size(18.dp))
                        }
                        DropdownMenu(modelsOpen, onDismissRequest = { modelsOpen = false }) {
                            state.capabilities?.models.orEmpty().forEach { model ->
                                DropdownMenuItem(text = { Text("${model.title} · ${model.cost}") },
                                    trailingIcon = { if (state.selectedModel?.id == model.id) Icon(Icons.Outlined.Check, "Выбрана") },
                                    onClick = { store.choose(model.id); modelsOpen = false })
                            }
                        }
                    }
                    if (loadingFiles) Text("Открываем вложения…", style = TimoraText.caption, color = TimoraColors.inkSecondary)
                    else if (state.remaining == 0) TextButton(onClick = store::refresh) { Text("Проверить лимит") }
                }
                if (files.isNotEmpty()) {
                    Row(Modifier.horizontalScroll(rememberScrollState()).padding(start = 4.dp),
                        horizontalArrangement = Arrangement.spacedBy(6.dp)) {
                        files.forEachIndexed { index, file ->
                            InputChip(false, onClick = { if (!loadingFiles) files = files.filterIndexed { i, _ -> i != index } },
                                label = { Text(file.name.take(28)) }, trailingIcon = { Icon(Icons.Outlined.Close, "Убрать вложение") })
                        }
                    }
                }
                val enough = (state.remaining ?: Int.MAX_VALUE) >= (state.selectedModel?.cost ?: 1)
                val canSend = state.ready && !loadingFiles && enough && state.selectedModel != null &&
                    state.capabilities?.enabled == true && (draft.trim().length >= 2 || files.isNotEmpty())
                Row(Modifier.padding(bottom = 5.dp), verticalAlignment = Alignment.CenterVertically) {
                    IconButton(onClick = { picker.launch(MindMimeTypes.toTypedArray()) },
                        enabled = state.capabilities?.attachments == true && !loadingFiles && !state.streaming && files.size < MindAttachmentCount) {
                        Icon(Icons.Outlined.Add, "Прикрепить фото или файл")
                    }
                    OutlinedTextField(draft, { draft = it.take(12_000); if (it.isEmpty()) voiceDraft = false },
                        Modifier.weight(1f), placeholder = { Text("Сообщение") }, shape = RoundedCornerShape(24.dp),
                        maxLines = 4, textStyle = TimoraText.body)
                    when {
                        state.streaming -> FilledIconButton(onClick = store::stop, modifier = Modifier.padding(start = 5.dp)) {
                            Icon(Icons.Outlined.Stop, "Остановить ответ")
                        }
                        draft.isNotBlank() || files.isNotEmpty() -> FilledIconButton(onClick = ::send,
                            enabled = canSend, modifier = Modifier.padding(start = 5.dp)) {
                            Icon(Icons.AutoMirrored.Outlined.Send, "Отправить")
                        }
                        else -> IconButton(onClick = {
                            val intent = Intent(RecognizerIntent.ACTION_RECOGNIZE_SPEECH)
                                .putExtra(RecognizerIntent.EXTRA_LANGUAGE_MODEL, RecognizerIntent.LANGUAGE_MODEL_FREE_FORM)
                                .putExtra(RecognizerIntent.EXTRA_LANGUAGE, Locale.getDefault().toLanguageTag())
                            runCatching { speech.launch(intent) }.onFailure { localError = "На устройстве недоступен голосовой ввод" }
                        }) { Icon(Icons.Outlined.Mic, "Продиктовать сообщение") }
                    }
                }
                Text("Mind может ошибаться", style = TimoraText.caption, color = TimoraColors.inkSecondary,
                    modifier = Modifier.padding(start = 8.dp, bottom = 8.dp))
            }
        }
    }
}

@Composable
private fun MindMessageCard(message: MindMessage, live: Boolean) {
    val context = LocalContext.current
    val tint = if (message.user) TimoraColors.lessonLecture else TimoraColors.positive
    val time = remember(message.time) {
        Instant.ofEpochMilli(message.time).atZone(ZoneId.systemDefault()).format(DateTimeFormatter.ofPattern("HH:mm"))
    }
    BoxWithConstraints(Modifier.fillMaxWidth(), contentAlignment = if (message.user) Alignment.CenterEnd else Alignment.CenterStart) {
        Surface(Modifier.widthIn(max = maxWidth * if (message.user) .88f else .96f),
            shape = RoundedCornerShape(20.dp), color = if (message.user) tint.copy(alpha = .11f) else TimoraColors.surface,
            border = androidx.compose.foundation.BorderStroke(1.dp, tint.copy(alpha = if (live) .55f else .24f))) {
            Column(Modifier.padding(horizontal = 15.dp, vertical = 10.dp), verticalArrangement = Arrangement.spacedBy(7.dp)) {
                Row(verticalAlignment = Alignment.CenterVertically, horizontalArrangement = Arrangement.spacedBy(8.dp)) {
                    if (!message.user) MindMark(Modifier.size(18.dp))
                    Text(if (message.user) "Вы" else "Mind", style = TimoraText.captionStrong, color = tint)
                    Text(time, style = TimoraText.caption, color = TimoraColors.inkSecondary)
                    if (message.voice) Icon(Icons.Outlined.Mic, "Голосовой ввод", Modifier.size(14.dp), TimoraColors.inkSecondary)
                }
                message.labels.forEach { label ->
                    Row(verticalAlignment = Alignment.CenterVertically, horizontalArrangement = Arrangement.spacedBy(6.dp)) {
                        Icon(Icons.Outlined.AttachFile, null, Modifier.size(16.dp), tint)
                        Text(label, style = TimoraText.caption, color = TimoraColors.inkSecondary)
                    }
                }
                if (message.text.isBlank() && live) {
                    LinearProgressIndicator(Modifier.width(72.dp), color = tint)
                    Text("Готовлю ответ", style = TimoraText.caption, color = TimoraColors.inkSecondary)
                } else if (message.text.isNotBlank()) {
                    SelectionContainer {
                        if (message.user) Text(message.text, style = TimoraText.body, color = TimoraColors.ink)
                        else MindMarkdown(message.text)
                    }
                }
                if (!message.user && !live && message.text.isNotBlank()) {
                    TextButton(onClick = {
                        context.getSystemService(ClipboardManager::class.java)
                            ?.setPrimaryClip(ClipData.newPlainText("Ответ Mind", message.text))
                    }, contentPadding = PaddingValues(horizontal = 2.dp)) {
                        Icon(Icons.Outlined.ContentCopy, null, Modifier.size(14.dp))
                        Spacer(Modifier.width(6.dp))
                        Text("Скопировать", style = TimoraText.captionStrong)
                    }
                }
            }
        }
    }
}

private val MindInline = Regex("\\*\\*([^*]+)\\*\\*|`([^`]+)`")
private val MindHeading = Regex("^#{1,6}\\s+")
private val MindBullet = Regex("^[-*]\\s+")

/** Render the supported Markdown as selectable Compose text. No executable HTML in chat. */
@Composable
internal fun MindMarkdown(text: String) {
    val tint = TimoraColors.positive
    val formatted = remember(text, tint) {
        buildAnnotatedString {
            var code = false
            text.lineSequence().forEach { raw ->
                if (raw.startsWith("```")) {
                    code = !code
                } else {
                    val heading = !code && MindHeading.containsMatchIn(raw)
                    val line = if (code) raw else raw.replaceFirst(MindHeading, "").replaceFirst(MindBullet, "• ")
                    when {
                        code -> withStyle(SpanStyle(fontFamily = FontFamily.Monospace, background = tint.copy(alpha = .12f))) { append(line) }
                        heading -> withStyle(SpanStyle(fontWeight = FontWeight.Bold)) { append(line) }
                        else -> {
                            var cursor = 0
                            MindInline.findAll(line).forEach { match ->
                                append(line.substring(cursor, match.range.first))
                                val bold = match.groups[1]?.value
                                if (bold != null) withStyle(SpanStyle(fontWeight = FontWeight.Bold)) { append(bold) }
                                else withStyle(SpanStyle(fontFamily = FontFamily.Monospace, color = tint)) { append(match.groupValues[2]) }
                                cursor = match.range.last + 1
                            }
                            append(line.substring(cursor))
                        }
                    }
                    append('\n')
                }
            }
        }
    }
    Text(formatted, style = TimoraText.body, color = TimoraColors.ink)
}

private val MindMimeTypes = listOf("image/jpeg", "image/png", "image/webp", "image/gif", "application/pdf", "text/plain",
    "application/vnd.openxmlformats-officedocument.wordprocessingml.document")

private fun readMindAttachment(resolver: ContentResolver, uri: Uri, encodedBudget: Int): MindAttachment {
    val mime = resolver.getType(uri)?.takeIf { it in MindMimeTypes }
        ?: throw ApiException("Поддерживаются изображения, PDF, TXT и DOCX")
    val name = resolver.query(uri, arrayOf(OpenableColumns.DISPLAY_NAME), null, null, null)?.use {
        if (it.moveToFirst()) it.getString(0)?.take(100) else null
    } ?: "Вложение"
    val limit = minOf(MindFileBytes, (encodedBudget / 4) * 3)
    val bytes = resolver.openInputStream(uri)?.use { stream ->
        val output = ByteArrayOutputStream()
        val buffer = ByteArray(32 * 1024)
        while (true) {
            val read = stream.read(buffer)
            if (read < 0) break
            if (output.size() + read > limit) throw ApiException("Файл слишком большой или превышен лимит вложений")
            output.write(buffer, 0, read)
        }
        output.toByteArray()
    } ?: throw ApiException("Не удалось открыть вложение")
    if (bytes.isEmpty()) throw ApiException("Вложение пустое")
    return MindAttachment(name, mime, Base64.encodeToString(bytes, Base64.NO_WRAP))
}
