package com.timora.nativeapp.data

import android.content.Context
import android.net.ConnectivityManager
import android.net.NetworkCapabilities

/**
 * Почему запрос не дошёл — чтобы не писать «Нет соединения с интернетом», когда интернет есть (аудит VPN 14.11.2026).
 * Часть VPN-сервисов молча режет соединения с серверами Timora; человек видел «нет сети» и искал проблему в телефоне.
 */
object NetStatus {
    @Volatile private var app: Context? = null

    fun init(context: Context) { app = context.applicationContext }

    internal data class Route(val network: android.net.Network?, val online: Boolean, val vpn: Boolean)

    internal fun route(): Route? = runCatching {
        val manager = app?.getSystemService(ConnectivityManager::class.java) ?: return null
        val network = manager.activeNetwork
        val caps = manager.getNetworkCapabilities(network)
        Route(network, caps?.hasCapability(NetworkCapabilities.NET_CAPABILITY_INTERNET) == true,
            caps?.hasTransport(NetworkCapabilities.TRANSPORT_VPN) == true)
    }.getOrNull()

    fun online(): Boolean = route()?.online ?: true

    fun vpn(): Boolean = route()?.vpn ?: false

    /** Текст для запроса, который не дошёл до сервера ни по одному адресу. */
    fun unreachableText(online: Boolean = online(), vpn: Boolean = vpn()): String = when {
        !online -> "Нет соединения с интернетом"
        vpn -> "VPN не пускает к серверу Timora. Добавьте Timora в исключения VPN или выключите его."
        else -> "Сервер Timora не отвечает. Попробуйте позже."
    }
}
