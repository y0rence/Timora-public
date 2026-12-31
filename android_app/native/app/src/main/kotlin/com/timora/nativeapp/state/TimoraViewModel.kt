package com.timora.nativeapp.state

import android.app.Application
import android.net.Uri
import android.provider.OpenableColumns
import android.util.Base64
import androidx.lifecycle.AndroidViewModel
import androidx.lifecycle.viewModelScope
import com.timora.nativeapp.BuildConfig
import com.timora.nativeapp.data.*
import com.timora.nativeapp.widget.ScheduleWidget
import kotlinx.coroutines.*
import kotlinx.coroutines.flow.MutableStateFlow
import kotlinx.coroutines.flow.StateFlow
import kotlinx.coroutines.flow.asStateFlow
import kotlinx.coroutines.flow.update
import org.json.JSONArray
import org.json.JSONObject
import java.time.LocalDate
import java.time.temporal.TemporalAdjusters
import java.time.DayOfWeek

/** Кабинет старосты: сводка, заявки, открытый журнал предмета и черновик списка группы. */
data class CabinetUi(
    val overview: AttOverview? = null, val error: String? = null,
    val requests: GroupRequests? = null, val requestsError: String? = null,
    val journal: Journal? = null, val journalError: String? = null,
    val preview: RosterPreview? = null,
) {
    val requestsCount get() = requests?.requests?.size ?: 0
    val isStarosta get() = overview?.isStarosta ?: (requests?.role == "starosta")
}

/** «ип 514», «ИП-514», «ИП514» — одна группа. */
fun sameGroupName(a: String, b: String) = a.filterNot { it.isWhitespace() || it == '-' }.uppercase() == b.filterNot { it.isWhitespace() || it == '-' }.uppercase()

data class TimoraUiState(
    val ready: Boolean = false, val account: Account? = null, val guest: Boolean = false,
    val onboardingComplete: Boolean = false, val signInRequested: Boolean = false,
    val institution: String = "sibsutis", val institutions: List<Institution> = emptyList(),
    val groups: List<StudyGroup> = emptyList(), val group: String = "",
    val date: LocalDate = LocalDate.now(), val lessons: List<Lesson> = emptyList(),
    val todayLessons: List<Lesson> = emptyList(), val tomorrowLessons: List<Lesson> = emptyList(),
    val week: List<ScheduleDay> = emptyList(), val exams: List<Exam> = emptyList(),
    val grades: List<Grade> = emptyList(), val teachers: List<Teacher> = emptyList(),
    val teacherDays: List<ScheduleDay> = emptyList(),
    /** «Расписание преподавателя» (data/TeacherMode.kt): его пары вместо группы, своя группа — в красной рамке. */
    val teacherMode: TeacherMode = TeacherMode(),
    val certificateTypes: List<CertificateType> = emptyList(),
    val certificates: List<CertificateRequest> = emptyList(),
    val settings: UiSettings = UiSettings(),
    val socialLink: SocialLink? = null, val socialProvider: AuthProvider? = null,
    val socialStatus: SocialStatus? = null, val linkedProviders: Set<AuthProvider> = emptySet(),
    val busy: Set<String> = emptySet(), val error: String? = null, val notice: String? = null,
    val eiosLinked: Boolean = false, val emailVerified: Boolean = false,
    /** Вуз выбран явно. Порядок шагов как в iOS: вход → вуз → имя → группа. */
    val institutionChosen: Boolean = false,
    val favoriteGroups: List<String> = emptyList(),
    val groupsError: String? = null, val groupsUsingCache: Boolean = false,
    val socialState: SocialState = SocialState.NotLinked,
    /** Реклама с сервера: верхняя полоска и слоты карусели. adsOff — человек её отключил. */
    val ads: AdsState? = null,
    /** Технические работы с сервера и текст, который студент уже скрыл крестиком. */
    val maintenance: MaintenanceNotice? = null, val dismissedMaintenance: String = "",
    /** Пары, добавленные старостой (редактор): null — ещё не загружены. */
    val groupLessons: List<GroupLessonEntry>? = null,
    val notes: List<LessonNote> = emptyList(), val groupNotes: List<LessonNote> = emptyList(), val canShareNotes: Boolean = false,
    val groupNotesMember: Boolean = false,
    /** Посещаемость (СибГУТИ): роль и подтверждение, пары на сегодня с отметкой, моя статистика. */
    val roles: RolesState? = null, val myClasses: List<MyClass> = emptyList(), val myStats: MyStatsResponse? = null,
    val codeTarget: MyClass? = null,
    val cabinet: CabinetUi = CabinetUi(),
    /** Пересдачи группы из общей таблицы вуза (только СибГУТИ). */
    val retakes: List<Retake> = emptyList(),
    /** Несданные задания и тесты из курсов ЭИОС (СибГУТИ, с подключённым ЭИОС); ошибка — последнего обновления. */
    val courseTasks: List<CourseTask> = emptyList(), val courseTasksError: String? = null,
    /** Частные таблицы успеваемости: оценки из них — вместе с оценками ЭИОС. */
    val privateSheets: List<PrivateSheet> = emptyList(),
    /** Избранные преподаватели — наверху списка, как в iOS. */
    val favoriteTeachers: Set<String> = emptySet(),
    /** Избранные пары (закладка): ключ — предмет и тип (data/DesignModels.kt, FavoriteLessons). */
    val favoriteLessons: Set<String> = emptySet(),
    /** Сколько напоминаний о парах сейчас стоит — видно в настройках, что они реально запланированы. */
    val scheduledReminders: Int = 0,
    /** Пары, изменившиеся с прошлой загрузки дня («ЗАМЕНА»): день → подписи пар. */
    val changedLessons: Map<LocalDate, Set<String>> = emptyMap(),
    /** Когда расписание в последний раз получено с сервера (мс); 0 — ещё не получали. */
    val scheduleSyncedAt: Long = 0L,
    /** Сети не было, на экране сохранённое расписание — об этом сказано в подписи, а не выдано за свежее. */
    val scheduleStale: Boolean = false,
    /** Приложение заблокировано: после минуты в фоне (если включено в настройках) нужен код, отпечаток или шаблон телефона. */
    val locked: Boolean = false,
    /** Сервер, на который приложение сейчас ходит (выбирает само по отклику), и его отклик в секундах. */
    val serverUrl: String = "", val serverSeconds: Double? = null,
    /** Вошли в аккаунт, у которого ещё нет принятых документов: показываем экран согласий (один раз на аккаунт). */
    val consentRequired: Boolean = false,
) {
    fun isChanged(lesson: Lesson, date: LocalDate = this.date) =
        settings.highlightChanges && changedLessons[date]?.contains(lesson.signature) == true
    val authenticated get() = account != null
    val needsProfileSetup get() = authenticated && account?.firstName.isNullOrBlank()
    val needsInstitutionSetup get() = !institutionChosen
    val selectedInstitution get() = institutions.firstOrNull { it.id == institution }
    /** Откуда расписание: учебная группа или «преподаватель + своя группа» (ключ кэша, data/TeacherMode.kt). */
    val scheduleSource get() = if (teacherMode.isActive) teacherMode.sourceKey else group
    val availableInstitutions get() = AcademicInstitution.merged(institutions)
    val currentInstitution get() = availableInstitutions.firstOrNull { it.id == institution }
    fun isFavorite(group: String) = favoriteGroups.any { it.equals(group, ignoreCase = true) }
    val gradeScale get() = GradeRules.scale(institution, grades)
    /** Все события сессии впереди (экзамены, зачёты, консультации) — как на главной iOS. */
    val upcomingExams get() = exams.filter { (it.daysRemaining() ?: -1) >= 0 }.sortedBy { it.parsedDate }
    val courseTasksAvailable get() = institution == AcademicInstitution.SIBSUTIS && eiosLinked
    /** «Ближайшие дедлайны»: сессия и несданные работы из ЭИОС по времени, просроченные работы — первыми. */
    val deadlines get() = DeadlineEntry.merge(upcomingExams, courseTasks)
    /** На главной — ближайшее, что ещё впереди. */
    val nextDeadline get() = deadlines.firstOrNull { !it.isOverdue }
    /** Сервер присылает рекламу всех вузов — показываем ту, что для выбранного (смена вуза — без запроса). */
    private val visiblePromos get() = ads?.takeUnless { it.adsOff }?.banners?.filter { it.isShownFor(institution) }.orEmpty()
    val topPromo get() = visiblePromos.firstOrNull(PromoBanner::isTop)
    val mainPromos get() = visiblePromos.filterNot(PromoBanner::isTop)
    val adsOff get() = ads?.adsOff == true
    val attendanceAvailable get() = institution == AcademicInstitution.SIBSUTIS && roles?.available == true
    /** Что видно у пар: сначала заметки старосты (если включены), потом свои. */
    /** Скрытое студентом сообщение не возвращается, пока текст не изменится (то есть не начнётся другая неполадка). */
    val visibleMaintenance get() = maintenance?.takeIf { it.message != dismissedMaintenance }
    val visibleNotes get() = (if (settings.groupNotes) groupNotes else emptyList()) + (if (settings.lessonNotes) notes else emptyList())
    /**
     * Заметки к паре, как в iOS: по дню, началу и названию; пару перенесли на другое время —
     * находим по названию (если на это время в дне нет другой пары с таким же названием).
     */
    fun notesFor(lesson: Lesson, date: LocalDate, day: List<Lesson> = emptyList()): List<LessonNote> {
        val iso = date.toString()
        fun same(a: String, b: String) = a.trim().equals(b.trim(), ignoreCase = true)
        return visibleNotes.filter { note ->
            note.date == iso && same(note.name, lesson.name) &&
                (note.start == lesson.start || day.none { it.start == note.start && same(it.name, note.name) } &&
                    day.firstOrNull { same(it.name, note.name) } === lesson)
        }
    }
    /** Заметки к парам, которых в этот день уже нет (пару отменили) — их можно перенести или удалить. */
    fun orphanNotes(date: LocalDate, day: List<Lesson>): List<LessonNote> {
        val iso = date.toString()
        return visibleNotes.filter { note -> note.date == iso && day.none { it.name.trim().equals(note.name.trim(), ignoreCase = true) } }
    }
    fun isBusy(key: String) = key in busy
    fun isFavorite(lesson: Lesson) = FavoriteLessons.key(lesson) in favoriteLessons
    /** ✏️ в «Расписании»: подтверждённый староста или заместитель этой группы этого вуза (роль привязана к вузу). */
    val canEditLessons get() = roles?.isLeader == true && group.isNotBlank() && roles.institution.ifBlank { AcademicInstitution.SIBSUTIS } == institution &&
        sameGroupName(roles.group, group)
}

/** Список заданий ЭИОС свежий 20 минут — как в iOS и на сервере. */
private const val COURSE_TASKS_TTL_MS = 20 * 60 * 1000L
/** Точка, снятая перед вводом кода, годна 90 секунд: дольше человек мог уйти от корпуса. */
private const val HELD_FIX_MS = 90_000L
/** Не чаще раза в минуту проверяем кэш расписания при возвращении в приложение. */
private const val FOREGROUND_CHECK_MS = 60_000L

