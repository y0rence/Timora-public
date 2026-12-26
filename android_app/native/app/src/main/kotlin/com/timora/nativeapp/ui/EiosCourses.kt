package com.timora.nativeapp.ui

import android.net.Uri
import android.os.SystemClock
import android.text.TextUtils
import android.webkit.WebResourceRequest
import android.webkit.WebResourceResponse
import android.webkit.WebView
import android.webkit.WebViewClient
import androidx.activity.compose.BackHandler
import androidx.compose.foundation.layout.*
import androidx.compose.foundation.rememberScrollState
import androidx.compose.foundation.verticalScroll
import androidx.compose.foundation.lazy.items
import androidx.compose.foundation.text.selection.SelectionContainer
import androidx.compose.material.icons.Icons
import androidx.compose.material.icons.outlined.*
import androidx.compose.material3.*
import androidx.compose.runtime.*
import androidx.compose.runtime.saveable.rememberSaveable
import androidx.compose.ui.Alignment
import androidx.compose.ui.Modifier
import androidx.compose.ui.platform.LocalContext
import androidx.compose.ui.text.input.PasswordVisualTransformation
import androidx.compose.ui.unit.dp
import androidx.compose.ui.viewinterop.AndroidView
import androidx.core.text.HtmlCompat
import androidx.lifecycle.compose.collectAsStateWithLifecycle
import com.timora.nativeapp.data.*
import com.timora.nativeapp.state.TimoraViewModel
import kotlinx.coroutines.CancellationException
import kotlinx.coroutines.delay
import kotlinx.coroutines.launch
import kotlinx.coroutines.suspendCancellableCoroutine
import org.json.JSONArray
import org.json.JSONObject
import org.json.JSONTokener
import java.io.ByteArrayInputStream
import java.time.Instant
import java.time.ZoneId
import java.time.format.DateTimeFormatter
import kotlin.coroutines.resume

@Composable
internal fun EiosCoursesScreen(vm: TimoraViewModel, back: () -> Unit, navigate: (String) -> Unit) {
    var courses by rememberSaveable { mutableStateOf(false) }
    val load = remember(vm) { suspend { vm.eiosContent("work", json("force" to false)) } }
    EiosPage("ЭИОС СибГУТИ", back, load) { reply ->
        item {
            Row(horizontalArrangement = Arrangement.spacedBy(8.dp)) {
                TimoraChip("Задания и тесты", !courses, { courses = false })
                TimoraChip("Мои курсы", courses, { courses = true })
            }
        }
        if (reply.optBoolean("partial")) item { Text("ЭИОС вернула часть данных. Откройте список позже, чтобы обновить его.", color = TimoraColors.warning) }
        val rows = reply.objects(if (courses) "courses" else "items")
        if (rows.isEmpty()) item { TimoraEmptyState(if (courses) "Курсов пока нет" else "Заданий и тестов пока нет") }
        items(rows) { row ->
            if (courses) {
                val id = row.optInt("id")
                TimoraRow(row.text("name", row.text("fullName", row.text("fullname"))), icon = Icons.Outlined.MenuBook,
                    showsChevron = id > 0, onTap = { if (id > 0) navigate("eios-course:$id") })
            } else {
                val course = row.optInt("courseId")
                val module = row.optInt("cmid")
                val kind = if (row.text("kind") == "quiz") "quiz" else "assign"
                TimoraRow(row.text("title"), subtitle = listOf(row.text("course"), eiosDate(row.optLong("due")))
                    .filter(String::isNotBlank).joinToString(" · "), icon = if (kind == "quiz") Icons.Outlined.Quiz else Icons.Outlined.Assignment,
                    trailingText = row.text("statusText").takeIf(String::isNotBlank),
                    trailingTint = if (row.optBoolean("overdue")) TimoraColors.critical else TimoraColors.inkSecondary,
                    showsChevron = course > 0 && module > 0, onTap = {
                        if (course > 0 && module > 0) navigate("eios-module:$course:$module:$kind")
                    })
            }
        }
    }
}

