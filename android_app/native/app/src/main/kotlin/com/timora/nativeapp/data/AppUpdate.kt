package com.timora.nativeapp.data

import android.content.Context
import android.content.Intent
import android.net.Uri
import android.os.Build
import android.provider.Settings
import androidx.core.content.FileProvider
import com.timora.nativeapp.BuildConfig
import kotlinx.coroutines.CoroutineScope
import kotlinx.coroutines.Dispatchers
import kotlinx.coroutines.Job
import kotlinx.coroutines.flow.MutableStateFlow
import kotlinx.coroutines.flow.StateFlow
import kotlinx.coroutines.flow.asStateFlow
import kotlinx.coroutines.flow.update
import kotlinx.coroutines.launch
import kotlinx.coroutines.withContext
import org.json.JSONObject
import java.io.File
import java.math.BigInteger
import java.security.MessageDigest

/**
 * Обновление приложения (06.12.2026). Timora для Android ставится APK с сайта, поэтому новая версия ставится
 * оттуда же — кнопкой в Настройках, без браузера и ручной установки:
 *
 *  1. проверка — `downloads/latest.json` на том же сервере, что и остальное (его пишется сборкой сайта из APK,
 *     который лежит рядом: версия, ссылка и SHA-256 разойтись не могут);
 *  2. скачивание — файл в кэш приложения, по ходу считается SHA-256; не совпал — файл удаляется;
 *  3. установка — системный установщик. Android 8+ один раз спрашивает разрешение ставить приложения не из маркета
 *     ([AppInstaller.askPermission]); вернувшись из настроек, продолжаем сами ([onResume]).
 *
 * Новизну считаем по номеру версии как по цепочке чисел («1.10.0» > «1.9.0»), а не по versionCode: манифест
 * собирается из имени файла, где есть только номер.
 */

/** Что выложено на сайте: последняя версия Android (downloads/latest.json). */
data class AppRelease(val version: String, val url: String, val sha256: String, val bytes: Long, val notes: String) {
    companion object {
        private val VERSION = Regex("\\d+(?:\\.\\d+)+")
        private val SHA256 = Regex("[0-9a-fA-F]{64}")
        private val FILE = Regex("[A-Za-z0-9._-]+\\.apk")

        /** Манифест с опечаткой или чужими полями — null: приложение просто скажет, что обновления нет. */
        fun parse(text: String): AppRelease? = try {
            val json = JSONObject(text)
            val version = json.optString("version")
            val url = json.optString("url")
            val sha256 = json.optString("sha256")
            val name = url.substringAfterLast('/')
            if (!VERSION.matches(version) || !url.startsWith("/downloads/") || ".." in url || !SHA256.matches(sha256) ||
                !FILE.matches(name)) null
            else AppRelease(version, url, sha256, json.optLong("bytes").coerceAtLeast(0), json.optString("notes"))
        } catch (_: Exception) { null }
    }

    /** Имя файла на телефоне — как на сайте: файл отдаётся установщику, и понятное имя видно в его окне. */
    val fileName: String get() = url.substringAfterLast('/')
}

private val PART = Regex("\\d{1,6}")

/** Цепочка чисел номера («1.9.0» → [1, 9, 0]); null — это не номер версии. */
internal fun versionParts(version: String): List<Int>? {
    val parts = version.trim().split(".")
    return if (parts.all(PART::matches)) parts.map(String::toInt) else null
}

/** «1.10.0» новее «1.9.0»: числа сравниваются по очереди, недостающие ступени — нули («1.9» = «1.9.0»). */
internal fun isNewer(candidate: String, current: String): Boolean {
    val fresh = versionParts(candidate) ?: return false
    val installed = versionParts(current) ?: return true
    for (index in 0 until maxOf(fresh.size, installed.size)) {
        val difference = (fresh.getOrNull(index) ?: 0) - (installed.getOrNull(index) ?: 0)
        if (difference != 0) return difference > 0
    }
    return false
}

/**
 * Что происходит с обновлением. [release] — версия новее установленной; [required] — сервер уже не принимает
 * эту сборку (ответ 426); [progress] — доля скачанного, null — размер заранее неизвестен.
 */
