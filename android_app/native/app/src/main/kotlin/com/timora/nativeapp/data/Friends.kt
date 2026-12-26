package com.timora.nativeapp.data

import android.graphics.BitmapFactory
import android.util.Base64
import androidx.compose.runtime.getValue
import androidx.compose.runtime.mutableStateOf
import androidx.compose.runtime.setValue
import androidx.compose.ui.graphics.ImageBitmap
import androidx.compose.ui.graphics.asImageBitmap
import kotlinx.coroutines.CoroutineScope
import kotlinx.coroutines.Dispatchers
import kotlinx.coroutines.async
import kotlinx.coroutines.awaitAll
import kotlinx.coroutines.coroutineScope
import kotlinx.coroutines.launch
import kotlinx.coroutines.withContext
import org.json.JSONArray
import org.json.JSONObject
import java.time.LocalDate
import java.time.LocalTime
import java.util.UUID

/**
 * Друзья (28.10.2026) — как в iOS (Features/Friends): кто из друзей сейчас на паре и полное расписание друга.
 *
 * Включаются в настройках (по умолчанию выключены) — тогда на главной вместо «Ближайшего дедлайна» видно избранных
 * друзей: «На паре: Физика · до 11:25» или «Сегодня пар нет — отдыхает».
 *
 * Друг по ID Timora (короткий номер из профиля) — через запрос: только когда друг его примет, приходят его ФИО,
 * фото, вуз и группа (сервер: friends.py, /api/app/friends/…). Друг вручную — имя, вуз и группа, хранится только
 * на этом устройстве. Избранные — тоже только на устройстве.
 */
data class Friend(
    /** «acc:1234» — друг по ID, «man:<uuid>» — добавлен вручную. */
    val id: String,
    val number: Int?,
    val firstName: String,
    val lastName: String,
    val institution: String,
    val group: String,
    val avatarVersion: Int = 0,
) {
    val isManual get() = number == null
    val name get() = listOf(firstName, lastName).filter(String::isNotBlank).joinToString(" ")
    val initials get() = listOf(firstName, lastName).mapNotNull { it.firstOrNull()?.toString() }.joinToString("").uppercase().ifEmpty { "?" }

    fun toJson(): JSONObject = json("id" to id, "number" to number, "firstName" to firstName, "lastName" to lastName,
        "institution" to institution, "group" to group, "avatarVersion" to avatarVersion)

    companion object {
        fun from(j: JSONObject) = Friend(j.optString("id"), if (j.isNull("number") || !j.has("number")) null else j.optInt("number"),
            j.optString("firstName"), j.optString("lastName"), j.optString("institution"), j.optString("group"), j.optInt("avatarVersion"))
    }
}

data class FriendRequest(val number: Int, val firstName: String, val lastName: String) {
    val name get() = listOf(firstName, lastName).filter(String::isNotBlank).joinToString(" ")
}

/** Что делает друг прямо сейчас — по его расписанию на сегодня. */
sealed interface FriendStatus {
    data object Loading : FriendStatus
    data object Unknown : FriendStatus
    data class InLesson(val lesson: Lesson) : FriendStatus
    data class Next(val lesson: Lesson) : FriendStatus
    data object Finished : FriendStatus
    data object Resting : FriendStatus

    val text: String get() = when (this) {
        Loading -> "Смотрим расписание…"
        Unknown -> "Расписание недоступно"
        is InLesson -> "На паре: ${lesson.name} · до ${lesson.end}"
        is Next -> "Следующая в ${lesson.start}: ${lesson.name}"
        Finished -> "Пары закончились"
        Resting -> "Сегодня пар нет — отдыхает"
    }

    val isBusy get() = this is InLesson

    companion object {
        fun of(lessons: List<Lesson>, now: LocalTime = LocalTime.now()): FriendStatus {
            if (lessons.isEmpty()) return Resting
            val sorted = lessons.sortedBy { minutes(it.start) ?: 0 }
            sorted.firstOrNull { it.isNow(now) }?.let { return InLesson(it) }
            val minute = now.hour * 60 + now.minute
            sorted.firstOrNull { (minutes(it.start) ?: Int.MIN_VALUE) > minute }?.let { return Next(it) }
            return Finished
        }
    }
}

