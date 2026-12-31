package com.timora.nativeapp.data

import kotlinx.coroutines.Dispatchers
import kotlinx.coroutines.withContext
import org.json.JSONObject
import java.time.LocalDate

/** Explicit backend contracts; mutations are sent once, with no automatic replay. */
/** Запрос рекламы всех вузов — отбор по выбранному вузу делает приложение. */
private val ALL_INSTITUTIONS = mapOf("institution" to "*")
private val PUBLIC_SCHEDULE = setOf("api/institutions", "api/groups", "api/schedule", "api/schedule/range", "api/exams")

class TimoraApi(val session: DeviceSession, private val transport: HttpTransport) {
    suspend fun textbook(id: String): ByteArray {
        val token = session.ensure()
        val path = "api/app/textbooks/$id"
        return try {
            transport.download(path, token = token)
        } catch (error: ApiException) {
            if (error.code != 401) throw error
            transport.download(path, token = session.renew(token))
        }
    }
    /** Одноразовая ссылка сервера на файл (выгрузка журнала). */
    suspend fun download(path: String) = transport.download(path)
    /**
     * [preflight] — перед запросом проверить, отвечает ли сервер ([HttpTransport.ensureReachable]). По умолчанию — для всех:
     * проверка занимает доли секунды (и открывает соединение, по которому пойдёт сам запрос), а если сервер молчит —
     * сразу берётся работающий адрес вместо 12 секунд ожидания. Изменения нельзя повторить на другом сервере, если ответ
     * потерялся, поэтому им соединение нужно проверить заранее особенно.
     */
    private suspend fun request(path: String, body: JSONObject? = null, query: Map<String, String> = emptyMap(), timeout: Long = 30,
                                readOnly: Boolean = true, preflight: Boolean = true): JSONObject {
        val token = try {
            session.ensure()
        } catch (error: ApiException) {
            if (path !in PUBLIC_SCHEDULE || !(error.offline || error.code in 502..504)) throw error
            null
        }
        if (preflight) transport.ensureReachable()
        var raw = transport.execute(path, body, token, query, timeout)
        if (token != null && readOnly && raw.sessionRejected()) {
            val renewed = session.renew(token)
            raw = transport.execute(path, body, renewed, query, timeout)
        }
        return withContext(Dispatchers.Default) { raw.decode() }
    }
    suspend fun mindCapabilities() = MindCapabilities.from(request("api/ai/capabilities"))
    suspend fun mindLimits() = request("api/ai/limits", json())
    suspend fun streamMind(body: JSONObject) = transport.streamMind(body, session.ensure())
    suspend fun mindTutor(question: String, options: List<String>, about: String, model: String) =
        request("api/mind/tutor", json("question" to question.take(4000), "options" to org.json.JSONArray(options.take(40)),
            "about" to about.take(300), "model" to model), timeout = 90, readOnly = false).text("answer")