@Composable
internal fun EiosCourseScreen(vm: TimoraViewModel, course: Int, back: () -> Unit, navigate: (String) -> Unit) {
    val load = remember(vm, course) { suspend { vm.eiosContent("course", json("course" to course)) } }
    EiosPage("Материалы курса", back, load) { reply ->
        val sections = reply.objects("sections")
        if (sections.isEmpty()) item { TimoraEmptyState("Материалов пока нет") }
        sections.forEach { section ->
            item {
                TimoraSectionTitle(section.text("name"))
                EiosText(section.text("summary"))
            }
            items(section.objects("modules")) { module ->
                val available = module.optBoolean("available", true)
                val id = module.optInt("id")
                TimoraRow(module.text("name"), subtitle = if (available) module.text("typeName") else module.text("restriction"),
                    icon = if (available) Icons.Outlined.Article else Icons.Outlined.Lock,
                    trailingText = if (module.optBoolean("completed")) "Выполнено" else null,
                    showsChevron = available && id > 0,
                    onTap = { if (available && id > 0) navigate("eios-module:$course:$id:${module.text("type")}") })
            }
        }
    }
}

@Composable
internal fun EiosModuleScreen(vm: TimoraViewModel, course: Int, module: Int, kind: String, tutor: Boolean, back: () -> Unit) {
    val context = LocalContext.current
    val args = remember(course, module) { json("course" to course, "cmid" to module) }
    val endpoint = when (kind) { "assign", "quiz" -> kind; "page", "book" -> "page"; else -> "module" }
    val site = remember(module, kind) {
        val path = kind.takeIf { it.matches(Regex("[a-z][a-z0-9_]{0,30}")) } ?: "resource"
        "https://eios.sibsutis.ru/mod/$path/view.php?id=$module"
    }
    fun openSite() = openExternal(context, site, vm::showError)
    if (endpoint == "quiz") {
        EiosQuizScreen(vm, args, tutor, back, ::openSite)
        return
    }
    val load = remember(vm, endpoint, args) { suspend { vm.eiosContent(endpoint, args) } }
    EiosPage(if (kind == "assign") "Задание ЭИОС" else "Материал ЭИОС", back, load) { reply ->
        val material = reply.optJSONObject("module") ?: reply
        item {
            TimoraSectionTitle(material.text("name"))
            EiosText(material.text("intro", material.text("description")))
            EiosText(material.text("html"))
        }
        if (endpoint == "assign") item {
            listOf(material.text("statusText", material.text("status")), material.text("gradingText", material.text("grading")),
                material.text("grade"), eiosDate(material.optLong("due"))).filter(String::isNotBlank).forEach {
                Text(it, color = TimoraColors.inkSecondary)
            }
            EiosText(material.text("feedback"))
        }
        items(material.objects("chapters")) { chapter ->
            TimoraSectionTitle(chapter.text("title"))
            EiosText(chapter.text("html"))
        }
        items(material.objects("files")) { file ->
            val url = vm.api.eiosFileUrl(file.text("url"))
            TimoraRow(file.text("name", "Файл"), icon = Icons.Outlined.Description, showsChevron = url != null,
                onTap = { if (url != null) openExternal(context, url, vm::showError) else vm.showError("Обновите материал, чтобы открыть файл") })
        }
        val link = material.text("link").takeIf { Uri.parse(it).scheme == "https" }
        if (link != null) item { TimoraSecondaryButton("Открыть ссылку", { openExternal(context, link, vm::showError) }) }
        item { TimoraSecondaryButton("Открыть в ЭИОС", ::openSite, icon = Icons.Outlined.OpenInNew) }
    }
}

@Composable
private fun EiosPage(title: String, back: () -> Unit, load: suspend () -> JSONObject,
                     content: androidx.compose.foundation.lazy.LazyListScope.(JSONObject) -> Unit) {
    var value by remember(load) { mutableStateOf<JSONObject?>(null) }
    var failure by remember(load) { mutableStateOf<String?>(null) }
    var revision by remember(load) { mutableIntStateOf(0) }
    LaunchedEffect(load, revision) {
        failure = null
        try { value = load() }
        catch (error: ApiException) { failure = error.message }
    }
    ScreenPage(title, onBack = back) {
        val reply = value
        val error = failure
        if (reply != null) content(reply)
        if (error != null) item {
            TimoraEmptyState("Не удалось загрузить ЭИОС", message = error, actionTitle = "Повторить", onAction = { revision++ })
        } else if (reply == null) item { TimoraSkeletonList(count = 3) }
        else item { TimoraSecondaryButton("Обновить", { revision++ }, icon = Icons.Outlined.Refresh) }
    }
}