class FriendsStore(private val api: TimoraApi, private val store: SecretStore, private val scope: CoroutineScope) {
    var isEnabled by mutableStateOf(store.get(ENABLED) == "1"); private set
    var accountFriends by mutableStateOf(loadList(ACCOUNTS)); private set
    var manualFriends by mutableStateOf(loadList(MANUAL)); private set
    var favorites by mutableStateOf(loadFavorites()); private set
    var incoming by mutableStateOf<List<FriendRequest>>(emptyList()); private set
    var outgoing by mutableStateOf<List<Int>>(emptyList()); private set
    var myNumber by mutableStateOf<Int?>(null); private set
    var isRefreshing by mutableStateOf(false); private set
    var errorText by mutableStateOf<String?>(null); private set
    /** Расписание друзей на сегодня: id друга → пары; сбой — в [failed]. */
    var today by mutableStateOf<Map<String, List<Lesson>>>(emptyMap()); private set
    var failed by mutableStateOf<Set<String>>(emptySet()); private set
    var avatars by mutableStateOf<Map<String, ImageBitmap>>(emptyMap()); private set

    private val todayLoadedAt = mutableMapOf<String, Long>()
    private var todayDay: LocalDate? = null
    private val avatarRequests = mutableSetOf<String>()

    val all: List<Friend> get() = (accountFriends + manualFriends).sortedWith(
        compareBy<Friend> { it.id !in favorites }.thenBy { it.name.lowercase() })
    val favoriteFriends: List<Friend> get() = all.filter { it.id in favorites }

    fun updateEnabled(on: Boolean) {
        isEnabled = on
        save(ENABLED, if (on) "1" else "0")
        if (on) scope.launch { refresh() }
    }

    fun status(friend: Friend): FriendStatus = today[friend.id]?.let { FriendStatus.of(it) }
        ?: if (friend.id in failed) FriendStatus.Unknown else FriendStatus.Loading

    fun isFavorite(friend: Friend) = friend.id in favorites

    fun toggleFavorite(friend: Friend) {
        favorites = if (friend.id in favorites) favorites - friend.id else favorites + friend.id
        saveFavorites()
    }

    /** Друзья по ID, входящие и свои запросы. Сеть недоступна — остаются сохранённые. */
    suspend fun refresh() {
        if (isRefreshing) return
        isRefreshing = true
        try {
            val response = api.app("friends/list")
            errorText = null
            myNumber = if (response.isNull("number") || !response.has("number")) null else response.optInt("number")
            accountFriends = response.array("friends").map {
                Friend("acc:${it.optInt("number")}", it.optInt("number"), it.optString("firstName"), it.optString("lastName"),
                    it.optString("institution"), it.optString("group"), it.optInt("avatarVersion"))
            }
            incoming = response.array("incoming").map { FriendRequest(it.optInt("number"), it.optString("firstName"), it.optString("lastName")) }
            outgoing = response.array("outgoing").map { it.optInt("number") }
            saveList(ACCOUNTS, accountFriends)
            // Удалённые с другой стороны больше не в избранном.
            val ids = all.map(Friend::id).toSet()
            if (!ids.containsAll(favorites)) { favorites = favorites intersect ids; saveFavorites() }
        } catch (e: ApiException) {
            errorText = "Не удалось обновить друзей: ${e.message}"
        } finally {
            isRefreshing = false
        }
    }

    /** Запрос в друзья по ID. Возвращает текст для человека. */
    suspend fun request(number: Int): String = try {
        val status = api.app("friends/request", json("number" to number)).optString("status")
        refresh()
        when (status) {
            "accepted" -> "Готово — вы друзья"
            "already" -> "Вы уже друзья"
            else -> "Запрос отправлен. Как только друг подтвердит, появятся его ФИО, фото и расписание"
        }
    } catch (e: ApiException) { e.message }

    suspend fun answer(request: FriendRequest, accept: Boolean) {
        incoming = incoming.filterNot { it.number == request.number }
        runCatching { api.app("friends/answer", json("number" to request.number, "accept" to accept)) }
        refresh()
    }

    suspend fun cancelRequest(number: Int) {
        outgoing = outgoing - number
        runCatching { api.app("friends/remove", json("number" to number)) }
    }

    suspend fun remove(friend: Friend) {
        favorites = favorites - friend.id
        saveFavorites()
        if (friend.isManual) {
            manualFriends = manualFriends.filterNot { it.id == friend.id }
            saveList(MANUAL, manualFriends)
        } else if (friend.number != null) {
            accountFriends = accountFriends.filterNot { it.id == friend.id }
            saveList(ACCOUNTS, accountFriends)
            runCatching { api.app("friends/remove", json("number" to friend.number)) }
        }
    }