data class AppUpdateState(
    val release: AppRelease? = null,
    val required: Boolean = false,
    val checking: Boolean = false,
    val upToDate: Boolean = false,
    val downloading: Boolean = false,
    val progress: Float? = null,
    val downloaded: Boolean = false,
    val error: String? = null,
) {
    val busy get() = checking || downloading
}

/** Что предлагает карточка обновления в Настройках — по этому же рисуется кнопка. */
internal enum class AppUpdateAction { CHECK, DOWNLOAD, INSTALL, NONE }

internal fun actionFor(state: AppUpdateState): AppUpdateAction = when {
    state.busy -> AppUpdateAction.NONE
    state.release != null && state.downloaded -> AppUpdateAction.INSTALL
    state.release != null -> AppUpdateAction.DOWNLOAD
    else -> AppUpdateAction.CHECK
}

/** Размер файла в подписи кнопки: APK целиком меньше десяти мегабайт, десятые доли ни к чему. */
internal fun sizeText(bytes: Long): String =
    if (bytes >= 1048576) "%.0f МБ".format(bytes / 1048576.0) else "%.0f КБ".format(bytes / 1024.0)

internal fun sha256(file: File): String {
    val digest = MessageDigest.getInstance("SHA-256")
    file.inputStream().use { input ->
        val buffer = ByteArray(64 * 1024)
        while (true) {
            val read = input.read(buffer)
            if (read == -1) break
            digest.update(buffer, 0, read)
        }
    }
    return BigInteger(1, digest.digest()).toString(16).padStart(64, '0')
}

/** Системный установщик: файл отдаём через FileProvider, разрешение на установку не из маркета спрашиваем сами. */
object AppInstaller {
    /** Android 8+: можно ли ставить приложения не из магазина — разрешение даёт человек в настройках телефона. */
    fun canInstall(context: Context): Boolean =
        Build.VERSION.SDK_INT < Build.VERSION_CODES.O || context.packageManager.canRequestPackageInstalls()

    /** Экран Android «Разрешить установку неизвестных приложений» для Timora; null — разрешение не требуется. */
    fun askPermission(context: Context): Boolean {
        if (Build.VERSION.SDK_INT < Build.VERSION_CODES.O) return false
        // Экрана нет на редких прошивках без установщика пакетов: тогда остаётся сайт.
        return runCatching {
            context.startActivity(Intent(Settings.ACTION_MANAGE_UNKNOWN_APP_SOURCES, Uri.parse("package:${context.packageName}"))
                .addFlags(Intent.FLAG_ACTIVITY_NEW_TASK))
        }.isSuccess
    }

    fun install(context: Context, file: File) {
        val uri = FileProvider.getUriForFile(context, "${context.packageName}.files", file)
        context.startActivity(Intent(Intent.ACTION_INSTALL_PACKAGE).setData(uri)
            .addFlags(Intent.FLAG_GRANT_READ_URI_PERMISSION or Intent.FLAG_ACTIVITY_NEW_TASK)
            .putExtra(Intent.EXTRA_NOT_UNKNOWN_SOURCE, true))
    }
}