private data class EiosAttemptPage(val result: JSONObject, val receivedAt: Long = SystemClock.elapsedRealtime()) {
    val progress get() = result.optJSONObject("attempt") ?: JSONObject()
    val questions get() = result.objects("questions")
    val page get() = progress.optInt("page")
    val next get() = progress.optInt("nextPage", -1)
    val pages get() = progress.optInt("pages")
    val end get() = result.optLong("endTime")
    val serverTime get() = result.optLong("now")
    val remaining get() = (end - serverTime - (SystemClock.elapsedRealtime() - receivedAt) / 1000).coerceAtLeast(0)
}

@Composable
private fun EiosQuizScreen(vm: TimoraViewModel, args: JSONObject, tutor: Boolean, back: () -> Unit, site: () -> Unit) {
    var page by remember(args) { mutableStateOf<EiosAttemptPage?>(null) }
    var review by remember(args) { mutableStateOf<JSONObject?>(null) }
    var pending by remember { mutableStateOf(false) }
    var failure by remember { mutableStateOf<String?>(null) }
    var password by remember { mutableStateOf("") }
    var action by remember { mutableStateOf<(() -> Unit)?>(null) }
    var finishDialog by remember { mutableStateOf(false) }
    var leaveDialog by remember { mutableStateOf(false) }
    var web by remember { mutableStateOf<WebView?>(null) }
    var loaded by remember { mutableStateOf(false) }
    val scope = rememberCoroutineScope()
    var quiz by remember(args) { mutableIntStateOf(0) }
    var attempt by remember(args) { mutableIntStateOf(0) }
    var sequential by remember(args) { mutableStateOf(false) }
    val setPassword = action

    fun run(block: suspend () -> Unit) {
        if (pending) return
        pending = true
        failure = null
        scope.launch {
            try { block() }
            catch (error: ApiException) { failure = error.message }
            finally { pending = false }
        }
    }
    fun loadPage(number: Int) = run {
        val result = vm.eiosContent("quiz/page", json("quiz" to quiz, "attempt" to attempt, "page" to number, "quiz_password" to password))
        loaded = false
        page = EiosAttemptPage(result)
    }
    fun save(goto: Int = -1, finish: Boolean = false, timeup: Boolean = false, leave: Boolean = false) {
        val current = page ?: return
        val view = web ?: return
        if (!loaded) return
        run {
            val answers = view.eiosAnswers()
            val reply = vm.eiosContent("quiz/save", json("quiz" to quiz, "attempt" to attempt, "page" to current.page,
                "quiz_password" to password, "data" to answers, "goto" to goto, "finish" to finish, "timeup" to timeup), readOnly = false)
            when {
                reply.optJSONObject("review") != null -> {
                    review = reply.optJSONObject("review")
                    page = null
                }
                leave -> back()
                reply.optJSONObject("page") != null -> {
                    loaded = false
                    page = EiosAttemptPage(reply.getJSONObject("page"))
                }
                finish -> throw ApiException("ЭИОС не подтвердила завершение теста. Проверьте состояние попытки.")
            }
        }
    }

    if (setPassword != null) {
        AlertDialog(onDismissRequest = { action = null; password = "" }, title = { Text("Пароль теста") },
            text = { OutlinedTextField(password, { password = it.take(200) }, label = { Text("Пароль") },
                singleLine = true, visualTransformation = PasswordVisualTransformation()) },
            confirmButton = { TextButton(onClick = { action = null; setPassword() }, enabled = password.isNotBlank()) { Text("Продолжить") } },
            dismissButton = { TextButton(onClick = { action = null; password = "" }) { Text("Отмена") } })
    }
    if (finishDialog) AlertDialog(onDismissRequest = { finishDialog = false }, title = { Text("Отправить ответы?") },
        text = { Text("После завершения попытки ответы можно будет только посмотреть, если преподаватель разрешил просмотр.") },
        confirmButton = { TextButton(onClick = { finishDialog = false; save(finish = true) }) { Text("Завершить тест") } },
        dismissButton = { TextButton(onClick = { finishDialog = false }) { Text("Продолжить тест") } })
    if (leaveDialog) AlertDialog(onDismissRequest = { leaveDialog = false }, title = { Text("Выйти из попытки?") },
        confirmButton = { TextButton(onClick = { leaveDialog = false; save(leave = true) }, enabled = loaded && !pending) { Text("Сохранить и выйти") } },
        dismissButton = { TextButton(onClick = { leaveDialog = false }) { Text("Остаться") } })

    val current = page
    val finished = review
    if (current != null) {
        BackHandler { if (!pending) leaveDialog = true }
        var remaining by remember(current) { mutableLongStateOf(current.remaining) }
        LaunchedEffect(current) {
            if (current.end <= 0 || current.serverTime <= 0) return@LaunchedEffect
            while (remaining > 0) { delay(1000); remaining = current.remaining }
        }
        var timeupSent by remember(current) { mutableStateOf(false) }
        LaunchedEffect(remaining, loaded, pending) {
            if (current.end > 0 && current.serverTime > 0 && remaining == 0L && loaded && !pending && !timeupSent) {
                timeupSent = true
                save(finish = true, timeup = true)
            }
        }
        Column(Modifier.fillMaxSize()) {
            TimoraTopBar("Тест ЭИОС", onBack = { if (!pending) leaveDialog = true })
            Row(Modifier.fillMaxWidth().padding(horizontal = 16.dp), verticalAlignment = Alignment.CenterVertically) {
                Text(if (current.pages > 0) "Страница ${current.page + 1} из ${current.pages}" else "Страница ${current.page + 1}",
                    Modifier.weight(1f), color = TimoraColors.ink, style = TimoraText.captionStrong)
                if (current.end > 0 && current.serverTime > 0) Text("%d:%02d".format(remaining / 60, remaining % 60),
                    color = if (remaining < 60) TimoraColors.critical else TimoraColors.ink)
            }
            if (pending) LinearProgressIndicator(Modifier.fillMaxWidth())
            failure?.let { Text(it, Modifier.padding(12.dp), color = TimoraColors.critical) }
            key(current) {
                EiosQuestionWeb(vm, current.questions, Modifier.fillMaxWidth().weight(1f), onReady = { web = it; loaded = true })
            }
            if (tutor) EiosTutorControl(vm, current.questions)
            Row(Modifier.fillMaxWidth().padding(8.dp), horizontalArrangement = Arrangement.SpaceEvenly) {
                if (!sequential && current.page > 0) TextButton(onClick = { save(goto = current.page - 1) },
                    enabled = loaded && !pending) { Text("Назад") }
                if (current.next > current.page) Button(onClick = { save(goto = current.next) },
                    enabled = loaded && !pending) { Text("Далее") }
                else Button(onClick = { finishDialog = true }, enabled = loaded && !pending) { Text("Завершить") }
            }
        }
        return
    }
    if (finished != null) {
        ScreenPage("Результат попытки", onBack = back) {
            item {
                val title = finished.text("grade").ifBlank { "Попытка завершена" }
                TimoraSectionTitle(title)
                EiosText(finished.text("message"))
            }
            if (finished.optBoolean("canReview", true)) items(finished.objects("questions")) { question ->
                TimoraSectionTitle("Вопрос ${question.text("number")}")
                EiosText(question.text("html"))
            }
        }
        return
    }

    val load = remember(vm, args) { suspend { vm.eiosContent("quiz", args) } }
    EiosPage("Тест ЭИОС", back, load) { data ->
        val item = data.optJSONObject("quiz") ?: JSONObject()
        val id = item.optInt("id")
        val resume = data.optInt("inProgress")
        val nativeQuiz = data.optBoolean("separateQuizPassword") && !data.optBoolean("sebRequired") && id > 0 &&
            (data.optJSONArray("unsupported")?.length() ?: 0) == 0
        item {
            TimoraSectionTitle(item.text("name"))
            EiosText(item.text("intro"))
            if (item.optInt("timeLimit") > 0) Text("Ограничение по времени: ${item.optInt("timeLimit") / 60} мин")
            if (pending) LinearProgressIndicator(Modifier.fillMaxWidth().padding(vertical = 8.dp))
            failure?.let { Text(it, color = TimoraColors.critical) }
        }
        val reasons = data.optJSONArray("reasons") ?: JSONArray()
        repeat(reasons.length()) { index -> item { EiosText(reasons.optString(index)) } }
        if (nativeQuiz && (resume > 0 || data.optBoolean("canAttempt"))) {
            item {
                TimoraPrimaryButton(if (resume > 0) "Продолжить попытку" else "Начать тест", {
                    quiz = id
                    sequential = item.optBoolean("sequential")
                    val start: () -> Unit = {
                        if (resume > 0) {
                            attempt = resume
                            loadPage(data.optInt("inProgressPage"))
                        } else run {
                            val started = vm.eiosContent("quiz/start", json("quiz" to id, "quiz_password" to password), readOnly = false)
                            attempt = started.optInt("attemptId")
                            if (attempt <= 0) throw ApiException("ЭИОС не подтвердила начало попытки")
                            page = EiosAttemptPage(vm.eiosContent("quiz/page",
                                json("quiz" to id, "attempt" to attempt, "page" to 0, "quiz_password" to password)))
                        }
                    }
                    if (data.optBoolean("needsPassword")) action = start else start()
                }, isDisabled = pending)
            }
        }
        items(data.objects("attempts")) { row ->
            val number = row.optInt("id")
            val canReview = data.optBoolean("canReview") && number > 0 && row.text("state") in setOf("finished", "abandoned")
            TimoraRow("Попытка ${row.optInt("number", row.optInt("attempt"))}", subtitle = row.text("grade"),
                icon = Icons.Outlined.History, showsChevron = canReview, onTap = {
                    if (canReview) run { review = vm.eiosContent("quiz/review", json("quiz" to id, "attempt" to number)) }
                })
        }
        item { TimoraSecondaryButton("Открыть в ЭИОС", site, icon = Icons.Outlined.OpenInNew) }
    }
}