    suspend fun institutions() = request("api/institutions").objects("items").map(Institution::from)
    suspend fun groups(institution: String) = request("api/groups", query = mapOf("institution" to institution)).objects("groups").map(StudyGroup::from).filter { it.name.isNotBlank() }
    suspend fun lessons(institution: String, group: String, date: LocalDate) = request("api/schedule", json("institution" to institution, "group" to group, "date" to date.format(apiDate))).objects("lessons").map(Lesson::from)
    suspend fun lessonsRange(institution: String, group: String, from: LocalDate, to: LocalDate): Map<LocalDate, List<Lesson>> {
        val days = request("api/schedule/range", json("institution" to institution, "group" to group,
            "from" to from.format(apiDate), "to" to to.format(apiDate)), timeout = 30).optJSONObject("days")
            ?: throw ApiException("Не удалось прочитать расписание")
        // Missing, null or malformed days are not evidence of a day without classes.
        return buildMap {
            for (rawDate in days.keys()) {
                val date = runCatching { LocalDate.parse(rawDate, apiDate) }.getOrNull() ?: continue
                if (date.format(apiDate) != rawDate) continue
                if (date < from || date > to) continue
                val lessons = days.optJSONArray(rawDate) ?: continue
                if ((0 until lessons.length()).any { lessons.optJSONObject(it) == null }) continue
                put(date, lessons.objects().map(Lesson::from))
            }
        }
    }
    suspend fun teacherSchedule(institution: String, teacher: String, date: LocalDate) = request("api/teacher-schedule", json("institution" to institution, "teacher" to teacher, "date" to date.format(apiDate))).objects("days").map(ScheduleDay::from)
    suspend fun teachers(institution: String) = request("api/teachers", query = mapOf("institution" to institution)).objects("teachers").map(Teacher::from)
    /** Какой экран открыт (код без содержимого) — для статистики экранов; ответ не нужен. */
    suspend fun screen(code: String) { request("api/screen", json("screen" to code, "platform" to "android")) }
    suspend fun retakes(institution: String, group: String) = request("api/retakes", json("institution" to institution, "group" to group, "history" to true)).objects("retakes").map(Retake::from)
    suspend fun exams(institution: String, group: String) = request("api/exams", json("institution" to institution, "group" to group)).objects("exams").map(Exam::from)
    suspend fun grades(login: String, password: String, institution: String = AcademicInstitution.SIBSUTIS) =
        request("api/grades", json("login" to login, "password" to password, "institution" to institution), timeout = 45).objects("grades").map(Grade::from)
    suspend fun privateGrades(fullName: String, url: String) = request("api/private-grades", json("sources" to listOf(json("fullName" to fullName, "url" to url)).jsonArray()), timeout = 45).objects("grades").map(Grade::from)
    suspend fun validateEios(login: String, password: String, institution: String = AcademicInstitution.SIBSUTIS) =
        request("api/auth/check", json("login" to login, "password" to password, "institution" to institution), timeout = 45, readOnly = false).optBoolean("ok")
    suspend fun certificateTypes(institution: String = AcademicInstitution.SIBSUTIS) =
        request("api/certificate-types", query = mapOf("institution" to institution)).objects("items").map(CertificateType::from)
    suspend fun certificates(login: String, password: String, force: Boolean = false, institution: String = AcademicInstitution.SIBSUTIS) =
        request("api/certificates/list", json("login" to login, "password" to password, "institution" to institution),
        query = if (force) mapOf("force" to "true") else emptyMap(), timeout = 60).objects("items").map(CertificateRequest::from)
    /** Несданные задания и тесты из всех курсов ЭИОС: сервер входит в курсы и обходит каждый — отсюда долгий таймаут. */
    suspend fun courseTasks(login: String, password: String, force: Boolean = false) = request("api/eios/deadlines",
        json("login" to login, "password" to password), query = if (force) mapOf("force" to "true") else emptyMap(),
        timeout = 90).objects("items").map(CourseTask::from)
    suspend fun eiosContent(path: String, login: String, password: String, args: JSONObject, readOnly: Boolean): JSONObject =
        request("api/eios/$path", json("login" to login, "password" to password,
            "institution" to AcademicInstitution.SIBSUTIS).apply {
            args.keys().forEach { key -> if (!has(key)) put(key, args.get(key)) }
        }, timeout = if (path == "work") 90 else 45, readOnly = readOnly)

    fun eiosFileUrl(path: String): String? =
        path.takeIf { it.matches(Regex("/api/mini/eios/file/[A-Za-z0-9_-]+/[A-Za-z0-9._~%!-]+")) }
            ?.let { transport.baseUrl.trimEnd('/') + it }