/** All state writes occur on the main dispatcher. Network and Keystore work stay off it. */
class TimoraViewModel @JvmOverloads constructor(
    application: Application,
    private val store: SecretStore = KeystoreStore(application),
    private val transport: HttpTransport = HttpTransport(BuildConfig.API_BASE, BuildConfig.API_FALLBACK, extras = listOf(BuildConfig.API_NSK, BuildConfig.API_NL_ALIAS, BuildConfig.API_EDGE)),
    private val widgetUpdater: (Application) -> Unit = { ScheduleWidget.updateAll(it) },
    private val widgetPinRequester: (Application) -> Boolean = { ScheduleWidget.requestPin(it) },
    private val reminderScheduler: (Application, List<Lesson>, List<Lesson>, Int, Boolean) -> Int =
        { app, today, tomorrow, lead, enabled -> com.timora.nativeapp.reminders.LessonReminders.reschedule(app, today, tomorrow, lead, enabled) },
    /** Есть ли на телефоне экран блокировки (код, шаблон, отпечаток): без него блокировку приложения включить нельзя. */
    private val deviceSecure: (Application) -> Boolean = { app -> app.getSystemService(android.app.KeyguardManager::class.java)?.isDeviceSecure == true },
) : AndroidViewModel(application) {
    val api = TimoraApi(DeviceSession(store, transport), transport)
    /** Друзья (data/Friends.kt): по ID с подтверждением друга или вручную; по умолчанию выключены. */
    val friends = FriendsStore(api, store, viewModelScope)
    val mind = MindStore(api, store, viewModelScope)
    /** Обновление приложения (data/AppUpdate.kt): проверить → скачать → установить, карточка в Настройках. */
    val appUpdates = AppUpdates(application, transport, viewModelScope)
    /** Колокольчики у пересдач (reminders/RetakeReminders.kt): бот и локальные напоминания. */
    val retakeBells = com.timora.nativeapp.reminders.RetakeBells(api, application)
    /** «Пары в Календаре»: выгруженные дни и id событий хранятся в зашифрованном хранилище. */
    private val calendar = com.timora.nativeapp.reminders.CalendarSync(application, { store.get("calendar.days") }, { store.put("calendar.days", it) })
    private val schedule = ScheduleRepository(viewModelScope, store,
        fetch = { scheduleDay(it.institution, it.group, it.date) },
        fetchRange = { scheduleRange(it.institution, it.group, it.from, it.to) })
    private val mutable = MutableStateFlow(TimoraUiState())
    val state: StateFlow<TimoraUiState> = mutable.asStateFlow()
    private val jobs = mutableMapOf<String, Job>()
    private var eiosLogin = ""
    private var eiosInstitution = AcademicInstitution.SIBSUTIS
    private var eiosPasswordSaved = false
    private fun gradeCacheKey(institution: String, login: String) =
        if (institution == AcademicInstitution.SIBSUTIS) "grades:$login" else "grades:$institution:$login"
    private var eiosPassword = ""
    private var contextVersion = 0L
    private fun updateWidget() = widgetUpdater(getApplication())
    /** Язык интерфейса сменили: виджеты рисуются вне экрана и сами не узнают. */
    fun languageChanged() = updateWidget()

    init {
        com.timora.nativeapp.i18n.Tr.remote = { lang, texts -> api.translate(lang, texts) }
        bootstrap()
    }
    private fun launch(key: String, replace: Boolean = false, block: suspend () -> Unit) {
        if ((jobs["delete"]?.isActive == true || jobs["logout"]?.isActive == true) && key !in setOf("delete", "logout")) return
        if (key in setOf("delete", "logout") && (jobs["delete"]?.isActive == true || jobs["logout"]?.isActive == true)) return
        if (jobs[key]?.isActive == true && !replace) return
        val previous = jobs.remove(key)
        previous?.cancel()
        // Mark queued work immediately: bootstrap/selection must not briefly report idle
        // before their newly scheduled day/home jobs start on the next dispatcher turn.
        mutable.update { it.copy(busy = it.busy + key, error = null) }
        val job = viewModelScope.launch(start = CoroutineStart.LAZY) {
            // An old encrypted preference write must finish before its replacement begins.
            previous?.join()
            try { block() } catch (e: CancellationException) { throw e }
            catch (e: Exception) {
                // Сообщение без причины ничего не говорит: добавляем короткий код (тип сбоя) — по нему видно, что сломалось.
                if (e !is ApiException) android.util.Log.w("Timora", "Сбой действия «$key»", e)
                mutable.update { it.copy(error = (e as? ApiException)?.message ?: "Не удалось выполнить действие. Попробуйте ещё раз. [${e.javaClass.simpleName}]") }
            }
            finally { if (jobs[key] === coroutineContext[Job]) { jobs.remove(key); mutable.update { it.copy(busy = it.busy - key) } } }
        }
        jobs[key] = job; job.start()
    }
    private suspend fun persist(name: String, value: String) = withContext(Dispatchers.IO) { store.put(name, value) }
    private suspend fun remove(name: String) = withContext(Dispatchers.IO) { store.remove(name) }
    private var lastScreen = ""
    /** Вышел из аккаунта, и гостевого режима уже нет: после выхода прежний аккаунт не создаёт новую сессию устройства (AND-1-04). */
    private fun sessionGone() = mutable.value.account == null && !mutable.value.guest
    /** Открыт экран (код вкладки или маршрута): уходит в статистику «какие экраны открывают чаще». Без ожидания, ошибки молча. */
    fun trackScreen(code: String) {
        if (code.isBlank() || code == lastScreen) return
        lastScreen = code
        viewModelScope.launch {
            if (sessionGone()) return@launch
            runCatching { api.screen(code) }
        }
    }
    fun clearFeedback() { mutable.update { it.copy(error = null, notice = null) } }
    fun showError(message: String) { mutable.update { it.copy(error = message) } }
    fun showNotice(message: String) { mutable.update { it.copy(notice = message) } }
    /** Вернуться со шага группы к выбору вуза (ошибся вузом на онбординге). */
    fun resetInstitutionChoice() = launch("selection", replace = true) {
        remove("institution.chosen")
        mutable.update { it.copy(institutionChosen = false) }
    }
    fun bootstrap() = launch("bootstrap") {
        withContext(Dispatchers.IO) {
            // Одна сбойная запись (сброс Keystore после обновления ОС, битая страница флеша) не должна оставлять
            // приложение навсегда на «loading»: нечитаемая запись — как отсутствующая, её поле получает значение
            // по умолчанию, а сама запись убирается, чтобы не портить каждый следующий запуск (AND-1-02).
            fun read(name: String): String? = try { store.get(name) } catch (e: CancellationException) { throw e }
                catch (e: Exception) {
                    android.util.Log.w("Timora", "Нечитаемая запись «$name» пропущена", e)
                    runCatching { store.remove(name) }
                    null
                }
            // Сервер, выбранный в прошлый раз, и список живых адресов — до первого запроса.
            transport.persistIn(store)
            val account = read("account")?.let { Account.from(JSONObject(it)) }
            val settings = JSONObject(read("settings") ?: "{}")
            // Timora AI убран, как в iOS: стираем его историю, ключ и настройки с устройства.
            listOf("ai.settings", "ai.key", "ai.messages").forEach(store::remove)
            try { mind.restore() } catch (e: CancellationException) { throw e } catch (e: Exception) {
                android.util.Log.w("Timora", "История Mind не восстановлена из-за сбоя хранилища", e)
            }
            eiosLogin = read("eios.login").orEmpty(); eiosPassword = read("eios.password").orEmpty()
            eiosInstitution = read("eios.institution") ?: AcademicInstitution.SIBSUTIS
            eiosPasswordSaved = read("eios.password.saved") == "true"
            val storedInstitution = read("institution")
            val institution = storedInstitution ?: AcademicInstitution.SIBSUTIS
            val storedGroup = read("group").orEmpty()
            TimoraUiState(ready = true, account = account,
                guest = account == null && read("guest") == "true", onboardingComplete = read("onboarding") == "true",
                institution = institution, group = storedGroup,
                // Уже настроенные установки (есть сохранённый вуз или группа) заново вуз не спрашиваем.
                emailVerified = account != null && read("email.verified") == "true",
                institutionChosen = read("institution.chosen") == "true" || storedInstitution != null || storedGroup.isNotBlank(),
                favoriteGroups = read("favorites")?.let { raw -> JSONArray(raw).let { a -> (0 until a.length()).map { a.optString(it) } } }.orEmpty(),
                institutions = read("institutions")?.let { JSONArray(it).objects().map(Institution::from) }.orEmpty(),
                grades = (if (account != null && eiosInstitution == institution) read(gradeCacheKey(institution, eiosLogin))?.let { JSONArray(it).objects().map(Grade::from) }.orEmpty() else emptyList()) +
                    (read("private.grades")?.let { JSONArray(it).objects().map(Grade::from) }.orEmpty()),
                privateSheets = read("private.sheets")?.let { JSONArray(it).objects().map(PrivateSheet::from) }.orEmpty(),
                favoriteTeachers = read("teachers.favorites")?.let { raw -> JSONArray(raw).let { a -> (0 until a.length()).map { a.optString(it) } } }.orEmpty().toSet(),
                favoriteLessons = read("lessons.favorites")?.let { raw -> JSONArray(raw).let { a -> (0 until a.length()).map { a.optString(it) } } }.orEmpty().toSet(),
                teacherMode = TeacherMode.from(read(TeacherMode.STORE_KEY)),
                eiosLinked = account != null && eiosInstitution == institution && eiosLogin.isNotBlank() &&
                    (eiosPassword.isNotBlank() || eiosPasswordSaved),
                courseTasks = (if (account != null) read("tasks:$eiosLogin")?.let { JSONArray(it).objects().map(CourseTask::from) } else null).orEmpty(),
                settings = UiSettings.from(settings),
                dismissedMaintenance = read("maintenance.dismissed").orEmpty(),
            )
        }.also { restored -> mutable.value = restored.copy(busy = mutable.value.busy) }
        applyZone()
        applyLockPolicy()
        loadInstitutions(); loadGroups(); loadAds(); refreshServiceStatus()
        if (mutable.value.group.isNotBlank()) { refreshSchedule(); loadExams(); loadNotes() }
        if (mutable.value.account != null) { refreshAccount(); loadRoles(); loadCourseTasks() }
        // Фоновое обновление расписания могло слететь (переустановка, очистка данных) — ставим заново.
        if (mutable.value.group.isNotBlank()) com.timora.nativeapp.reminders.ScheduleWatch.schedule(getApplication(), true)
    }

    fun loadInstitutions() = launch("institutions", replace = true) {
        val items = api.institutions()
        persist("institutions", items.jsonArray { json("id" to it.id, "name" to it.name, "short" to it.short, "features" to JSONArray(it.features),
            "logo" to it.logo, "city" to it.city, "tz" to it.tz) }.toString())
        mutable.update { it.copy(institutions = items) }
        applyZone()
    }
    fun loadGroups() = launch("groups", replace = true) {
        val institution = mutable.value.institution
        var cached: List<StudyGroup>? = null
        withContext(Dispatchers.IO) { store.get("groups:$institution") }?.let { raw ->
            cached = withContext(Dispatchers.Default) { JSONArray(raw).objects().map(StudyGroup::from) }
            if (institution == mutable.value.institution) mutable.update { it.copy(groups = cached.orEmpty()) }
        }
        try {
            val items = api.groups(institution)
            persist("groups:$institution", items.jsonArray { json("id" to it.id, "name" to it.name, "institute" to it.institute, "course" to it.course, "speciality" to it.speciality) }.toString())
            if (institution == mutable.value.institution) mutable.update { it.copy(groups = items, groupsError = null, groupsUsingCache = false) }
        } catch (e: ApiException) {
            // Как в iOS: ошибка не всплывает тостом, а показывается над списком; есть кэш — работаем на нём.
            if (institution == mutable.value.institution) mutable.update { it.copy(
                groupsError = if (e.offline) "Нет сети — показан сохранённый список групп" else "Не удалось обновить список групп",
                groupsUsingCache = !cached.isNullOrEmpty()) }
        }
    }
    fun toggleFavoriteGroup(name: String) = launch("favorites") {
        val current = mutable.value.favoriteGroups
        val next = if (current.any { it.equals(name, true) }) current.filterNot { it.equals(name, true) } else current + name
        persist("favorites", JSONArray(next).toString())
        mutable.update { it.copy(favoriteGroups = next) }
    }

    fun continueAsGuest() = launch("auth") {
        if (mutable.value.account != null) return@launch
        cancelSocial()
        persist("guest", "true"); mutable.update { it.copy(guest = true, signInRequested = false) }
    }
    fun enterSignIn() {
        if (mutable.value.account == null) mutable.update { it.copy(signInRequested = true, error = null, notice = null) }
    }
    fun returnToGuest() {
        if (mutable.value.account != null || !mutable.value.guest) return
        jobs.remove("auth")?.cancel(); cancelSocial()
        mutable.update { it.copy(signInRequested = false, error = null, notice = null, busy = it.busy - "auth") }
    }
    private fun requireAccount(): Account = mutable.value.account ?: run {
        enterSignIn()
        throw ApiException("Для этого действия войдите в аккаунт")
    }
    fun completeOnboarding() = launch("onboarding") {
        persist("onboarding", "true"); mutable.update { it.copy(onboardingComplete = true) }
    }
    private suspend fun cancelContextJobs() {
        contextVersion++
        listOf("schedule", "home", "week", "exams", "grades", "teachers", "teacher", "prefetch").forEach { key ->
            jobs.remove(key)?.cancel()
            mutable.update { it.copy(busy = it.busy - key) }
        }
        schedule.cancelPending()
    }
    /** Дни, «сейчас» и даты запросов — в поясе выбранного вуза (TimoraZone, 16.11.2026). */
    private fun applyZone() {
        val state = mutable.value
        com.timora.nativeapp.data.TimoraZone.apply(getApplication(),
            com.timora.nativeapp.data.TimoraZone.idFor(state.institutions.firstOrNull { it.id == state.institution }))
    }
    fun selectInstitution(id: String) = launch("selection", replace = true) { setInstitution(id) }
    private suspend fun setInstitution(id: String) {
        persist("institution.chosen", "true")
        if (id == mutable.value.institution) {
            persist("institution", id)
            mutable.update { it.copy(institutionChosen = true) }
            if (mutable.value.groups.isEmpty()) loadGroups()
            return
        }
        cancelContextJobs()
        persist("institution", id); persist("group", "")
        // «ЗАМЕНА» прежнего вуза не подсвечивает пары нового: совпавшая подпись — ещё не замена (AND-1-05).
        mutable.update { it.copy(institution = id, institutionChosen = true, group = "", groups = emptyList(), groupsError = null, groupsUsingCache = false, lessons = emptyList(), todayLessons = emptyList(), tomorrowLessons = emptyList(), week = emptyList(), grades = emptyList(), exams = emptyList(), teachers = emptyList(), teacherDays = emptyList(), changedLessons = emptyMap()) }
        mutable.update { it.copy(eiosLinked = eiosInstitution == id && eiosLogin.isNotBlank() &&
            (eiosPassword.isNotBlank() || eiosPasswordSaved),
            certificates = emptyList(), certificateTypes = emptyList()) }
        remove("certificates.cache")
        applyZone()
        updateWidget()
        loadGroups()
    }
    fun selectGroup(name: String) = launch("selection", replace = true) {
        val group = name.trim()
        if (group.isEmpty()) throw ApiException("Выберите группу")
        cancelContextJobs(); persist("group", group)
        // «ЗАМЕНА» прежней группы не подсвечивает пары новой: подписи совпадают у общих лекций и физкультуры (AND-1-05).
        mutable.update { it.copy(group = group, lessons = emptyList(), todayLessons = emptyList(), tomorrowLessons = emptyList(), week = emptyList(), exams = emptyList(), date = LocalDate.now(), changedLessons = emptyMap()) }
        updateWidget()
        com.timora.nativeapp.reminders.ScheduleWatch.schedule(getApplication(), true)
        refreshSchedule(); loadExams(); loadNotes()
        mutable.value.account?.let { account -> api.syncAccount(account, group, eiosLogin) }
    }
    fun selectDate(date: LocalDate) {
        mutable.update { it.copy(date = date, lessons = emptyList()) }; loadDay()
    }
    private fun selectedKey(date: LocalDate = mutable.value.date) = mutable.value.let { ScheduleKey(it.institution, it.scheduleSource, date) }
    private fun sameContext(key: ScheduleKey) = mutable.value.institution == key.institution && mutable.value.scheduleSource == key.group

    /** Пары дня по источнику расписания: группа или «преподаватель + своя группа» (data/TeacherMode.kt). */
    private suspend fun scheduleDay(institution: String, source: String, date: LocalDate): List<Lesson> {
        val (teacher, own) = TeacherMode.parse(source) ?: return api.lessons(institution, source, date)
        return coroutineScope {
            val week = async { api.teacherSchedule(institution, teacher, date) }
            val studying = async { if (own.isBlank()) emptyList() else api.lessons(institution, own, date) }
            TeacherSchedule.merge(TeacherSchedule.lessons(week.await(), date), studying.await(), teacher, own)
        }
    }
    private suspend fun scheduleRange(institution: String, source: String, from: LocalDate, to: LocalDate): Map<LocalDate, List<Lesson>> {
        val (teacher, own) = TeacherMode.parse(source) ?: return api.lessonsRange(institution, source, from, to)
        return coroutineScope {
            val mondays = generateSequence(from.with(TemporalAdjusters.previousOrSame(DayOfWeek.MONDAY))) { it.plusWeeks(1) }
                .takeWhile { !it.isAfter(to) }.toList()
            val weeks = mondays.map { monday -> async { api.teacherSchedule(institution, teacher, monday) } }
            val studying = async { if (own.isBlank()) emptyMap() else api.lessonsRange(institution, own, from, to) }
            val teaching = weeks.awaitAll().flatten()
            val studyDays = studying.await()
            generateSequence(from) { it.plusDays(1) }.takeWhile { !it.isAfter(to) }.associateWith { day ->
                TeacherSchedule.merge(TeacherSchedule.lessons(teaching, day), studyDays[day].orEmpty(), teacher, own)
            }
        }
    }
    /** Включить, выключить или поменять режим преподавателя: расписание перечитывается под новый источник. */
    fun updateTeacherMode(next: TeacherMode) = launch("teacherMode", replace = true) {
        persist(TeacherMode.STORE_KEY, next.toJson().toString())
        if (next.isActive) persist(TeacherMode.SOURCE_KEY, next.sourceKey) else remove(TeacherMode.SOURCE_KEY)
        mutable.update { it.copy(teacherMode = next, lessons = emptyList(), todayLessons = emptyList(), tomorrowLessons = emptyList(), week = emptyList()) }
        refreshSchedule(force = true)
        loadWeek(true)
    }
    private fun loadDay(force: Boolean = false) = launch("schedule", replace = true) {
        val key = selectedKey(); if (key.group.isBlank()) return@launch
        val calendarGroup = mutable.value.group
        val cached = schedule.cached(key)
        cached?.let { c -> if (sameContext(key) && mutable.value.date == key.date) mutable.update { it.copy(lessons = c) } }
        // Кэш моложе срока годности (5 минут рядом с сегодняшним днём) не перезапрашиваем; старше — идём в сеть,
        // а при обрыве показываем сохранённое, но с пометкой «данные от …».
        val loaded = schedule.loadFresh(key, LocalDate.now(), force)
        val fresh = loaded.lessons
        // «Подсветка замен»: чего не было в прошлой загрузке этого дня — перенос или замена. Только по данным из сети.
        val changed = if (loaded.fromNetwork && !cached.isNullOrEmpty()) fresh.map { it.signature }.toSet() - cached.map { it.signature }.toSet() else null
        if (sameContext(key) && mutable.value.date == key.date) mutable.update {
            it.copy(lessons = fresh, changedLessons = when {
                changed == null -> it.changedLessons
                changed.isEmpty() -> it.changedLessons - key.date
                else -> it.changedLessons + (key.date to changed)
            }, scheduleSyncedAt = loaded.fetchedAt ?: it.scheduleSyncedAt, scheduleStale = loaded.stale)
        }
        updateWidget()
        if (mutable.value.settings.calendarSync && sameContext(key)) syncCalendar(fresh, key.date, calendarGroup)
    }
    /** День расписания — в календарь телефона. Доступ отозвали — выключаем, чтобы не пытаться зря. */
    private suspend fun syncCalendar(lessons: List<Lesson>, day: LocalDate, group: String = mutable.value.group) {
        try { withContext(Dispatchers.IO) { calendar.sync(lessons, day, group) } }
        catch (_: SecurityException) {
            val next = mutable.value.settings.copy(calendarSync = false)
            persist("settings", next.toJson().toString())
            mutable.update { it.copy(settings = next, notice = "Нет доступа к Календарю — синхронизация выключена") }
        }
    }
    /**
     * Обновить расписание. [force] — жест «потянуть»: всегда в сеть. Без него (возврат в приложение, смена дня) данные
     * моложе срока годности берутся из кэша, а просроченные запрашиваются заново.
     */
    fun refreshSchedule(force: Boolean = true) {
        lastScheduleCheck = System.currentTimeMillis()
        loadDay(force)
        launch("home", replace = true) {
            val today = LocalDate.now()
            val key = selectedKey(today); if (key.group.isBlank()) return@launch
            val cachedToday = schedule.cached(key)
            val cachedTomorrow = schedule.cached(key.copy(date = key.date.plusDays(1)))
            if (sameContext(key) && LocalDate.now() == today) {
                mutable.update { it.copy(todayLessons = cachedToday ?: it.todayLessons, tomorrowLessons = cachedTomorrow ?: it.tomorrowLessons) }
            }
            val (a, b) = coroutineScope {
                val first = async { schedule.loadFresh(key, today, force) }
                val second = async { schedule.loadFresh(key.copy(date = key.date.plusDays(1)), today, force) }
                first.await() to second.await()
            }
            if (!sameContext(key) || LocalDate.now() != today) return@launch
            mutable.update {
                it.copy(todayLessons = a.lessons, tomorrowLessons = b.lessons,
                    scheduleSyncedAt = a.fetchedAt ?: it.scheduleSyncedAt, scheduleStale = a.stale || b.stale)
            }
            updateWidget()
            rescheduleReminders()
            if (sameContext(key)) prefetchSchedule()
        }
    }
    private var lastScheduleCheck = 0L
    /**
     * Приложение вернулось на экран. Если за время в фоне наступил новый день — «сегодня» сдвигаем сами (раньше
     * выбранная дата оставалась вчерашней), и не чаще раза в минуту проверяем, не просрочен ли кэш.
     */
    fun onForeground(now: LocalDate = LocalDate.now(), nowMillis: Long = System.currentTimeMillis()) {
        // Вернулись с экрана разрешения на установку — продолжаем обновление.
        appUpdates.onResume()
        val s = mutable.value
        if (!s.ready) return
        applyLockPolicy(nowMillis)
        val rolled = rollScheduleDay(now)
        if (s.scheduleSource.isNotBlank() && (rolled || nowMillis - lastScheduleCheck >= FOREGROUND_CHECK_MS)) {
            refreshSchedule(force = false)
        }
    }
    private var seenDay: LocalDate = LocalDate.now()

    private fun rollScheduleDay(now: LocalDate): Boolean {
        val previous = seenDay
        if (now == previous) return false
        seenDay = now
        mutable.update { state ->
            val followToday = state.date == previous
            state.copy(date = if (followToday) now else state.date,
                lessons = if (followToday) emptyList() else state.lessons,
                todayLessons = emptyList(), tomorrowLessons = emptyList(), myClasses = emptyList())
        }
        return true
    }

    private var backgroundedAt = 0L
    /** Приложение ушло в фон: от этого момента отсчитывается минута, после которой нужна разблокировка. */
    fun onBackground() { backgroundedAt = System.currentTimeMillis() }
    /** Телефон разблокирован системным экраном (код / шаблон / отпечаток) — открываем приложение. */
    fun unlock() { backgroundedAt = System.currentTimeMillis(); mutable.update { it.copy(locked = false) } }
    private fun applyLockPolicy(now: Long = System.currentTimeMillis()) {
        val s = mutable.value
        val secure = deviceSecure(getApplication())
        if (AppLockPolicy.mustDisable(s.settings.appLock, secure)) {
            // С телефона убрали экран блокировки: разблокироваться нечем, поэтому не запираем и выключаем настройку.
            val next = s.settings.copy(appLock = false)
            mutable.update { it.copy(settings = next, locked = false, notice = "Блокировка приложения выключена: на телефоне не задан экран блокировки") }
            viewModelScope.launch { persist("settings", next.toJson().toString()) }
            return
        }
        val lock = AppLockPolicy.shouldLock(s.settings.appLock, secure, backgroundedAt, now, s.locked)
        if (lock != s.locked) mutable.update { it.copy(locked = lock) }
    }
    /** Тихая проверка, пока экран открыт и держится на расписании: вызывает интерфейс раз в несколько минут. */
    fun tickSchedule() {
        val s = mutable.value
        if (!s.ready || s.scheduleSource.isBlank()) return
        if (rollScheduleDay(LocalDate.now()) || System.currentTimeMillis() - lastScheduleCheck >= ScheduleFreshness.NEAR_MS) {
            refreshSchedule(force = false)
        }
    }
    /** «Очистить кэш»: расписание и оценки на телефоне стираются и грузятся заново; вход, настройки и заметки остаются. */
    fun clearCache() = launch("clearCache") {
        schedule.clear()
        withContext(Dispatchers.IO) { if (eiosLogin.isNotBlank()) { store.remove(gradeCacheKey(eiosInstitution, eiosLogin)); store.remove("tasks:$eiosLogin") } }
        courseTasksAt = 0L
        mutable.update { it.copy(lessons = emptyList(), todayLessons = emptyList(), tomorrowLessons = emptyList(), week = emptyList(),
            grades = emptyList(), courseTasks = emptyList(), notice = "Кэш очищен") }
        refreshHome()
        if (mutable.value.eiosLinked) loadGrades()
    }
    /** Потянули главную вниз: расписание, сессия, заметки, реклама и отметки — одним жестом. */
    fun refreshHome() {
        refreshSchedule(); loadExams(); loadNotes(); loadAds(); loadCourseTasks()
        if (mutable.value.roles?.isActive == true) loadMyClasses()
    }
    private fun prefetchSchedule(replace: Boolean = false) {
        val s = mutable.value
        if (s.scheduleSource.isNotBlank()) launch("prefetch", replace = replace) {
            schedule.prefetch(s.institution, s.scheduleSource, s.settings.preload.days)
            // Предзагрузка освежила неделю вперёд — виджет (он показывает и завтра) перерисовываем.
            updateWidget()
        }
    }
    fun loadWeek(force: Boolean = false) = launch("week", replace = true) {
        val key = selectedKey(); if (key.group.isBlank()) return@launch
        val monday = key.date.with(TemporalAdjusters.previousOrSame(DayOfWeek.MONDAY))
        val today = LocalDate.now()
        val keys = (0L..6L).map { key.copy(date = monday.plusDays(it)) }
        fun day(k: ScheduleKey, lessons: List<Lesson>) = ScheduleDay(k.date.ru("EEEE"), k.date.format(apiDate), lessons)
        // Неделя целиком есть в кэше — показываем сразу (пока не знаем, свежая ли, лучше старая, чем пустая).
        val cachedWeek = keys.map { schedule.cached(it) }
        if (cachedWeek.none { it == null } && sameContext(key)) mutable.update { it.copy(week = keys.zip(cachedWeek) { k, l -> day(k, l.orEmpty()) }) }
        // Одним запросом обновляем всю неделю, если хоть один день просрочен; обрыв сети — остаёмся на кэше.
        val allFresh = !force && keys.all { schedule.isFresh(it, today) }
        if (!allFresh) try { schedule.refreshRange(key.institution, key.group, keys.first().date, keys.last().date) }
            catch (cancelled: CancellationException) { throw cancelled } catch (_: Exception) { }
        val loaded = coroutineScope { keys.map { k -> async { k to schedule.loadFresh(k, today, force = false) } }.awaitAll() }
        if (sameContext(key)) mutable.update {
            it.copy(week = loaded.map { (k, l) -> day(k, l.lessons) }, scheduleStale = it.scheduleStale || loaded.any { (_, l) -> l.stale })
        }
        // Неделя пришла из сети — виджет читает тот же кэш, но сам о новых данных не узнает (жалоба 14.11.2026).
        if (!allFresh) updateWidget()
    }
    fun loadRetakes() = launch("retakes", replace = true) {
        val key = selectedKey(); if (key.group.isBlank() || key.institution != AcademicInstitution.SIBSUTIS) {
            mutable.update { it.copy(retakes = emptyList()) }; return@launch
        }
        val items = api.retakes(key.institution, key.group)
        if (sameContext(key)) mutable.update { it.copy(retakes = items) }
    }
    fun loadExams() = launch("exams", replace = true) {
        val key = selectedKey(); if (key.group.isBlank()) return@launch
        val items = api.exams(key.institution, key.group)
        if (sameContext(key)) mutable.update { it.copy(exams = items) }
    }
    private var courseTasksAt = 0L
    /**
     * Несданные задания и тесты из курсов ЭИОС. Сервер обходит все курсы — до минуты, поэтому ошибка не всплывает
     * общим сообщением, а остаётся у списка; свежий список (моложе 20 минут) повторно не просим.
     */
    fun loadCourseTasks(force: Boolean = false) {
        // Пустой локальный пароль при «Пароль ЭИОС на сервере» — не повод пропускать дедлайны: сервер подставит
        // сохранённый пароль сам, как для оценок и справок. Заглушка — только когда пароля нет нигде (AND-1-01).
        if (!mutable.value.courseTasksAvailable || eiosLogin.isBlank() || (eiosPassword.isBlank() && !eiosPasswordSaved)) {
            if (mutable.value.courseTasks.isNotEmpty()) mutable.update { it.copy(courseTasks = emptyList(), courseTasksError = null) }
            return
        }
        if (!force && System.currentTimeMillis() - courseTasksAt < COURSE_TASKS_TTL_MS) return
        launch("courseTasks", replace = force) {
            val version = contextVersion; val login = eiosLogin
            try {
                val items = api.courseTasks(login, eiosPassword, force)
                if (version == contextVersion && login == eiosLogin) {
                    courseTasksAt = System.currentTimeMillis()
                    persist("tasks:$login", items.jsonArray(CourseTask::toJson).toString())
                    mutable.update { it.copy(courseTasks = items, courseTasksError = null) }
                }
            } catch (e: CancellationException) { throw e }
            catch (e: Exception) {
                if (version == contextVersion) mutable.update {
                    it.copy(courseTasksError = (e as? ApiException)?.message ?: "Не удалось проверить курсы ЭИОС. Попробуйте позже.")
                }
            }
        }
    }
    fun loadGrades() = launch("grades", replace = true) {
        requireEios()
        val institution = mutable.value.institution
        val version = contextVersion; val login = eiosLogin
        val items = api.grades(login, eiosPassword, institution)
        if (version == contextVersion && login == eiosLogin) {
            persist(gradeCacheKey(institution, login), items.jsonArray(Grade::toJson).toString())
            // Оценки частных таблиц не из ЭИОС — при обновлении ЭИОС их сохраняем.
            mutable.update { it.copy(grades = items + it.grades.filter(Grade::isPrivate)) }
        }
    }
    // ── Частные таблицы (как PrivateSheetsView в iOS) ─────────────────────────

    private suspend fun savePrivate(sheets: List<PrivateSheet>, grades: List<Grade>) {
        persist("private.sheets", sheets.jsonArray(PrivateSheet::toJson).toString())
        persist("private.grades", grades.jsonArray(Grade::toJson).toString())
    }
    fun addPrivateSheet(fullName: String, url: String) = launch("privateSheet") {
        requireAccount()
        val name = fullName.trim(); val link = url.trim()
        if (PrivateSheet.normalizedName(name).split(" ").size < 2) throw ApiException("Введите ФИО полностью")
        val key = PrivateSheet.key(link) ?: throw ApiException(if (link.isBlank()) "Вставьте ссылку на Google-таблицу" else "Введите корректную ссылку на Google-таблицу")
        if (mutable.value.privateSheets.any { PrivateSheet.key(it.url) == key && PrivateSheet.normalizedName(it.fullName) == PrivateSheet.normalizedName(name) })
            throw ApiException("Эта таблица уже добавлена")
        val sheet = PrivateSheet(java.util.UUID.randomUUID().toString(), name, link)
        mutable.update { it.copy(privateSheets = it.privateSheets + sheet) }
        refreshSheet(sheet.id)
        if (mutable.value.privateSheets.firstOrNull { it.id == sheet.id }?.status == "loaded") mutable.update { it.copy(notice = "Частная таблица добавлена") }
    }
    fun refreshPrivateSheet(id: String) = launch("privateSheet:$id") { refreshSheet(id) }
    private suspend fun refreshSheet(id: String) {
        val sheet = mutable.value.privateSheets.firstOrNull { it.id == id } ?: return
        fun update(next: PrivateSheet) = mutable.update { s -> s.copy(privateSheets = s.privateSheets.map { if (it.id == id) next else it }) }
        update(sheet.copy(status = "loading", error = ""))
        val result = runCatching { api.privateGrades(sheet.fullName, sheet.url) }
        val items = result.getOrNull()
        val next = when {
            items == null -> sheet.copy(status = "failed", error = (result.exceptionOrNull() as? ApiException)?.message ?: "Проверьте ссылку или доступ к Google-таблице")
            items.isEmpty() -> sheet.copy(status = "failed", error = "ФИО не найдено в таблице — проверьте, как оно записано")
            else -> sheet.copy(status = "loaded", error = "", lastSync = System.currentTimeMillis(), count = items.size,
                title = items.firstOrNull()?.sourceTitle?.takeIf(String::isNotBlank) ?: sheet.title.ifBlank { "Частная таблица" })
        }
        update(next)
        val tagged = items.orEmpty().map { it.copy(isPrivate = true, status = id, sourceTitle = next.title.ifBlank { "Частная таблица" }) }
        val grades = if (items == null) mutable.value.grades else mutable.value.grades.filterNot { it.isPrivate && it.status == id } + tagged
        mutable.update { it.copy(grades = grades) }
        savePrivate(mutable.value.privateSheets, grades.filter(Grade::isPrivate))
    }
    fun removePrivateSheet(id: String) = launch("privateSheet:$id") {
        val sheets = mutable.value.privateSheets.filterNot { it.id == id }
        val grades = mutable.value.grades.filterNot { it.isPrivate && it.status == id }
        mutable.update { it.copy(privateSheets = sheets, grades = grades, notice = "Частная таблица удалена") }
        savePrivate(sheets, grades.filter(Grade::isPrivate))
    }
    fun toggleFavoriteTeacher(name: String) = launch("favoriteTeacher") {
        val next = mutable.value.favoriteTeachers.let { if (name in it) it - name else it + name }
        persist("teachers.favorites", JSONArray(next.toList()).toString())
        mutable.update { it.copy(favoriteTeachers = next, notice = if (name in next) "Добавлено в избранное" else "Удалено из избранного") }
    }
    /** Закладка у пары: в избранное попадает повторяющееся занятие (предмет + тип), а не одна дата. */
    fun toggleFavoriteLesson(lesson: Lesson) = launch("favoriteLesson") {
        val key = FavoriteLessons.key(lesson)
        val next = mutable.value.favoriteLessons.let { if (key in it) it - key else it + key }
        persist("lessons.favorites", JSONArray(next.toList()).toString())
        mutable.update { it.copy(favoriteLessons = next) }
    }
    fun removeFavoriteLesson(key: String) = launch("favoriteLesson") {
        val next = mutable.value.favoriteLessons - key
        persist("lessons.favorites", JSONArray(next.toList()).toString())
        mutable.update { it.copy(favoriteLessons = next) }
    }
    fun loadTeachers() = launch("teachers", replace = true) {
        if (mutable.value.institution != "sibsutis") throw ApiException("Каталог преподавателей доступен для СибГУТИ")
        val institution = mutable.value.institution; val items = api.teachers(institution)
        if (institution == mutable.value.institution) mutable.update { it.copy(teachers = items) }
    }
    fun loadTeacher(name: String, date: LocalDate = LocalDate.now()) = launch("teacher", replace = true) {
        if (mutable.value.institution != "sibsutis") throw ApiException("Расписание преподавателей доступно для СибГУТИ")
        val institution = mutable.value.institution
        mutable.update { it.copy(teacherDays = emptyList()) }
        val items = api.teacherSchedule(institution, name, date)
        if (institution == mutable.value.institution) mutable.update { it.copy(teacherDays = items) }
    }

    fun requestEmailCode(email: String, signIn: Boolean, onSent: (Int) -> Unit) = launch("email") {
        if (!signIn) requireAccount()
        val cooldown = api.requestEmailCode(email, signIn)
        if (cooldown == null) {
            applyProfile(api.accountMe(), requireAccount().provider)
            mutable.update { it.copy(notice = "Эта почта уже подтверждена") }
        } else onSent(cooldown)
    }

    fun confirmEmail(email: String, code: String, signIn: Boolean, onConfirmed: () -> Unit = {}) = launch("email") {
        val provider = if (signIn) AuthProvider.EMAIL else requireAccount().provider
        val profile = api.confirmEmail(email, code, signIn)
        if (!profile.optBoolean("emailVerified")) throw ApiException("Сервер не подтвердил почту")
        applyProfile(profile, provider, adopt = signIn)
        if (signIn) {
            remove("guest")
            mutable.update { it.copy(guest = false, signInRequested = false) }
        } else {
            mutable.update { it.copy(notice = "Почта подтверждена") }
        }
        onConfirmed()
    }

    fun signInEios(login: String, password: String, institution: String = mutable.value.institution) = launch("auth") {
        if (login.isBlank() || password.isBlank()) throw ApiException("Введите логин и пароль ЭИОС")
        if (mutable.value.availableInstitutions.none { it.id == institution && it.supportsEios }) {
            throw ApiException("Выберите вуз, в котором доступен вход через ЭИОС")
        }
        val version = contextVersion
        if (!api.validateEios(login.trim(), password, institution)) throw ApiException("Не удалось подтвердить вход в ЭИОС")
        if (version != contextVersion) return@launch
        val account = mutable.value.account ?: Account(provider = AuthProvider.EIOS)
        // Пароль уходит на сервер только с явного согласия (переключатель «Пароль ЭИОС на сервере»).
        val fresh = mutable.value.account == null
        // Знакомый аккаунт ЭИОС: сначала смотрим, что о нём знает сервер, — вуз и группу не переспрашиваем.
        val known = if (fresh) runCatching { api.accountMe() }.getOrNull()?.takeIf {
            it.text("group").isNotBlank() && it.text("institution").ifBlank { AcademicInstitution.SIBSUTIS } == institution
        } else null
        val switchedInstitution = institution != mutable.value.institution
        val profile = api.syncAccount(account,
            known?.text("group") ?: mutable.value.group.takeUnless { switchedInstitution }.orEmpty(), login.trim(),
            eiosPassword = if (mutable.value.settings.passwordOnServer) password else "", institution = institution)
        if (switchedInstitution || !mutable.value.institutionChosen) setInstitution(institution)
        if (switchedInstitution) {
            persist("onboarding", "false")
            mutable.update { it.copy(onboardingComplete = false) }
        }
        persist("eios.login", login.trim()); persist("eios.password", password)
        persist("eios.institution", institution)
        eiosInstitution = institution
        eiosLogin = login.trim(); eiosPassword = password
        applyProfile(if (known != null) profile.put("institution", known.text("institution")) else profile, account.provider, adopt = known != null)
        mutable.update { it.copy(eiosLinked = true, guest = false, signInRequested = false, notice = "ЭИОС подключена") }
        courseTasksAt = 0L; loadCourseTasks()
        remove("guest"); loadGrades()
    }
    fun startSocial(provider: AuthProvider) = launch("social", replace = true) {
        if (provider == AuthProvider.EIOS) return@launch
        val link = api.startSocial(provider)
        mutable.update { it.copy(socialProvider = provider, socialLink = link, socialStatus = null,
            socialState = SocialState.AwaitingConfirmation(link.code, link.botUrl)) }
    }
    /**
     * «Войти через ВКонтакте», как в iOS: страница VK ID в браузере. verifier и state переживают выгрузку
     * приложения из памяти, пока человек в браузере, — поэтому лежат в защищённом хранилище.
     */
    fun startVkId(open: (String) -> Unit) = launch("social", replace = true) {
        val request = VkId.newRequest()
        persist("vkid.pending", json("verifier" to request.verifier, "state" to request.state, "at" to System.currentTimeMillis()).toString())
        mutable.update { it.copy(socialProvider = AuthProvider.VK, socialLink = null, socialStatus = null, socialState = SocialState.NotLinked) }
        open(request.url)
    }
    /** Возврат из VK ID: код меняет сервер, а вход завершается только после подтверждённой сервером привязки. */
    fun completeVkId(callback: String) = launch("social", replace = true) {
        val pending = withContext(Dispatchers.IO) { store.get("vkid.pending") }?.let { runCatching { JSONObject(it) }.getOrNull() }
        if (pending == null) return@launch
        if (System.currentTimeMillis() - pending.optLong("at") > 15 * 60_000L) {
            remove("vkid.pending")
            throw ApiException("Вход через ВКонтакте устарел — начните заново")
        }
        when (val result = VkId.parse(callback, pending.text("state"))) {
            VkId.Callback.Cancelled -> remove("vkid.pending")
            is VkId.Callback.Failed -> throw ApiException(result.message)
            is VkId.Callback.Code -> {
                remove("vkid.pending")
                val confirmed = api.vkExchange(result.code, pending.text("verifier"), result.vkDeviceId, pending.text("state"))
                val profile = confirmed.optJSONObject("profile") ?: api.accountMe()
                val fresh = mutable.value.account == null
                applyProfile(profile, AuthProvider.VK, adopt = fresh)
                remove("guest")
                mutable.update { it.copy(guest = false, signInRequested = false, socialLink = null,
                    socialProvider = null, notice = if (fresh) "Вход подтверждён" else "ВКонтакте подключён") }
            }
        }
    }
    /**
     * Google и Яндекс ID — как в iOS: страница провайдера в браузере, сервер возвращает в приложение
     * `timora://oauth/<провайдер>?state&code`. `link` — подключение из профиля к текущему аккаунту.
     * state переживает выгрузку приложения из памяти, пока человек в браузере.
     */
    fun startWebSignIn(provider: AuthProvider, link: Boolean = false, open: (String) -> Unit) = launch("social", replace = true) {
        val start = try { api.oauthStart(provider, if (link) "link" else "signin") } catch (e: ApiException) {
            // 404 — сервер ещё без этого входа, 503 — на сервере нет ключей провайдера.
            if (e.code == 404 || e.code == 503) throw ApiException(webUnavailable(provider)) else throw e
        }
        persist("oauth.pending", json("state" to start.text("state"), "provider" to provider.name, "link" to link,
            "at" to System.currentTimeMillis()).toString())
        open(start.text("url"))
    }
    private fun webUnavailable(provider: AuthProvider) =
        "Вход через ${provider.title} подключается и скоро заработает. Пока войдите другим способом — потом ${provider.title} можно будет подключить в профиле."
    /** Возврат из браузера после Google или Яндекса. Вход считается сделанным только после ответа сервера. */
    fun completeWebSignIn(uri: String) = launch("social", replace = true) {
        val callback = WebSignIn.parse(uri) ?: return@launch
        val pending = withContext(Dispatchers.IO) { store.get("oauth.pending") }?.let { runCatching { JSONObject(it) }.getOrNull() }
        remove("oauth.pending")
        if (pending == null || pending.text("state") != callback.state || System.currentTimeMillis() - pending.optLong("at") > 15 * 60_000L)
            throw ApiException("Вход устарел — начните заново")
        val provider = AuthProvider.entries.firstOrNull { it.name == pending.text("provider") } ?: return@launch
        if (callback.error == "cancelled") return@launch
        if (callback.error != null || callback.code.isBlank()) throw ApiException("Не удалось войти через ${provider.title}. Попробуйте ещё раз.")
        val result = api.oauthFinish(callback.state, callback.code)
        val profile = result.optJSONObject("profile") ?: api.accountMe()
        if (pending.optBoolean("link") && mutable.value.account != null) {
            mutable.update { it.copy(linkedProviders = linkedProviders(profile) + provider, notice = "${provider.title} подключён") }
            return@launch
        }
        val fresh = mutable.value.account == null
        applyProfile(profile, provider, adopt = fresh); remove("guest")
        mutable.update { it.copy(guest = false, signInRequested = false, notice = if (fresh) "Вход подтверждён" else "${provider.title} подключён") }
    }
    /** Открыт экран привязки: сбрасываем чужое состояние и узнаём текущее у сервера. */
    fun openSocial(provider: AuthProvider) {
        if (mutable.value.socialProvider != provider) mutable.update { it.copy(socialProvider = provider,
            socialLink = null, socialStatus = null, socialState = SocialState.NotLinked) }
        checkSocial()
    }
    /** Тихая проверка статуса (как опрос iOS раз в 4 секунды): без тостов, пока нечего сказать. */
    fun checkSocial() = launch("socialStatus") {
        val provider = mutable.value.socialProvider ?: return@launch
        val link = mutable.value.socialLink
        if (mutable.value.isBusy("social")) return@launch
        val status = try { api.socialStatus(provider) } catch (e: ApiException) {
            if (mutable.value.socialProvider == provider && mutable.value.socialLink == link && link == null)
                mutable.update { it.copy(socialState = SocialState.Unavailable("Не удалось получить статус привязки")) }
            return@launch
        }
        if (mutable.value.socialProvider != provider || mutable.value.socialLink != link || mutable.value.isBusy("social")) return@launch
        val next = SocialState.from(status, provider, link)
        mutable.update { it.copy(socialStatus = status, socialState = next,
            socialLink = if (next is SocialState.NotLinked) null else link) }
        if (!next.isLinked) return@launch
        // Only server-confirmed linkage can create an authenticated local account.
        val remote = try { api.accountMe() } catch (e: ApiException) { if (e.code == 404) null else throw e }
        if (mutable.value.socialProvider != provider || mutable.value.socialLink != link) return@launch
        val parts = status.name.trim().split(' ', limit = 2)
        val fresh = mutable.value.account == null
        val account = mutable.value.account ?: Account(parts.firstOrNull().orEmpty(), parts.getOrNull(1).orEmpty(), provider = provider)
        val profile = remote ?: api.syncAccount(account, mutable.value.group)
        // Знакомый аккаунт (вуз и группа уже есть на сервере) открывается сразу, без настройки.
        applyProfile(profile, provider, adopt = fresh && remote != null); remove("guest")
        mutable.update { it.copy(guest = false, signInRequested = false, socialLink = null, socialProvider = null, notice = "Вход подтверждён") }
    }
    fun cancelSocial() { jobs.remove("social")?.cancel(); jobs.remove("socialStatus")?.cancel(); mutable.update { it.copy(socialProvider = null, socialLink = null, socialStatus = null, socialState = SocialState.NotLinked, busy = it.busy - "social" - "socialStatus") } }
    private suspend fun applyProfile(profile: JSONObject, provider: AuthProvider, adopt: Boolean = false) {
        if (profile.optString("id").isBlank()) throw ApiException("Сервер не подтвердил профиль")
        val account = Account.from(profile).copy(provider = provider, avatarPath = mutable.value.account?.avatarPath.orEmpty())
        persist("account", account.toJson().toString())
        val emailVerified = profile.optBoolean("emailVerified")
        persist("email.verified", emailVerified.toString())
        mutable.update { it.copy(account = account, linkedProviders = linkedProviders(profile), emailVerified = emailVerified) }
        evaluateConsent(profile)
        if (adopt) adoptAccount(profile)
        val login = profile.text("eiosLogin")
        val institution = profile.text("eiosInstitution").ifBlank { AcademicInstitution.SIBSUTIS }
        if (login.isNotBlank() && institution == mutable.value.institution) {
            val saved = profile.optBoolean("hasEiosPassword")
            if (saved || eiosLogin == login && eiosInstitution == institution) {
                if (eiosLogin != login || eiosInstitution != institution) {
                    eiosPassword = ""
                    remove("eios.password")
                }
                eiosLogin = login
                eiosInstitution = institution
                eiosPasswordSaved = saved
                persist("eios.login", login)
                persist("eios.institution", institution)
                persist("eios.password.saved", saved.toString())
                mutable.update { it.copy(eiosLinked = saved || eiosPassword.isNotBlank()) }
            }
        }
        applySyncedSettings(profile.optJSONObject("settings"))
        applyRemoteAvatar(profile.optJSONObject("avatar"))
    }
    /**
     * Нужно ли показать согласия. Сервер возвращает принятые документы в профиле: у знакомого аккаунта они есть —
     * не спрашиваем, даже если человек вышел из всех привязанных аккаунтов и вошёл заново.
     */
    private var consentProfileId = ""

    private suspend fun evaluateConsent(profile: JSONObject) {
        val id = profile.optString("id")
        consentProfileId = id
        val local = withContext(Dispatchers.IO) { store.get("consent.account").orEmpty() }
        if (consentProfileId != id) return
        when (ConsentPolicy.decide(profile.optJSONObject("consent") != null, local, id)) {
            ConsentPolicy.Decision.SKIP -> {
                if (local != id) persist("consent.account", id)
                mutable.update { it.copy(consentRequired = false) }
            }
            ConsentPolicy.Decision.SKIP_AND_UPLOAD -> {
                mutable.update { it.copy(consentRequired = false) }
                launch("consentSync") { api.acceptConsent(ConsentPolicy.VERSION, ConsentPolicy.DOCUMENTS) }
            }
            ConsentPolicy.Decision.ASK -> mutable.update { it.copy(consentRequired = true) }
        }
    }
    /** «Принимаю»: сервер запоминает согласие за аккаунтом, экран закрывается только после его подтверждения. */
    fun acceptConsent() = launch("consent") {
        val account = mutable.value.account ?: return@launch
        val id = consentProfileId
        if (id.isBlank()) throw ApiException("Не удалось определить профиль. Откройте приложение повторно.")
        val response = api.acceptConsent(ConsentPolicy.VERSION, ConsentPolicy.DOCUMENTS)
        if (response.optJSONObject("consent") == null) throw ApiException("Сервер не подтвердил согласие. Попробуйте ещё раз.")
        if (consentProfileId != id) return@launch
        persist("consent.account", id)
        if (consentProfileId != id) return@launch
        mutable.update { it.copy(consentRequired = false, notice = "Спасибо! Добро пожаловать в Timora, ${account.firstName.ifBlank { "студент" }}") }
    }
    /** Отказ: из аккаунта выходим (данные на сервере не трогаем — их можно удалить в настройках), остаётся гостевой режим. */
    fun declineConsent() { mutable.update { it.copy(consentRequired = false) }; signOut() }
    /** Какими способами этот профиль уже подтверждён — «Подключён» в профиле, даже если вошли другим. */
    private fun linkedProviders(profile: JSONObject) = buildSet {
        if (!profile.isNull("telegramId") || profile.optString("telegramUsername").isNotBlank()) add(AuthProvider.TELEGRAM)
        if (!profile.isNull("vkId")) add(AuthProvider.VK)
        if (profile.optString("eiosLogin").isNotBlank()) add(AuthProvider.EIOS)
        if (profile.optBoolean("googleConnected")) add(AuthProvider.GOOGLE)
        if (profile.optBoolean("yandexConnected")) add(AuthProvider.YANDEX)
    }
    /**
     * Вход в уже знакомый аккаунт (просьба владельца 29.09): если вуз и группа есть на сервере — входили раньше
     * здесь, в мини-аппе или на другом телефоне, — выбор вуза и группы не показываем, всё берём из аккаунта.
     * Профили до выбора вуза знали только группу СибГУТИ.
     */
    private suspend fun adoptAccount(profile: JSONObject) {
        val group = profile.text("group").trim()
        if (group.isBlank()) return
        val institution = profile.text("institution").ifBlank { "sibsutis" }
        val known = mutable.value.institutions
        if (known.isNotEmpty() && known.none { it.id == institution && "schedule" in it.features }) return
        val changed = institution != mutable.value.institution
        if (changed || group != mutable.value.group) cancelContextJobs()
        persist("institution", institution); persist("institution.chosen", "true"); persist("group", group); persist("onboarding", "true")
        mutable.update { it.copy(institution = institution, institutionChosen = true, group = group, onboardingComplete = true,
            lessons = emptyList(), todayLessons = emptyList(), tomorrowLessons = emptyList(), week = emptyList(), exams = emptyList(),
            date = LocalDate.now(), notice = "С возвращением! Группа $group") }
        if (changed) loadGroups()
        updateWidget(); refreshSchedule(); loadExams(); loadNotes()
    }

    // ── Один аккаунт на все платформы (как ProfileSync в iOS) ─────────────────

    private suspend fun syncStamps(): JSONObject = withContext(Dispatchers.IO) { JSONObject(store.get("sync.at") ?: "{}") }
    private suspend fun saveStamps(stamps: JSONObject) = persist("sync.at", stamps.toString())

    /** Человек поменял общую настройку здесь — отправляем её со временем изменения. */
    private fun pushSynced(changes: Map<String, Boolean>) {
        if (mutable.value.account == null || changes.isEmpty()) return
        val at = System.currentTimeMillis() / 1000.0
        viewModelScope.launch {
            val stamps = syncStamps()
            // Выход мог случиться, пока корутина ждала своей очереди или сети: после него прежнему аккаунту
            // ничего не пишем и не отправляем — в том числе не создаём новую сессию устройства (AND-1-04).
            if (sessionGone()) return@launch
            changes.keys.forEach { stamps.put(it, at) }; saveStamps(stamps)
            if (sessionGone()) return@launch
            runCatching { api.app("sync/settings", json("changes" to JSONObject(changes.mapValues { it.value as Any }), "at" to at)) }
        }
    }

    /** Настройки из аккаунта: новее местных — применяем; здесь поменяли позже — отправляем своё. */
    internal suspend fun applySyncedSettings(remote: JSONObject?) {
        val stamps = syncStamps()
        var settings = mutable.value.settings
        val push = mutableMapOf<String, Boolean>()
        for (key in UiSettings.syncedKeys) {
            val entry = remote?.optJSONObject(key)
            val local = stamps.optDouble(key, 0.0)
            if (entry != null && entry.has("value")) {
                val at = entry.optDouble("at", 0.0); val value = entry.optBoolean("value")
                if (at > local) { settings = settings.withSynced(key, value); stamps.put(key, at) }
                else if (at < local && value != settings.synced(key)) push[key] = settings.synced(key)
            } else if (local > 0) push[key] = settings.synced(key)
        }
        saveStamps(stamps)
        if (settings != mutable.value.settings) {
            persist("settings", settings.toJson().toString())
            mutable.update { it.copy(settings = settings) }
            updateWidget()
        }
        if (push.isNotEmpty()) runCatching { api.app("sync/settings", json("changes" to JSONObject(push.mapValues { it.value as Any }),
            "at" to System.currentTimeMillis() / 1000.0)) }
    }

    private val avatarFile get() = java.io.File(getApplication<Application>().filesDir, "avatar.jpg")

    /** Фото в аккаунте новее местного — скачиваем; удалено в другом месте — убираем и здесь. */
    private suspend fun applyRemoteAvatar(info: JSONObject?) {
        info ?: return
        val version = info.optDouble("version", 0.0)
        val local = withContext(Dispatchers.IO) { store.get("avatar.version")?.toDoubleOrNull() ?: 0.0 }
        if (version <= local) return
        if (info.optString("source") == "removed") {
            withContext(Dispatchers.IO) { avatarFile.delete() }
            setAvatarPath("")
        } else {
            val data = runCatching { api.app("sync/avatar", readOnly = true).optJSONObject("avatar")?.optString("data") }.getOrNull()
                ?.let { Base64.decode(it, Base64.DEFAULT) } ?: return
            withContext(Dispatchers.IO) { avatarFile.writeBytes(data) }
            setAvatarPath(avatarFile.absolutePath + "?v=" + version.toLong())
        }
        persist("avatar.version", version.toString())
    }
    private suspend fun setAvatarPath(path: String) {
        val account = mutable.value.account ?: return
        val next = account.copy(avatarPath = path)
        persist("account", next.toJson().toString())
        mutable.update { it.copy(account = next) }
    }

    /** Новое фото из галереи: сжимаем до 512 px, храним у себя и отправляем в аккаунт (мини-аппы покажут его же). */
    fun setAvatar(uri: Uri) = launch("avatar") {
        requireAccount()
        val jpeg = withContext(Dispatchers.IO) { compressAvatar(uri) } ?: throw ApiException("Не удалось открыть фото. Выберите другое.")
        withContext(Dispatchers.IO) { avatarFile.writeBytes(jpeg) }
        setAvatarPath(avatarFile.absolutePath + "?v=" + System.currentTimeMillis())
        val response = api.app("sync/avatar/upload", json("image" to Base64.encodeToString(jpeg, Base64.NO_WRAP)), timeout = 40)
        persist("avatar.version", response.optDouble("version", System.currentTimeMillis() / 1000.0).toString())
        mutable.update { it.copy(notice = "Фото обновлено") }
    }
    fun removeAvatar() = launch("avatar") {
        requireAccount()
        withContext(Dispatchers.IO) { avatarFile.delete() }
        setAvatarPath("")
        api.app("sync/avatar/delete")
        persist("avatar.version", (System.currentTimeMillis() / 1000.0).toString())
        mutable.update { it.copy(notice = "Фото удалено") }
    }
    private fun compressAvatar(uri: Uri): ByteArray? {
        val resolver = getApplication<Application>().contentResolver
        val bounds = android.graphics.BitmapFactory.Options().apply { inJustDecodeBounds = true }
        resolver.openInputStream(uri)?.use { android.graphics.BitmapFactory.decodeStream(it, null, bounds) }
        if (bounds.outWidth <= 0) return null
        var sample = 1
        while (bounds.outWidth / (sample * 2) >= 512 && bounds.outHeight / (sample * 2) >= 512) sample *= 2
        val bitmap = resolver.openInputStream(uri)?.use { android.graphics.BitmapFactory.decodeStream(it, null,
            android.graphics.BitmapFactory.Options().apply { inSampleSize = sample }) } ?: return null
        val side = minOf(bitmap.width, bitmap.height)
        val square = android.graphics.Bitmap.createBitmap(bitmap, (bitmap.width - side) / 2, (bitmap.height - side) / 2, side, side)
        val scaled = if (side > 512) android.graphics.Bitmap.createScaledBitmap(square, 512, 512, true) else square
        return java.io.ByteArrayOutputStream().use { out -> scaled.compress(android.graphics.Bitmap.CompressFormat.JPEG, 85, out); out.toByteArray() }
    }
    fun refreshAccount() = launch("profile") {
        requireAccount()
        val profile = api.accountMe(); applyProfile(profile, mutable.value.account?.provider ?: AuthProvider.EIOS)
    }
    fun saveProfile(firstName: String, lastName: String) = launch("profile") {
        if (firstName.isBlank()) throw ApiException("Введите имя")
        val account = requireAccount().copy(firstName = firstName.trim(), lastName = lastName.trim())
        api.syncAccount(account, mutable.value.group, eiosLogin)
        persist("account", account.toJson().toString())
        mutable.update { it.copy(account = account, notice = "Профиль сохранён") }
    }
    fun unlinkEios() = launch("profile") {
        val account = requireAccount()
        api.syncAccount(account, mutable.value.group, forgetEiosPassword = true)
        remove("eios.login"); remove("eios.password"); remove("eios.institution"); remove("eios.password.saved")
        remove(gradeCacheKey(eiosInstitution, eiosLogin)); remove("tasks:$eiosLogin")
        eiosPasswordSaved = false
        eiosLogin = ""; eiosPassword = ""; contextVersion++; courseTasksAt = 0L
        mutable.update { it.copy(eiosLinked = false, grades = emptyList(), courseTasks = emptyList(), courseTasksError = null,
            notice = "Пароль ЭИОС удалён с устройства и сервера") }
    }
    fun unlinkSocial(provider: AuthProvider) = launch("profile") {
        requireAccount()
        if (provider.isWeb) api.unlinkAccountProvider(provider) else api.unlinkSocial(provider)
        mutable.update { it.copy(linkedProviders = it.linkedProviders - provider, notice = "${provider.title} отключён") }
    }
    fun signOut() = launch("logout") {
        requireAccount()
        cancelOtherJobs()
        // Local credentials are cleared even when an offline device cannot revoke its token yet.
        try { api.revokeSession() } catch (e: CancellationException) { throw e } catch (_: Exception) { }
        clearLocalAccount()
    }
    /** Удаление работает и для гостя: на сервере есть привязка устройства, группа и заметки. */
    fun deleteAccount() = launch("delete") {
        if (mutable.value.account == null && !mutable.value.guest) return@launch
        cancelOtherJobs()
        val owner = api.session.deviceId()
        api.forgetAccount() // Never present deletion as complete before server confirmation.
        val libraryRemoved = try {
            com.timora.nativeapp.ui.BookDownloads.eraseLibrary(getApplication(), owner)
        } catch (error: CancellationException) {
            throw error
        } catch (_: Exception) {
            false
        }
        clearLocalAccount()
        mutable.update { it.copy(notice = if (libraryRemoved) "Аккаунт удалён. Данные стёрты с сервера и телефона"
            else "Аккаунт удалён. Часть файлов учебников осталась на устройстве.") }
    }
    private suspend fun cancelOtherJobs() {
        val current = currentCoroutineContext()[Job]
        jobs.values.toList().filter { it !== current }.forEach { it.cancelAndJoin() }
    }
    /** Напоминания ставятся по расписанию на сегодня и завтра — том же, что видно на главной. */
    fun rescheduleReminders() {
        val s = mutable.value
        val count = reminderScheduler(getApplication(), s.todayLessons, s.tomorrowLessons, s.settings.reminderMinutes,
            s.settings.reminders && s.group.isNotBlank())
        mutable.update { it.copy(scheduledReminders = count) }
    }
    private suspend fun clearLocalAccount() {
        reminderScheduler(getApplication(), emptyList(), emptyList(), 15, false)
        com.timora.nativeapp.reminders.ScheduleWatch.schedule(getApplication(), false)
        withContext(Dispatchers.IO) { runCatching { calendar.removeAll() } }
        cancelOtherJobs()
        cancelContextJobs(); jobs.remove("social")?.cancel()
        consentProfileId = ""
        schedule.clear(); api.session.clearIdentity()
        friends.reset()
        mind.reset()
        retakeBells.reset() // подписки колокольчиков — аккаунтные: следующему студенту той же группы чужие не показывать
        withContext(Dispatchers.IO) { store.clear() }
        eiosLogin = ""; eiosPassword = ""; eiosPasswordSaved = false; courseTasksAt = 0L
        mutable.value = TimoraUiState(ready = true, institutions = mutable.value.institutions)
        updateWidget()
    }

    suspend fun eiosContent(path: String, args: JSONObject = json(), readOnly: Boolean = true): JSONObject {
        requireEios()
        if (mutable.value.institution != AcademicInstitution.SIBSUTIS) throw ApiException("Курсы доступны для СибГУТИ")
        val version = contextVersion
        val result = api.eiosContent(path, eiosLogin, eiosPassword, args, readOnly)
        if (version != contextVersion) throw CancellationException()
        return result
    }

    private var certificateRevision = 0L
    fun loadCertificates() = launch("certificates", replace = true) {
        val revision = certificateRevision
        requireEios()
        val institution = mutable.value.institution
        val version = contextVersion; val login = eiosLogin; val password = eiosPassword
        val (types, items) = coroutineScope {
            val types = async { api.certificateTypes(institution) }
            val items = async { api.certificates(login, password, institution = institution) }
            types.await() to items.await()
        }
        if (version != contextVersion) return@launch
        mutable.update { it.copy(certificateTypes = types, certificates = if (revision == certificateRevision) items else it.certificates) }
        if (revision == certificateRevision) cacheCertificates(items)
    }
    /** Список заявок на справки для виджета «Справки»: он читает только зашифрованный кэш и сам в сеть не ходит. */
    private suspend fun cacheCertificates(items: List<CertificateRequest>) {
        persist("certificates.cache", JSONArray(items.map { json("text" to it.text, "stage" to it.stageCode) }).toString())
        updateWidget()
    }
    private fun requireEios() {
        requireAccount()
        if (mutable.value.currentInstitution?.supportsEios != true || eiosInstitution != mutable.value.institution ||
            !mutable.value.eiosLinked || eiosLogin.isBlank())
            throw ApiException("Подключите ЭИОС выбранного вуза в профиле")
    }
    fun orderCertificate(text: String, amount: Int = 1) = launch("certificate") {
        requireEios()
        if (text.isBlank()) throw ApiException("Выберите тип справки")
        val version = contextVersion
        val previous = mutable.value.certificates.mapTo(mutableSetOf()) { it.id }
        val items = api.orderCertificate(text.trim(), amount, eiosLogin, eiosPassword, mutable.value.institution, previous)
        if (version != contextVersion) return@launch
        certificateRevision++
        mutable.update { it.copy(certificates = items, notice = "Заявка на справку отправлена") }
        cacheCertificates(items)
    }
    fun refreshCertificates() = launch("certificates", replace = true) {
        val revision = certificateRevision
        requireEios()
        val version = contextVersion
        val items = api.certificates(eiosLogin, eiosPassword, force = true, institution = mutable.value.institution)
        if (version == contextVersion && revision == certificateRevision) { mutable.update { it.copy(certificates = items) }; cacheCertificates(items) }
    }
    fun report(text: String) = launch("report") {
        if (text.isBlank()) throw ApiException("Опишите проблему")
        if (!api.report(text.trim())) throw ApiException("Не удалось отправить сообщение")
        mutable.update { it.copy(notice = "Сообщение отправлено") }
    }
    fun updateSettings(requested: UiSettings) = launch("settings", replace = true) {
        val previous = mutable.value.settings
        // Блокировку приложения нечем снимать без экрана блокировки телефона — не включаем её вслепую.
        var settings = requested
        if (settings.appLock && !previous.appLock && !deviceSecure(getApplication())) {
            settings = settings.copy(appLock = false)
            mutable.update { it.copy(notice = "Сначала задайте код, шаблон или отпечаток в настройках телефона") }
        }
        // Общие настройки уходят в аккаунт со временем изменения — их увидят iOS и мини-аппы.
        val changes = UiSettings.syncedKeys.filter { previous.synced(it) != settings.synced(it) }
        if (changes.isNotEmpty()) pushSynced(changes.associateWith(settings::synced))
        val wasEnabled = previous.widgetEnabled
        persist("settings", settings.toJson().toString())
        mutable.update { it.copy(settings = settings) }
        updateWidget()
        // Фоновое обновление идёт всегда, пока выбрана группа; настройка решает лишь, присылать ли уведомления.
        if (mutable.value.group.isNotBlank()) com.timora.nativeapp.reminders.ScheduleWatch.schedule(getApplication(), true)
        if (previous.calendarSync != settings.calendarSync) {
            if (settings.calendarSync) {
                syncCalendar(mutable.value.lessons, mutable.value.date)
                if (mutable.value.settings.calendarSync) mutable.update { it.copy(notice = "Пары добавляются в Календарь") }
            } else {
                withContext(Dispatchers.IO) { calendar.removeAll() }
                mutable.update { it.copy(notice = "События Timora убраны из Календаря") }
            }
        }
        if (previous.reminders != settings.reminders || previous.reminderMinutes != settings.reminderMinutes) {
            rescheduleReminders()
            if (settings.reminders && !previous.reminders) mutable.update { it.copy(notice =
                if (it.scheduledReminders > 0) "Напомню за ${settings.reminderMinutes} мин до пары" else "Напоминания включены — поставлю их, когда будут пары") }
        }
        if (settings.widgetEnabled && !wasEnabled && !widgetPinRequester(getApplication())) {
            mutable.update { it.copy(notice = "Добавьте виджет Timora через меню виджетов домашнего экрана") }
        }
        prefetchSchedule(replace = true)
    }


    // ── Пароль ЭИОС на сервере ─────────────────────────────────────────────

    /** Включено — пароль хранится на сервере зашифрованным (оценки в мини-аппах без ввода); выключено — стирается там. */
    fun setPasswordOnServer(enabled: Boolean) = launch("passwordOnServer", replace = true) {
        val account = requireAccount()
        val next = mutable.value.settings.copy(passwordOnServer = enabled)
        persist("settings", next.toJson().toString()); mutable.update { it.copy(settings = next) }
        if (eiosLogin.isBlank()) return@launch
        if (enabled) api.syncAccount(account, mutable.value.group, eiosLogin, eiosPassword = eiosPassword)
        else api.syncAccount(account, mutable.value.group, eiosLogin, forgetEiosPassword = true)
        mutable.update { it.copy(notice = if (enabled) "Пароль сохранён на сервере в зашифрованном виде" else "Пароль удалён с сервера") }
    }

    // ── Состояние сервиса ─────────────────────────────────────────────────

    /**
     * Баннер технических работ. При возвращении в приложение сеть могла смениться — сначала заново
     * замеряем серверы и переходим на самый быстрый, потом спрашиваем статус.
     */
    fun refreshServiceStatus(pickServer: Boolean = true) = launch("status", replace = true) {
        if (pickServer) api.pickFastestServer()
        mutable.update { it.copy(serverUrl = transport.baseUrl, serverSeconds = transport.lastTimings[transport.baseUrl]) }
        val notice = api.serviceStatus()
        mutable.update { it.copy(maintenance = notice, serverUrl = transport.baseUrl) }
        // Заодно смотрим, не вышла ли версия новее (не чаще раза в сутки): Настройки → «Обновление» покажут её сами.
        appUpdates.checkInBackground()
    }
    fun dismissMaintenance() = launch("maintenanceDismiss") {
        val message = mutable.value.maintenance?.message ?: return@launch
        mutable.update { it.copy(dismissedMaintenance = message) }
        persist("maintenance.dismissed", message)
    }

    // ── Реклама ────────────────────────────────────────────────────────────

    private val shownPromos = mutableMapOf<String, Long>()
    fun loadAds() = launch("ads", replace = true) {
        val ads = try { api.ads() } catch (e: ApiException) { return@launch }
        mutable.update { it.copy(ads = ads) }
    }
    fun setAdsEnabled(enabled: Boolean) = launch("adsSettings", replace = true) {
        val ads = api.setAdsOff(!enabled)
        mutable.update { it.copy(ads = ads, notice = if (enabled) "Реклама включена" else "Реклама отключена") }
    }
    /** Показ считаем один раз за запуск, как в iOS. */
    fun promoShown(banner: PromoBanner) {
        val now = android.os.SystemClock.elapsedRealtime()
        if (shownPromos[banner.id]?.let { now - it < 1_800_000 } == true) return
        shownPromos[banner.id] = now
        viewModelScope.launch {
            if (sessionGone()) return@launch
            try { api.adEvent(banner.id, "view") }
            catch (error: CancellationException) { throw error }
            catch (_: ApiException) { if (shownPromos[banner.id] == now) shownPromos.remove(banner.id) }
        }
    }
    fun promoTapped(banner: PromoBanner) {
        viewModelScope.launch {
            if (sessionGone()) return@launch
            runCatching { api.adEvent(banner.id, "click") }
        }
    }

    // ── Заметки к парам ────────────────────────────────────────────────────

    private fun notesBody() = mutable.value.let { json("institution" to it.institution, "group" to it.group, "withGroup" to it.settings.groupNotes) }
    fun loadNotes() = launch("notes", replace = true) {
        val s = mutable.value
        if (s.group.isBlank() || !s.settings.lessonNotes) return@launch
        val response = NotesResponse.from(api.app("notes/list", notesBody(), readOnly = true))
        if (sameGroup(s)) mutable.update { it.copy(notes = response.notes, groupNotes = response.groupNotes, canShareNotes = response.canShare,
            groupNotesMember = response.groupMember) }
    }
    private fun sameGroup(s: TimoraUiState) = s.group == mutable.value.group && s.institution == mutable.value.institution
    fun saveNote(lesson: Lesson, date: LocalDate, text: String, shared: Boolean = false, id: Int = 0) =
        saveNote(NoteTarget(date.toString(), lesson.start, lesson.name, lesson.type), text, shared, id)
    /** Заметка к выбранной паре: этой, следующей или через одну (как в iOS). */
    fun saveNote(target: NoteTarget, text: String, shared: Boolean = false, id: Int = 0, onSaved: () -> Unit = {}) = launch("noteSave") {
        if (text.isBlank()) throw ApiException("Заметка пустая — напишите хотя бы пару слов.")
        api.app("notes/save", notesBody().apply {
            put("id", id); put("date", target.date); put("start", target.start); put("name", target.name)
            put("type", target.type); put("text", text.trim()); put("shared", shared)
        })
        mutable.update { it.copy(notice = if (shared) "Заметка для группы сохранена" else "Заметка сохранена") }
        loadNotes()
        onSaved()
    }
    // ── Пары, добавленные старостой ────────────────────────────────────────────
    /** Карандаш в «Расписании»: только подтверждённый староста или заместитель группы СибГУТИ. */
    val canEditLessons get() = mutable.value.canEditLessons
    fun loadGroupLessons() = launch("groupLessons", replace = true) {
        val s = mutable.value
        if (!canEditLessons) return@launch
        val items = api.groupLessons(s.institution, s.group)
        if (sameGroup(s)) mutable.update { it.copy(groupLessons = items) }
    }
    /** После правки пар расписание группы изменилось на сервере: кэш дней устарел — берём заново (и виджеты тоже). */
    private suspend fun scheduleChangedByLeader() {
        schedule.clear()
        refreshSchedule(force = true)
        updateWidget()
    }
    fun saveGroupLesson(draft: GroupLessonDraft, onSaved: () -> Unit = {}) = launch("groupLessonSave") {
        val s = mutable.value
        if (!canEditLessons) throw ApiException("Пары в расписание группы добавляют староста и заместитель.")
        api.saveGroupLesson(s.institution, s.group, draft)
        val items = api.groupLessons(s.institution, s.group)
        if (sameGroup(s)) mutable.update { it.copy(groupLessons = items, notice = if (draft.id == 0) "Пара добавлена в расписание группы" else "Пара обновлена") }
        scheduleChangedByLeader()
        onSaved()
    }
    fun deleteGroupLesson(id: Int, day: String = "", onDone: () -> Unit = {}) = launch("groupLessonSave") {
        val s = mutable.value
        api.deleteGroupLesson(s.institution, s.group, id, day)
        val items = api.groupLessons(s.institution, s.group)
        if (sameGroup(s)) mutable.update { it.copy(groupLessons = items, notice = if (day.isBlank()) "Пара убрана" else "Пара убрана за этот день") }
        scheduleChangedByLeader()
        onDone()
    }
    /** Две ближайшие следующие пары того же предмета и типа — одним запросом на 8 недель вперёд. */
    suspend fun nextNoteTargets(lesson: Lesson, date: LocalDate): List<NoteTarget> {
        val s = mutable.value
        if (s.group.isBlank()) return emptyList()
        val days = runCatching { api.lessonsRange(s.institution, s.group, date.plusDays(1), date.plusDays(56)) }.getOrNull() ?: return emptyList()
        fun same(a: String, b: String) = a.trim().equals(b.trim(), ignoreCase = true)
        return days.toSortedMap().mapNotNull { (day, lessons) ->
            lessons.firstOrNull { same(it.name, lesson.name) && same(it.type, lesson.type) }?.let { NoteTarget(day.toString(), it.start, it.name, it.type) }
        }.take(2)
    }
    fun deleteNote(note: LessonNote) = launch("noteDelete") {
        api.app("notes/delete", json("id" to note.id, "shared" to note.shared, "institution" to mutable.value.institution, "group" to mutable.value.group))
        mutable.update { it.copy(notes = it.notes.filterNot { n -> n.key == note.key }, groupNotes = it.groupNotes.filterNot { n -> n.key == note.key },
            notice = "Заметка удалена") }
    }

    // ── Посещаемость ───────────────────────────────────────────────────────

    fun loadRoles() = launch("roles", replace = true) {
        if (mutable.value.account == null) return@launch
        val roles = RolesState.from(api.app("roles", readOnly = true))
        mutable.update { it.copy(roles = roles) }
        // Отметки на парах — только СибГУТИ; у старост других вузов роль нужна для пар в расписании.
        if (roles.isActive && mutable.value.institution == AcademicInstitution.SIBSUTIS) { loadMyClasses() }
    }
    /** Староста вне СибГУТИ: заявка на роль (посещаемости там нет), чтобы добавлять пары в расписание группы. Подтверждает администратор. */
    fun applyStarostaElsewhere(lastName: String, firstName: String, middleName: String, role: String = "starosta", code: String = "", onDone: () -> Unit = {}) = launch("rolesApply") {
        requireAccount()
        val s = mutable.value
        api.app("roles/settings", json("enabled" to true, "consent" to true))
        val response = ApplyResponse.from(api.app("roles/apply", json("role" to role, "lastName" to lastName.trim(),
            "firstName" to firstName.trim(), "middleName" to middleName.trim(), "group" to s.group,
            "institution" to s.institution, "code" to code)))
        mutable.update { it.copy(roles = response.state, notice = if (response.joined) "Участие в группе подтверждено" else "Заявка отправлена") }
        onDone()
    }
    /** Первое включение — только с согласием на обработку ФИО (152-ФЗ), как в iOS и мини-аппе. */
    fun setAttendanceEnabled(enabled: Boolean, consent: Boolean = false) = launch("rolesSettings", replace = true) {
        requireAccount()
        val roles = RolesState.from(api.app("roles/settings", json("enabled" to enabled, "consent" to consent)))
        mutable.update { it.copy(roles = roles, myClasses = if (enabled) it.myClasses else emptyList(), myStats = if (enabled) it.myStats else null,
            notice = if (enabled) "Посещаемость включена" else "Посещаемость выключена") }
    }
    /** Заявка как в iOS: группа — из формы (с кодом группы её подставит сервер), код — 6 цифр. */
    fun applyRole(role: String, lastName: String, firstName: String, middleName: String, group: String, code: String,
                  onDone: () -> Unit = {}) = launch("rolesApply") {
        requireAccount()
        val response = ApplyResponse.from(api.app("roles/apply", json("role" to role, "lastName" to lastName.trim(), "firstName" to firstName.trim(),
            "middleName" to middleName.trim(), "group" to group.trim().ifBlank { mutable.value.group }, "code" to code.filter(Char::isDigit),
            "institution" to mutable.value.institution)))
        mutable.update { it.copy(roles = response.state, notice = when {
            response.joined -> "Готово! Вы подтверждены в группе ${response.state.group}"
            response.codeNote.isNotBlank() -> response.codeNote
            role == "starosta" -> "Заявка отправлена — напишите в поддержку"
            else -> "Заявка отправлена старосте"
        }) }
        if (response.state.isActive) loadMyClasses()
        onDone()
    }
    fun loadMyClasses() = launch("attMe", replace = true) {
        val initial = mutable.value
        val roles = initial.roles?.takeIf { it.isActive } ?: return@launch
        val day = LocalDate.now()
        val response = MyClassesResponse.from(api.app("att/me", readOnly = true))
        val current = mutable.value
        if (current.institution == initial.institution && current.account == initial.account && current.authenticated == initial.authenticated &&
            current.group == initial.group && current.roles?.group == roles.group &&
            current.roles?.isActive == true && LocalDate.now() == day) {
            mutable.update { it.copy(myClasses = response.classes) }
        }
    }
    fun loadMyStats() = launch("attMy", replace = true) {
        val response = MyStatsResponse.from(api.app("att/my", readOnly = true))
        mutable.update { it.copy(myStats = response) }
    }
    /** Координаты между шагами «геолокация → код» (режим «Геолокация и код») живут здесь, а не в общей переменной экрана. */
    private var heldFix: GeoFix? = null
    private var heldFixAt = 0L
    fun holdFix(fix: GeoFix, now: Long = System.currentTimeMillis()) { heldFix = fix; heldFixAt = now }
    fun requestCode(target: MyClass?) {
        if (target == null) heldFix = null          // диалог закрыли — координаты не задерживаем
        mutable.update { it.copy(codeTarget = target) }
    }
    /**
     * Отметка на паре. Геолокация нужна только для проверки расстояния — сервер координаты не хранит, поэтому они уходят
     * ТОЛЬКО в режимах с геолокацией: в режиме «Код» или «Кнопка» лишние координаты не отправляются вовсе.
     * В режиме «Геолокация и код» точка, снятая перед вводом кода, годна 90 секунд — потом определяем заново.
     */
    fun checkin(target: MyClass, code: String = "", fix: GeoFix? = null, now: Long = System.currentTimeMillis()) = launch("checkin:${target.id}") {
        val mode = target.checkinMode
        val used = if (mode.needsLocation) fix ?: heldFix?.takeIf { now - heldFixAt < HELD_FIX_MS } else null
        if (mode.needsLocation && used == null) {
            heldFix = null
            throw ApiException("Сначала определите местоположение — отметиться можно только у корпуса.")
        }
        val body = json("subjectId" to target.subjectId, "date" to target.date, "start" to target.start, "code" to code.filter(Char::isDigit))
        if (used != null) { body.put("lat", used.latitude); body.put("lon", used.longitude); body.put("accuracy", used.accuracy) }
        val status = try { api.app("att/checkin", body).optString("status", "present") }
            catch (e: CancellationException) { throw e }
            catch (e: ApiException) {
                // «Окно закрылось», «староста уже отметил», «пара у другой подгруппы»: экран мог устареть — сверяемся с сервером.
                if (e.code in 400..499) loadMyClasses()
                throw e
            }
        heldFix = null
        mutable.update { it.copy(codeTarget = null, myClasses = it.myClasses.map { c -> if (c.id == target.id) c.copy(status = status) else c },
            notice = "Отмечено: вы на паре") }
    }

    // ── Кабинет старосты (как CabinetStore в iOS) ─────────────────────────────

    private fun cabinet(change: (CabinetUi) -> CabinetUi) = mutable.update { it.copy(cabinet = change(it.cabinet)) }
    private fun describe(e: Exception) = (e as? ApiException)?.message ?: "Не удалось выполнить действие. Попробуйте ещё раз."

    fun loadCabinet() = launch("cabinet", replace = true) {
        try {
            val fresh = AttOverview.from(api.app("att/overview", timeout = 40, readOnly = true))
            cabinet { it.copy(overview = fresh, error = null) }
        } catch (e: CancellationException) { throw e } catch (e: Exception) { cabinet { it.copy(error = describe(e)) } }
        loadCabinetRequests()
    }
    private suspend fun loadCabinetRequests() {
        try {
            val fresh = GroupRequests.from(api.app("roles/group", readOnly = true))
            cabinet { it.copy(requests = fresh, requestsError = null) }
        } catch (e: CancellationException) { throw e } catch (e: Exception) { cabinet { it.copy(requestsError = describe(e)) } }
    }
    /** Действие кабинета: одно за раз, ошибка — всплывающим текстом, экран не ломается. */
    private fun cabinetAction(notice: String? = null, work: suspend () -> Unit) = launch("cabinetAction") {
        work()
        if (notice != null) mutable.update { it.copy(notice = notice) }
    }

    fun openJournal(subjectId: Int) = launch("journal", replace = true) {
        cabinet { it.copy(journal = null, journalError = null) }
        try {
            val journal = Journal.from(api.app("att/journal", json("subjectId" to subjectId), timeout = 40, readOnly = true))
            cabinet { it.copy(journal = journal) }
        } catch (e: CancellationException) { throw e } catch (e: Exception) { cabinet { it.copy(journalError = describe(e)) } }
    }
    fun closeJournal() = cabinet { it.copy(journal = null, journalError = null) }

    /** Нажатие по клетке: следующая отметка по кругу. Показываем сразу, при ошибке возвращаем как было. */
    fun cycleMark(row: Int, column: Int) {
        val current = mutable.value.cabinet.journal ?: return
        val student = current.students.getOrNull(row) ?: return
        val col = current.columns.getOrNull(column) ?: return
        val old = student.marks.getOrNull(column) ?: return
        val next = current.journalScheme.next(old)
        fun withMark(journal: Journal, mark: String, percent: Int? = null, resetVia: Boolean = false) = journal.copy(students = journal.students.mapIndexed { i, r ->
            if (i != row) r else r.copy(marks = r.marks.toMutableList().also { it[column] = mark },
                via = if (resetVia && column < r.via.size) r.via.toMutableList().also { it[column] = "" } else r.via,
                percent = percent ?: r.percent)
        })
        cabinet { it.copy(journal = withMark(current, next, resetVia = true)) }
        val subjectId = current.subject.id
        viewModelScope.launch {
            try {
                val result = api.app("att/mark", json("subjectId" to subjectId, "date" to col.date, "start" to col.start,
                    "studentId" to student.id, "status" to next))
                val percent = if (result.has("percent") && !result.isNull("percent")) result.optInt("percent") else null
                // Ответ по клетке относится к тому предмету, чей журнал был открыт при нажатии: староста мог уже
                // открыть другой предмет — чужому журналу отметку не переписываем (AND-1-03).
                mutable.value.cabinet.journal?.takeIf { it.subject.id == subjectId }
                    ?.let { j -> cabinet { it.copy(journal = withMark(j, next, percent)) } }
            } catch (e: CancellationException) { throw e } catch (e: Exception) {
                mutable.value.cabinet.journal?.takeIf { it.subject.id == subjectId }
                    ?.let { j -> cabinet { it.copy(journal = withMark(j, old)) } }
                showError(describe(e))
            }
        }
    }
    /** «Отметить всех «был»» — заполняет только пустые клетки столбца. */
    fun markColumn(column: Int) {
        val current = mutable.value.cabinet.journal ?: return
        val col = current.columns.getOrNull(column) ?: return
        val subjectId = current.subject.id
        cabinetAction("Отмечены все, у кого было пусто") {
            val journal = Journal.from(api.app("att/column", json("subjectId" to subjectId, "date" to col.date,
                "start" to col.start, "status" to "present")))
            // Целый журнал предмета A не подменяет открытый журнал предмета B (AND-1-03).
            if (mutable.value.cabinet.journal?.subject?.id == subjectId) cabinet { it.copy(journal = journal) }
        }
    }
    fun setSubjectMode(mode: String) {
        val subject = mutable.value.cabinet.journal?.subject ?: return
        val subjectId = subject.id
        cabinetAction {
            val overview = AttOverview.from(api.app("att/settings", json("subjectId" to subjectId, "subjectMode" to mode)))
            // Режим применяется к журналу того предмета, по которому пришёл ответ (AND-1-03).
            cabinet { c -> c.copy(overview = overview, journal = c.journal?.takeIf { it.subject.id == subjectId }
                ?.let { it.copy(subject = it.subject.copy(mode = mode)) }) }
        }
    }
    fun saveCabinetSettings(body: JSONObject, notice: String? = null) = cabinetAction(notice) {
        val overview = AttOverview.from(api.app("att/settings", body))
        val scheme = body.optString("scheme")
        cabinet { c -> c.copy(overview = overview, journal = if (scheme.isNotBlank()) c.journal?.copy(scheme = scheme) else c.journal) }
    }

    fun previewRoster(source: String, text: String = "", url: String = "", fileName: String = "", data: ByteArray? = null) = cabinetAction {
        val body = json("source" to source)
        if (text.isNotBlank()) body.put("text", text)
        if (url.isNotBlank()) body.put("url", url.trim())
        if (data != null) { body.put("fileName", fileName); body.put("fileBase64", Base64.encodeToString(data, Base64.NO_WRAP)) }
        val preview = RosterPreview.from(api.app("att/roster/preview", body, timeout = 40))
        cabinet { it.copy(preview = preview) }
        if (preview.rows.isEmpty()) showError("В списке не нашлось ни одного ФИО")
    }
    /** Файл Excel или CSV со списком группы (до 2 МБ — столько принимает сервер). */
    fun previewRosterFile(uri: Uri) = cabinetAction {
        val resolver = getApplication<Application>().contentResolver
        val name = withContext(Dispatchers.IO) {
            resolver.query(uri, arrayOf(OpenableColumns.DISPLAY_NAME), null, null, null)?.use { c -> if (c.moveToFirst()) c.getString(0) else null }
        } ?: "roster.xlsx"
        val bytes = withContext(Dispatchers.IO) {
            resolver.openInputStream(uri)?.use { input ->
                val output = java.io.ByteArrayOutputStream()
                val buffer = ByteArray(8192)
                val maxBytes = 2_000_000
                while (output.size() <= maxBytes) {
                    val count = input.read(buffer, 0, minOf(buffer.size, maxBytes + 1 - output.size()))
                    if (count < 0) break
                    output.write(buffer, 0, count)
                }
                if (output.size() > maxBytes) throw ApiException("Файл больше 2 МБ — сохраните список без лишних листов")
                output.toByteArray()
            }
        } ?: throw ApiException("Не удалось прочитать файл")
        val body = json("source" to "file", "fileName" to name, "fileBase64" to Base64.encodeToString(bytes, Base64.NO_WRAP))
        val preview = RosterPreview.from(api.app("att/roster/preview", body, timeout = 40))
        cabinet { it.copy(preview = preview) }
        if (preview.rows.isEmpty()) showError("В списке не нашлось ни одного ФИО")
    }
    fun cancelRosterPreview() = cabinet { it.copy(preview = null) }
    fun saveRoster() {
        val rows = mutable.value.cabinet.preview?.rows.orEmpty()
        if (rows.isEmpty()) return
        cabinetAction {
            val fresh = AttOverview.from(api.app("att/roster/save", json("rows" to rows.map { json("fullName" to it.fullName, "subgroup" to it.subgroup) }.jsonArray()), timeout = 40))
            cabinet { it.copy(overview = fresh, preview = null) }
            val added = fresh.counts["added"] ?: 0; val updated = fresh.counts["updated"] ?: 0; val removed = fresh.counts["removed"] ?: 0
            showNotice("Список сохранён: новых $added, обновлено $updated" + if (removed > 0) ", убрано $removed" else "")
        }
    }
    fun setSubgroup(person: RosterPerson, subgroup: String) = cabinetAction {
        val overview = AttOverview.from(api.app("att/roster/student", json("studentId" to person.id, "subgroup" to subgroup)))
        cabinet { it.copy(overview = overview) }
    }
    fun removeFromRoster(person: RosterPerson) = cabinetAction("${person.fullName} убран(а) из списка") {
        val overview = AttOverview.from(api.app("att/roster/student", json("studentId" to person.id, "remove" to true)))
        cabinet { it.copy(overview = overview) }
    }

    fun decide(person: GroupPerson, approve: Boolean) = cabinetAction(if (approve) "Подтверждено" else "Заявка отклонена") {
        val requests = GroupRequests.from(api.app("roles/decide", json("userId" to person.userId, "approve" to approve)))
        cabinet { it.copy(requests = requests) }
        // Подтверждённый мог найтись в списке группы — обновляем отметку «есть в Timora».
        if (approve) runCatching { AttOverview.from(api.app("att/overview", timeout = 40, readOnly = true)) }.getOrNull()
            ?.let { fresh -> cabinet { it.copy(overview = fresh) } }
    }
    fun resetInvite() = cabinetAction("Новый код готов — старый больше не работает") {
        val requests = GroupRequests.from(api.app("roles/invite", json("reset" to true)))
        cabinet { it.copy(requests = requests) }
    }
    fun approveRoster() = cabinetAction {
        val fresh = GroupRequests.from(api.app("roles/approve_roster", timeout = 40))
        cabinet { it.copy(requests = fresh) }
        showNotice(if (fresh.approved > 0) "Подтверждено: ${fresh.approved}" else "Некого подтверждать")
        runCatching { AttOverview.from(api.app("att/overview", timeout = 40, readOnly = true)) }.getOrNull()
            ?.let { overview -> cabinet { it.copy(overview = overview) } }
    }
    fun revoke(person: GroupPerson) = cabinetAction("${person.fullName} убран(а) из группы") {
        val requests = GroupRequests.from(api.app("roles/revoke", json("userId" to person.userId)))
        cabinet { it.copy(requests = requests) }
    }
    fun setDeputy(person: GroupPerson, on: Boolean) = cabinetAction(if (on) "Назначен заместитель" else "Заместитель снят") {
        val overview = AttOverview.from(api.app("att/deputy", json("userId" to person.userId, "on" to on)))
        cabinet { it.copy(overview = overview) }
        loadCabinetRequests()
    }
    /** Места отметки по геолокации (до трёх). Пустой список — снова у корпусов вуза. */
    fun savePoints(points: List<GeoPoint>, onDone: () -> Unit = {}) = cabinetAction(if (points.isEmpty()) "Снова отмечаются у корпусов вуза" else "Места сохранены — отмечаться можно рядом с ними") {
        val overview = AttOverview.from(api.app("att/points", json("points" to points.map(GeoPoint::toJson).jsonArray())))
        cabinet { it.copy(overview = overview) }
        onDone()
    }
    /** Выгрузка в Excel: файл во временной папке приложения, её же отдаём в «Поделиться». */
    fun exportJournal(subjectId: Int = 0, onReady: (java.io.File) -> Unit) = cabinetAction {
        val result = ExportResult.from(api.app("att/export", json("subjectId" to subjectId), timeout = 60))
        if (result.url.isBlank()) throw ApiException("Сервер не подготовил файл")
        val data = api.download(result.url)
        val file = withContext(Dispatchers.IO) {
            // В журнале ФИО всей группы: своя папка, старые выгрузки удаляем.
            val folder = java.io.File(getApplication<Application>().cacheDir, "attendance-export")
            folder.deleteRecursively(); folder.mkdirs()
            java.io.File(folder, result.fileName.ifBlank { "Посещаемость.xlsx" }.replace("/", " ")).also { it.writeBytes(data) }
        }
        onReady(file)
    }
    /** Экран «Код для пары»: код меняется каждые 30 секунд. */
    suspend fun codeScreen(entry: TodayClass) = CodeScreen.from(api.app("att/code",
        json("subjectId" to entry.subjectId, "date" to entry.date, "start" to entry.start), readOnly = true))
}