@Composable
private fun EiosQuestionWeb(vm: TimoraViewModel, questions: List<JSONObject>, modifier: Modifier, onReady: (WebView) -> Unit) {
    val ink = if (TimoraColors.dark) "#f2f2f4" else "#141414"
    val background = if (TimoraColors.dark) "#101012" else "#f6f6f7"
    val colorScheme = if (TimoraColors.dark) "dark" else "light"
    val origin = vm.state.collectAsStateWithLifecycle().value.serverUrl.trimEnd('/')
        .takeIf { it.matches(Regex("https://[a-zA-Z0-9.-]+(:[0-9]+)?")) } ?: "https://mytimora.ru"
    val render = remember(questions, ink, background, origin) {
        val content = questions.joinToString("") {
            val label = listOf(it.text("number"), it.text("status")).filter(String::isNotBlank).joinToString(" · ")
            "<section><h2>${TextUtils.htmlEncode(label)}</h2>${it.text("html")}</section>"
        }
        """<!doctype html><html lang="ru"><head>
            <meta name="viewport" content="width=device-width,initial-scale=1">
            <meta http-equiv="Content-Security-Policy" content="default-src 'none'; script-src 'none'; img-src $origin data:; style-src 'unsafe-inline'; form-action 'none'; base-uri 'none'; frame-src 'none'">
            <style>
            :root { color-scheme:$colorScheme }
            body { color:$ink; background:$background; font:16px/1.45 system-ui,sans-serif; margin:14px; overflow-wrap:anywhere; }
            section { padding:12px; margin-bottom:12px; border:1px solid #80808075; border-radius:14px; }
            h2 { font-size:15px; margin-top:0; } img,table { max-width:100%; } img { height:auto; }
            label { cursor:pointer; } input,select,textarea { box-sizing:border-box; max-width:100%; margin:4px; font-size:16px; }
            input[type=radio],input[type=checkbox] { width:20px; height:20px; vertical-align:middle; }
            .answer > div { padding:6px 0; }
            </style></head><body>$content</body></html>"""
    }
    val currentOnReady by rememberUpdatedState(onReady)
    key(render) {
        AndroidView(
            factory = { context ->
                WebView(context).apply {
                    // The server strips scripts. A restrictive CSP and resource filter keep this form local.
                    settings.javaScriptEnabled = true
                    settings.allowFileAccess = false
                    settings.allowContentAccess = false
                    settings.domStorageEnabled = false
                    settings.cacheMode = android.webkit.WebSettings.LOAD_NO_CACHE
                    if (android.os.Build.VERSION.SDK_INT >= 26) {
                        importantForAutofill = android.view.View.IMPORTANT_FOR_AUTOFILL_NO_EXCLUDE_DESCENDANTS
                    }
                    webViewClient = object : WebViewClient() {
                        override fun shouldOverrideUrlLoading(view: WebView, request: WebResourceRequest) = true
                        override fun onPageFinished(view: WebView, url: String?) { currentOnReady(view) }
                        override fun shouldInterceptRequest(view: WebView, request: WebResourceRequest): WebResourceResponse? {
                            if (request.isForMainFrame && request.url.toString() == "$origin/") return null
                            val allowed = vm.api.eiosFileUrl(request.url.encodedPath.orEmpty())
                            if (request.method == "GET" && !request.isForMainFrame && allowed == request.url.toString()) return null
                            return WebResourceResponse("text/plain", "utf-8", ByteArrayInputStream(byteArrayOf()))
                        }
                    }
                    loadDataWithBaseURL("$origin/", render, "text/html", "UTF-8", null)
                }
            },
            modifier = modifier,
            onRelease = { it.stopLoading(); it.destroy() },
            update = {},
        )
    }
}