    fun addManual(name: String, institution: String, group: String) {
        val parts = name.trim().split(Regex("\\s+"), limit = 2)
        val friend = Friend("man:${UUID.randomUUID()}", null, parts.getOrElse(0) { "" }, parts.getOrElse(1) { "" }, institution, group.trim())
        manualFriends = manualFriends + friend
        saveList(MANUAL, manualFriends)
        scope.launch { loadToday(listOf(friend)) }
    }

    fun friend(id: String): Friend? = all.firstOrNull { it.id == id }

    /** Пары друзей на сегодня — не чаще раза в 10 минут на друга, по четыре запроса одновременно. */
    suspend fun loadToday(friends: List<Friend>, force: Boolean = false) {
        val day = LocalDate.now()
        if (day != todayDay) { todayDay = day; today = emptyMap(); todayLoadedAt.clear(); failed = emptySet() }
        val now = System.currentTimeMillis()
        val due = friends.filter { it.group.isNotBlank() && (force || (todayLoadedAt[it.id]?.let { at -> now - at > 600_000 } ?: true)) }
        for (batch in due.chunked(4)) {
            val results = coroutineScope {
                batch.map { friend ->
                    async { friend.id to runCatching { api.lessons(friend.institution, friend.group, day) }.getOrNull() }
                }.awaitAll()
            }
            for ((id, lessons) in results) {
                todayLoadedAt[id] = System.currentTimeMillis()
                if (lessons != null) { today = today + (id to lessons); failed = failed - id }
                else if (id !in today) failed = failed + id
            }
        }
    }

    /** Фото друга по ID — один раз на версию (в памяти), у добавленных вручную фото нет. */
    fun avatar(friend: Friend): ImageBitmap? {
        val number = friend.number ?: return null
        if (friend.avatarVersion <= 0) return null
        val key = "$number-${friend.avatarVersion}"
        avatars[key]?.let { return it }
        if (avatarRequests.add(key)) scope.launch {
            val data = runCatching { api.app("friends/avatar", json("number" to number)).optJSONObject("avatar")?.optString("data") }.getOrNull()
                ?: return@launch
            val bytes = runCatching { Base64.decode(data, Base64.DEFAULT) }.getOrNull() ?: return@launch
            val bitmap = withContext(Dispatchers.Default) { BitmapFactory.decodeByteArray(bytes, 0, bytes.size) } ?: return@launch
            avatars = avatars + (key to bitmap.asImageBitmap())
        }
        return null
    }

    /** Выход из аккаунта: друзья принадлежат аккаунту и этому устройству. */
    fun reset() {
        accountFriends = emptyList(); manualFriends = emptyList(); favorites = emptySet()
        incoming = emptyList(); outgoing = emptyList(); today = emptyMap()
        scope.launch(Dispatchers.IO) { listOf(MANUAL, FAVORITES, ACCOUNTS).forEach(store::remove) }
    }

    private fun loadList(key: String): List<Friend> = runCatching {
        val array = JSONArray(store.get(key) ?: return emptyList())
        (0 until array.length()).map { Friend.from(array.getJSONObject(it)) }
    }.getOrDefault(emptyList())

    private fun loadFavorites(): Set<String> = runCatching {
        val array = JSONArray(store.get(FAVORITES) ?: return emptySet())
        (0 until array.length()).map { array.optString(it) }.toSet()
    }.getOrDefault(emptySet())

    private fun saveList(key: String, list: List<Friend>) = save(key, JSONArray(list.map(Friend::toJson)).toString())
    private fun saveFavorites() = save(FAVORITES, JSONArray(favorites.toList()).toString())
    private fun save(key: String, value: String) { scope.launch(Dispatchers.IO) { store.put(key, value) } }

    private fun JSONObject.array(name: String): List<JSONObject> {
        val array = optJSONArray(name) ?: return emptyList()
        return (0 until array.length()).mapNotNull { array.optJSONObject(it) }
    }

    companion object {
        const val ENABLED = "friends.on"
        private const val MANUAL = "friends.manual"
        private const val FAVORITES = "friends.favorites"
        private const val ACCOUNTS = "friends.accounts"
    }
}
