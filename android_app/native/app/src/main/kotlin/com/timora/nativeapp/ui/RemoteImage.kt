package com.timora.nativeapp.ui

import android.graphics.BitmapFactory
import android.util.LruCache
import androidx.compose.foundation.Image
import androidx.compose.runtime.Composable
import androidx.compose.runtime.getValue
import androidx.compose.runtime.produceState
import androidx.compose.ui.Modifier
import androidx.compose.ui.graphics.ColorFilter
import androidx.compose.ui.graphics.ColorMatrix
import androidx.compose.ui.graphics.ImageBitmap
import androidx.compose.ui.graphics.asImageBitmap
import androidx.compose.ui.layout.ContentScale
import com.timora.nativeapp.BuildConfig
import kotlinx.coroutines.Dispatchers
import kotlinx.coroutines.withContext
import okhttp3.OkHttpClient
import okhttp3.Request
import java.util.concurrent.TimeUnit

/**
 * Маленькие картинки с нашего сервера (логотипы вузов). Отдельная библиотека не нужна:
 * OkHttp уже в проекте, картинок единицы, память кэша ограничена.
 */
object RemoteImages {
    private val cache = LruCache<String, ImageBitmap>(64)
    private val client = OkHttpClient.Builder()
        .connectTimeout(10, TimeUnit.SECONDS).readTimeout(15, TimeUnit.SECONDS).build()

    /** Сервер отдаёт относительный путь («/app/logos/nstu.png»): смена домена не требует обновления. */
    fun absolute(path: String): String? = when {
        path.isBlank() -> null
        path.startsWith("https://") -> path
        else -> BuildConfig.API_BASE.trimEnd('/') + "/" + path.trimStart('/')
    }

    fun cached(url: String): ImageBitmap? = cache.get(url)

    suspend fun load(url: String): ImageBitmap? = cache.get(url) ?: withContext(Dispatchers.IO) {
        runCatching {
            client.newCall(Request.Builder().url(url).build()).execute().use { response ->
                val bytes = response.body?.takeIf { response.isSuccessful }?.bytes() ?: return@use null
                if (bytes.size > 2 * 1024 * 1024) return@use null
                BitmapFactory.decodeByteArray(bytes, 0, bytes.size)?.asImageBitmap()
            }
        }.getOrNull()?.also { cache.put(url, it) }
    }
}

/** Картинка по адресу; пока грузится или если её нет — `placeholder` (экран не «прыгает»). */
@Composable
fun RemoteImage(
    path: String,
    modifier: Modifier = Modifier,
    grayscale: Boolean = false,
    contentScale: ContentScale = ContentScale.Fit,
    placeholder: @Composable () -> Unit,
) {
    val url = RemoteImages.absolute(path)
    val bitmap by produceState(url?.let(RemoteImages::cached), url) {
        if (url != null && value == null) value = RemoteImages.load(url)
    }
    val image = bitmap
    if (image == null) placeholder()
    else Image(image, null, modifier, contentScale = contentScale,
        colorFilter = if (grayscale) ColorFilter.colorMatrix(ColorMatrix().apply { setToSaturation(0f) }) else null)
}