private suspend fun WebView.eiosAnswers(): JSONArray = suspendCancellableCoroutine { continuation ->
    evaluateJavascript(
        """(function() {
            const out = [];
            for (const field of document.querySelectorAll('input[name], select[name], textarea[name]')) {
                if (field.disabled || ['submit','button','reset','file'].includes(field.type)) continue;
                if (['radio','checkbox'].includes(field.type) && !field.checked) continue;
                if (field.multiple) {
                    for (const option of field.selectedOptions) out.push({name:field.name,value:option.value});
                } else out.push({name:field.name,value:field.value || ''});
            }
            return JSON.stringify(out);
        })()""".trimIndent(),
    ) { encoded ->
        if (continuation.isActive) {
            val answers = runCatching { JSONArray(JSONTokener(encoded).nextValue() as String) }
            continuation.resumeWith(answers.recoverCatching { throw ApiException("Не удалось прочитать ответы. Попробуйте ещё раз.") })
        }
    }
}

@Composable
private fun EiosTutorControl(vm: TimoraViewModel, questions: List<JSONObject>) {
    val available = questions.filter { it.optBoolean("supported", true) && !it.optBoolean("blocked") && it.text("html").isNotBlank() }
    if (available.isEmpty()) return
    var choice by remember(questions) { mutableStateOf<JSONObject?>(null) }
    var choose by remember { mutableStateOf(false) }
    var hint by remember(choice) { mutableStateOf<String?>(null) }
    var error by remember(choice) { mutableStateOf<String?>(null) }
    LaunchedEffect(choice) {
        val question = choice ?: return@LaunchedEffect
        val plain = HtmlCompat.fromHtml(question.text("html"), HtmlCompat.FROM_HTML_MODE_COMPACT).toString().trim()
        try {
            val result = vm.api.mindTutor(plain, emptyList(), "", vm.mind.state.value.selectedModel?.id.orEmpty())
            if (result.isBlank()) throw ApiException("Mind не вернула подсказку")
            hint = result
        } catch (failure: ApiException) { error = failure.message }
    }
    Box {
        TextButton(onClick = { if (available.size == 1) choice = available.first() else choose = true }) {
            Text("Подсказка Mind")
        }
        DropdownMenu(choose, onDismissRequest = { choose = false }) {
            available.forEachIndexed { index, question ->
                DropdownMenuItem(text = { Text("Вопрос ${question.text("number").ifBlank { (index + 1).toString() }}") },
                    onClick = { choose = false; choice = question })
            }
        }
    }
    if (choice != null) {
        AlertDialog(onDismissRequest = { choice = null }, title = { Text("Подсказка Mind") },
            text = {
                val value = hint
                val failure = error
                when {
                    value != null -> Column(Modifier.heightIn(max = 360.dp).verticalScroll(rememberScrollState())) { MindMarkdown(value) }
                    failure != null -> Text(failure, color = TimoraColors.critical)
                    else -> CircularProgressIndicator(Modifier.size(24.dp), strokeWidth = 2.dp)
                }
            }, confirmButton = { TextButton(onClick = { choice = null }) { Text("Закрыть") } })
    }
}

@Composable
private fun EiosText(html: String) {
    val plain = remember(html) { HtmlCompat.fromHtml(html, HtmlCompat.FROM_HTML_MODE_COMPACT).toString().trim() }
    if (plain.isNotEmpty()) SelectionContainer { Text(plain, style = TimoraText.body, color = TimoraColors.ink) }
}

private fun eiosDate(seconds: Long): String = if (seconds <= 0) "" else Instant.ofEpochSecond(seconds)
    .atZone(ZoneId.systemDefault()).format(DateTimeFormatter.ofPattern("dd.MM.yyyy HH:mm"))