class AppUpdates(
    context: Context,
    private val transport: HttpTransport,
    private val scope: CoroutineScope,
    private val currentVersion: String = BuildConfig.VERSION_NAME,
) {
    // Приложение и его хранилище берём, только когда они нужны: в юнит-тестах без Android у контекста их нет.
    private val app: Context = context.applicationContext ?: context
    private val prefs by lazy { runCatching { app.getSharedPreferences(PREFS, Context.MODE_PRIVATE) }.getOrNull() }
    private val mutable = MutableStateFlow(AppUpdateState())
    val state: StateFlow<AppUpdateState> = mutable.asStateFlow()
    private var job: Job? = null
    /** Человек ушёл давать разрешение на установку: вернувшись, ставим скачанное. */
    private var waitingForPermission = false

    init {
        // Сервер перестал принимать эту сборку — карточка в Настройках говорит, что обновиться нужно, а не можно.
        transport.onOutdated = { mutable.update { it.copy(required = true) } }
    }

    /**
     * Спрашивает сервер, нет ли версии новее, и возвращает её (null — её нет). [announce] = false — фоновая проверка:
     * ошибка связи не показывается, человек её не просил. Новая версия при этом всё равно появится в Настройках.
     */
    suspend fun check(announce: Boolean = true): AppRelease? {
        if (job?.isActive == true) return null
        if (announce) mutable.update { it.copy(checking = true, error = null) }
        try {
            val reply = transport.execute(MANIFEST, timeoutSeconds = 15)
            if (reply.code !in 200..299) throw decodeFailure(reply.code)
            val release = AppRelease.parse(reply.text)?.takeIf { isNewer(it.version, currentVersion) }
            // Новой версии нет — скачанный прежде файл не нужен.
            if (release == null) discard()
            mutable.value = AppUpdateState(release = release, required = mutable.value.required, upToDate = release == null,
                                           downloaded = release != null && verified(release))
            return release
        } catch (e: ApiException) {
            val message = if (announce || mutable.value.release != null || mutable.value.required) {
                e.message ?: UNREACHABLE
            } else null
            mutable.update { it.copy(checking = false, error = message) }
            return null
        }
    }

    /** Фоновая проверка — не чаще раза в сутки: лишний запрос каждому открытию приложения не нужен. */
    suspend fun checkInBackground(now: Long = System.currentTimeMillis()) {
        val memory = prefs ?: return
        if (now - memory.getLong(KEY_CHECKED, 0L) < CHECK_EVERY_MS) return
        memory.edit().putLong(KEY_CHECKED, now).apply()
        check(announce = false)
    }

    fun download() {
        val release = mutable.value.release ?: return
        if (job?.isActive == true) return
        job = scope.launch {
            mutable.update { it.copy(downloading = true, progress = null, downloaded = false, error = null) }
            try {
                val file = file(release)
                transport.downloadToFile(release.url, file, release.sha256) { done, total ->
                    mutable.update { it.copy(progress = if (total > 0) (done.toFloat() / total).coerceIn(0f, 1f) else null) }
                }
                mutable.update { it.copy(downloading = false, progress = null, downloaded = true) }
            } catch (e: ApiException) {
                mutable.update { it.copy(downloading = false, progress = null, error = e.message ?: UNREACHABLE) }
            }
        }
    }

    /** Открывает установщик. Не скачано — сначала качаем; нет разрешения — сначала за ним. */
    fun install() {
        val state = mutable.value
        val release = state.release ?: return
        if (state.downloading || state.checking) return
        if (!state.downloaded) { download(); return }
        if (!AppInstaller.canInstall(app)) {
            waitingForPermission = true
            if (!AppInstaller.askPermission(app)) waitingForPermission = false
            return
        }
        runCatching { AppInstaller.install(app, file(release)) }
            .onFailure { mutable.update { it.copy(error = "Не удалось открыть установщик. Скачайте APK с сайта mytimora.ru/android") } }
    }

    /** Возврат в приложение: если человек разрешил установку — продолжаем. */
    fun onResume() {
        if (waitingForPermission && AppInstaller.canInstall(app)) {
            waitingForPermission = false
            install()
        }
    }

    private fun file(release: AppRelease) = File(File(app.cacheDir, FOLDER), release.fileName)

    /** Скачан ли уже этот файл: размер и SHA-256 совпадают с манифестом. */
    private suspend fun verified(release: AppRelease) = withContext(Dispatchers.IO) {
        val file = file(release)
        file.isFile && file.length() == release.bytes && sha256(file).equals(release.sha256, ignoreCase = true)
    }

    private suspend fun discard() = withContext(Dispatchers.IO) { File(app.cacheDir, FOLDER).deleteRecursively() }

    companion object {
        const val MANIFEST = "downloads/latest.json"
        const val PREFS = "updates"
        private const val KEY_CHECKED = "checked"
        private const val FOLDER = "updates"
        internal val CHECK_EVERY_MS = 24 * 60 * 60 * 1000L
        internal const val UNREACHABLE = "Не удалось проверить обновления. Проверьте соединение."
    }
}
