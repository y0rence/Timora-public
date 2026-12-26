package com.timora.nativeapp

import android.content.Intent
import android.content.res.Configuration
import android.os.Bundle
import android.view.WindowManager
import androidx.activity.ComponentActivity
import androidx.activity.compose.setContent
import androidx.activity.enableEdgeToEdge
import androidx.activity.SystemBarStyle
import androidx.compose.runtime.LaunchedEffect
import androidx.compose.runtime.key
import androidx.lifecycle.compose.collectAsStateWithLifecycle
import androidx.lifecycle.ViewModelProvider
import androidx.compose.runtime.getValue
import androidx.compose.runtime.mutableStateOf
import androidx.compose.runtime.setValue
import com.timora.nativeapp.state.TimoraViewModel
import com.timora.nativeapp.ui.LockScreen
import com.timora.nativeapp.ui.TimoraApp
import com.timora.nativeapp.ui.TimoraColors
import com.timora.nativeapp.data.VkId
import com.timora.nativeapp.data.ConnectInfo
import com.timora.nativeapp.data.WebSignIn
import com.timora.nativeapp.ui.TimoraTheme

class MainActivity : ComponentActivity() {
    private lateinit var model: TimoraViewModel
    private var pendingRoute by mutableStateOf<String?>(null)
    override fun onCreate(savedInstanceState: Bundle?) {
        super.onCreate(savedInstanceState)
        com.timora.nativeapp.i18n.Tr.init(this)
        // Как в iOS: «Системная» следует теме телефона, либо всегда светлая / всегда тёмная (Настройки → Оформление).
        val systemDark = (resources.configuration.uiMode and Configuration.UI_MODE_NIGHT_MASK) == Configuration.UI_MODE_NIGHT_YES
        TimoraColors.dark = systemDark
        enableEdgeToEdge()
        model = ViewModelProvider(this)[TimoraViewModel::class.java]
        if (shouldHandleRoute(savedInstanceState)) handleRoute(intent)
        // Процесс могли выгрузить, пока человек входил в VK ID: возврат приходит сюда, а не в onNewIntent.
        if (savedInstanceState == null) intent.data?.toString()?.takeIf(VkId::isCallback)?.let(model::completeVkId)
        // То же для Google и Яндекса: вернулись из браузера в заново запущенное приложение.
        if (savedInstanceState == null) intent.data?.toString()?.takeIf(WebSignIn::isCallback)?.let(model::completeWebSignIn)
        setContent {
            val state by model.state.collectAsStateWithLifecycle()
            val dark = when (state.settings.theme) { "light" -> false; "dark" -> true; else -> systemDark }
            LaunchedEffect(dark) {
                val transparent = android.graphics.Color.TRANSPARENT
                enableEdgeToEdge(if (dark) SystemBarStyle.dark(transparent) else SystemBarStyle.light(transparent, transparent),
                    if (dark) SystemBarStyle.dark(transparent) else SystemBarStyle.light(transparent, transparent))
            }
            // Защита экрана: у вошедшего в аккаунт (оценки, справки, журнал) скриншоты запрещены, а в списке
            // недавних приложений окно пустое. Заблокированное приложение скрыто всегда.
            // В отладочной сборке (её ставит разработчик) скриншоты не запрещаем — иначе экран нельзя проверить.
            val debuggable = (applicationInfo.flags and android.content.pm.ApplicationInfo.FLAG_DEBUGGABLE) != 0
            val protect = state.locked || (!debuggable && state.settings.screenProtection && state.account != null)
            LaunchedEffect(protect) {
                if (protect) window.setFlags(WindowManager.LayoutParams.FLAG_SECURE, WindowManager.LayoutParams.FLAG_SECURE)
                else window.clearFlags(WindowManager.LayoutParams.FLAG_SECURE)
            }
            // Цвета Timora читаются из TimoraColors: при смене темы пересобираем дерево целиком.
            key(dark) {
                TimoraColors.dark = dark
                TimoraTheme {
                    // Пока заблокировано, остальное приложение не собирается вовсе: его не прочтёт ни глаз, ни служба доступности.
                    if (state.locked) LockScreen(model::unlock)
                    else TimoraApp(model, pendingRoute) { pendingRoute = null }
                }
            }
        }
    }
    override fun onNewIntent(intent: Intent) {
        super.onNewIntent(intent)
        setIntent(intent)
        handleRoute(intent)
        intent.data?.toString()?.takeIf(VkId::isCallback)?.let { model.completeVkId(it); return }
        intent.data?.toString()?.takeIf(WebSignIn::isCallback)?.let { model.completeWebSignIn(it); return }
        // A URL is only a prompt to check server state, never proof of successful sign-in.
        if (intent.data?.scheme == "timora" && model.state.value.socialProvider != null) model.checkSocial()
    }
    private fun handleRoute(intent: Intent) {
        val uri = intent.data ?: return
        if (uri.scheme != "timora") return
        val route = uri.host ?: uri.path?.trim('/')
        if (route in setOf("home", "schedule", "study", "ai", "assistant", "profile", "map")) pendingRoute = route
        // «Войти через Timora» из стороннего приложения: timora://connect?code=ABCD-EFGH.
        if (route == "connect") ConnectInfo.cleanCode(uri.getQueryParameter("code"))?.let { pendingRoute = "connect:$it" }
    }
    override fun onStop() {
        super.onStop()
        // От этого момента идёт минута, после которой приложение запросит разблокировку.
        if (::model.isInitialized) model.onBackground()
    }
    override fun onResume() {
        // Система сбрасывает пояс процесса при смене пояса телефона — возвращаем пояс вуза (TimoraZone).
        com.timora.nativeapp.data.TimoraZone.applyStored(this)
        super.onResume()
        if (::model.isInitialized && model.state.value.socialProvider != null) model.checkSocial()
        // Вернулись в приложение: новый день сдвигает «сегодня», просроченный кэш расписания обновляется (не чаще раза в минуту).
        if (::model.isInitialized) model.onForeground()
        // Работы могли закончиться, а сеть — смениться: заново выбираем сервер и спрашиваем статус.
        if (::model.isInitialized && model.state.value.ready) model.refreshServiceStatus()
    }

    companion object {
        /**
         * Маршрут из Intent обрабатываем только при первом создании Activity. При пересоздании (тема, язык телефона,
         * split-screen) приходит тот же intent: глубокая ссылка уводила человека с текущего экрана ещё раз.
         */
        internal fun shouldHandleRoute(savedInstanceState: Bundle?) = savedInstanceState == null
    }
}
