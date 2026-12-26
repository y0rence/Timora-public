package com.timora.nativeapp.ui

import android.graphics.Bitmap
import android.graphics.Color
import android.graphics.pdf.PdfRenderer
import android.net.Uri
import android.net.ConnectivityManager
import android.net.NetworkCapabilities
import android.os.ParcelFileDescriptor
import android.provider.OpenableColumns
import android.util.Base64
import androidx.activity.compose.BackHandler
import androidx.activity.compose.rememberLauncherForActivityResult
import androidx.activity.result.contract.ActivityResultContracts
import androidx.compose.foundation.Image
import androidx.compose.foundation.background
import androidx.compose.material.icons.Icons
import androidx.compose.material.icons.outlined.Delete
import androidx.compose.foundation.layout.*
import androidx.compose.foundation.pager.HorizontalPager
import androidx.compose.foundation.pager.rememberPagerState
import androidx.compose.foundation.rememberScrollState
import androidx.compose.foundation.text.KeyboardOptions
import androidx.compose.foundation.verticalScroll
import androidx.compose.material3.*
import androidx.compose.runtime.*
import androidx.compose.ui.Alignment
import androidx.compose.ui.Modifier
import androidx.compose.ui.graphics.asImageBitmap
import androidx.compose.ui.platform.LocalContext
import androidx.compose.ui.text.input.KeyboardType
import androidx.compose.ui.unit.dp
import com.timora.nativeapp.data.TimoraApi
import java.io.File
import java.util.UUID
import kotlinx.coroutines.CancellationException
import kotlinx.coroutines.CoroutineScope
import kotlinx.coroutines.CoroutineStart
import kotlinx.coroutines.Deferred
import kotlinx.coroutines.Dispatchers
import kotlinx.coroutines.SupervisorJob
import kotlinx.coroutines.async
import kotlinx.coroutines.cancelAndJoin
import kotlinx.coroutines.ensureActive
import kotlinx.coroutines.launch
import kotlinx.coroutines.withContext
import org.json.JSONArray
import org.json.JSONObject

internal data class Book(val id: String, val name: String, val file: File)

internal object BookDownloads {
    private const val RETENTION = 30L * 24 * 60 * 60 * 1000
    private val scope = CoroutineScope(SupervisorJob() + Dispatchers.IO)
    private val flights = mutableMapOf<File, Deferred<File>>()

    suspend fun get(book: Book, touch: Boolean = true, fetch: suspend () -> ByteArray): File {
        val target = book.file
        return withContext(Dispatchers.IO) {
            val job = synchronized(flights) {
                if (target.isFile && target.length() > 0) {
                    if (touch) target.setLastModified(System.currentTimeMillis())
                    return@withContext target
                }
                flights[target] ?: scope.async(start = CoroutineStart.LAZY) {
                    val bytes = fetch()
                    ensureActive()
                    require(bytes.size in 5..(24 * 1024 * 1024) && bytes.decodeToString(0, 5) == "%PDF-")
                    val temp = File.createTempFile("timora-", ".part", target.parentFile)
                    try {
                        temp.writeBytes(bytes)
                        ensureActive()
                        check(temp.renameTo(target)) { "Не удалось сохранить PDF" }
                    } finally {
                        temp.delete()
                    }
                    target
                }.also { pending ->
                    flights[target] = pending
                    pending.invokeOnCompletion { synchronized(flights) { flights.remove(target, pending) } }
                }
            }
            job.await()
        }
    }

    suspend fun delete(file: File) = withContext(Dispatchers.IO) {
        synchronized(flights) { flights[file] }?.cancelAndJoin()
        file.delete()
    }

    suspend fun prune(folder: File, prefix: String = "textbook-") = withContext(Dispatchers.IO) {
        val cutoff = System.currentTimeMillis() - RETENTION
        folder.listFiles()?.forEach { file ->
            synchronized(flights) {
                if (file.name.startsWith(prefix) && file.extension == "pdf" &&
                    file.lastModified() < cutoff && file !in flights) file.delete()
            }
        }
    }