    /** Заказ справки: сервер отвечает обновлённым списком заявок. Повтор того же вида за 3 минуты сервер отклонит (409). */
    suspend fun orderCertificate(text: String, amount: Int, login: String, password: String,
                                 institution: String = AcademicInstitution.SIBSUTIS, previous: Set<String> = emptySet()): List<CertificateRequest> {
        val response = request("api/certificates", json("text" to text, "amount" to amount, "login" to login,
            "password" to password, "institution" to institution), timeout = 110, readOnly = false)
        val items = response.objects("items").map(CertificateRequest::from)
        if (!response.optBoolean("ok") || items.none { it.id.isNotBlank() && it.id !in previous && it.text.trim().equals(text.trim(), true)
                && it.amount.trim().toIntOrNull() == amount && it.stage != CertificateStage.REJECTED })
            throw ApiException("Вуз пока не подтвердил заказ. Обновите «Мои справки» перед повтором.")
        return items
    }
    suspend fun report(text: String) = request("api/report", json("text" to text), readOnly = false).optBoolean("ok")
    private fun socialPath(provider: AuthProvider): String = when (provider) { AuthProvider.TELEGRAM -> "telegram"; AuthProvider.VK -> "vk"; else -> error("EIOS is not a social provider") }
    /** Обмен кода VK ID: сервер получает профиль и сразу привязывает ВКонтакте к этому устройству. */
    suspend fun vkExchange(code: String, verifier: String, vkDeviceId: String, state: String = "") = request("api/vk/exchange",
        json("code" to code, "code_verifier" to verifier, "redirect_uri" to VkId.redirectUri,
            "device_id" to session.deviceId(), "vk_device_id" to vkDeviceId, "state" to state), timeout = 30, readOnly = false)
    suspend fun startSocial(provider: AuthProvider) = SocialLink.from(request("api/${socialPath(provider)}/link", json("device_id" to session.deviceId()), timeout = 20, readOnly = false))
    suspend fun socialStatus(provider: AuthProvider) = SocialStatus.from(request("api/${socialPath(provider)}/status", query = mapOf("device_id" to session.deviceId()), timeout = 20, preflight = true))
    suspend fun unlinkSocial(provider: AuthProvider) = request("api/${socialPath(provider)}/unlink", json("device_id" to session.deviceId()), readOnly = false)
    suspend fun requestEmailCode(email: String, signIn: Boolean): Int? {
        val scope = if (signIn) "auth" else "account"
        val response = request("api/$scope/email/start", json("device_id" to session.deviceId(), "email" to email), readOnly = false)
        if (!signIn && response.optBoolean("already")) return null
        if (!response.optBoolean("sent")) {
            throw ApiException("Сервер не подтвердил отправку кода")
        }
        return response.optInt("resendAfter", 60).coerceIn(0, 3600)
    }
    suspend fun confirmEmail(email: String, code: String, signIn: Boolean): JSONObject {
        val scope = if (signIn) "auth" else "account"
        return request("api/$scope/email/confirm", json(
            "device_id" to session.deviceId(), "email" to email, "code" to code), readOnly = false)
    }
    suspend fun accountMe(): JSONObject = request("api/account/me", json("device_id" to session.deviceId()), preflight = true)
    /** Человек принял документы (правила, политику, согласие на обработку данных): сервер запомнит это за аккаунтом. */
    suspend fun acceptConsent(version: String, documents: List<String>): JSONObject = request("api/account/consent",
        json("device_id" to session.deviceId(), "version" to version, "documents" to org.json.JSONArray(documents)), timeout = 20, readOnly = false)
    /** Google и Яндекс ID (social_auth.py): адрес страницы входа провайдера и одноразовый state. */
    suspend fun oauthStart(provider: AuthProvider, purpose: String) = request("api/oauth/start",
        json("device_id" to session.deviceId(), "provider" to provider.apiName, "purpose" to purpose), timeout = 20, readOnly = false)
    /** Возврат из браузера: state и наш одноразовый код меняются на профиль Timora. */
    suspend fun oauthFinish(state: String, code: String) = request("api/oauth/finish",
        json("device_id" to session.deviceId(), "state" to state, "code" to code), timeout = 30, readOnly = false)
    /** Отключает Google или Яндекс от профиля (вход на этом устройстве остаётся). */
    /** «Войти через Timora»: что за приложение просит доступ, решение студента, его подключённые приложения. */
    suspend fun connectInfo(code: String) = ConnectInfo.from(request("api/account/connect/info", json("code" to code), timeout = 15))
    suspend fun connectDecide(code: String, allow: Boolean) = ConnectInfo.from(request("api/account/connect/decide",
        json("code" to code, "allow" to allow), timeout = 15, readOnly = false))
    suspend fun connections() = request("api/account/connections", json(), timeout = 15).objects("items").map(ConnectedApp::from)
    suspend fun revokeConnection(id: String) = request("api/account/connections/revoke", json("id" to id), timeout = 15,
        readOnly = false).objects("items").map(ConnectedApp::from)
    suspend fun unlinkAccountProvider(provider: AuthProvider) = request("api/account/unlink",
        json("device_id" to session.deviceId(), "provider" to provider.apiName), readOnly = false)
    suspend fun syncAccount(account: Account, group: String, eiosLogin: String = "", forgetEiosPassword: Boolean = false,
                            eiosPassword: String = "", institution: String = ""): JSONObject = request("api/account/sync", json(
        "device_id" to session.deviceId(), "first_name" to account.firstName, "last_name" to account.lastName,
        "email" to account.email, "group" to group, "eios_login" to eiosLogin, "forget_eios_password" to forgetEiosPassword,
    ).apply {
        // Пустые поля не отправляем: null сервер для строк не принимает.
        if (eiosPassword.isNotBlank()) put("eios_password", eiosPassword)
        if (institution.isNotBlank()) put("institution", institution)
    }, readOnly = false).also { if (it.text("id").isBlank()) throw ApiException("Сервер не подтвердил сохранение профиля") }
    suspend fun forgetAccount(): JSONObject = request("api/account/forget", json("device_id" to session.deviceId()), readOnly = false)
        .also { if (!it.optBoolean("ok")) throw ApiException("Сервер не подтвердил удаление аккаунта. Попробуйте позже.") }
    suspend fun exportAccount(): JSONObject = request("api/account/export", json("device_id" to session.deviceId()))
    suspend fun revokeSession(): JSONObject = request("api/session/revoke", json("device_id" to session.deviceId()), readOnly = false)
    /** Пары, добавленные старостой группы: список, сохранение, удаление (целиком или за один день) — мост на мини-апп. */
    suspend fun groupLessons(institution: String, group: String): List<GroupLessonEntry> =
        app("lessons/list", json("institution" to institution, "group" to group), readOnly = true).objects("items").map(GroupLessonEntry::from)
    suspend fun saveGroupLesson(institution: String, group: String, draft: GroupLessonDraft): GroupLessonEntry {
        val body = draft.toJson().apply { put("institution", institution); put("group", group) }
        return GroupLessonEntry.from(app("lessons/save", body).getJSONObject("item"))
    }
    suspend fun deleteGroupLesson(institution: String, group: String, id: Int, day: String = "") {
        app("lessons/delete", json("institution" to institution, "group" to group, "id" to id, "day" to day))
    }
    /** Посещаемость, заметки и синхронизация — через мост /api/app/…: те же обработчики, что у мини-аппа. */
    suspend fun app(path: String, body: JSONObject = JSONObject(), timeout: Long = 30, readOnly: Boolean = false): JSONObject =
        request("api/app/$path", body, timeout = timeout, readOnly = readOnly)
    /**
     * Состояние сервиса. Молча null при сбое: баннер — не повод для ошибки. Сервер заодно называет живые
     * адреса — они сразу уходят в выбор самого быстрого.
     */
    suspend fun serviceStatus(): MaintenanceNotice? {
        val status = try { request("api/status", timeout = 12) } catch (e: ApiException) { return null }
        transport.remember(status.strings("endpoints"))
        return MaintenanceNotice.from(status.optJSONObject("maintenance"))
    }
    /** Замер `/health` у всех серверов и переход на самый быстрый (при запуске и возвращении в приложение). */
    suspend fun pickFastestServer() = transport.pickFastest()
    /** Названия предметов, корпусов и типов занятий на языке интерфейса (открытые данные: до 60 строк за запрос). */
    suspend fun translate(lang: String, texts: List<String>): Map<String, String> {
        if (texts.isEmpty()) return emptyMap()
        val items = request("api/mini/translate", json("lang" to lang, "texts" to texts.take(60).jsonArray()), timeout = 25, readOnly = false)
            .optJSONObject("items") ?: return emptyMap()
        return items.keys().asSequence().associateWith { items.optString(it) }.filterValues(String::isNotBlank)
    }
    /** «institution=*» — все баннеры с вузами: приложение само показывает рекламу выбранного вуза (как iOS и мини-апп). */
    suspend fun ads() = AdsState.from(request("api/ads", json(), query = ALL_INSTITUTIONS, timeout = 15))
    suspend fun setAdsOff(off: Boolean) = AdsState.from(request("api/ads/settings", json("off" to off), query = ALL_INSTITUTIONS,
        timeout = 15, readOnly = false))
    suspend fun adEvent(id: String, kind: String) { request("api/ads/event", json("id" to id, "kind" to kind, "visible" to (kind == "view")), timeout = 10, readOnly = false) }
    suspend fun places(): PlacesResult {
        val j = request("api/places")
        val center = j.optJSONObject("city")?.optJSONArray("center")?.takeIf { it.length() >= 2 }?.let { LatLon(it.getDouble(0), it.getDouble(1)) }
        return PlacesResult(j.objects("items").map(CampusPlace::from), center)
    }
    suspend fun cityMap(): JSONObject = request("api/map/city", timeout = 60)
    suspend fun route(from: LatLon, to: LatLon, mode: String = "foot"): RoutePlan = RoutePlan.from(request("api/route", json("from_lat" to from.lat, "from_lon" to from.lon, "to_lat" to to.lat, "to_lon" to to.lon, "mode" to mode)))
}