    suspend fun eraseLibrary(context: android.content.Context, owner: String): Boolean = withContext(Dispatchers.IO) {
        val prefix = "textbook-$owner-"
        val pending = synchronized(flights) { flights.filterKeys { it.name.startsWith(prefix) }.values.toList() }
        pending.forEach { it.cancelAndJoin() }
        val personal = File(context.filesDir, "textbooks/$owner").deleteRecursively()
        val cached = context.cacheDir.listFiles().orEmpty().filter { it.name.startsWith(prefix) }
            .map { it.delete() || !it.exists() }.all { it }
        val settings = context.getSharedPreferences("textbooks-$owner", 0).edit().clear().commit()
        personal && cached && settings
    }

    fun close(reader: BookReader) { scope.launch { reader.close() } }
}

internal class BookReader(private val file: File) {
    private var renderer: PdfRenderer? = null
    private var closed = false

    @Synchronized fun pageCount(): Int = document().pageCount

    @Synchronized fun render(index: Int): Bitmap {
        return document().openPage(index).use { page ->
            val scale = 1800.0 / maxOf(page.width, page.height)
            val bitmap = Bitmap.createBitmap(maxOf(1, (page.width * scale).toInt()),
                maxOf(1, (page.height * scale).toInt()), Bitmap.Config.ARGB_8888)
            bitmap.eraseColor(Color.WHITE)
            page.render(bitmap, null, null, PdfRenderer.Page.RENDER_MODE_FOR_DISPLAY)
            bitmap
        }
    }

    private fun document(): PdfRenderer {
        check(!closed)
        return renderer ?: open().also { renderer = it }
    }

    private fun open(): PdfRenderer {
        val descriptor = ParcelFileDescriptor.open(file, ParcelFileDescriptor.MODE_READ_ONLY)
        return try { PdfRenderer(descriptor) } catch (e: Exception) {
            descriptor.close()
            throw e
        }
    }

    @Synchronized fun close() {
        closed = true
        renderer?.close()
        renderer = null
    }
}

@Composable
private fun BookPages(reader: BookReader, count: Int, initialPage: Int, modifier: Modifier, savePage: (Int) -> Unit) {
    val pager = rememberPagerState(initialPage = initialPage.coerceIn(0, count - 1)) { count }
    val scope = rememberCoroutineScope()
    var jump by remember { mutableStateOf(false) }
    var number by remember { mutableStateOf("") }
    LaunchedEffect(pager.settledPage) { savePage(pager.settledPage) }

    Column(modifier.fillMaxWidth()) {
        HorizontalPager(pager, Modifier.weight(1f).fillMaxWidth(), beyondViewportPageCount = 1,
            pageSpacing = 12.dp) { page ->
            Box(Modifier.fillMaxSize(), contentAlignment = Alignment.Center) {
                var attempt by remember { mutableIntStateOf(0) }
                val rendered by produceState<Result<Bitmap>?>(null, reader, page, attempt) {
                    value = null
                    try {
                        value = Result.success(withContext(Dispatchers.IO) { reader.render(page) })
                    } catch (error: CancellationException) {
                        throw error
                    } catch (error: Exception) {
                        value = Result.failure(error)
                    }
                }
                val image = rendered?.getOrNull()
                when {
                    image != null -> Image(image.asImageBitmap(), "Страница ${page + 1}", Modifier.fillMaxSize())
                    rendered == null -> CircularProgressIndicator()
                    else -> TextButton(onClick = { attempt++ }) { Text("Повторить загрузку страницы") }
                }
            }
        }
        Row(Modifier.fillMaxWidth(), horizontalArrangement = Arrangement.SpaceBetween,
            verticalAlignment = Alignment.CenterVertically) {
            TextButton(enabled = pager.currentPage > 0, onClick = {
                scope.launch { pager.animateScrollToPage((pager.currentPage - 1).coerceAtLeast(0)) }
            }) { Text("Назад") }
            TextButton(onClick = { number = (pager.currentPage + 1).toString(); jump = true }) {
                Text("${pager.currentPage + 1} / $count")
            }
            TextButton(enabled = pager.currentPage + 1 < count, onClick = {
                scope.launch { pager.animateScrollToPage((pager.currentPage + 1).coerceAtMost(count - 1)) }
            }) { Text("Далее") }
        }
    }
    if (jump) {
        val target = number.toIntOrNull()?.takeIf { it in 1..count }
        AlertDialog(onDismissRequest = { jump = false }, title = { Text("Перейти к странице") }, text = {
            OutlinedTextField(number, { input -> number = input.filter(Char::isDigit).take(count.toString().length) },
                label = { Text("Номер страницы") }, singleLine = true,
                keyboardOptions = KeyboardOptions(keyboardType = KeyboardType.Number))
        }, confirmButton = {
            TextButton(enabled = target != null, onClick = {
                jump = false
                target?.let { page -> scope.launch { pager.scrollToPage(page - 1) } }
            }) { Text("Открыть") }
        }, dismissButton = { TextButton(onClick = { jump = false }) { Text("Отмена") } })
    }
}

@Composable
fun TextbooksScreen(api: TimoraApi, institution: String, group: String, groupOnly: Boolean = false, back: () -> Unit) {
    val context = LocalContext.current
    val scope = rememberCoroutineScope()
    var owner by remember { mutableStateOf("") }
    LaunchedEffect(api) { owner = api.session.deviceId() }
    if (owner.isEmpty()) return
    val folder = remember(owner) { File(context.filesDir, "textbooks/$owner") }
    val prefs = remember(owner) { context.getSharedPreferences("textbooks-$owner", 0) }
    val cachePrefix = "textbook-$owner-"
    val catalogueKey = "catalogue.$institution/$group"
    val currentCatalogue by rememberUpdatedState(catalogueKey)
    val personal = remember(owner) { mutableStateListOf<Book>() }
    fun parseBooks(items: JSONArray) = List(items.length()) { index ->
        val item = items.getJSONObject(index)
        val id = item.getString("id")
        require(id.matches(Regex("[a-f0-9]{32}")))
        Book(id, item.getString("title"), File(context.cacheDir, "$cachePrefix$id.pdf"))
    }
    var shared by remember(owner, catalogueKey) { mutableStateOf(emptyList<Book>()) }
    var canPublish by remember(owner, catalogueKey) { mutableStateOf(false) }
    var removal by remember { mutableStateOf<Book?>(null) }
    var openRow by remember { mutableStateOf<String?>(null) }
    var selected by remember { mutableStateOf<Book?>(null) }
    var publish by remember { mutableStateOf(false) }
    var publicationScope by remember { mutableStateOf<String?>(null) }
    var pending by remember { mutableStateOf<Uri?>(null) }
    var name by remember { mutableStateOf("") }
    var busy by remember { mutableStateOf(false) }
    var error by remember { mutableStateOf("") }
    var groupError by remember(owner, catalogueKey) { mutableStateOf("") }
    var reload by remember { mutableIntStateOf(0) }
    LaunchedEffect(owner) {
        val list = withContext(Dispatchers.IO) {
            folder.mkdirs()
            folder.listFiles().orEmpty().filter { it.extension == "pdf" }.map {
                Book(it.nameWithoutExtension, prefs.getString("name.${it.nameWithoutExtension}", null) ?: "Учебник", it)
            }.sortedBy { it.name }
        }
        personal.clear()
        personal.addAll(list)
        BookDownloads.prune(context.cacheDir, cachePrefix)
    }
    LaunchedEffect(owner, catalogueKey, reload) {
        if (shared.isEmpty()) {
            shared = withContext(Dispatchers.IO) {
                runCatching { parseBooks(JSONArray(prefs.getString(catalogueKey, "[]"))) }.getOrDefault(emptyList())
            }
        }
        try {
            val reply = api.app("textbooks/list", readOnly = true)
            val items = reply.getJSONArray("items")
            val books = parseBooks(items)
            canPublish = reply.getBoolean("canPublish")
            shared = books
            groupError = ""
            prefs.edit().putString(catalogueKey, items.toString()).apply()
            val network = context.getSystemService(ConnectivityManager::class.java)
            for (book in books.take(2)) {
                val key = "prefetched.${book.id}"
                if (prefs.getBoolean(key, false)) continue
                val caps = network?.getNetworkCapabilities(network.activeNetwork)
                if (caps?.hasCapability(NetworkCapabilities.NET_CAPABILITY_NOT_METERED) != true) break
                try {
                    BookDownloads.get(book, touch = false) { api.textbook(book.id) }
                    prefs.edit().putBoolean(key, true).apply()
                } catch (e: CancellationException) {
                    throw e
                } catch (_: Exception) {
                    // Ошибка предзагрузки не мешает открыть учебник вручную.
                }
            }
        } catch (e: CancellationException) {
            throw e
        } catch (e: Exception) {
            groupError = e.localizedMessage ?: "Не удалось загрузить учебники группы"
        }
    }
    LaunchedEffect(catalogueKey) {
        if (selected?.file?.parentFile == context.cacheDir) selected = null
        if (removal?.file?.parentFile == context.cacheDir) removal = null
        if (publish && publicationScope != catalogueKey) pending = null
    }
    val picker = rememberLauncherForActivityResult(ActivityResultContracts.OpenDocument()) { uri ->
        if (uri != null && (!publish || publicationScope == currentCatalogue && canPublish)) {
            name = context.contentResolver.query(uri, arrayOf(OpenableColumns.DISPLAY_NAME), null, null, null)?.use {
                if (it.moveToFirst()) it.getString(0) else null
            }?.substringBeforeLast('.')?.take(120) ?: "Учебник"
            pending = uri
        }
    }
    val current = selected
    if (current != null) {
        BackHandler { selected = null }
        val reader = remember(current.file) { BookReader(current.file) }
        DisposableEffect(reader) { onDispose { BookDownloads.close(reader) } }
        val progressKey = "page." + current.id
        var pageCount by remember(reader) { mutableIntStateOf(0) }
        LaunchedEffect(reader) {
            try {
                pageCount = withContext(Dispatchers.IO) { reader.pageCount().also { require(it > 0) } }
            } catch (e: CancellationException) {
                throw e
            } catch (_: Exception) {
                if (current.file.parentFile == context.cacheDir) BookDownloads.delete(current.file)
                error = "Не удалось открыть PDF"
                selected = null
            }
        }
        Column(Modifier.fillMaxSize().padding(16.dp)) {
            TextButton(onClick = { selected = null }) { Text("К учебникам") }
            TimoraScreenTitle(current.name)
            if (pageCount == 0) {
                LinearProgressIndicator(Modifier.fillMaxWidth())
            } else {
                key(reader) {
                    BookPages(reader, pageCount, prefs.getInt(progressKey, 0), Modifier.weight(1f)) {
                        prefs.edit().putInt(progressKey, it).apply()
                    }
                }
            }
        }
        return
    }
    Column(Modifier.fillMaxSize().verticalScroll(rememberScrollState()).padding(16.dp), verticalArrangement = Arrangement.spacedBy(8.dp)) {
        TextButton(onClick = back) { Text(if (groupOnly) "К кабинету старосты" else "К учёбе") }
        TimoraScreenTitle(if (groupOnly) "Учебники группы" else "Мои учебники")
        if (!groupOnly) {
            TimoraSectionTitle("Личные")
            personal.forEach { book ->
                BookRow(book, !busy, openRow, { openRow = it }, { selected = book }, { removal = book })
            }
            Button(enabled = !busy, onClick = { publish = false; picker.launch(arrayOf("application/pdf")) }) { Text("Добавить PDF") }
        }
        TimoraSectionTitle("От старосты")
        shared.forEach { book -> BookRow(book, canPublish && !busy, openRow, { openRow = it }, {
            if (!busy) scope.launch {
                busy = true
                try {
                    BookDownloads.get(book) { api.textbook(book.id) }
                    selected = book
                } catch (e: CancellationException) { throw e }
                catch (e: Exception) { error = e.localizedMessage ?: "Не удалось открыть учебник" }
                finally { busy = false }
            }
        }, { removal = book }) }
        if (canPublish) Button(enabled = !busy, onClick = { publicationScope = catalogueKey; publish = true; picker.launch(arrayOf("application/pdf")) }) { Text("Добавить PDF для группы") }
        TextButton(onClick = { reload++; error = "" }) { Text("Обновить список") }
        if (busy) LinearProgressIndicator()
        if (groupError.isNotBlank()) Text(groupError)
        if (error.isNotBlank()) Text(error)
    }
    removal?.let { book ->
        val isPersonal = book in personal
        AlertDialog(onDismissRequest = { removal = null }, title = { Text("Удалить учебник?") },
            text = { Text(if (isPersonal) "Удалить «${book.name}» с этого устройства?" else "«${book.name}» будет удалён у всей группы.") },
            dismissButton = { TextButton(onClick = { removal = null }) { Text("Отмена") } },
            confirmButton = { TextButton(onClick = {
                removal = null
                busy = true
                scope.launch {
                    try {
                        if (isPersonal) {
                            check(withContext(Dispatchers.IO) { book.file.delete() || !book.file.exists() }) { "Не удалось удалить PDF" }
                            personal.remove(book)
                        } else {
                            api.app("textbooks/remove", JSONObject().put("id", book.id))
                            shared = shared.filterNot { it.id == book.id }
                            BookDownloads.delete(book.file)
                            prefs.edit().putString(catalogueKey, JSONArray(shared.map {
                                JSONObject().put("id", it.id).put("title", it.name)
                            }).toString()).apply()
                        }
                        prefs.edit().remove("name.${book.id}").remove("page.${book.id}").apply()
                    } catch (e: Exception) { error = e.localizedMessage ?: "Не удалось удалить учебник" }
                    finally { busy = false }
                }
            }) { Text("Удалить") } })
    }
    pending?.let { uri ->
        AlertDialog(onDismissRequest = { pending = null }, title = { Text(if (publish) "Учебник для группы" else "Личный учебник") },
            text = { OutlinedTextField(name, { name = it.take(120) }, label = { Text("Название") }) },
            dismissButton = { TextButton(onClick = { pending = null }) { Text("Отмена") } },
            confirmButton = { Button(enabled = name.isNotBlank(), onClick = {
                val title = name.trim()
                val uploadsShared = publish
                val requestScope = publicationScope
                pending = null
                busy = true
                scope.launch {
                    val id = UUID.randomUUID().toString()
                    val temp = File(folder, "$id.tmp")
                    try {
                        withContext(Dispatchers.IO) {
                            requireNotNull(context.contentResolver.openInputStream(uri)).use { input ->
                                temp.outputStream().use { out ->
                                    val buffer = ByteArray(65536)
                                    var total = 0L
                                    while (true) {
                                        val n = input.read(buffer)
                                        if (n < 0) break
                                        total += n
                                        require(!uploadsShared || total <= 24L*1024*1024) { "Для группы выберите PDF до 24 МБ" }
                                        out.write(buffer, 0, n)
                                    }
                                }
                            }
                            ParcelFileDescriptor.open(temp, ParcelFileDescriptor.MODE_READ_ONLY).use { fd -> PdfRenderer(fd).use { require(it.pageCount > 0) } }
                        }
                        if (uploadsShared) {
                            val encoded = withContext(Dispatchers.IO) { Base64.encodeToString(temp.readBytes(), Base64.NO_WRAP) }
                            if (currentCatalogue != requestScope) return@launch
                            api.app("textbooks/upload", JSONObject().put("title", title).put("pdf", encoded), timeout = 90)
                            if (currentCatalogue == requestScope) reload++
                        } else {
                            val file = File(folder, "$id.pdf")
                            check(temp.renameTo(file))
                            prefs.edit().putString("name.$id", title).apply()
                            personal.add(Book(id, title, file))
                        }
                    } catch (e: Exception) { error = e.localizedMessage ?: "Не удалось добавить PDF" }
                    finally { temp.delete(); busy = false }
                }
            }) { Text("Добавить") } })
    }
}

@Composable
private fun BookRow(book: Book, canRemove: Boolean, openRow: String?, onOpenRow: (String?) -> Unit,
                    open: () -> Unit, remove: () -> Unit) {
    SwipeActionsBox(book.id, canRemove, openRow, onOpenRow, onRight = null,
        actions = listOf(SwipeAction("Удалить", Icons.Outlined.Delete, destructive = true, onTap = remove)),
        modifier = Modifier.fillMaxWidth()) {
        Row(Modifier.fillMaxWidth().background(TimoraColors.background),
            verticalAlignment = androidx.compose.ui.Alignment.CenterVertically) {
            TimoraRow(book.name, Modifier.weight(1f), showsChevron = true, onTap = {
                if (openRow == book.id) onOpenRow(null) else open()
            })
            if (canRemove) TextButton(onClick = { onOpenRow(null); remove() }) { Text("Удалить") }
        }
    }
}
