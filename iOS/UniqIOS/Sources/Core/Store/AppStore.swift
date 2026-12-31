import Foundation
import Observation
import UIKit
import WidgetKit

/// Перезагрузка таймлайнов виджетов за протоколом: WidgetCenter в юнит-тестах ненаблюдаем,
/// а тесты должны видеть, какие именно виджеты просит перерисовать приложение.
protocol WidgetReloading: AnyObject {
    func reloadTimelines(ofKind kind: String)
    func reloadAllTimelines()
}

/// Продакшн-обёртка: те же вызовы WidgetCenter, что и до введения протокола.
final class SystemWidgetReloader: WidgetReloading {
    func reloadTimelines(ofKind kind: String) { WidgetCenter.shared.reloadTimelines(ofKind: kind) }
    func reloadAllTimelines() { WidgetCenter.shared.reloadAllTimelines() }
}

@MainActor
/// Состояние экранов, локальный кэш и синхронизация Timora.
@Observable
final class AppStore {
    var selectedRole: UserRole? = AppStore.loadSelectedRole()
    var selectedInstitution: AcademicInstitution? = AppStore.loadSelectedInstitution() {
        didSet {
            if oldValue?.id != selectedInstitution?.id { gradesMemo = nil }
            GradeThresholds.institutionID = selectedInstitution?.id ?? AcademicInstitution.sibsutisID
            TimoraZone.apply(selectedInstitution?.scheduleTimeZoneID)
        }
    }
    var selectedStudyGroup = AppStore.loadSelectedStudyGroup()
    var studyGroups = AppStore.loadCachedStudyGroups()
    var favoriteStudyGroups = AppStore.loadFavoriteStudyGroups()
    var isGroupsLoading = false
    var groupsErrorMessage: String?
    var groupsUsingCache = false
    var group = AppStore.loadSelectedStudyGroup()?.name ?? (UserDefaults.standard.string(forKey: "student.group") ?? "")
    var needsInstitutionSetup = AppStore.loadSelectedInstitution() == nil
    /// Список вузов с сервера (кэшируется между запусками). Пока он не пришёл —
    /// показываем вшитый `AcademicInstitution.all`, чтобы экран выбора не пустовал.
    var institutions: [AcademicInstitution] = AppStore.loadCachedInstitutions()
    var needsStudentGroupSetup = (AppStore.loadSelectedStudyGroup()?.name ?? (UserDefaults.standard.string(forKey: "student.group") ?? "")).isEmpty
    var selectedDate = Date.timoraNow
    var visibleWeekStartDate = AppStore.weekStart(for: .timoraNow)
    /// iPad, доска «Неделя»: пары каждого дня видимой недели (ключ — NSKDate.key) и дни, что ещё грузятся.
    var weekBoardDays: [String: [Lesson]] = [:]
    var weekBoardPending: Set<String> = []
    /// iPad, главная: ближайший учебный день после сегодняшнего (завтра или следующий с парами).
    var upcomingStudyDay: UpcomingStudyDay?
    var schedulePreloadRange = AppStore.loadSchedulePreloadRange()
    var scheduleLoadingMessage = ""
    var scheduleLastUpdated: Date?
    var isScheduleRefreshing = false
    var teachersLoadingMessage = ""
    var gradesLoadingMessage = ""
    /// Идёт запрос оценок в ЭИОС: пока списка нет, экраны показывают скелетоны вместо «Оценок пока нет».
    var isGradesFetching = false
    var appThemeMode = AppStore.loadAppThemeMode()
    var tabBarStyleMode = AppStore.loadTabBarStyleMode()
    var tabBarScrollIntensity: CGFloat = 0
    // Возможности — отключаются в настройках (см. setterы ниже)
    var offlineCacheEnabled = AppStore.loadFeatureFlag("feature.offlineCache", default: true)
    var highlightChangesEnabled = AppStore.loadFeatureFlag("feature.highlightChanges", default: true)
    var calendarSyncEnabled = AppStore.loadFeatureFlag("feature.calendarSync", default: false)
    var pushEnabled = AppStore.loadFeatureFlag("feature.push", default: false)
    var widgetEnabled = AppStore.loadFeatureFlag("feature.widget", default: true)
    /// Показывать «окна» (свободные промежутки) в расписании.
    var windowsEnabled = AppStore.loadFeatureFlag("feature.windows", default: true)
    /// Листать дни расписания свайпом влево и вправо. По умолчанию выключено (решение владельца 14.10).
    var swipeDaysEnabled = AppStore.loadFeatureFlag("feature.swipeDays", default: true)
    /// Кнопка «Где аудитория» (карточка пары на главной и свайп карточек расписания). По умолчанию выключена (решение владельца 03.11).
    var roomButtonEnabled = AppStore.loadFeatureFlag("feature.roomButton", default: false)
    /// «Я преподаватель» (только СибГУТИ): в профиле появляется вход преподавателя, приглашения и журналы.
    /// Общая настройка с мини-аппами (`teacherMode`).
    var teacherModeEnabled = AppStore.loadFeatureFlag("timora.teacherMode", default: false)
    /// «Оценки в Telegram/VK» — общая настройка `gradeNotify`: сообщение от бота в мессенджер,
    /// когда в ЭИОС появится новая оценка. Пуш в приложение (см. ниже) выключается отдельно.
    var gradeNotifyEnabled = AppStore.loadFeatureFlag("timora.gradeNotify", default: true)
    /// «Пуш об оценках» — общая настройка `gradePush`: уведомление в приложении о новой оценке.
    var gradePushEnabled = AppStore.loadFeatureFlag("timora.gradePush", default: true)
    /// «Расписание преподавателя» (TeacherSchedule.swift): его пары вместо расписания группы, плюс пары группы,
    /// где он учится сам. Только на этом устройстве.
    private(set) var teacherSchedule = TeacherScheduleSettings.load()
    /// Дублировать окна на главном экране — отдельно, чтобы главная не перегружалась.
    var windowsOnHomeEnabled = AppStore.loadFeatureFlag("feature.windowsOnHome", default: true)
    /// Mind (бета): вкладка помощника — только после включения в настройках.
    var mindEnabled = AppStore.loadFeatureFlag("feature.mind", default: false)
    /// Подсказки Mind у вопросов тестов ЭИОС: объясняют тему и ведут к мысли, ответ не выдают.
    var mindTutorEnabled = AppStore.loadFeatureFlag("feature.mindTutor", default: false)
    // подсветка замен: подписи изменившихся/новых пар по дню (ключ = scheduleCacheKey)
    var changedSignaturesByDay: [String: Set<String>] = [:]
    // Тест AI (Beta): включает вкладку «Тест» в меню
    var lessons: [Lesson] = []
    // MARK: - Timora
    /// Пары на сегодня — отдельно от `lessons`, который следует за выбранным днём в расписании.
    var todayLessons: [Lesson] = [] {
        didSet { nextLessonMemo = nil }
    }
    @ObservationIgnored private var nextLessonMemo: (minute: Int, result: (lesson: Lesson, isNow: Bool)?)?
    /// Состояния экранов Timora: loading / loaded / empty / offline / error.
    var homeState: TimoraLoadState = .idle
    var scheduleState: TimoraLoadState = .idle
    var studyState: TimoraLoadState = .idle
    /// Почему последняя загрузка не удалась — для текста полоски (ConnectionIssue): «нет сети»,
    /// «VPN не пускает к Timora», «сервер не отвечает» или ответ сервера. Раньше всё было «нет сети».
    var homeIssue: ConnectionIssue = .noInternet
    var scheduleIssue: ConnectionIssue = .noInternet
    var studyIssue: ConnectionIssue = .noInternet
    var certificatesState: TimoraLoadState = .idle
    var teachers: [Teacher] = []
    var exams: [Exam] = [] {
        didSet { upcomingExamsMemo = nil; deadlinesMemo = nil }
    }
    /// Несданные задания и тесты из курсов ЭИОС (СибГУТИ, при подключённом ЭИОС).
    var courseTasks: [CourseTask] = [] {
        didSet { deadlinesMemo = nil }
    }
    var courseTasksState: TimoraLoadState = .idle
    /// Почему не удалось обновить задания (сохранённый список при этом остаётся на экране).
    var courseTasksError: String?
    @ObservationIgnored private var courseTasksLoadedAt: (login: String, at: Date)?
    @ObservationIgnored private var courseTasksLoading: Task<Void, Never>?
    @ObservationIgnored private var deadlinesMemo: (minute: Int, result: [DeadlineEntry])?
    /// Готовый список ближайших событий сессии: его читают главная и «Учёба» при
    /// каждой перерисовке, а пересчитывать нужно лишь при смене экзаменов или дня.
    @ObservationIgnored private var upcomingExamsMemo: (day: Date, result: [Exam])?
    var grades: [Grade] = [] {
        didSet { gradesMemo = nil }
    }
    var privateGrades: [Grade] = AppStore.protectedDataIsUnreadable ? [] : AppStore.loadPrivateGrades() {
        didSet { gradesMemo = nil }
    }
    /// Производные оценок (шкала, средний балл, долги, предметы). Их читают главная и
    /// «Учёба» при каждой перерисовке, а разбор каждой оценки — строковые операции;
    /// считаем один раз, пока оценки не изменились.
    @ObservationIgnored private var gradesMemo: GradesDerived? {
        didSet { if gradesMemo == nil { gradePeriodsMemo = nil; gradeSummaryMemo = [:] } }
    }
    /// Периоды и сводки фильтра «Оценок» (экран перечитывает их при каждой перерисовке).
    @ObservationIgnored private var gradePeriodsMemo: [String]?
    @ObservationIgnored private var gradeSummaryMemo: [String: (subjects: [SubjectSummary], average: Double?)] = [:]
    var privateGradeSheets = AppStore.protectedDataIsUnreadable ? [] : AppStore.loadPrivateGradeSheets()
    @ObservationIgnored private var privateGradeRequests: [UUID: Task<Void, Never>] = [:]
    var certificates: [CertificateRequest] = [] {
        // Виджет «Мои справки» видит то же, что и экран справок.
        didSet { if certificates != oldValue { publishCertificatesWidget() } }
    }
    @ObservationIgnored private var certificatesRevision = 0
    var certificatesError: String?
    var certificateTypes: [CertificateType] = AppStore.defaultCertificateTypes
    var credentials = AppStore.loadCredentials()
    var credentialsVerified = false
    /// Пароль ЭИОС, приватные оценки и кэш оценок открываются только на разблокированном телефоне.
    /// iOS запускает приложение в фоне и на заблокированном (обновление виджета): тогда при старте эти
    /// данные не читаются, а `unlockProtectedData` перечитывает их, когда приложение откроют. Без этого
    /// ЭИОС до перезапуска выглядел отключённым, а новая приватная оценка затирала прежние.
    private(set) var protectedDataUnreadable = AppStore.protectedDataIsUnreadable

    /// Фоновый запуск на заблокированном телефоне узнаём по записи токена: она всегда есть у устройства,
    /// которое хоть раз входило, и закрыта, пока телефон заблокирован. Записи нет (первый запуск, сборка
    /// без подписи) — считаем, что данные читаются.
    private static let probeProtectedData: Bool = {
        #if DEBUG
        if DemoScreenshots.isOn { return false }
        #endif
        return Keychain.reading(account: SessionToken.keychainAccount) == .locked
    }()
    #if DEBUG
    /// Тестам: «приложение запущено на заблокированном телефоне».
    static var forcedProtectedDataUnreadable: Bool?
    #endif

    private static var protectedDataIsUnreadable: Bool {
        #if DEBUG
        if let forced = forcedProtectedDataUnreadable { return forced }
        #endif
        return probeProtectedData
    }
    /// Пароль ЭИОС лежит на сервере (студент сам это разрешил). Тогда на новом
    /// устройстве оценки грузятся сразу после входа: пароль подставляет сервер,
    /// а в приложение он не приходит.
    var eiosPasswordOnServer = UserDefaults.standard.bool(forKey: AppStore.eiosPasswordOnServerKey) {
        // Помним между запусками: иначе до синхронизации профиля ЭИОС считался неподключённым,
        // и оценки при входе в «Учёбу» не грузились, пока не нажать «Обновить оценки».
        didSet {
            if eiosPasswordOnServer != oldValue {
                UserDefaults.standard.set(eiosPasswordOnServer, forKey: AppStore.eiosPasswordOnServerKey)
            }
        }
    }
    static let eiosPasswordOnServerKey = "timora.eios.passwordOnServer"
    /// Вызывается после успешного подключения ЭИОС, когда включено хранение пароля
    /// на сервере. Отправку делает TimoraSession — у стора нет доступа к аккаунту.
    @ObservationIgnored var onCredentialsSynced: ((SibsutisCredentials) -> Void)?

    /// Пересдачи из общей таблицы вуза — они есть и без подключённого ЭИОС.
    var retakes: [Retake] = []
    @ObservationIgnored private var retakesGroup = ""
    @ObservationIgnored private var retakesFetchedAt = Date.distantPast
    @ObservationIgnored private var retakesRequest = UUID()
    /// Текущая минута. Экраны, которым важно время («через 5 мин», «Идёт сейчас»), читают её —
    /// с @Observable раз в минуту перерисовываются только они, а не все 28 экранов приложения.
    private(set) var clockMinute = TimoraClock.currentMinutes()
    private(set) var clockScheduleDay = NSKDate.key(.timoraNow)
    /// Сообщение о технических работах с сервера — баннер сверху.
    private(set) var maintenance: MaintenanceNotice?
    private var sibsutisPlanAgeHours: Int?
    /// Текст сообщения, которое студент закрыл крестиком.
    private var dismissedMaintenance = UserDefaults.standard.string(forKey: "timora.maintenance.dismissed") ?? ""
    /// Реклама на главной — те же баннеры, что в мини-аппах. Последний список храним
    /// на устройстве, чтобы при запуске баннеры стояли на месте сразу.
    private(set) var promoBanners: [PromoBanner] = AppStore.loadPromoBanners()
    /// Студент отключил рекламу (выбор хранится и на сервере — общий с мини-аппами).
    private(set) var adsOff = UserDefaults.standard.bool(forKey: AppStore.adsOffKey)
    /// Как часто центральный баннер переключается на следующий слот (владелец задаёт /timerslot).
    private(set) var promoRotateSeconds = AppStore.loadPromoRotateSeconds()
    private(set) var adsSaving = false
    /// С какого баннера начинать: при каждом запуске — со случайного, чтобы показы делились поровну.
    private let promoStart = Int.random(in: 0..<1000)
    /// Показ считаем один раз за запуск; сервер дополнительно отсекает повторы.
    @ObservationIgnored private var promoSeen: [String: Date] = [:]
    @ObservationIgnored private var adsRefreshedAt: Date?
    /// Показывать, сколько минут осталось до конца текущей пары.
    /// «Сколько осталось до конца пары» — включено по умолчанию (27.10.2026).
    var showsLessonCountdown = AppStore.loadFeatureFlag("timora.lessonCountdown", default: true) {
        didSet { UserDefaults.standard.set(showsLessonCountdown, forKey: "timora.lessonCountdown") }
    }
    /// Напоминать о начале пары. Локальные уведомления — работают без сети.
    private(set) var lessonRemindersEnabled = UserDefaults.standard.bool(forKey: "timora.lessonReminders")
    /// За сколько минут предупреждать.
    private(set) var reminderLeadMinutes = UserDefaults.standard.object(forKey: "timora.reminderLead") as? Int ?? 15
    /// Сколько напоминаний реально запланировано — показываем в настройках.
    private(set) var scheduledReminders = 0
    @ObservationIgnored private var clockTimer: Timer?
    var favoriteTeacherNames = AppStore.loadFavoriteTeacherNames()
    /// Избранные пары: повторяющееся занятие (предмет + тип), а не одна дата.
    var favoriteLessons = FavoriteLesson.load(
        institution: AppStore.loadSelectedInstitution()?.id ?? AcademicInstitution.sibsutisID,
        group: AppStore.loadSelectedStudyGroup()?.name ?? (UserDefaults.standard.string(forKey: "student.group") ?? "")
    )
    var toast: String?
    var isLoading = false

    private let api: AppAPI
    private struct LessonRequest {
        let id: UUID
        let task: Task<[Lesson], Error>
        var isBackground: Bool
    }
    @ObservationIgnored private var lessonRequests: [String: LessonRequest] = [:]
    /// Неделя преподавателя одним запросом на все дни недели (день, неделя, доска, предзагрузка просят её разом).
    @ObservationIgnored private var teacherWeekRequests: [String: Task<[ScheduleDay], Error>] = [:]
    @ObservationIgnored private var scheduleGeneration = UUID()
    @ObservationIgnored private var prefetchTask: Task<Void, Never>?
    @ObservationIgnored private var prefetchID: UUID?
    @ObservationIgnored private var prefetchKey: String?
    @ObservationIgnored private var visibleScheduleRequestID: UUID?
    @ObservationIgnored private var visibleScheduleRequestKey: String?
    @ObservationIgnored private var groupsRequestID = UUID()
    @ObservationIgnored private var lessonCache: [String: CacheRecord<[Lesson]>] = [:]
    @ObservationIgnored private var teacherWeekCache: [String: CacheRecord<[ScheduleDay]>] = [:]
    @ObservationIgnored private var teachersCache: CacheRecord<[Teacher]>?
    @ObservationIgnored private var examsCache: [String: CacheRecord<[Exam]>] = [:]
    @ObservationIgnored private var examRequests: [String: Task<[Exam], Error>] = [:]
    @ObservationIgnored private var gradesCache: [String: CacheRecord<[Grade]>] = [:]
    @ObservationIgnored private var loadedStudentDataGroup = ""
    @ObservationIgnored private var lastGroupsFetchAt: Date?
    /// Какому вузу принадлежит `studyGroups`: список другого вуза нельзя показывать и считать свежим.
    @ObservationIgnored private var groupsInstitutionID = UserDefaults.standard.string(forKey: "student.institution") ?? AcademicInstitution.sibsutisID
    private let maxLessonCacheEntries = 730
    private let maxTeacherWeekCacheEntries = 260
    private let scheduleCacheTTL: TimeInterval = 60 * 60 * 3
    private let examsCacheTTL: TimeInterval = 20 * 60
    /// Открытый день перепроверяем у сервера, если кэшу больше 10 минут: вуз переносит пары
    /// в течение дня, и 3 часа старого расписания на экране — слишком долго.
    private let visibleRevalidateAge: TimeInterval = 10 * 60
    /// Ближайшие дни (вчера…послезавтра) меняются чаще всего — переносы, замены, пары старосты, — поэтому
    /// их перепроверяем через 5 минут; дальние живут `scheduleCacheTTL`. Как на Android (`ScheduleFreshness`).
    private let nearScheduleTTL: TimeInterval = 60 * 5
    /// Всё, что сохранено раньше этой отметки, считается устаревшим (пару добавили, расписание обновили вручную).
    @ObservationIgnored private var lessonsValidAfter = (UserDefaults.standard.object(forKey: "schedule.validAfter") as? Date) ?? .distantPast
    @ObservationIgnored private var lastForegroundRevalidate: Date?
    /// Когда последний раз обновляли данные из-за смены сети (VPN включали и выключали подряд).
    @ObservationIgnored private var lastNetworkRevalidate = Date.distantPast
    private let emptyScheduleCacheTTL: TimeInterval = 60
    private let teacherCacheTTL: TimeInterval = 60 * 60 * 6
    private let gradesCacheTTL: TimeInterval = 60 * 15

    init(api: AppAPI) {
        self.api = api
        GradeThresholds.institutionID = selectedInstitution?.id ?? AcademicInstitution.sibsutisID
        TimoraZone.apply(selectedInstitution?.scheduleTimeZoneID)   // дни и «сейчас» — в поясе вуза (16.11.2026)
        clockScheduleDay = NSKDate.key(.timoraNow)
        clockMinute = TimoraClock.currentMinutes()
        if !protectedDataUnreadable { AppStore.migrateLegacyProtectedCaches() }
        migrateLegacySelectedGroupIfNeeded()
        CalendarSync.adoptLegacyRecords(institution: currentInstitution.id, group: group)
        if !protectedDataUnreadable {
            privateGrades = AppStore.loadPrivateGrades()
            credentialsVerified = credentials.isComplete
            restoreCachedGrades()
        }
        registerMemoryWarningPurge()
    }

    /// Приложение открыли после запуска в фоне на заблокированном телефоне: личные данные теперь читаются.
    /// До этого момента экранов нет, поэтому переписать пустым списком ничего не успевает.
    func unlockProtectedData() {
        guard protectedDataUnreadable else { return }
        protectedDataUnreadable = false
        AppStore.migrateLegacyProtectedCaches()
        privateGrades = AppStore.loadPrivateGrades()
        privateGradeSheets = AppStore.loadPrivateGradeSheets()
        credentials = AppStore.loadCredentials()
        credentialsVerified = credentials.isComplete
        restoreCachedGrades()
    }

    /// Оценки из файлового кэша — сразу, ещё до сети: «Учёба» открывается с ними, а не с пустым экраном.
    private func restoreCachedGrades() {
        guard isEIOSConnected, grades.isEmpty else { return }
        let key = gradeCacheKey(credentials.login)
        guard let cached = ProtectedFileCache.read([Grade].self, namespace: ProtectedFileCache.Namespace.grades.rawValue,
                                                   key: key) else { return }
        gradesCache[key] = cached
        grades = cached.value
    }

    private func registerMemoryWarningPurge() {
        NotificationCenter.default.addObserver(
            forName: UIApplication.didReceiveMemoryWarningNotification,
            object: nil,
            queue: .main
        ) { [weak self] _ in
            Task { @MainActor in self?.purgeInMemoryCaches() }
        }
    }

    /// Сбрасывает кэши расписания из оперативной памяти при нехватке памяти.
    /// Файловый кэш (ProtectedFileCache) остаётся — данные перечитаются по запросу.
    func purgeInMemoryCaches() {
        lessonCache.removeAll(keepingCapacity: false)
        teacherWeekCache.removeAll(keepingCapacity: false)
    }

    func choose(_ role: UserRole) {
        guard role.isEnabled else {
            toast = "Раздел для поступающих временно недоступен"
            return
        }
        selectedRole = role
        UserDefaults.standard.set(role.rawValue, forKey: "user.role")
    }

    /// Обязательная настройка после входа любым способом (просьба владельца): всегда сначала вуз, потом группа.
    /// Автоматическая подстановка из профиля на сервере шаг не закрывает — выбор подтверждает сам студент.
    enum OnboardingStep: String { case institution, group }
    private static let onboardingKey = "timora.onboarding.step"
    private(set) var onboardingStep = OnboardingStep(rawValue: UserDefaults.standard.string(forKey: AppStore.onboardingKey) ?? "")

    func beginOnboarding() { setOnboardingStep(.institution) }
    func backToInstitutionStep() { setOnboardingStep(.institution) }
    /// Студент выбрал вуз на шаге настройки — дальше группа.
    func completeInstitutionStep(_ institution: AcademicInstitution) {
        chooseInstitution(institution)
        if onboardingStep == .institution { setOnboardingStep(.group) }
    }
    /// Студент выбрал группу на шаге настройки — настройка закончена.
    func completeGroupStep() {
        if onboardingStep != nil { setOnboardingStep(nil) }
    }

    /// Вход в уже знакомый аккаунт (просьба владельца 29.09): если вуз и группа есть на сервере — входили раньше
    /// здесь, в мини-аппе или на другом телефоне, — настройку не показываем, всё берём из аккаунта.
    /// Профили до выбора вуза знали только группу СибГУТИ. Возвращает false, если настраивать всё же нужно.
    func adoptAccount(group rawGroup: String, institutionID: String?) async -> Bool {
        let groupName = rawGroup.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !groupName.isEmpty else { return false }
        let id = institutionID?.isEmpty == false ? institutionID! : AcademicInstitution.sibsutisID
        guard let institution = availableInstitutions.first(where: { $0.id == id }),
              institution.isEnabled, institution.supportsSchedule else { return false }
        if selectedInstitution?.id != institution.id || needsInstitutionSetup {
            chooseInstitution(institution)
        }
        setOnboardingStep(nil)
        if group != groupName {
            await timoraSelectGroup(StudyGroup(name: groupName))
        }
        toast = "С возвращением! Группа \(groupName)"
        return true
    }
    private func setOnboardingStep(_ step: OnboardingStep?) {
        onboardingStep = step
        if let step { UserDefaults.standard.set(step.rawValue, forKey: AppStore.onboardingKey) }
        else { UserDefaults.standard.removeObject(forKey: AppStore.onboardingKey) }
    }

    func chooseInstitution(_ institution: AcademicInstitution) {
        guard institution.isEnabled else {
            toast = "Это учебное заведение скоро появится"
            return
        }
        // Первый выбор вуза сохраняет прежнюю группу.
        // становилось пустым.
        // Вуз, к которому относится текущая группа. Группа, выбранная до появления экрана
        // выбора вуза, — группа СибГУТИ: иначе её расписание запрашивалось бы у другого вуза.
        let previousID = selectedInstitution?.id
            ?? UserDefaults.standard.string(forKey: "student.group.institution")
            ?? (group.isEmpty ? nil : AcademicInstitution.sibsutisID)
        let changed = previousID != nil && previousID != institution.id
        selectedInstitution = institution
        needsInstitutionSetup = false
        UserDefaults.standard.set(institution.id, forKey: "student.institution")
        favoriteLessons = changed ? [] : FavoriteLesson.load(institution: institution.id, group: group)
        if changed {
            cancelScheduleRequests()
            grades = []
            certificates = []
            certificatesError = nil
            certificateTypes = []
            groupsRequestID = UUID()
            isGroupsLoading = false
            // У разных вузов разные группы — сбрасываем выбор группы и загруженные данные.
            group = ""
            selectedStudyGroup = nil
            loadedStudentDataGroup = ""
            lessons = []
            todayLessons = []
            teachers = []
            teachersCache = nil
            exams = []
            studyGroups = AppStore.loadCachedStudyGroups(institutionID: institution.id)
            groupsInstitutionID = institution.id
            lastGroupsFetchAt = nil
            homeState = .idle
            scheduleState = .idle
            studyState = .idle
            WidgetStore.clear()
            WidgetCenter.shared.reloadAllTimelines()
            UserDefaults.standard.removeObject(forKey: "student.group")
            UserDefaults.standard.removeObject(forKey: "selectedStudyGroup")
            UserDefaults.standard.removeObject(forKey: "student.group.institution")
            needsStudentGroupSetup = institution.supportsSchedule
        } else if !group.isEmpty {
            // Группа уже выбрана — сразу перечитываем её расписание для этого вуза.
            Task { await timoraLoadHome(force: true) }
        }
    }

    /// Текущий выбранный вуз (по умолчанию — СибГУТИ). Если сервер уже прислал
    /// список, берём запись оттуда: в ней актуальные features.
    var currentInstitution: AcademicInstitution {
        let fallback = selectedInstitution
            ?? AcademicInstitution.institution(id: AcademicInstitution.sibsutisID)
            ?? AcademicInstitution.all[0]
        return institutions.first { $0.id == fallback.id } ?? fallback
    }

    /// Что показывать на экране выбора: ответ сервера, иначе вшитый список.
    var availableInstitutions: [AcademicInstitution] {
        institutions.isEmpty ? AcademicInstitution.all : institutions
    }

    /// Обновляет список вузов. Ошибку глушим: экран выбора работает и на кэше.
    func fetchInstitutions() async {
        guard let items = try? await api.institutions(), !items.isEmpty else { return }
        institutions = items
        if let data = try? JSONEncoder().encode(items) {
            UserDefaults.standard.set(data, forKey: "student.institutions.cache")
        }
        // Выбранный вуз мог потерять или получить возможности — обновляем копию.
        if let selectedInstitution, let fresh = items.first(where: { $0.id == selectedInstitution.id }) {
            self.selectedInstitution = fresh
        }
    }

    private static func loadCachedInstitutions() -> [AcademicInstitution] {
        guard let data = UserDefaults.standard.data(forKey: "student.institutions.cache"),
              let items = try? JSONDecoder().decode([AcademicInstitution].self, from: data) else {
            return []
        }
        return items
    }
    /// Доступны ли оценки/справки (ЭИОС) для выбранного вуза. У колледжей — пока «Скоро».
    var eiosAvailable: Bool { currentInstitution.supportsEios }
    /// Подключено ли расписание выбранного вуза. У колледжей включается по мере готовности парсеров.
    var scheduleAvailable: Bool { currentInstitution.supportsSchedule }
    /// Доступно ли расписание преподавателей (у колледжей преподавателей в источнике нет).
    var teachersAvailable: Bool { currentInstitution.supportsTeachers }

    func resetRoleSelection() {
        selectedRole = nil
        selectedInstitution = nil
        needsInstitutionSetup = true
        UserDefaults.standard.removeObject(forKey: "user.role")
        UserDefaults.standard.removeObject(forKey: "student.institution")
    }

    func saveGroup(_ value: String) {
        let normalized = value.trimmingCharacters(in: .whitespacesAndNewlines).uppercased()
        guard normalized.count >= 2 else {
            toast = "Введите номер группы"
            return
        }
        persistGroup(StudyGroup(name: normalized))
        upsertStudyGroup(StudyGroup(name: normalized))
        toast = "Группа сохранена"
        Task { await reloadForGroupChange() }
    }

    func setupInitialGroup(_ value: String) async {
        let normalized = value.trimmingCharacters(in: .whitespacesAndNewlines).uppercased()
        guard normalized.count >= 2 else {
            toast = "Введите номер группы"
            return
        }
        persistGroup(StudyGroup(name: normalized))
        upsertStudyGroup(StudyGroup(name: normalized))
        await loadStudentData()
    }

    func fetchGroups(force: Bool = false, retry: Bool = true) async {
        let institution = currentInstitution.id
        if groupsInstitutionID != institution {
            // В памяти список другого вуза: берём сохранённый список этого вуза и идём в сеть.
            studyGroups = AppStore.loadCachedStudyGroups(institutionID: institution)
            groupsInstitutionID = institution
            lastGroupsFetchAt = nil
            groupsErrorMessage = nil
        }
        if !force, let lastGroupsFetchAt, Date().timeIntervalSince(lastGroupsFetchAt) < 300, !studyGroups.isEmpty {
            return
        }
        if studyGroups.isEmpty {
            useFallbackGroups(message: "Показаны группы по умолчанию")
        } else if !force {
            groupsUsingCache = true
        }
        let requestID = UUID()
        groupsRequestID = requestID
        isGroupsLoading = true
        groupsErrorMessage = nil
        defer { if groupsRequestID == requestID { isGroupsLoading = false } }
        let api = api
        // Запрос не привязан к жизни экрана: SwiftUI отменяет `.task`, когда экран
        // пересоздаётся, и уже полученный список выбрасывался — студент видел
        // «Группа не найдена» при живом сервере.
        let request = Task { try await api.groups(institutionID: institution) }
        do {
            let fetched = try await request.value
            let normalized = AppStore.uniqueSortedGroups(fetched)
            if !normalized.isEmpty {
                AppStore.saveCachedStudyGroups(normalized, institutionID: institution)
            }
            guard currentInstitution.id == institution, groupsRequestID == requestID else { return }
            guard !normalized.isEmpty else {
                useFallbackGroups(message: "Показаны группы по умолчанию")
                return
            }
            studyGroups = normalized
            groupsInstitutionID = institution
            groupsUsingCache = false
            groupsErrorMessage = nil
            lastGroupsFetchAt = Date()
        } catch {
            guard currentInstitution.id == institution, groupsRequestID == requestID else { return }
            if studyGroups.isEmpty, retry {
                // Первый сбой часто случаен (сеть ещё просыпается) — одна тихая повторная попытка.
                try? await Task.sleep(nanoseconds: 1_500_000_000)
                guard currentInstitution.id == institution, groupsRequestID == requestID else { return }
                await fetchGroups(force: true, retry: false)
                return
            }
            lastGroupsFetchAt = Date()
            useFallbackGroups(message: studyGroups.isEmpty ? "Не удалось загрузить группы. Проверьте интернет и обновите." : "Показаны сохранённые группы")
        }
    }

    func selectGroup(_ studyGroup: StudyGroup) async {
        let normalized = StudyGroup(
            id: studyGroup.id,
            name: studyGroup.name,
            institute: studyGroup.institute,
            course: studyGroup.course,
            speciality: studyGroup.speciality
        )
        persistGroup(normalized)
        upsertStudyGroup(normalized)
        toast = "Группа \(normalized.name) выбрана"
        await reloadForGroupChange()
    }

    func isFavoriteGroup(_ studyGroup: StudyGroup) -> Bool {
        favoriteStudyGroups.contains { $0.name == studyGroup.name }
    }

    func toggleFavoriteGroup(_ studyGroup: StudyGroup) {
        let normalized = StudyGroup(
            id: studyGroup.id,
            name: studyGroup.name,
            institute: studyGroup.institute,
            course: studyGroup.course,
            speciality: studyGroup.speciality
        )
        if let index = favoriteStudyGroups.firstIndex(where: { $0.name == normalized.name }) {
            favoriteStudyGroups.remove(at: index)
            toast = "\(normalized.name) убрана из избранного"
        } else {
            favoriteStudyGroups.removeAll { $0.name == normalized.name }
            favoriteStudyGroups.insert(normalized, at: 0)
            toast = "\(normalized.name) добавлена в избранное"
        }
        saveFavoriteStudyGroups()
    }

    func filteredStudyGroups(query: String) -> [StudyGroup] {
        let normalizedQuery = AppStore.normalizedGroupSearch(query)
        guard !normalizedQuery.isEmpty else { return studyGroups }
        return studyGroups.filter { group in
            let searchable = [
                group.name,
                group.institute ?? "",
                group.speciality ?? ""
            ].joined(separator: " ")
            return AppStore.normalizedGroupSearch(searchable).contains(normalizedQuery)
        }
    }

    func loadStudentData() async {
        guard !group.isEmpty else {
            needsStudentGroupSetup = true
            return
        }
        if loadedStudentDataGroup == group && (!lessons.isEmpty || !teachers.isEmpty || !exams.isEmpty) {
            Task { await prefetchScheduleRange() }
            return
        }
        selectedDate = Date.timoraNow
        visibleWeekStartDate = AppStore.weekStart(for: selectedDate)
        isLoading = true
        do {
            // Критичные данные — расписание/преподаватели/экзамены. Грузим параллельно;
            // именно они определяют, удалась ли загрузка.
            async let nextLessons = cachedLessons(for: selectedDate)
            async let nextTeachers = cachedTeachers()
            async let nextExams = cachedExams(group: group)
            lessons = try await nextLessons
            teachers = try await nextTeachers
            exams = try await nextExams
            loadedStudentDataGroup = group
            refreshExpiredVisibleDataIfNeeded()
        } catch {
            toast = "Не удалось подгрузить данные"
        }
        isLoading = false
        Task { await prefetchScheduleRange() }
        // ЭИОС/оценки/справки — необязательны и медленнее (через прокси). Грузим фоном,
        // чтобы расписание показалось сразу, а их сбой/таймаут не ронял основной экран
        // и не сбрасывал отметку загрузки (иначе данные перезагружались бы каждый раз).
        Task { await loadEiosExtras() }
        // Расписание могло измениться — напоминания должны идти по новому.
        Task { await rescheduleReminders() }
    }

    private func loadEiosExtras() async {
        // Историю справок здесь не грузим: это ещё один вход в ЭИОС на каждом запуске,
        // а нужна она только на экране справок — там и подгружается.
        let institution = currentInstitution.id
        let requested = credentials
        async let nextGrades = isEIOSConnected ? cachedGrades(credentials: requested) : []
        async let nextCertificateTypes = api.certificateTypes()
        let (freshGrades, freshTypes) = await ((try? nextGrades), (try? nextCertificateTypes))
        guard currentInstitution.id == institution, credentials == requested else { return }
        if let freshGrades { grades = freshGrades }
        if let freshTypes { certificateTypes = freshTypes }
        await refreshPrivateGrades()
    }

    func reloadForGroupChange() async {
        guard !group.isEmpty else { return }
        let generation = scheduleGeneration
        visibleWeekStartDate = AppStore.weekStart(for: selectedDate)
        loadedStudentDataGroup = ""
        lessons = []
        exams = []
        scheduleState = .idle
        // Choosing a group must not wait for exam/grade providers or the offline preload.
        await timoraLoadSelectedDay()
        guard scheduleGeneration == generation else { return }
        loadedStudentDataGroup = group
        Task { [weak self] in
            guard let self, self.scheduleGeneration == generation else { return }
            await self.timoraLoadStudy()
        }
    }

    func selectDate(_ date: Date) async {
        selectedDate = date
        visibleWeekStartDate = AppStore.weekStart(for: date)
        let key = scheduleCacheKey(for: date, group: group)
        if let cached = lessonCacheRecord(for: key) {
            lessons = cached.value
            scheduleLoadingMessage = cacheMessage(prefix: "Расписание из кэша", record: cached, refreshing: true)
            Task { await refreshLessons() }
        } else {
            lessons = []
            await refreshLessons()
        }
        Task { await prefetchScheduleRange(startingAt: visibleWeekStartDate) }
    }

    func shiftVisibleWeek(by weeks: Int) async {
        guard let nextStart = Calendar.current.date(byAdding: .day, value: weeks * 7, to: visibleWeekStartDate) else {
            return
        }
        visibleWeekStartDate = nextStart
        await selectDate(nextStart)
        Task { await prefetchScheduleRange(startingAt: nextStart) }
    }

    func refreshLessons() async {
        await timoraLoadSelectedDay(force: true)
    }

    func prefetchScheduleRange(startingAt startDate: Date? = nil) async {
        await prefetchScheduleRange(startingAt: startDate ?? selectedDate, range: schedulePreloadRange)
    }

    private func prefetchScheduleRange(startingAt start: Date, range: SchedulePreloadRange) async {
        guard hasScheduleSource, !Task.isCancelled else { return }
        let currentGroup = group
        let institution = currentInstitution.id
        let generation = scheduleGeneration
        let week = AppStore.weekStart(for: start)
        let source = teacherSchedule
        let key = "\(institution)|\(currentGroup)|\(DateFormatter.cacheDate.string(from: week))|\(range.rawValue)"
            + source.cacheSuffix
        if prefetchKey == key, let prefetchTask {
            await prefetchTask.value
            return
        }
        cancelSchedulePrefetch()
        let id = UUID()
        prefetchID = id
        prefetchKey = key
        // Видимая неделя — раньше дальних дат. Неделю каждой даты считаем один раз, а не
        // дважды в каждом сравнении сортировки: календарные вычисления небесплатны.
        let dates = preloadDates(startingAt: start, range: range)
            .map { (date: $0, visible: AppStore.weekStart(for: $0) == week, distance: abs($0.timeIntervalSince(start))) }
            .sorted { left, right in
                if left.visible != right.visible { return left.visible }
                return left.distance < right.distance
            }
            .map(\.date)
        let api = api
        let task = Task(priority: .background) { [weak self] in
            guard let self else { return }
            // Один запрос на весь диапазон вместо запроса на каждый день: раньше открытие
            // группы порождало ~125 запросов подряд. Если сервер не умеет — идём по дням.
            // Дни, которых ещё нет в памяти, читаем с диска разом и не на главном потоке:
            // раньше это были десятки синхронных чтений файлов при каждом открытии.
            let keys = dates.map { self.scheduleCacheKey(for: $0, group: currentGroup, institutionID: institution) }
            let unread = keys.filter { self.lessonCache[$0] == nil }
            if !unread.isEmpty {
                let namespace = ProtectedFileCache.Namespace.lessons.rawValue
                let loaded = await Task.detached(priority: .utility) {
                    unread.compactMap { key in
                        ProtectedFileCache.read([Lesson].self, namespace: namespace, key: key).map { (key, $0) }
                    }
                }.value
                guard !Task.isCancelled, self.scheduleGeneration == generation else { return }
                for (key, record) in loaded where self.lessonCache[key] == nil { self.lessonCache[key] = record }
            }
            let missing = dates.filter { date in
                let key = self.scheduleCacheKey(for: date, group: currentGroup, institutionID: institution)
                return self.lessonCacheRecord(for: key).map { self.isScheduleStale($0, for: date) } ?? true
            }
            var remaining = missing.filter { AppStore.weekStart(for: $0) == week }
            let requestedAt = Date()
            if missing.count > 1,
               let loaded = try? await self.sourceLessonsRange(for: missing, group: currentGroup,
                                                                institutionID: institution, source: source, api: api),
               !Task.isCancelled, self.scheduleGeneration == generation,
               self.group == currentGroup, self.currentInstitution.id == institution {
                for date in missing {
                    guard let dayLessons = loaded[date] else { continue }
                    let key = self.scheduleCacheKey(for: date, group: currentGroup, institutionID: institution)
                    guard self.lessonRequests[key] == nil,
                          self.lessonCache[key].map({ $0.savedAt <= requestedAt }) ?? true else { continue }
                    self.storeLessons(dayLessons, date: date, key: key)
                }
                self.trimLessonCache()
                // Дней, которых нет в ответе, сервер не знает (неделя ещё не опубликована и т. п.):
                // по одному догружаем только видимую неделю, как мини-апп. Раньше так шёл весь
                // период предзагрузки, и каждый запрос кончался 503 — 23.09 это 304 запроса за 3 минуты.
                remaining.removeAll { loaded[$0] != nil }
            }
            for batch in remaining.chunked(into: 2) {
                guard !Task.isCancelled, self.scheduleGeneration == generation else { return }
                await withTaskGroup(of: Void.self) { tasks in
                    for date in batch {
                        tasks.addTask { [weak self] in
                            _ = try? await self?.cachedLessons(for: date, group: currentGroup,
                                institutionID: institution, background: true)
                        }
                    }
                }
            }
        }
        prefetchTask = task
        await task.value
        if prefetchID == id {
            prefetchTask = nil
            prefetchKey = nil
            prefetchID = nil
        }
        // Неделя загружена — у виджета появились и следующие дни.
        if scheduleGeneration == generation, group == currentGroup { timoraPublishWidget() }
    }

    func prefetchNearestWeek() async {
        await prefetchScheduleRange(startingAt: selectedDate, range: .week)
    }

    private func cancelSchedulePrefetch() {
        prefetchTask?.cancel()
        prefetchTask = nil
        prefetchKey = nil
        prefetchID = nil
        for (key, request) in lessonRequests where request.isBackground {
            request.task.cancel()
            lessonRequests.removeValue(forKey: key)
        }
    }

    private func cancelScheduleRequests() {
        cancelSchedulePrefetch()
        for request in lessonRequests.values { request.task.cancel() }
        lessonRequests.removeAll()
        scheduleGeneration = UUID()
        visibleScheduleRequestID = nil
        visibleScheduleRequestKey = nil
        isScheduleRefreshing = false
    }

    func setSchedulePreloadRange(_ range: SchedulePreloadRange) async {
        schedulePreloadRange = range
        UserDefaults.standard.set(range.rawValue, forKey: "schedule.preloadRange")
        toast = "Предзагрузка: \(range.title.lowercased())"
        await prefetchScheduleRange(startingAt: selectedDate)
    }

    func setAppThemeMode(_ mode: AppThemeMode) {
        appThemeMode = mode
        UserDefaults.standard.set(mode.rawValue, forKey: "appearance.themeMode")
        toast = "Тема: \(mode.title.lowercased())"
    }

    // MARK: - Возможности (тумблеры фич, отключаемые в настройках)
    static func loadFeatureFlag(_ key: String, default def: Bool) -> Bool {
        UserDefaults.standard.object(forKey: key) == nil ? def : UserDefaults.standard.bool(forKey: key)
    }
    func setOfflineCacheEnabled(_ on: Bool) { offlineCacheEnabled = on; UserDefaults.standard.set(on, forKey: "feature.offlineCache") }
    func setHighlightChangesEnabled(_ on: Bool) { highlightChangesEnabled = on; UserDefaults.standard.set(on, forKey: "feature.highlightChanges") }
    func setCalendarSyncEnabled(_ on: Bool) { calendarSyncEnabled = on; UserDefaults.standard.set(on, forKey: "feature.calendarSync") }
    func setPushEnabled(_ on: Bool) { pushEnabled = on; UserDefaults.standard.set(on, forKey: "feature.push") }
    func setWidgetEnabled(_ on: Bool) { widgetEnabled = on; UserDefaults.standard.set(on, forKey: "feature.widget") }
    func setWindowsEnabled(_ on: Bool) { windowsEnabled = on; UserDefaults.standard.set(on, forKey: "feature.windows") }
    func setRoomButtonEnabled(_ on: Bool) { roomButtonEnabled = on; UserDefaults.standard.set(on, forKey: "feature.roomButton") }
    func setSwipeDaysEnabled(_ on: Bool) { swipeDaysEnabled = on; UserDefaults.standard.set(on, forKey: "feature.swipeDays") }
    func setTeacherModeEnabled(_ on: Bool) { teacherModeEnabled = on; UserDefaults.standard.set(on, forKey: "timora.teacherMode") }
    func setGradeNotifyEnabled(_ on: Bool) { gradeNotifyEnabled = on; UserDefaults.standard.set(on, forKey: "timora.gradeNotify") }
    func setGradePushEnabled(_ on: Bool) { gradePushEnabled = on; UserDefaults.standard.set(on, forKey: "timora.gradePush") }

    /// Значения оценочных настроек из аккаунта применяются по правилам ProfileSync.apply: новее местных —
    /// берём, старее — оставляем местное и отправляем его обратно; нет в аккаунте, а здесь выбрано своё —
    /// отправляем. Отдельный метод (а не общий цикл ProfileSync.localKeys), потому что у настроек оценки
    /// свои ключи UserDefaults и выключатель пуша не должен гасить сообщение бота.
    func applySyncedGradeSettings(_ remote: [String: SyncedSetting]?) {
        applySyncedGradeSetting("gradeNotify", remote ?? [:], current: { gradeNotifyEnabled }) { setGradeNotifyEnabled($0) }
        applySyncedGradeSetting("gradePush", remote ?? [:], current: { gradePushEnabled }) { setGradePushEnabled($0) }
    }

    /// Один ключ по правилам «последнее изменение побеждает» (метки времени — как у ProfileSync).
    private func applySyncedGradeSetting(_ key: String, _ remote: [String: SyncedSetting],
                                         current: () -> Bool, apply: (Bool) -> Void) {
        let stampKey = "timora.sync.at.\(key)"
        let stamp = UserDefaults.standard.double(forKey: stampKey)
        guard let entry = remote[key] else {
            // В аккаунте настройки нет, а здесь своё выбрано — отправляем, как это делает мини-апп.
            if UserDefaults.standard.object(forKey: "timora.\(key)") != nil { ProfileSync.push(key, current()) }
            return
        }
        if entry.at > stamp {
            UserDefaults.standard.set(entry.at, forKey: stampKey)
            apply(entry.value)
        } else if entry.at < stamp, entry.value != current() {
            // Здесь поменяли позже, чем в аккаунте, — отправляем своё, иначе другие устройства
            // так и видели бы устаревшее значение.
            ProfileSync.push(key, current())
        }
    }
    func setWindowsOnHomeEnabled(_ on: Bool) { windowsOnHomeEnabled = on; UserDefaults.standard.set(on, forKey: "feature.windowsOnHome") }

    /// Вкладки нижней панели: Mind стоит перед профилем, если включена.
    var visibleTabs: [TimoraTab] { TimoraTab.allCases.filter { $0 != .mind || mindEnabled } }

    func setMindEnabled(_ on: Bool) {
        mindEnabled = on
        UserDefaults.standard.set(on, forKey: "feature.mind")
        // Без вкладки Mind подсказки в тестах тоже не показываем.
        if !on, mindTutorEnabled { setMindTutorEnabled(false) }
    }

    func setMindTutorEnabled(_ on: Bool) {
        mindTutorEnabled = on && mindEnabled
        UserDefaults.standard.set(mindTutorEnabled, forKey: "feature.mindTutor")
    }
    /// Изменилась ли пара (замена/новая) в текущем дне относительно прошлого снимка.
    func isLessonChanged(signature: String) -> Bool {
        guard highlightChangesEnabled else { return false }
        return changedSignaturesByDay[scheduleCacheKey(for: selectedDate, group: group)]?.contains(signature) ?? false
    }

    /// Кладёт расписание СЕГОДНЯ в App Group и просит виджет перерисоваться.
    func publishWidgetSchedule() {
        guard widgetEnabled, AppStore.isSameDay(selectedDate, .timoraNow) else { return }
        publishWidget(lessons)
    }

    /// То же расписание повторно не публикуем: каждая перезагрузка запускает расширение
    /// виджета, а WidgetKit за частые перезагрузки урезает ему бюджет обновлений.
    @ObservationIgnored private var lastWidgetSignature = ""
    /// Смена расписания перезагружает только виджеты расписания, не все подряд —
    /// релоадер заменяемый, чтобы тесты видели адреса перезагрузок.
    @ObservationIgnored var widgetReloader: WidgetReloading = SystemWidgetReloader()

    private func publishWidget(_ source: [Lesson], force: Bool = false) {
        let days = widgetDays(today: source)
        let items = days.first { $0.date == WidgetPlan.key(.timoraNow) }?.lessons ?? []
        let signature = ([group] + days.map { day in
            ([day.date] + day.lessons.map { [$0.start, $0.end, $0.name, $0.room, $0.type, $0.teacher ?? ""].joined(separator: "\u{1}") })
                .joined(separator: "\u{3}")
        }).joined(separator: "\u{2}")
        guard force || signature != lastWidgetSignature else { return }
        lastWidgetSignature = signature
        WidgetStore.save(WidgetSchedule(group: group, dayTitle: "Сегодня", lessons: items, updatedAt: Date(), days: days))
        widgetReloader.reloadTimelines(ofKind: "TimoraScheduleWidget")
        widgetReloader.reloadTimelines(ofKind: "TimoraNextLessonWidget")
    }

    /// Сегодня и неделя вперёд — из уже загруженного расписания. Виджет сам решает, какой день показать
    /// (днём сегодня, вечером завтра), и не покажет устаревший день, если приложение давно не открывали.
    /// Дня, которого нет в памяти, в снимке нет: виджет честно попросит открыть приложение.
    private func widgetDays(today source: [Lesson]) -> [WidgetDay] {
        let calendar = Calendar.current
        let now = Date.timoraNow
        func items(_ lessons: [Lesson]) -> [WidgetLesson] {
            lessons.map {
                WidgetLesson(start: $0.start, end: $0.end, name: $0.name, room: $0.room, type: $0.type,
                             teacher: $0.teachers.joined(separator: ", "))
            }
        }
        var days: [WidgetDay] = []
        for offset in 0...7 {
            guard let date = calendar.date(byAdding: .day, value: offset, to: now) else { continue }
            let key = WidgetPlan.key(date, calendar: calendar)
            // Только из памяти: чтение файлов на главном потоке подтормаживало бы интерфейс,
            // а неделю вперёд предзагрузка и так поднимает с диска в фоне.
            if let cached = lessonCache[scheduleCacheKey(for: date, group: group)]?.value {
                days.append(WidgetDay(date: key, lessons: items(cached)))
            } else if offset == 0, !source.isEmpty {
                days.append(WidgetDay(date: key, lessons: items(source)))
            }
        }
        return days
    }

    /// Снимок справок для виджета: название и этап каждой заявки (не больше десяти, новые сверху).
    func publishCertificatesWidget() {
        let items = certificates.prefix(10).map {
            WidgetCertificate(id: $0.id, title: $0.text, stage: $0.stage.rawValue, created: $0.created)
        }
        let snapshot = WidgetCertificates(items: Array(items), connected: isEIOSConnected, updatedAt: Date())
        let previous = WidgetStore.loadCertificates()
        guard snapshot.items != previous?.items || snapshot.connected != previous?.connected else { return }
        WidgetStore.saveCertificates(snapshot)
        widgetReloader.reloadTimelines(ofKind: WidgetStore.certificatesKind)
    }

    func setTabBarStyleMode(_ mode: TabBarStyleMode) {
        tabBarStyleMode = mode
        UserDefaults.standard.set(mode.rawValue, forKey: "appearance.tabBarStyle")
        toast = "Нижнее меню: \(mode.title)"
    }

    /// Нижний отступ контента под тап-бар. На iOS 26 используется системный `TabView`,
    /// который сам резервирует место под баром — добавляем лишь небольшой зазор.
    /// На iOS < 26 (кастомная панель) резервируем высоту выбранного стиля.
    var contentBottomInset: CGFloat {
        if #available(iOS 26.0, *) {
            return 12
        }
        return tabBarStyleMode.reservedHeight
    }

    func teacherWeek(for query: String, force: Bool = false) async -> [ScheduleDay] {
        do {
            return try await teacherWeek(for: query, weekOf: visibleWeekStartDate, force: force)
        } catch {
            teachersLoadingMessage = TimoraErrorText.describe(error)
            return []
        }
    }

    /// Дата передаётся явно: просмотр преподавателя не переключает расписание студента.
    func teacherWeek(for query: String, weekOf date: Date, force: Bool = false) async throws -> [ScheduleDay] {
        let trimmed = query.trimmingCharacters(in: .whitespacesAndNewlines)
        guard trimmed.count >= 2 else { throw URLError(.badURL) }
        let institution = currentInstitution.id
        let monday = AppStore.weekStart(for: date)
        let key = "\(institution)|\(trimmed.lowercased())|\(DateFormatter.cacheDate.string(from: monday))"
        if !force, let cached = teacherWeekRecord(for: key), !cached.isExpired {
            return cached.value
        }
        let days = try await api.teacherWeek(for: trimmed, weekOf: monday)
        try Task.checkCancellation()
        guard currentInstitution.id == institution else { throw CancellationError() }
        storeTeacherWeek(days, key: key)
        trimTeacherWeekCache()
        return days
    }

    func isFavorite(_ teacher: Teacher) -> Bool {
        favoriteTeacherNames.contains(teacher.name)
    }

    func toggleFavorite(_ teacher: Teacher) {
        if let index = favoriteTeacherNames.firstIndex(of: teacher.name) {
            favoriteTeacherNames.remove(at: index)
        } else {
            favoriteTeacherNames.insert(teacher.name, at: 0)
        }
        UserDefaults.standard.set(favoriteTeacherNames, forKey: "teachers.favorites")
    }

    func orderedTeachers(matching query: String) -> [Teacher] {
        let normalized = query.trimmingCharacters(in: .whitespacesAndNewlines)
        let source = normalized.isEmpty ? teachers : teachers.filter {
            $0.name.localizedCaseInsensitiveContains(normalized) ||
            $0.subjects.joined(separator: " ").localizedCaseInsensitiveContains(normalized) ||
            $0.email.localizedCaseInsensitiveContains(normalized)
        }
        return source.sorted { first, second in
            let firstIndex = favoriteTeacherNames.firstIndex(of: first.name)
            let secondIndex = favoriteTeacherNames.firstIndex(of: second.name)
            switch (firstIndex, secondIndex) {
            case let (.some(left), .some(right)):
                return left < right
            case (.some, .none):
                return true
            case (.none, .some):
                return false
            case (.none, .none):
                return first.name.localizedCaseInsensitiveCompare(second.name) == .orderedAscending
            }
        }
    }

    @discardableResult
    func saveCredentials(login: String, password: String) async -> Bool {
        let institution = currentInstitution.id
        let nextCredentials = SibsutisCredentials(
            login: login.trimmingCharacters(in: .whitespacesAndNewlines),
            password: password
        )
        guard nextCredentials.isComplete else {
            toast = "Заполните логин и пароль"
            return false
        }
        do {
            guard try await api.validateCredentials(nextCredentials) else {
                toast = "Вуз не принял логин или пароль ЭИОС"
                return false
            }
        } catch is CancellationError {
            return false
        } catch let status as BackendStatusError {
            // EIOS-BE: сервер отвечает машинным кодом рядом с detail. Различаем причины по коду:
            // «ЭИОС не отвечает» (eios_unavailable) — не отказ входа, сохранённое подключение не
            // трогаем, студент просто попробует позже; «слишком много попыток» — объяснение сервера.
            switch status.code {
            case "eios_auth":
                toast = status.detail.isEmpty ? "Неверный логин или пароль ЭИОС" : status.detail
            case "eios_throttled":
                toast = status.detail.isEmpty ? "Слишком много попыток входа. Попробуйте позже" : status.detail
            case "eios_unavailable":
                toast = "ЭИОС сейчас не отвечает. Попробуйте позже"
            default:
                switch status.statusCode {
                case 401:
                    toast = "Вуз не принял логин или пароль ЭИОС"
                case 429:
                    toast = "Слишком много попыток входа. Попробуйте позже"
                default:
                    toast = "Сервер временно недоступен. Попробуйте войти ещё раз"
                }
            }
            return false
        } catch {
            toast = "Не удалось проверить аккаунт ЭИОС. Проверьте соединение и повторите вход"
            return false
        }
        guard currentInstitution.id == institution else { return false }
        do {
            try SecureCredentialStore.save(nextCredentials)
        } catch {
            toast = "Не удалось сохранить аккаунт в Keychain"
            return false
        }
        if credentials != nextCredentials {
            grades = []
            gradesCache.removeAll()
            courseTasks = []
            courseTasksLoadedAt = nil
            EiosStore.shared.forget()
        }
        credentials = nextCredentials
        UserDefaults.standard.set(institution, forKey: "eios.credentials.institution")
        credentialsVerified = true
        // Демо-аккаунт для проверки App Store включается только своей парой логин + пароль;
        // подключение настоящего ЭИОС его выключает.
        ReviewDemo.setActive(ReviewDemo.matches(nextCredentials))
        eiosPasswordOnServer = ProfileSyncSettings.storePasswordOnServer && !ReviewDemo.isActive
        toast = ReviewDemo.isActive ? "Демо-аккаунт: данные вымышленные" : "Аккаунт ЭИОС проверен"
        // Если студент разрешил хранить пароль на сервере, отправляем его сразу
        // при подключении. Раньше это делал только тумблер в настройках: включённый
        // заранее, он ничего не отправлял, и синхронизация молча не работала.
        if ProfileSyncSettings.storePasswordOnServer, !ReviewDemo.isActive {
            onCredentialsSynced?(nextCredentials)
        }
        // Оценки загружаются после входа: медленный ЭИОС не удерживает экран авторизации.
        Task { await refreshGrades() }
        startCourseTasksRefresh()
        return true
    }

    /// Текст сбоя ЭИОС для экрана оценок и дедлайнов: по машинному коду ответа (EIOS-BE),
    /// не по догадке о статусе. nil — кода ЭИОС нет, покажем общий текст (TimoraErrorText).
    private static func eiosFailureMessage(_ error: Error) -> String? {
        guard let status = error as? BackendStatusError else { return nil }
        // Готовый текст сервера доводим до конца предложения: дальше дописывается
        // «Показаны сохранённые оценки.» и фраза не должна склеиваться.
        func sentence(_ text: String) -> String {
            guard let last = text.last else { return text }
            return last == "." || last == "!" || last == "?" ? text : text + "."
        }
        switch status.code {
        case "eios_auth":
            // Неверный пароль — не сбой сервера и не «сеанс истёк».
            return sentence(status.detail.isEmpty ? "Неверный логин или пароль ЭИОС" : status.detail)
        case "eios_throttled":
            // Слишком много неверных входов — ждём, не просим менять пароль.
            return sentence(status.detail.isEmpty ? "Слишком много попыток входа в ЭИОС. Попробуйте позже" : status.detail)
        case "eios_unavailable":
            // ЭИОС не отвечает — подключение живо, показываем сохранённые оценки и ждём.
            return "ЭИОС сейчас не отвечает. Попробуйте позже."
        default:
            return nil
        }
    }

    func refreshGrades() async {
        let requestedCredentials = credentials
        // Пароль может лежать не в приложении, а на сервере — тогда он уйдёт пустым,
        // и сервер подставит сохранённый (см. /api/grades).
        guard isEIOSConnected else {
            await refreshPrivateGrades()
            return
        }
        isGradesFetching = true
        defer { isGradesFetching = false }
        do {
            gradesLoadingMessage = "Обновляем оценки..."
            let fresh = try await cachedGrades(credentials: requestedCredentials, force: true)
            guard isEIOSConnected, credentials == requestedCredentials else { return }
            grades = fresh
            await refreshPrivateGrades()
            gradesLoadingMessage = fresh.contains { $0.status == "cached" }
                ? "Показаны сохранённые оценки" : updatedMessage(prefix: "Оценки")
        } catch {
            guard isEIOSConnected, credentials == requestedCredentials else { return }
            // Сбой ЭИОС объясняем по машинному коду; сохранённые оценки остаются на экране.
            gradesLoadingMessage = Self.eiosFailureMessage(error) ?? TimoraErrorText.describe(error)
            if !grades.isEmpty { gradesLoadingMessage += " Показаны сохранённые оценки." }
        }
    }

    func refreshPrivateGrades(force: Bool = true) async {
        guard !privateGradeSheets.isEmpty else {
            if !privateGrades.isEmpty {
                privateGrades = []
                savePrivateGrades()
            }
            return
        }
        let now = Date()
        for sheet in privateGradeSheets {
            guard !Task.isCancelled else { return }
            if !force, sheet.status == .loaded, let synced = sheet.lastSyncAt,
               now.timeIntervalSince(synced) < gradesCacheTTL {
                continue
            }
            await refreshPrivateGradeSheet(id: sheet.id)
        }
    }

    @discardableResult
    func addPrivateGradeSheet(fullName: String, url: String) async -> Bool {
        let name = fullName.trimmingCharacters(in: .whitespacesAndNewlines)
        let link = url.trimmingCharacters(in: .whitespacesAndNewlines)
        guard normalizedPrivateName(name).split(separator: " ").count >= 2 else {
            toast = "Введите ФИО полностью"
            return false
        }
        guard let parsed = parseGoogleSheetURL(link) else {
            toast = link.isEmpty ? "Вставьте ссылку на Google-таблицу" : "Введите корректную ссылку на Google-таблицу"
            return false
        }
        let normalizedName = normalizedPrivateName(name)
        let isDuplicate = privateGradeSheets.contains { sheet in
            sheet.spreadsheetId == parsed.spreadsheetId &&
            (sheet.gid ?? "") == (parsed.gid ?? "") &&
            normalizedPrivateName(sheet.fullName) == normalizedName
        }
        guard !isDuplicate else {
            toast = "Эта таблица уже добавлена"
            return false
        }
        privateGradeSheets.insert(
            PrivateGradeSheet(
                fullName: name,
                url: link,
                spreadsheetId: parsed.spreadsheetId,
                gid: parsed.gid,
                title: "Частная таблица успеваемости",
                status: .idle
            ),
            at: 0
        )
        savePrivateGradeSheets()
        toast = "Частная таблица добавлена"
        if let id = privateGradeSheets.first?.id {
            Task { await refreshPrivateGradeSheet(id: id) }
        }
        return true
    }

    func removePrivateGradeSheet(_ sheet: PrivateGradeSheet) async {
        privateGradeRequests[sheet.id]?.cancel()
        privateGradeSheets.removeAll { $0.id == sheet.id }
        savePrivateGradeSheets()
        privateGrades.removeAll { $0.status == sheet.id.uuidString }
        savePrivateGrades()
        toast = "Частная таблица удалена"
    }

    func refreshPrivateGradeSheet(id: UUID) async {
        if let request = privateGradeRequests[id] {
            await request.value
            return
        }
        let request = Task { await loadPrivateGradeSheet(id: id) }
        privateGradeRequests[id] = request
        await request.value
        privateGradeRequests[id] = nil
    }

    private func loadPrivateGradeSheet(id: UUID) async {
        guard !Task.isCancelled, let index = privateGradeSheets.firstIndex(where: { $0.id == id }) else { return }
        var sheet = privateGradeSheets[index]
        if sheet.spreadsheetId.isEmpty, let parsed = parseGoogleSheetURL(sheet.url) {
            sheet.spreadsheetId = parsed.spreadsheetId
            sheet.gid = parsed.gid
        }
        guard !sheet.spreadsheetId.isEmpty else {
            updatePrivateGradeSheet(
                id: id,
                status: .failed,
                errorMessage: "Введите корректную ссылку на Google-таблицу"
            )
            return
        }
        updatePrivateGradeSheet(id: id, status: .loading, errorMessage: "")
        do {
            let rows = try await loadPrivateGradeRows(sheet: sheet)
            guard !Task.isCancelled, privateGradeSheets.contains(where: { $0.id == id }) else { return }
            var next = sheet
            next.status = .loaded
            next.updatedAt = Date()
            next.lastSyncAt = Date()
            next.errorMessage = ""
            next.title = rows.title
            next.headerRow = rows.matched.headerRow
            next.studentRow = rows.matched.studentRow
            next.headerRowIndex = rows.matched.headerRowIndex
            next.matchedRowIndex = rows.matched.studentRowIndex
            replacePrivateGradeSheet(next)
            privateGrades.removeAll { $0.status == id.uuidString }
            privateGrades.append(contentsOf: grades(from: next))
            savePrivateGrades()
        } catch let error as PrivateGradeLoadError {
            guard !Task.isCancelled else { return }
            updatePrivateGradeSheet(
                id: id,
                status: .failed,
                errorMessage: error.localizedDescription
            )
        } catch {
            guard !Task.isCancelled else { return }
            updatePrivateGradeSheet(
                id: id,
                status: .failed,
                errorMessage: "Проверьте ссылку или доступ к Google-таблице"
            )
        }
    }

    /// Заказ справки. Возвращает новую заявку (её уже видно в истории ЭИОС) или nil при ошибке.
    func createCertificate(type: String, amount: Int) async -> CertificateRequest? {
        guard isEIOSConnected else {
            toast = "Сначала подключите ЭИОС"
            return nil
        }
        let institution = currentInstitution.id
        let requested = credentials
        do {
            // Историю берём из ответа ЭИОС: раньше строка «Отправлено» дорисовывалась
            // локально и держалась на экране, даже если заявки на самом деле не было.
            let previous = try await api.certificates(credentials: requested, force: true)
            let before = Set(previous.map(\.id)).union(certificates.map(\.id))
            guard !Task.isCancelled, currentInstitution.id == institution, credentials == requested else { return nil }

            var fresh = try await api.createCertificate(type: type, amount: amount, credentials: requested)
            guard currentInstitution.id == institution, credentials == requested else { return nil }
            if Self.newCertificate(in: fresh, previousIDs: before, type: type, amount: amount) == nil,
               let reloaded = try? await api.certificates(credentials: requested, force: true), !reloaded.isEmpty {
                fresh = reloaded
            }
            guard currentInstitution.id == institution, credentials == requested else { return nil }
            if !fresh.isEmpty { certificatesRevision += 1; certificates = fresh }
            let created = Self.newCertificate(in: fresh, previousIDs: before, type: type, amount: amount)
            certificatesError = created == nil ? "Пока не удалось подтвердить заказ. Обновите историю справок." : nil
            if let certificatesError { toast = certificatesError }
            return created
        } catch {
            guard currentInstitution.id == institution, credentials == requested else { return nil }
            // Показываем причину от ЭИОС, а не общее «не удалось»: чаще всего это
            // «нет активной зачётки» или «ЭИОС не принял заказ».
            toast = TimoraErrorText.describe(error)
            return nil
        }
    }

    static func newCertificate(in requests: [CertificateRequest], previousIDs: Set<String>, type: String, amount: Int? = nil) -> CertificateRequest? {
        let requestedType = type.trimmingCharacters(in: .whitespacesAndNewlines)
        return requests.first {
            !$0.id.isEmpty && !previousIDs.contains($0.id) && $0.stage != .rejected
                && (amount == nil || Int($0.amount.trimmingCharacters(in: .whitespacesAndNewlines)) == amount)
                && $0.text.trimmingCharacters(in: .whitespacesAndNewlines).caseInsensitiveCompare(requestedType) == .orderedSame
        }
    }

    func report(_ text: String) async {
        guard text.trimmingCharacters(in: .whitespacesAndNewlines).count > 2 else {
            toast = "Опишите ошибку"
            return
        }
        do {
            try await api.reportError(text: text)
            toast = "Спасибо, передали"
        } catch {
            toast = "Не удалось отправить"
        }
    }

    private static func loadCredentials() -> SibsutisCredentials {
        #if DEBUG
        if DemoScreenshots.isOn { return DemoScreenshots.credentials }
        #endif
        return SecureCredentialStore.load()
    }

    private static func loadSelectedRole() -> UserRole? {
        guard let rawValue = UserDefaults.standard.string(forKey: "user.role"),
              let role = UserRole(rawValue: rawValue),
              role.isEnabled else {
            return nil
        }
        return role
    }

    private static func loadSelectedInstitution() -> AcademicInstitution? {
        guard let id = UserDefaults.standard.string(forKey: "student.institution"), !id.isEmpty else {
            return nil
        }
        // Вуз мог прийти с сервера и отсутствовать во вшитом списке — тогда берём его из кэша.
        if let cached = loadCachedInstitutions().first(where: { $0.id == id }) {
            return cached.isEnabled ? cached : nil
        }
        guard let institution = AcademicInstitution.institution(id: id), institution.isEnabled else {
            return nil
        }
        return institution
    }

    private static func loadSelectedStudyGroup() -> StudyGroup? {
        if let data = UserDefaults.standard.data(forKey: "selectedStudyGroup"),
           let group = try? JSONDecoder().decode(StudyGroup.self, from: data),
           !group.name.isEmpty {
            return StudyGroup(
                id: group.id,
                name: group.name,
                institute: group.institute,
                course: group.course,
                speciality: group.speciality
            )
        }
        guard let legacy = UserDefaults.standard.string(forKey: "student.group")?.trimmingCharacters(in: .whitespacesAndNewlines),
              !legacy.isEmpty else {
            return nil
        }
        return StudyGroup(name: legacy)
    }

    private static func loadCachedStudyGroups(institutionID: String? = nil) -> [StudyGroup] {
        let institution = institutionID ?? UserDefaults.standard.string(forKey: "student.institution") ?? AcademicInstitution.sibsutisID
        guard let data = UserDefaults.standard.data(forKey: "cachedStudyGroups.\(institution)"),
              let groups = try? JSONDecoder().decode([StudyGroup].self, from: data) else {
            return []
        }
        return uniqueSortedGroups(groups)
    }

    private static func loadFavoriteStudyGroups() -> [StudyGroup] {
        guard let data = UserDefaults.standard.data(forKey: "favoriteStudyGroups"),
              let groups = try? JSONDecoder().decode([StudyGroup].self, from: data) else {
            return []
        }
        return uniqueGroupsPreservingOrder(groups)
    }

    private static func saveCachedStudyGroups(_ groups: [StudyGroup], institutionID: String) {
        if let data = try? JSONEncoder().encode(groups) {
            UserDefaults.standard.set(data, forKey: "cachedStudyGroups.\(institutionID)")
        }
    }

    private func saveCachedStudyGroups(_ groups: [StudyGroup]) {
        if let data = try? JSONEncoder().encode(groups) {
            UserDefaults.standard.set(data, forKey: "cachedStudyGroups.\(currentInstitution.id)")
        }
    }

    private func saveFavoriteStudyGroups() {
        favoriteStudyGroups = AppStore.uniqueGroupsPreservingOrder(favoriteStudyGroups)
        if let data = try? JSONEncoder().encode(favoriteStudyGroups) {
            UserDefaults.standard.set(data, forKey: "favoriteStudyGroups")
        }
    }

    private func upsertStudyGroup(_ studyGroup: StudyGroup) {
        let normalized = StudyGroup(
            id: studyGroup.id,
            name: studyGroup.name,
            institute: studyGroup.institute,
            course: studyGroup.course,
            speciality: studyGroup.speciality
        )
        guard !studyGroups.contains(where: { $0.name == normalized.name }) else { return }
        studyGroups = AppStore.uniqueSortedGroups(studyGroups + [normalized])
        saveCachedStudyGroups(studyGroups)
    }

    private static func loadLessonCache() -> [String: [Lesson]] {
        [:]
    }

    private func saveLessonCache() {
    }

    private static func loadTeacherWeekCache() -> [String: [ScheduleDay]] {
        [:]
    }

    private func saveTeacherWeekCache() {
    }

    private func migrateLegacySelectedGroupIfNeeded() {
        guard selectedStudyGroup == nil, !group.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty else {
            return
        }
        persistGroup(StudyGroup(name: group))
    }

    private func useFallbackGroups(message: String) {
        guard currentInstitution.id == AcademicInstitution.sibsutisID || !studyGroups.isEmpty else {
            groupsUsingCache = false
            groupsErrorMessage = "Не удалось загрузить группы выбранного вуза. Повторите обновление."
            return
        }
        if studyGroups.isEmpty {
            studyGroups = AppStore.defaultStudyGroups
            saveCachedStudyGroups(studyGroups)
        }
        groupsUsingCache = true
        groupsErrorMessage = message
    }

    private static func uniqueSortedGroups(_ groups: [StudyGroup]) -> [StudyGroup] {
        var seen: Set<String> = []
        let unique = groups.compactMap { group -> StudyGroup? in
            let normalizedName = group.name.trimmingCharacters(in: .whitespacesAndNewlines).uppercased()
            guard normalizedName.count >= 2 else { return nil }
            let key = normalizedGroupSearch(normalizedName)
            guard !seen.contains(key) else { return nil }
            seen.insert(key)
            return StudyGroup(
                id: group.id,
                name: normalizedName,
                institute: group.institute,
                course: group.course,
                speciality: group.speciality
            )
        }
        return unique.sorted {
            $0.name.localizedStandardCompare($1.name) == .orderedAscending
        }
    }

    private static func uniqueGroupsPreservingOrder(_ groups: [StudyGroup]) -> [StudyGroup] {
        var seen: Set<String> = []
        return groups.compactMap { group -> StudyGroup? in
            let normalizedName = group.name.trimmingCharacters(in: .whitespacesAndNewlines).uppercased()
            guard normalizedName.count >= 2 else { return nil }
            let key = normalizedGroupSearch(normalizedName)
            guard !seen.contains(key) else { return nil }
            seen.insert(key)
            return StudyGroup(
                id: group.id,
                name: normalizedName,
                institute: group.institute,
                course: group.course,
                speciality: group.speciality
            )
        }
    }

    private static func normalizedGroupSearch(_ value: String) -> String {
        value
            .lowercased()
            .replacingOccurrences(of: "ё", with: "е")
            .components(separatedBy: CharacterSet.alphanumerics.inverted)
            .filter { !$0.isEmpty }
            .joined()
    }

    private static let defaultStudyGroups: [StudyGroup] = uniqueSortedGroups(
        ["ИП", "ИБ", "ИК", "ИВ", "ИТ", "ИС", "БИ", "ПИ", "РТ", "РК", "МТ", "ЭБ", "ЗИ"].flatMap { prefix in
            (1...5).flatMap { course in
                (1...17).map { number in
                    StudyGroup(name: "\(prefix)-\(course)\(String(format: "%02d", number))")
                }
            }
        }
    )

    private static func loadFavoriteTeacherNames() -> [String] {
        UserDefaults.standard.stringArray(forKey: "teachers.favorites") ?? []
    }

    private static func loadPrivateGradeSheets() -> [PrivateGradeSheet] {
        ProtectedFileCache.migrateUserDefaultsCodable(
            legacyKey: "grades.privateSheets",
            namespace: ProtectedFileCache.Namespace.privateGrades.rawValue,
            key: "sheets",
            as: [PrivateGradeSheet].self
        )
        return ProtectedFileCache.read(
            [PrivateGradeSheet].self,
            namespace: ProtectedFileCache.Namespace.privateGrades.rawValue,
            key: "sheets"
        )?.value ?? []
    }

    private static func loadPrivateGrades() -> [Grade] {
        ProtectedFileCache.migrateUserDefaultsCodable(
            legacyKey: "grades.privateRows",
            namespace: ProtectedFileCache.Namespace.privateGrades.rawValue,
            key: "rows",
            as: [Grade].self
        )
        return (ProtectedFileCache.read(
            [Grade].self,
            namespace: ProtectedFileCache.Namespace.privateGrades.rawValue,
            key: "rows"
        )?.value ?? [])
            .filter { UUID(uuidString: $0.status) != nil }
    }

    private static func migrateLegacyProtectedCaches() {
        if let data = UserDefaults.standard.data(forKey: "schedule.lessonCache"),
           let cache = try? JSONDecoder().decode([String: [Lesson]].self, from: data) {
            for (key, value) in cache {
                ProtectedFileCache.write(
                    value,
                    namespace: ProtectedFileCache.Namespace.lessons.rawValue,
                    key: key,
                    ttl: 0
                )
            }
            UserDefaults.standard.removeObject(forKey: "schedule.lessonCache")
        }

        if let data = UserDefaults.standard.data(forKey: "schedule.teacherWeekCache"),
           let cache = try? JSONDecoder().decode([String: [ScheduleDay]].self, from: data) {
            for (key, value) in cache {
                ProtectedFileCache.write(
                    value,
                    namespace: ProtectedFileCache.Namespace.teacherWeeks.rawValue,
                    key: key,
                    ttl: 0
                )
            }
            UserDefaults.standard.removeObject(forKey: "schedule.teacherWeekCache")
        }
        UserDefaults.standard.removeObject(forKey: "grades.privateRows.cacheVersion")
    }

    private static func loadSchedulePreloadRange() -> SchedulePreloadRange {
        guard let rawValue = UserDefaults.standard.string(forKey: "schedule.preloadRange"),
              let range = SchedulePreloadRange(rawValue: rawValue) else {
            return .month
        }
        return range
    }

    private static func loadAppThemeMode() -> AppThemeMode {
        guard let rawValue = UserDefaults.standard.string(forKey: "appearance.themeMode"),
              let mode = AppThemeMode(rawValue: rawValue) else {
            return .system
        }
        return mode
    }

    private static func loadTabBarStyleMode() -> TabBarStyleMode {
        guard let rawValue = UserDefaults.standard.string(forKey: "appearance.tabBarStyle"),
              let mode = TabBarStyleMode(rawValue: rawValue) else {
            return .classic
        }
        return mode
    }

    /// Ровно те виды, что принимает форма ЭИОС (как на sibsutis.ru/students/certificate).
    /// В том же порядке, что `CERT_TYPES` на сервере: иначе при открытии «Справок»
    /// список перескакивал, когда приходил ответ сервера.
    private static let defaultCertificateTypes = ["В Пенсионный фонд", "По месту требования", "Результаты сессии",
                                                  "История приказов", "В органы соцзащиты"]
        .map { CertificateType(id: $0, title: $0) }

    private func savePrivateGradeSheets() {
        ProtectedFileCache.write(
            privateGradeSheets,
            namespace: ProtectedFileCache.Namespace.privateGrades.rawValue,
            key: "sheets"
        )
    }

    private func savePrivateGrades() {
        ProtectedFileCache.write(
            privateGrades,
            namespace: ProtectedFileCache.Namespace.privateGrades.rawValue,
            key: "rows"
        )
    }

    private func updatePrivateGradeSheetsStatus(
        _ status: PrivateGradeSheetStatus,
        lastSyncAt: Date? = nil,
        errorMessage: String
    ) {
        privateGradeSheets = privateGradeSheets.map { sheet in
            var next = sheet
            next.status = status
            next.updatedAt = Date()
            if let lastSyncAt {
                next.lastSyncAt = lastSyncAt
            }
            next.errorMessage = errorMessage
            return next
        }
        savePrivateGradeSheets()
    }

    private func replacePrivateGradeSheet(_ sheet: PrivateGradeSheet) {
        guard let index = privateGradeSheets.firstIndex(where: { $0.id == sheet.id }) else { return }
        privateGradeSheets[index] = sheet
        savePrivateGradeSheets()
    }

    private func updatePrivateGradeSheet(
        id: UUID,
        status: PrivateGradeSheetStatus,
        errorMessage: String
    ) {
        guard let index = privateGradeSheets.firstIndex(where: { $0.id == id }) else { return }
        privateGradeSheets[index].status = status
        privateGradeSheets[index].updatedAt = Date()
        privateGradeSheets[index].errorMessage = errorMessage
        savePrivateGradeSheets()
    }

    private func loadPrivateGradeRows(sheet: PrivateGradeSheet) async throws -> PrivateGradeRows {
        let parsed = PrivateGoogleSheetURL(
            spreadsheetId: sheet.spreadsheetId,
            gid: sheet.gid,
            originalURL: sheet.url
        )
        do {
            let rows = try await loadGoogleRows(parsed)
            guard !rows.isEmpty else {
                throw PrivateGradeLoadError.emptyTable
            }
            let matched = try matchedPrivateGradeRows(rows: rows, fullName: sheet.fullName)
            return PrivateGradeRows(
                title: await loadGoogleSheetTitle(parsed) ?? sheet.resolvedTitle,
                matched: matched
            )
        } catch let onDeviceError {
            // На устройстве не вышло (частая причина в РФ — docs.google.com недоступен без VPN,
            // либо у таблицы закрыт доступ). Пробуем через бэкенд: он тянет лист через резидентский
            // прокси и сам ищет строку по ФИО. Из вернувшихся оценок собираем строку для таблицы.
            let backendGrades = await api.backendPrivateGrades(fullName: sheet.fullName, url: sheet.url)
            guard !backendGrades.isEmpty else { throw onDeviceError }
            return PrivateGradeRows(
                title: sheet.resolvedTitle,
                matched: GradeMatchedRows(
                    headerRow: backendGrades.map { $0.discipline },
                    studentRow: backendGrades.map { $0.value },
                    studentRowIndex: 0,
                    headerRowIndex: nil
                )
            )
        }
    }

    private func matchedPrivateGradeRows(rows: [[String]], fullName: String) throws -> GradeMatchedRows {
        guard let match = privateStudentMatch(rows: rows, fullName: fullName) else {
            throw PrivateGradeLoadError.nameNotFound
        }
        let studentIndex = match.rowIndex
        let headerIndex = privateHeaderRowIndex(rows: rows, before: studentIndex)
        let endIndex = privateStudentEndIndex(rows: rows, start: studentIndex, personColumnIndex: match.columnIndex)
        var header = headerIndex.flatMap { rows[safe: $0] } ?? []
        let student = mergedPrivateStudentRows(
            Array(rows[studentIndex..<endIndex]),
            personColumnIndex: match.columnIndex
        )
        guard !looksLikeBrokenSingleCellRow(student) else {
            throw PrivateGradeLoadError.invalidTable
        }
        if header.isEmpty {
            header = (0..<max(student.count, 1)).map { "Колонка \($0 + 1)" }
        }
        let normalized = alignedPrivateRows(header: header, student: student)
        guard !looksLikeBrokenSingleCellRow(normalized.student) else {
            throw PrivateGradeLoadError.invalidTable
        }
        return GradeMatchedRows(
            headerRow: normalized.header,
            studentRow: normalized.student,
            studentRowIndex: studentIndex,
            headerRowIndex: headerIndex
        )
    }

    private func loadGoogleRows(_ parsed: PrivateGoogleSheetURL) async throws -> [[String]] {
        if let csvRows = try await loadGoogleCSVRows(parsed), !looksLikeBrokenParsedRows(csvRows) {
            return csvRows
        }
        if let htmlRows = try await loadGoogleHTMLRows(parsed), !looksLikeBrokenParsedRows(htmlRows) {
            return htmlRows
        }
        throw PrivateGradeLoadError.invalidTable
    }

    private func loadGoogleCSVRows(_ parsed: PrivateGoogleSheetURL) async throws -> [[String]]? {
        let gidSuffix = parsed.gid.map { "&gid=\($0)" } ?? ""
        let urls = [
            "https://docs.google.com/spreadsheets/d/\(parsed.spreadsheetId)/export?format=csv\(gidSuffix)",
            "https://docs.google.com/spreadsheets/d/\(parsed.spreadsheetId)/gviz/tq?tqx=out:csv\(gidSuffix)",
            "https://docs.google.com/spreadsheets/d/\(parsed.spreadsheetId)/gviz/tq?tqx=out:csv"
        ].compactMap(URL.init(string:))
        for url in urls {
            do {
                let (data, response) = try await URLSession.shared.data(from: url)
                guard let http = response as? HTTPURLResponse, 200..<300 ~= http.statusCode else {
                    continue
                }
                guard let text = String(data: data, encoding: .utf8),
                      !text.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty else {
                    continue
                }
                // Таблица бывает большой, а разбор посимвольный — не на главном потоке.
                let rows = await Task.detached(priority: .userInitiated) { Self.parsePrivateCSV(text) }.value
                if !rows.isEmpty {
                    return rows
                }
            } catch {
                continue
            }
        }
        return nil
    }

    private func loadGoogleHTMLRows(_ parsed: PrivateGoogleSheetURL) async throws -> [[String]]? {
        let gidFragment = parsed.gid.map { "#gid=\($0)" } ?? ""
        guard let url = URL(string: "https://docs.google.com/spreadsheets/d/\(parsed.spreadsheetId)/htmlview\(gidFragment)") else {
            return nil
        }
        do {
            let (data, response) = try await URLSession.shared.data(from: url)
            guard let http = response as? HTTPURLResponse, 200..<300 ~= http.statusCode,
                  let html = String(data: data, encoding: .utf8),
                  !html.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty else {
                return nil
            }
            let rows = parsePrivateHTMLTable(html)
            return rows.isEmpty ? nil : rows
        } catch {
            return nil
        }
    }

    private func loadGoogleSheetTitle(_ parsed: PrivateGoogleSheetURL) async -> String? {
        guard let url = URL(string: "https://docs.google.com/spreadsheets/d/\(parsed.spreadsheetId)/htmlview") else {
            return nil
        }
        do {
            let (data, response) = try await URLSession.shared.data(from: url)
            guard let http = response as? HTTPURLResponse, 200..<300 ~= http.statusCode,
                  let text = String(data: data, encoding: .utf8) else {
                return nil
            }
            if let ogRange = text.range(of: #"<meta property="og:title" content="([^"]+)""#, options: .regularExpression) {
                return cleanPrivateGoogleTitle(String(text[ogRange]))
            }
            if let titleRange = text.range(of: #"<title>[\s\S]*?</title>"#, options: .regularExpression) {
                return cleanPrivateGoogleTitle(String(text[titleRange]))
            }
        } catch {
            return nil
        }
        return nil
    }

    private func cleanPrivateGoogleTitle(_ value: String) -> String {
        var text = value
            .replacingOccurrences(of: #"<meta property="og:title" content=""#, with: "")
            .replacingOccurrences(of: #"""#, with: "")
            .replacingOccurrences(of: "<title>", with: "")
            .replacingOccurrences(of: "</title>", with: "")
        text = text
            .replacingOccurrences(of: " - Google Таблицы", with: "")
            .replacingOccurrences(of: " - Google Sheets", with: "")
        let normalized = text.replacingOccurrences(of: "\u{00a0}", with: " ")
            .components(separatedBy: .whitespacesAndNewlines)
            .filter { !$0.isEmpty }
            .joined(separator: " ")
        return normalized.isEmpty ? "Google таблица" : normalized
    }

    private func parseGoogleSheetURL(_ value: String) -> PrivateGoogleSheetURL? {
        let trimmed = value.trimmingCharacters(in: .whitespacesAndNewlines)
        guard trimmed.contains("docs.google.com/spreadsheets"),
              let idRange = trimmed.range(of: #"/spreadsheets/d/([A-Za-z0-9_-]+)"#, options: .regularExpression) else {
            return nil
        }
        let id = String(trimmed[idRange])
            .replacingOccurrences(of: "/spreadsheets/d/", with: "")
            .trimmingCharacters(in: CharacterSet(charactersIn: "/?#&"))
        guard !id.isEmpty else { return nil }
        let gid = trimmed.range(of: #"gid=([0-9]+)"#, options: .regularExpression)
            .map { String(trimmed[$0]).replacingOccurrences(of: "gid=", with: "") }
        return PrivateGoogleSheetURL(spreadsheetId: id, gid: gid, originalURL: trimmed)
    }

    nonisolated static func parsePrivateCSV(_ text: String) -> [[String]] {
        var rows: [[String]] = []
        var row: [String] = []
        var field = ""
        var isQuoted = false
        var index = text.startIndex
        while index < text.endIndex {
            let character = text[index]
            let nextIndex = text.index(after: index)
            if character == "\"" {
                if isQuoted, nextIndex < text.endIndex, text[nextIndex] == "\"" {
                    field.append("\"")
                    index = text.index(after: nextIndex)
                    continue
                }
                isQuoted.toggle()
            } else if character == "," && !isQuoted {
                row.append(field)
                field = ""
            } else if character.isNewline && !isQuoted {
                // «\r\n» в Swift — один символ: сравнение с "\n" его не находило, и таблица
                // с переводами строк Windows сливалась в одну строку.
                row.append(field)
                rows.append(row)
                row = []
                field = ""
            } else {
                field.append(character)
            }
            index = nextIndex
        }
        if !field.isEmpty || !row.isEmpty {
            row.append(field)
            rows.append(row)
        }
        return rows.filter { row in
            row.contains { !normalizedPrivateCell($0).isEmpty }
        }
    }

    private func parsePrivateHTMLTable(_ html: String) -> [[String]] {
        let rowMatches = regexMatches(pattern: #"<tr[\s\S]*?</tr>"#, in: html)
        return rowMatches.compactMap { rowHTML in
            let cellMatches = regexMatches(pattern: #"<t[dh][^>]*>[\s\S]*?</t[dh]>"#, in: rowHTML)
            let cells = cellMatches.map { cellHTML in
                htmlCellText(cellHTML)
            }
            return cells.contains { !normalizedPrivateCell($0).isEmpty } ? cells : nil
        }
    }

    private func regexMatches(pattern: String, in text: String) -> [String] {
        guard let regex = try? NSRegularExpression(pattern: pattern, options: [.caseInsensitive]) else {
            return []
        }
        let range = NSRange(text.startIndex..<text.endIndex, in: text)
        return regex.matches(in: text, range: range).compactMap { match in
            guard let range = Range(match.range, in: text) else { return nil }
            return String(text[range])
        }
    }

    private func htmlCellText(_ html: String) -> String {
        let withoutTags = html
            .replacingOccurrences(of: #"<br\s*/?>"#, with: " ", options: [.regularExpression, .caseInsensitive])
            .replacingOccurrences(of: #"<[^>]+>"#, with: " ", options: .regularExpression)
        return decodeHTMLEntities(withoutTags)
            .replacingOccurrences(of: "\u{00a0}", with: " ")
            .components(separatedBy: .whitespacesAndNewlines)
            .filter { !$0.isEmpty }
            .joined(separator: " ")
    }

    private func decodeHTMLEntities(_ value: String) -> String {
        var result = value
            .replacingOccurrences(of: "&nbsp;", with: " ")
            .replacingOccurrences(of: "&amp;", with: "&")
            .replacingOccurrences(of: "&lt;", with: "<")
            .replacingOccurrences(of: "&gt;", with: ">")
            .replacingOccurrences(of: "&quot;", with: "\"")
            .replacingOccurrences(of: "&#39;", with: "'")

        let numericMatches = regexMatches(pattern: #"&#([0-9]+);"#, in: result)
        for match in numericMatches {
            let digits = match.replacingOccurrences(of: "&#", with: "").replacingOccurrences(of: ";", with: "")
            if let scalarValue = UInt32(digits), let scalar = UnicodeScalar(scalarValue) {
                result = result.replacingOccurrences(of: match, with: String(Character(scalar)))
            }
        }
        return result
    }

    private func privateStudentMatch(rows: [[String]], fullName: String) -> (rowIndex: Int, columnIndex: Int)? {
        let name = normalizedPrivateName(fullName)
        let parts = name.split(separator: " ").map(String.init)
        guard parts.count >= 2 else { return nil }
        let compactName = parts.joined()
        for (rowIndex, row) in rows.enumerated() {
            let joined = normalizedPrivateName(row.joined(separator: " "))
            if joined.replacingOccurrences(of: " ", with: "").contains(compactName) {
                let columnIndex = row.firstIndex { cell in
                    let cellParts = normalizedPrivateName(cell).split(separator: " ").map(String.init)
                    return normalizedPrivateName(cell).replacingOccurrences(of: " ", with: "").contains(compactName) ||
                    cellParts.first == parts.first
                } ?? 0
                return (rowIndex, columnIndex)
            }
        }
        return nil
    }

    private func privateStudentEndIndex(rows: [[String]], start: Int, personColumnIndex: Int) -> Int {
        guard start + 1 < rows.count else { return rows.count }
        for index in (start + 1)..<rows.count {
            if privateRowLooksLikePersonStart(rows[index], personColumnIndex: personColumnIndex) {
                return index
            }
        }
        return rows.count
    }

    private func privateRowLooksLikePersonStart(_ row: [String], personColumnIndex: Int) -> Bool {
        guard personColumnIndex < row.count else { return false }
        let cells = row[personColumnIndex..<min(row.count, personColumnIndex + 4)]
        let words = normalizedPrivateName(cells.joined(separator: " "))
            .split(separator: " ")
            .map(String.init)
            .filter { $0.range(of: #"^[а-яёa-z-]{2,}$"#, options: [.regularExpression, .caseInsensitive]) != nil }
        return words.count >= 2 && !words.contains("фио") && !words.contains("фамилия")
    }

    private func mergedPrivateStudentRows(_ rows: [[String]], personColumnIndex: Int) -> [String] {
        guard var result = rows.first else { return [] }
        guard rows.count > 1 else { return result }
        let maxCount = rows.map(\.count).max() ?? result.count
        if result.count < maxCount {
            result.append(contentsOf: Array(repeating: "", count: maxCount - result.count))
        }
        for row in rows.dropFirst() {
            for index in row.indices {
                let value = normalizedPrivateCell(row[index])
                guard !value.isEmpty else { continue }
                if result[index].trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
                    result[index] = value
                } else if index != personColumnIndex {
                    result[index] = "\(result[index]) \(value)"
                }
            }
        }
        return result
    }

    private func looksLikeBrokenParsedRows(_ rows: [[String]]) -> Bool {
        guard rows.count == 1, let first = rows.first else { return false }
        return looksLikeBrokenSingleCellRow(first)
    }

    private func looksLikeBrokenSingleCellRow(_ row: [String]) -> Bool {
        guard row.count == 1, let text = row.first else { return false }
        return text.count > 1000 || text.components(separatedBy: "\n").count > 8 || text.components(separatedBy: "\r").count > 8
    }

    private func privateHeaderRowIndex(rows: [[String]], before studentIndex: Int) -> Int? {
        guard studentIndex > 0 else { return nil }
        let range = stride(from: studentIndex - 1, through: 0, by: -1)
        for index in range {
            let row = rows[index]
            let normalized = normalizedPrivateName(row.joined(separator: " "))
            let nonEmptyCount = row.filter { !normalizedPrivateCell($0).isEmpty }.count
            if normalized.contains("фио") ||
                normalized.contains("фамилия") ||
                normalized.contains("студент") ||
                normalized.contains("номер") ||
                row.contains(where: { normalizedPrivateCell($0) == "№" }) ||
                nonEmptyCount >= 3 {
                return index
            }
        }
        return nil
    }

    private func alignedPrivateRows(header: [String], student: [String]) -> (header: [String], student: [String]) {
        let count = max(header.count, student.count)
        let nextHeader = (0..<count).map { index in
            let value = index < header.count ? normalizedPrivateCell(header[index]) : ""
            return value.isEmpty ? "Колонка \(index + 1)" : value
        }
        let nextStudent = (0..<count).map { index in
            let value = index < student.count ? normalizedPrivateCell(student[index]) : ""
            return value.isEmpty ? "—" : value
        }
        return (nextHeader, nextStudent)
    }

    private func normalizedPrivateName(_ value: String) -> String {
        value
            .lowercased()
            .replacingOccurrences(of: "ё", with: "е")
            .replacingOccurrences(of: "\u{00a0}", with: " ")
            .components(separatedBy: CharacterSet.whitespacesAndNewlines.union(.controlCharacters))
            .filter { !$0.isEmpty }
            .joined(separator: " ")
    }

    private func normalizedPrivateCell(_ value: String) -> String { Self.normalizedPrivateCell(value) }

    nonisolated private static func normalizedPrivateCell(_ value: String) -> String {
        value
            .replacingOccurrences(of: "\u{00a0}", with: " ")
            .components(separatedBy: .whitespacesAndNewlines)
            .filter { !$0.isEmpty }
            .joined(separator: " ")
    }

    private func persistGroup(_ studyGroup: StudyGroup) {
        if group != studyGroup.name { cancelScheduleRequests() }
        selectedStudyGroup = studyGroup
        group = studyGroup.name
        favoriteLessons = FavoriteLesson.load(institution: currentInstitution.id, group: group)
        UserDefaults.standard.set(studyGroup.name, forKey: "student.group")
        UserDefaults.standard.set(currentInstitution.id, forKey: "student.group.institution")
        if let data = try? JSONEncoder().encode(studyGroup) {
            UserDefaults.standard.set(data, forKey: "selectedStudyGroup")
        }
        needsStudentGroupSetup = false
    }

    private func cachedLessons(for date: Date, group targetGroup: String? = nil,
                               force: Bool = false, institutionID: String? = nil,
                               background: Bool = false) async throws -> [Lesson] {
        try Task.checkCancellation()
        let effectiveGroup = targetGroup ?? group
        let institution = institutionID ?? currentInstitution.id
        let generation = scheduleGeneration
        guard institution == currentInstitution.id, effectiveGroup == group else { throw CancellationError() }
        let key = scheduleCacheKey(for: date, group: effectiveGroup, institutionID: institution)
        if !force, let cached = lessonCacheRecord(for: key), !isScheduleStale(cached, for: date) { return cached.value }
        let request: LessonRequest
        if var existing = lessonRequests[key] {
            if !background { existing.isBackground = false; lessonRequests[key] = existing }
            request = existing
        } else {
            let api = api
            let source = teacherSchedule
            request = LessonRequest(id: UUID(), task: Task(priority: background ? .background : .userInitiated) { [weak self] in
                try Task.checkCancellation()
                if source.isActive, let self {
                    return try await self.teacherSourceLessons(for: date, settings: source, institutionID: institution,
                                                               force: force)
                }
                return try await api.lessons(for: date, group: effectiveGroup, institutionID: institution)
            }, isBackground: background)
            lessonRequests[key] = request
        }
        defer {
            if lessonRequests[key]?.id == request.id { lessonRequests.removeValue(forKey: key) }
        }
        let fresh = try await request.task.value
        try Task.checkCancellation()
        guard scheduleGeneration == generation, currentInstitution.id == institution, group == effectiveGroup else {
            throw CancellationError()
        }
        storeLessons(fresh, date: date, key: key)
        trimLessonCache()
        return fresh
    }

    private func trimLessonCache() {
        guard lessonCache.count > maxLessonCacheEntries else { return }
        let keepKeys = lessonCache.keys.sorted().suffix(maxLessonCacheEntries)
        lessonCache = Dictionary(uniqueKeysWithValues: keepKeys.compactMap { key in
            lessonCache[key].map { (key, $0) }
        })
        ProtectedFileCache.trimInBackground(namespace: ProtectedFileCache.Namespace.lessons.rawValue, maxEntries: maxLessonCacheEntries)
    }

    private func trimTeacherWeekCache() {
        guard teacherWeekCache.count > maxTeacherWeekCacheEntries else { return }
        let keepKeys = teacherWeekCache.keys.sorted().suffix(maxTeacherWeekCacheEntries)
        teacherWeekCache = Dictionary(uniqueKeysWithValues: keepKeys.compactMap { key in
            teacherWeekCache[key].map { (key, $0) }
        })
        ProtectedFileCache.trim(namespace: ProtectedFileCache.Namespace.teacherWeeks.rawValue, maxEntries: maxTeacherWeekCacheEntries)
    }

    private func lessonCacheRecord(for key: String) -> CacheRecord<[Lesson]>? {
        if let cached = lessonCache[key] {
            if shouldDropEmptyLessonCache(cached) {
                lessonCache.removeValue(forKey: key)
                ProtectedFileCache.removeInBackground(namespace: ProtectedFileCache.Namespace.lessons.rawValue, key: key)
                return nil
            }
            return cached
        }
        if let cached = ProtectedFileCache.read(
            [Lesson].self,
            namespace: ProtectedFileCache.Namespace.lessons.rawValue,
            key: key
        ) {
            if shouldDropEmptyLessonCache(cached) {
                ProtectedFileCache.removeInBackground(namespace: ProtectedFileCache.Namespace.lessons.rawValue, key: key)
                return nil
            }
            lessonCache[key] = cached
            return cached
        }
        return nil
    }

    private func shouldDropEmptyLessonCache(_ record: CacheRecord<[Lesson]>) -> Bool {
        record.value.isEmpty && Date().timeIntervalSince(record.savedAt) > emptyScheduleCacheTTL
    }

    /// Срок жизни дня в кэше: ближайшие дни — 5 минут, дальние — 3 часа, пустой день — минута.
    private func scheduleTTL(for date: Date) -> TimeInterval {
        let calendar = Calendar.current
        let distance = calendar.dateComponents([.day], from: calendar.startOfDay(for: .timoraNow),
                                               to: calendar.startOfDay(for: date)).day ?? Int.max
        return abs(distance) <= 2 ? nearScheduleTTL : scheduleCacheTTL
    }

    /// День в кэше устарел: вышел срок, прошла отметка «обновить всё» или он старше положенного для своей даты.
    /// Возраст считаем и по `savedAt`: записи, сохранённые прошлыми версиями, жили до 3 часов в любом случае.
    private func isScheduleStale(_ record: CacheRecord<[Lesson]>, for date: Date) -> Bool {
        record.isExpired
            || record.savedAt < lessonsValidAfter
            || Date().timeIntervalSince(record.savedAt) > scheduleTTL(for: date)
    }

    /// Пару добавили или убрали (кабинет старосты), расписание вуза обновили вручную: весь кэш расписания
    /// считается устаревшим, видимый день грузится заново, а соседние подтягиваются одним запросом.
    func invalidateSchedule() async {
        lessonsValidAfter = Date()
        UserDefaults.standard.set(lessonsValidAfter, forKey: "schedule.validAfter")
        guard !group.isEmpty else { return }
        await timoraLoadSelectedDay(force: true)
    }

    /// Возврат в приложение: пока оно было свёрнуто, вуз мог обновить расписание, а староста — добавить пару.
    /// Не чаще раза в минуту, чтобы быстрые переключения между приложениями не плодили запросы.
    func revalidateScheduleOnForeground() async {
        guard !group.isEmpty, !needsStudentGroupSetup else { return }
        if let last = lastForegroundRevalidate, Date().timeIntervalSince(last) < 60 { return }
        lastForegroundRevalidate = Date()
        await timoraLoadSelectedDay(force: true)
    }

    private func storeLessons(_ lessons: [Lesson], date: Date, key: String) {
        let record = CacheRecord(
            value: lessons,
            savedAt: Date(),
            expiresAt: Date().addingTimeInterval(lessons.isEmpty ? emptyScheduleCacheTTL : scheduleTTL(for: date))
        )
        lessonCache[key] = record
        ProtectedFileCache.writeInBackground(record, namespace: ProtectedFileCache.Namespace.lessons.rawValue, key: key)
        // Виджет показывает сегодня и неделю вперёд (вечером — завтра). Раньше его снимок пересобирался только
        // после загрузки СЕГОДНЯ: обновлённый в приложении завтрашний день в виджет не попадал (жалоба 14.11.2026).
        let distance = Calendar.current.dateComponents([.day], from: Calendar.current.startOfDay(for: .timoraNow),
                                                       to: Calendar.current.startOfDay(for: date)).day ?? -1
        if (0...7).contains(distance), key == scheduleCacheKey(for: date, group: group) { scheduleWidgetPublish() }
    }

    @ObservationIgnored private var widgetPublishTask: Task<Void, Never>?

    /// Пересобрать снимок виджета чуть позже: предзагрузка кладёт неделю по дню, и без паузы виджет
    /// перезагружался бы на каждый день. Одинаковый снимок `publishWidget` и так не публикует повторно.
    private func scheduleWidgetPublish() {
        widgetPublishTask?.cancel()
        widgetPublishTask = Task { [weak self] in
            try? await Task.sleep(for: .milliseconds(600))
            guard !Task.isCancelled else { return }
            self?.timoraPublishWidget()
        }
    }

    private func teacherWeekRecord(for key: String) -> CacheRecord<[ScheduleDay]>? {
        if let cached = teacherWeekCache[key] { return cached }
        if let cached = ProtectedFileCache.read(
            [ScheduleDay].self,
            namespace: ProtectedFileCache.Namespace.teacherWeeks.rawValue,
            key: key
        ) {
            teacherWeekCache[key] = cached
            return cached
        }
        return nil
    }

    private func storeTeacherWeek(_ days: [ScheduleDay], key: String) {
        let record = CacheRecord(
            value: days,
            savedAt: Date(),
            expiresAt: Date().addingTimeInterval(days.allSatisfy { $0.lessons.isEmpty } ? emptyScheduleCacheTTL : teacherCacheTTL)
        )
        teacherWeekCache[key] = record
        ProtectedFileCache.write(record, namespace: ProtectedFileCache.Namespace.teacherWeeks.rawValue, key: key)
    }

    private func cachedTeachers(force: Bool = false) async throws -> [Teacher] {
        if !force {
            let cached = teachersCache ?? ProtectedFileCache.read(
                [Teacher].self,
                namespace: ProtectedFileCache.Namespace.teachers.rawValue,
                key: "all"
            )
            if let cached, !cached.value.isEmpty {
                teachersCache = cached
                teachersLoadingMessage = cacheMessage(prefix: "Преподаватели из кэша", record: cached, refreshing: cached.isExpired)
                if cached.isExpired {
                    Task {
                        if let fresh = try? await cachedTeachers(force: true) {
                            teachers = fresh
                        }
                    }
                }
                return cached.value
            } else if cached?.value.isEmpty == true {
                teachersLoadingMessage = "Обновляем преподавателей..."
            }
        }
        teachersLoadingMessage = "Обновляем преподавателей..."
        let fresh = try await api.teachers()
        guard !fresh.isEmpty else {
            teachersLoadingMessage = "Не удалось загрузить преподавателей"
            throw URLError(.cannotLoadFromNetwork)
        }
        let record = CacheRecord(
            value: fresh,
            savedAt: Date(),
            expiresAt: Date().addingTimeInterval(teacherCacheTTL)
        )
        teachersCache = record
        ProtectedFileCache.write(record, namespace: ProtectedFileCache.Namespace.teachers.rawValue, key: "all")
        teachersLoadingMessage = updatedMessage(prefix: "Преподаватели")
        return fresh
    }

    private func cachedExams(group: String, force: Bool = false) async throws -> [Exam] {
        let institution = currentInstitution.id
        let key = "\(institution)|\(group.uppercased())"
        if !force {
            let cached = examsCache[key] ?? ProtectedFileCache.read(
                [Exam].self,
                namespace: ProtectedFileCache.Namespace.exams.rawValue,
                key: key
            )
            if let cached {
                examsCache[key] = cached
                if cached.isExpired || Date().timeIntervalSince(cached.savedAt) >= examsCacheTTL {
                    Task {
                        if let fresh = try? await cachedExams(group: group, force: true),
                           self.group == group, currentInstitution.id == institution {
                            exams = fresh
                        }
                    }
                }
                return cached.value
            }
        }
        if let request = examRequests[key] { return try await request.value }
        let request = Task { try await api.exams(group: group) }
        examRequests[key] = request
        defer { examRequests[key] = nil }
        let fresh = try await request.value
        let record = CacheRecord(
            value: fresh,
            savedAt: Date(),
            expiresAt: Date().addingTimeInterval(examsCacheTTL)
        )
        examsCache[key] = record
        ProtectedFileCache.write(record, namespace: ProtectedFileCache.Namespace.exams.rawValue, key: key)
        return fresh
    }

    private func cachedGrades(credentials: SibsutisCredentials, force: Bool = false) async throws -> [Grade] {
        let institution = currentInstitution.id
        let key = gradeCacheKey(credentials.login)
        if !force {
            let cached = gradesCache[key] ?? ProtectedFileCache.read(
                [Grade].self,
                namespace: ProtectedFileCache.Namespace.grades.rawValue,
                key: key
            )
            if let cached {
                gradesCache[key] = cached
                gradesLoadingMessage = cacheMessage(prefix: "Оценки из кэша", record: cached, refreshing: cached.isExpired)
                if cached.isExpired {
                    Task {
                        if currentInstitution.id == institution, self.credentials == credentials,
                           let fresh = try? await cachedGrades(credentials: credentials, force: true),
                           currentInstitution.id == institution, self.credentials == credentials {
                            grades = fresh
                        }
                    }
                }
                return cached.value
            }
        }
        let fresh = try await api.grades(credentials: credentials)
        guard currentInstitution.id == institution, self.credentials == credentials else { throw CancellationError() }
        let record = CacheRecord(
            value: fresh,
            savedAt: Date(),
            expiresAt: Date().addingTimeInterval(gradesCacheTTL)
        )
        gradesCache[key] = record
        ProtectedFileCache.write(record, namespace: ProtectedFileCache.Namespace.grades.rawValue, key: key)
        gradesLoadingMessage = fresh.contains { $0.status == "cached" }
            ? "Показаны сохранённые оценки" : updatedMessage(prefix: "Оценки")
        return fresh
    }

    private func gradeCacheKey(_ login: String) -> String {
        let key = normalizedPrivateName(login)
        return currentInstitution.id == AcademicInstitution.sibsutisID ? key : "\(currentInstitution.id):\(key)"
    }

    private func refreshExpiredVisibleDataIfNeeded() {
        let scheduleKey = scheduleCacheKey(for: selectedDate, group: group)
        if lessonCacheRecord(for: scheduleKey)?.isExpired == true {
            Task { await refreshLessons() }
        }
        if teachersCache?.isExpired == true {
            Task { _ = try? await cachedTeachers(force: true) }
        }
        if credentialsVerified, !credentials.login.isEmpty {
            let key = gradeCacheKey(credentials.login)
            if gradesCache[key]?.isExpired == true {
                Task { await refreshGrades() }
            }
        }
    }

    private func cacheMessage<Value: Codable>(prefix: String, record: CacheRecord<Value>, refreshing: Bool) -> String {
        let savedAt = DateFormatter.shortTime.string(from: record.savedAt)
        if refreshing {
            return "\(prefix) · \(savedAt), обновляем..."
        }
        return "\(prefix) · обновлено в \(savedAt)"
    }

    private func updatedMessage(prefix: String) -> String {
        "\(prefix) · обновлено в \(DateFormatter.shortTime.string(from: .timoraNow))"
    }

    func clearCredentialsAndPrivateData() async {
        SecureCredentialStore.delete()
        ReviewDemo.setActive(false)
        ProtectedFileCache.removePrivateApplicationData()
        EiosStore.shared.forget()
        PracticeStore.shared.forget()
        MindStore.shared.forget()
        credentials = SibsutisCredentials(login: "", password: "")
        credentialsVerified = false
        grades = []
        courseTasks = []
        courseTasksLoadedAt = nil
        privateGrades = []
        privateGradeSheets = []
        favoriteStudyGroups = []
        UserDefaults.standard.removeObject(forKey: "favoriteStudyGroups")
        favoriteLessons = []
        FavoriteLesson.clear()
        certificates = []
        lessons = []
        exams = []
        lessonCache.removeAll()
        teacherWeekCache.removeAll()
        teachersCache = nil
        examsCache.removeAll()
        gradesCache.removeAll()
        scheduleLastUpdated = nil
        scheduleLoadingMessage = "Локальные данные удалены"
        teachersLoadingMessage = ""
        gradesLoadingMessage = ""
        loadedStudentDataGroup = ""
        toast = "Данные удалены"
        if !group.isEmpty {
            await loadStudentData()
        }
    }

    private func grades(from sheet: PrivateGradeSheet) -> [Grade] {
        zip(sheet.headerRow.indices, sheet.headerRow).compactMap { index, header in
            let value = sheet.studentRow[safe: index] ?? ""
            let cleanedHeader = normalizedPrivateCell(header)
            let cleanedValue = normalizedPrivateCell(value)
            guard !cleanedHeader.isEmpty || !cleanedValue.isEmpty else { return nil }
            return Grade(
                discipline: cleanedHeader.isEmpty ? "Колонка \(index + 1)" : cleanedHeader,
                controlType: "Частная таблица",
                value: cleanedValue.isEmpty ? "—" : cleanedValue,
                points: "",
                date: "",
                teacher: sheet.resolvedTitle,
                status: sheet.id.uuidString,
                sourceTitle: sheet.resolvedTitle,
                isPrivate: true
            )
        }
    }

    private func scheduleCacheKey(for date: Date, group: String, institutionID: String? = nil) -> String {
        // В режиме преподавателя — свой ключ: объединённые пары не смешиваются с расписанием группы.
        "\(institutionID ?? currentInstitution.id)|\(group.uppercased())|\(DateFormatter.cacheDate.string(from: date))"
            + teacherSchedule.cacheSuffix
    }

    private func preloadDates(startingAt start: Date, range: SchedulePreloadRange? = nil) -> [Date] {
        let range = range ?? schedulePreloadRange
        let calendar = Calendar.current
        let normalizedStart = calendar.startOfDay(for: start)
        return (-range.backwardDays...range.forwardDays).compactMap {
            calendar.date(byAdding: .day, value: $0, to: normalizedStart)
        }
    }

    private static func weekStart(for date: Date) -> Date {
        var calendar = Calendar(identifier: .gregorian)
        calendar.timeZone = TimoraClock.scheduleTimeZone
        calendar.firstWeekday = 2
        let startOfDay = calendar.startOfDay(for: date)
        let weekday = calendar.component(.weekday, from: startOfDay)
        let daysFromMonday = (weekday + 5) % 7
        return calendar.date(byAdding: .day, value: -daysFromMonday, to: startOfDay) ?? startOfDay
    }

    private static func isSameDay(_ left: Date, _ right: Date) -> Bool {
        var calendar = Calendar(identifier: .gregorian)
        calendar.timeZone = TimoraClock.scheduleTimeZone
        return calendar.isDate(left, inSameDayAs: right)
    }
}

private struct PrivateGoogleSheetURL {
    let spreadsheetId: String
    let gid: String?
    let originalURL: String
}

private struct PrivateGradeRows {
    let title: String
    let matched: GradeMatchedRows
}

private enum PrivateGradeLoadError: LocalizedError {
    case accessDenied
    case emptyTable
    case nameNotFound
    case invalidTable

    var errorDescription: String? {
        switch self {
        case .accessDenied:
            return "Проверьте ссылку или доступ к Google-таблице"
        case .emptyTable:
            return "Google-таблица пустая"
        case .nameNotFound:
            return "ФИО не найдено в таблице"
        case .invalidTable:
            return "Таблица была загружена, но не удалось разделить её на строки"
        }
    }
}

private extension Array {
    subscript(safe index: Index) -> Element? {
        indices.contains(index) ? self[index] : nil
    }

    func chunked(into size: Int) -> [[Element]] {
        guard size > 0, !isEmpty else { return [] }
        return stride(from: 0, to: count, by: size).map { start in
            Array(self[start..<Swift.min(start + size, count)])
        }
    }
}

/// Посчитанные один раз производные оценок (см. `AppStore.gradesDerived`).
private struct GradesDerived {
    let scale: GradeScale
    let average: Double?
    let debts: [Grade]
    let subjects: [SubjectSummary]
}

private extension DateFormatter {
    static let shortDateTime: DateFormatter = {
        let formatter = DateFormatter()
        formatter.dateFormat = "dd.MM.yyyy HH:mm"
        return formatter
    }()

    static let cacheDate: DateFormatter = {
        let formatter = DateFormatter()
        formatter.dateFormat = "yyyy-MM-dd"
        return formatter
    }()

    static let shortTime: DateFormatter = {
        let formatter = DateFormatter()
        formatter.dateFormat = "HH:mm"
        return formatter
    }()
}

// MARK: - Timora
//
// Экраны Timora работают через этот слой. Он не дублирует сетевую логику: под капотом всё те же
// `NativeAPI` + защищённый файловый кэш, что и раньше, — добавлены только явные состояния
// (loading/empty/offline/error) и данные, которых требует новый дизайн.
extension AppStore {

    /// Update on the schedule minute boundary, only while the app is in the foreground.
    func startClock() {
        refreshClock()
        guard clockTimer == nil else { return }
        let now = Date()
        let fraction = Date.timoraNow.timeIntervalSince1970.truncatingRemainder(dividingBy: 60)
        let next = now.addingTimeInterval(60 - fraction)
        let timer = Timer(fire: next, interval: 60, repeats: true) { [weak self] _ in
            Task { @MainActor in self?.refreshClock() }
        }
        timer.tolerance = 0.2
        RunLoop.main.add(timer, forMode: .common)
        clockTimer = timer
    }

    func stopClock() {
        clockTimer?.invalidate()
        clockTimer = nil
    }

    /// Включает напоминания. Разрешение спрашиваем здесь: молчаливое включение
    /// без него выглядело бы как «работает», хотя ничего бы не приходило.
    func setLessonReminders(_ enabled: Bool) async -> Bool {
        if enabled, !(await PushManager.shared.enable()) {
            toast = "Разрешите уведомления в настройках iOS"
            return false
        }
        lessonRemindersEnabled = enabled
        UserDefaults.standard.set(enabled, forKey: "timora.lessonReminders")
        await rescheduleReminders()
        return true
    }

    func setReminderLead(_ minutes: Int) async {
        reminderLeadMinutes = minutes
        UserDefaults.standard.set(minutes, forKey: "timora.reminderLead")
        await rescheduleReminders()
    }

    /// Перепланирует напоминания под текущее расписание. Вызывается после каждой
    /// загрузки расписания — иначе они устаревали бы вместе с ним.
    func rescheduleReminders() async {
        await LessonNotifications.reschedule(
            today: todayLessons,
            tomorrow: tomorrowLessonsForReminders,
            leadMinutes: reminderLeadMinutes,
            enabled: lessonRemindersEnabled
        )
        scheduledReminders = await LessonNotifications.pendingCount()
    }

    /// Пары на завтра из кэша — чтобы вечернее напоминание на утреннюю пару
    /// уже стояло, когда телефон лежит на зарядке.
    private var tomorrowLessonsForReminders: [Lesson] {
        guard !group.isEmpty, let tomorrow = Calendar.current.date(byAdding: .day, value: 1, to: .timoraNow) else { return [] }
        let key = scheduleCacheKey(for: tomorrow, group: group, institutionID: currentInstitution.id)
        return lessonCacheRecord(for: key)?.value ?? []
    }

    /// Получает состояние сервиса и возраст снимка расписания.
    func refreshServiceStatus() async {
        guard let status = await api.serviceStatus() else { return }
        maintenance = status.maintenance
        sibsutisPlanAgeHours = status.planAgeHours
    }

    var showsStaleScheduleNotice: Bool {
        currentInstitution.id == AcademicInstitution.sibsutisID && hasScheduleSource
            && maintenance?.scheduleWorks != false && (sibsutisPlanAgeHours ?? -1) >= 48
    }

    // MARK: Реклама

    private static let promoKey = "timora.promo"
    private static let adsOffKey = "timora.ads.off"
    private static let promoRotateKey = "timora.promo.rotate"

    private static func loadPromoRotateSeconds() -> Int {
        let saved = UserDefaults.standard.integer(forKey: promoRotateKey)
        return saved >= 2 ? saved : 10      // по умолчанию 10 с, как на сервере
    }

    /// Верхняя полоска: одна, как в мини-аппе.
    var topPromo: PromoBanner? { rotated(visiblePromos.filter(\.isTop)).first }
    /// Карточки посреди главной — листаются.
    var mainPromos: [PromoBanner] { rotated(visiblePromos.filter { !$0.isTop }) }

    private var visiblePromos: [PromoBanner] {
        #if DEBUG
        if DemoScreenshots.isOn { return [] }          // на скриншотах для App Store рекламы нет
        #endif
        // Сервер присылает рекламу всех вузов — показываем ту, что для выбранного (смена вуза — без запроса).
        let institution = currentInstitution.id
        return adsOff ? [] : promoBanners.filter { $0.isShown(for: institution) }
    }

    private func rotated(_ items: [PromoBanner]) -> [PromoBanner] {
        guard items.count > 1 else { return items }
        let start = promoStart % items.count
        return Array(items[start...] + items[..<start])
    }

    /// Баннеры и выбор студента с сервера. Не чаще раза в 5 минут, если не force.
    func refreshAds(force: Bool = false) async {
        if !force, let last = adsRefreshedAt, Date().timeIntervalSince(last) < 300 { return }
        guard let state = await api.ads() else { return }
        adsRefreshedAt = Date()
        applyAds(state)
    }

    /// Включение — сразу; отключение экран спрашивает заранее (как в мини-аппе).
    func setAdsEnabled(_ enabled: Bool) async {
        guard !adsSaving else { return }
        adsSaving = true
        defer { adsSaving = false }
        let previous = adsOff
        setAdsOffLocal(!enabled)            // интерфейс меняем сразу, не дожидаясь сети
        do {
            applyAds(try await api.setAdsOff(!enabled))
            adsRefreshedAt = Date()
            toast = enabled ? "Спасибо! Реклама помогает Timora развиваться" : "Реклама отключена"
        } catch {
            setAdsOffLocal(previous)
            toast = "Не удалось сохранить настройку"
        }
    }

    /// Открыта вкладка: уходит в статистику экранов (без ожидания, сбой молча).
    func trackScreen(_ code: String) {
        let api = api
        Task { await api.screen(code) }
    }

    func promoShown(_ banner: PromoBanner, visible: Bool = false) {
        let now = Date()
        if let last = promoSeen[banner.id], now.timeIntervalSince(last) < 1800 { return }
        promoSeen[banner.id] = now
        let api = api
        Task { await api.adEvent(id: banner.id, kind: "view", visible: visible) }
    }

    /// Переход по баннеру: отмечаем для статистики и отдаём ссылку экрану.
    func promoTapped(_ banner: PromoBanner) -> URL? {
        let api = api
        Task { await api.adEvent(id: banner.id, kind: "click") }
        return banner.linkURL
    }

    private func applyAds(_ state: AdsState) {
        setAdsOffLocal(state.adsOff)
        if let seconds = state.rotateSeconds, seconds >= 2, seconds != promoRotateSeconds {
            promoRotateSeconds = seconds
            UserDefaults.standard.set(seconds, forKey: Self.promoRotateKey)
        }
        let banners = Array(state.banners
            .filter { !$0.id.isEmpty && $0.imageURL != nil && $0.linkURL != nil }
            .prefix(10))
        // Все картинки качаем сразу: листаемые слоты должны быть готовы до показа.
        // Картинки той темы, что включена сейчас; вторая подгрузится при смене темы.
        let dark = PromoBanner.prefersDark
        let institution = currentInstitution.id
        if !state.adsOff {
            // На iPad — его версии (если есть), на телефоне — телефонные.
            let pad = UIDevice.current.userInterfaceIdiom == .pad
            let visibleURLs = banners.filter { $0.isShown(for: institution) }
                .compactMap { $0.imageURL(dark: dark, pad: pad) }
            PromoImageCache.shared.prefetch(visibleURLs, retaining: Set(banners.flatMap(\.imageVariants)))
        }
        guard banners != promoBanners else { return }
        promoBanners = banners
        if let data = try? JSONEncoder().encode(banners) {
            UserDefaults.standard.set(data, forKey: Self.promoKey)
        }
    }

    private func setAdsOffLocal(_ off: Bool) {
        guard adsOff != off else { return }
        adsOff = off
        UserDefaults.standard.set(off, forKey: Self.adsOffKey)
    }

    private static func loadPromoBanners() -> [PromoBanner] {
        guard let data = UserDefaults.standard.data(forKey: promoKey),
              let banners = try? JSONDecoder().decode([PromoBanner].self, from: data) else { return [] }
        return banners
    }

    /// Что реально показывать: скрытое студентом сообщение не возвращается,
    /// пока его текст не изменится (то есть пока не начнётся другая неполадка).
    var visibleMaintenance: MaintenanceNotice? {
        guard let maintenance else { return nil }
        return maintenance.message == dismissedMaintenance ? nil : maintenance
    }

    func dismissMaintenance() {
        guard let maintenance else { return }
        dismissedMaintenance = maintenance.message
        UserDefaults.standard.set(maintenance.message, forKey: "timora.maintenance.dismissed")
    }

    /// Сколько минут осталось до конца идущей пары. nil — если пара не идёт.
    var minutesLeftInLesson: Int? {
        _ = clockMinute
        guard let current = timoraNextLesson, current.isNow,
              let end = current.lesson.endMinutes else { return nil }
        let left = end - TimoraClock.currentMinutes()
        return left > 0 ? left : nil
    }

    /// Advance the current-day data independently of the date the student is browsing.
    func refreshClock(now: Date = .timoraNow) {
        let minute = TimoraClock.currentMinutes(now)
        if minute != clockMinute { clockMinute = minute }
        let day = NSKDate.key(now)
        guard clockScheduleDay != day else { return }

        let followsToday = NSKDate.key(selectedDate) == clockScheduleDay
        clockScheduleDay = day
        let saved = hasScheduleSource ? lessonCacheRecord(for: scheduleCacheKey(for: now, group: group)) : nil
        todayLessons = saved?.value ?? []
        upcomingStudyDay = nil
        homeState = saved.map { $0.value.isEmpty ? .empty : .loaded } ?? (hasScheduleSource ? .loading : .empty)
        if followsToday {
            selectedDate = now
            visibleWeekStartDate = AppStore.weekStart(for: now)
            lessons = todayLessons
            scheduleState = homeState
        }
    }

    func timoraBootstrap() {
        if selectedRole == nil {
            choose(.student)
        }
        // Вуз намеренно НЕ подставляем: при первом запуске его выбирает сам студент
        // (RootView показывает InstitutionSelectionView, пока needsInstitutionSetup == true).
    }

    // MARK: Загрузка

    /// Главный экран: пары на сегодня + сессия + оценки.
    /// Пересдачи из таблицы вуза. Не требуют ЭИОС, поэтому грузятся отдельно от оценок.
    func timoraLoadRetakes(force: Bool = false) async {
        guard !group.isEmpty, currentInstitution.id == AcademicInstitution.sibsutisID else {
            retakes = []
            retakesGroup = ""
            retakesFetchedAt = .distantPast
            retakesRequest = UUID()
            return
        }
        let requested = group
        if retakesGroup != requested {
            retakes = []
            retakesGroup = requested
            retakesFetchedAt = .distantPast
        }
        if !force, Date().timeIntervalSince(retakesFetchedAt) < 10 * 60 { return }
        let request = UUID()
        retakesRequest = request
        guard let fresh = try? await api.retakes(group: requested),
              !Task.isCancelled, retakesRequest == request, group == requested,
              currentInstitution.id == AcademicInstitution.sibsutisID else { return }
        retakes = fresh
        retakesFetchedAt = Date()
    }

    /// Пересдачи, у которых уже назначены дата и время.
    var scheduledRetakes: [Retake] { retakes.filter { $0.isScheduled && !$0.isPast } }

    func timoraLoadHome(force: Bool = false) async {
        // Сессия и оценки не ждут расписание дня: раньше они шли строго после него.
        async let today: Void = timoraLoadToday(force: force)
        async let study: Void = timoraLoadStudy(force: force)
        _ = await (today, study)
    }

    /// Сеть сменилась: на экране остаётся сохранённое, свежее подтягиваем по новой сети (не чаще раза в 5 с).
    func revalidateAfterNetworkChange() async {
        guard hasScheduleSource, Date().timeIntervalSince(lastNetworkRevalidate) > 5 else { return }
        lastNetworkRevalidate = Date()
        async let today: Void = timoraLoadToday(force: true)
        async let day: Void = timoraLoadSelectedDay(force: true)
        _ = await (today, day)
    }

    /// Пары на сегодня (для «Следующей пары», списка «Сегодня» и виджета).
    func timoraLoadToday(force: Bool = false) async {
        guard hasScheduleSource else {
            homeState = .empty
            return
        }
        let today = Date.timoraNow
        let targetGroup = group
        let generation = scheduleGeneration
        // Сохранённое расписание на сегодня — на экран сразу, даже если ему больше 10 минут: свежее придёт
        // следом. Раньше при пустом экране ждали сеть, а после смены VPN это до 16 с со спиннером.
        if todayLessons.isEmpty, let saved = lessonCacheRecord(for: scheduleCacheKey(for: today, group: targetGroup)) {
            todayLessons = saved.value
            homeState = saved.value.isEmpty ? .empty : .loaded
        }
        if todayLessons.isEmpty, homeState != .empty { homeState = .loading }
        do {
            let todayRecord = lessonCacheRecord(for: scheduleCacheKey(for: today, group: targetGroup))
            let stale = todayRecord.map { Date().timeIntervalSince($0.savedAt) > visibleRevalidateAge } ?? false
            let fresh = try await cachedLessons(for: today, group: targetGroup, force: force || stale)
            guard !Task.isCancelled, scheduleGeneration == generation, group == targetGroup,
                  AppStore.isSameDay(today, .timoraNow) else { return }
            todayLessons = fresh
            homeState = fresh.isEmpty ? .empty : .loaded
            if AppStore.isSameDay(selectedDate, today) {
                lessons = fresh
                scheduleState = homeState
            }
            timoraPublishWidget()
            Task { await prefetchScheduleRange(startingAt: today) }
        } catch {
            guard !(error is CancellationError), !Task.isCancelled else { return }
            guard scheduleGeneration == generation, group == targetGroup,
                  AppStore.isSameDay(today, .timoraNow) else { return }
            homeIssue = ConnectionIssue.classify(error)
            if let cached = lessonCacheRecord(for: scheduleCacheKey(for: today, group: targetGroup))?.value {
                todayLessons = cached
                homeState = .offline(cached: true)
            } else if TimoraErrorText.isOffline(error) {
                homeState = .offline(cached: false)
            } else {
                homeState = .failed(TimoraErrorText.describe(error))
            }
            if AppStore.isSameDay(selectedDate, today), scheduleState == .loading {
                lessons = todayLessons
                scheduleState = homeState
                scheduleIssue = homeIssue
            }
        }
    }

    /// Расписание выбранного дня. Сохраняет оффлайн-кэш и подсветку замен.
    func timoraLoadSelectedDay(force: Bool = false) async {
        guard hasScheduleSource else {
            needsStudentGroupSetup = true
            scheduleState = .empty
            return
        }
        let targetDate = selectedDate
        let targetGroup = group
        let institution = currentInstitution.id
        let generation = scheduleGeneration
        let requestID = UUID()
        visibleScheduleRequestID = requestID
        let cacheKey = scheduleCacheKey(for: targetDate, group: targetGroup)
        let cache = lessonCacheRecord(for: cacheKey)
        let previousSignatures = highlightChangesEnabled ? Set((cache?.value ?? []).map(\.signature)) : []

        if let cached = cache {
            lessons = cached.value
            scheduleState = cached.value.isEmpty ? .empty : .loaded
        } else if lessons.isEmpty {
            scheduleState = .loading
        }
        if let oldKey = visibleScheduleRequestKey, oldKey != cacheKey {
            lessonRequests.removeValue(forKey: oldKey)?.task.cancel()
        }
        visibleScheduleRequestKey = cacheKey
        isScheduleRefreshing = true
        defer { if visibleScheduleRequestID == requestID { isScheduleRefreshing = false } }

        do {
            let stale = cache.map { Date().timeIntervalSince($0.savedAt) > visibleRevalidateAge } ?? false
            let fresh = try await cachedLessons(for: targetDate, group: targetGroup, force: force || stale)
            guard scheduleGeneration == generation, currentInstitution.id == institution, group == targetGroup,
                  visibleScheduleRequestID == requestID, AppStore.isSameDay(selectedDate, targetDate) else { return }
            lessons = fresh
            scheduleState = fresh.isEmpty ? .empty : .loaded
            scheduleLastUpdated = Date()
            if weekBoardDays[NSKDate.key(targetDate)] != nil { weekBoardDays[NSKDate.key(targetDate)] = fresh }
            if highlightChangesEnabled, !previousSignatures.isEmpty {
                let changed = Set(fresh.map(\.signature)).subtracting(previousSignatures)
                changedSignaturesByDay[cacheKey] = changed.isEmpty ? nil : changed
            }
            if AppStore.isSameDay(targetDate, .timoraNow) {
                todayLessons = fresh
                timoraPublishWidget()
            }
            Task { [weak self] in
                guard let self, self.scheduleGeneration == generation else { return }
                await self.prefetchScheduleRange(startingAt: targetDate)
            }
            Task { [weak self] in
                guard let self, self.scheduleGeneration == generation else { return }
                await self.timoraSyncCalendar(fresh, on: targetDate)
            }
        } catch {
            guard !(error is CancellationError), !Task.isCancelled else { return }
            guard scheduleGeneration == generation, currentInstitution.id == institution, group == targetGroup,
                  visibleScheduleRequestID == requestID, AppStore.isSameDay(selectedDate, targetDate) else { return }
            scheduleIssue = ConnectionIssue.classify(error)
            if offlineCacheEnabled, let cached = lessonCacheRecord(for: cacheKey)?.value {
                lessons = cached
                scheduleState = .offline(cached: true)
            } else if TimoraErrorText.isOffline(error) {
                scheduleState = .offline(cached: false)
            } else {
                scheduleState = .failed(TimoraErrorText.describe(error))
            }
        }
    }

    /// Переключение дня в расписании: сперва кэш (мгновенно), затем обновление из сети.
    func timoraSelectDate(_ date: Date) async {
        selectedDate = date
        visibleWeekStartDate = AppStore.weekStart(for: date)
        if let cached = lessonCacheRecord(for: scheduleCacheKey(for: date, group: group))?.value {
            lessons = cached
            scheduleState = cached.isEmpty ? .empty : .loaded
        } else {
            lessons = []
        }
        await timoraLoadSelectedDay()
    }

    func timoraShiftWeek(by weeks: Int) async {
        guard let nextStart = Calendar.current.date(
            byAdding: .day,
            value: weeks * 7,
            to: visibleWeekStartDate
        ) else { return }
        visibleWeekStartDate = nextStart
        let sameWeekday = Calendar.current.date(byAdding: .day, value: weeks * 7, to: selectedDate) ?? nextStart
        await timoraSelectDate(sameWeekday)
    }

    func timoraGoToToday() async {
        await timoraSelectDate(.timoraNow)
    }

    /// Учёба: сессия/пересдачи из расписания экзаменов + оценки ЭИОС и частных таблиц.
    func timoraLoadStudy(force: Bool = false) async {
        guard !group.isEmpty else {
            studyState = .empty
            return
        }
        let targetGroup = group
        let institution = currentInstitution.id
        let generation = scheduleGeneration
        if exams.isEmpty && grades.isEmpty { studyState = .loading }
        do {
            let loadedExams = try await cachedExams(group: targetGroup, force: force)
            guard !Task.isCancelled, scheduleGeneration == generation,
                  currentInstitution.id == institution, group == targetGroup else { return }
            exams = loadedExams
            studyState = (loadedExams.isEmpty && timoraGrades.isEmpty) ? .empty : .loaded
        } catch {
            guard !Task.isCancelled, scheduleGeneration == generation,
                  currentInstitution.id == institution, group == targetGroup else { return }
            studyIssue = ConnectionIssue.classify(error)
            if !exams.isEmpty || !timoraGrades.isEmpty {
                studyState = .offline(cached: true)
            } else if TimoraErrorText.isOffline(error) {
                studyState = .offline(cached: false)
            } else {
                studyState = .failed(TimoraErrorText.describe(error))
            }
        }

        // Обход курсов ЭИОС идёт до полуминуты — экран его не ждёт, список подставится сам.
        startCourseTasksRefresh(force: force)
        // Раньше смотрели на credentialsVerified — он ложный, когда пароль хранится на сервере, и оценки
        // не грузились вовсе, пока не нажать «Обновить оценки».
        if isEIOSConnected {
            await loadGrades(force: force)
            if scheduleGeneration == generation, !Task.isCancelled, studyState == .empty, !timoraGrades.isEmpty {
                studyState = .loaded
            }
        } else {
            await refreshPrivateGrades(force: force)
        }
    }

    /// Оценки для экрана: сохранённые — сразу (устаревшие обновятся фоном), с сервера — по запросу или
    /// когда кэша нет. Сбой сети оставляет на экране то, что было.
    func loadGrades(force: Bool) async {
        guard isEIOSConnected else { return }
        if force {
            await refreshGrades()
            return
        }
        let requested = credentials
        isGradesFetching = true
        defer { isGradesFetching = false }
        do {
            let loaded = try await cachedGrades(credentials: requested)
            guard isEIOSConnected, credentials == requested else { return }
            grades = loaded
        } catch {
            guard isEIOSConnected, credentials == requested else { return }
            gradesLoadingMessage = Self.eiosFailureMessage(error) ?? TimoraErrorText.describe(error)
            if !grades.isEmpty { gradesLoadingMessage += " Показаны сохранённые оценки." }
        }
        await refreshPrivateGrades(force: false)
    }

    // MARK: Задания и тесты ЭИОС

    /// Задания ЭИОС есть только у СибГУТИ и только с подключённым ЭИОС (пароль в приложении или на сервере).
    var courseTasksAvailable: Bool {
        currentInstitution.id == AcademicInstitution.sibsutisID && isEIOSConnected
    }

    /// Запускает обновление заданий, если оно ещё не идёт. Свежий список (моложе 20 минут) повторно не просим.
    func startCourseTasksRefresh(force: Bool = false) {
        guard courseTasksLoading == nil else { return }
        courseTasksLoading = Task { [weak self] in
            await self?.refreshCourseTasks(force: force)
            self?.courseTasksLoading = nil
        }
    }

    func refreshCourseTasks(force: Bool = false) async {
        guard courseTasksAvailable else {
            if !courseTasks.isEmpty { courseTasks = [] }
            courseTasksState = .idle
            courseTasksError = nil
            return
        }
        let requested = credentials
        let key = normalizedPrivateName(requested.login)
        if !force, let loaded = courseTasksLoadedAt, loaded.login == key,
           Date().timeIntervalSince(loaded.at) < Self.courseTasksTTL {
            return
        }
        var cachedFresh = false
        if courseTasks.isEmpty, let cached = ProtectedFileCache.read(
            [CourseTask].self, namespace: ProtectedFileCache.Namespace.courseTasks.rawValue, key: key
        ) {
            courseTasks = cached.value
            courseTasksState = cached.value.isEmpty ? .empty : .loaded
            cachedFresh = !cached.isExpired
        }
        if !force, cachedFresh { return }
        if courseTasks.isEmpty { courseTasksState = .loading }
        do {
            let fresh = try await api.courseTasks(credentials: requested, force: force)
            guard credentials == requested else { return }
            courseTasks = fresh
            courseTasksError = nil
            courseTasksState = fresh.isEmpty ? .empty : .loaded
            courseTasksLoadedAt = (key, Date())
            let record = CacheRecord(value: fresh, savedAt: Date(), expiresAt: Date().addingTimeInterval(Self.courseTasksTTL))
            ProtectedFileCache.write(record, namespace: ProtectedFileCache.Namespace.courseTasks.rawValue, key: key)
        } catch {
            guard credentials == requested, !(error is CancellationError) else { return }
            // Вуз закрыл мобильный API для этой учётной записи (EIOS-BE: 403 eios_mobile_api_closed /
            // eios_no_access) — это не сбой и не «неверный пароль»: дедлайны тихо уходят, оценки
            // продолжают работать, никаких ошибок при каждом старте и «войдите заново».
            if let status = error as? BackendStatusError,
               status.code == "eios_mobile_api_closed" || status.code == "eios_no_access" {
                courseTasksError = nil
                courseTasksState = courseTasks.isEmpty ? .empty : .offline(cached: true)
                return
            }
            let message = Self.eiosFailureMessage(error) ?? TimoraErrorText.describe(error)
            courseTasksError = message
            courseTasksState = courseTasks.isEmpty ? .failed(message) : .offline(cached: true)
        }
    }

    private static let courseTasksTTL: TimeInterval = 20 * 60

    /// Справки: типы и история заявок из ЭИОС.
    func timoraLoadCertificates(force: Bool = false) async {
        let institution = currentInstitution.id
        let requested = credentials
        let revision = certificatesRevision
        if certificates.isEmpty { certificatesState = .loading }
        async let types = api.certificateTypes()
        if isEIOSConnected {
            do {
                let items = try await api.certificates(credentials: requested, force: force)
                guard currentInstitution.id == institution, credentials == requested else { return }
                if revision == certificatesRevision {
                    certificates = items
                    certificatesError = nil
                }
            } catch {
                guard currentInstitution.id == institution, credentials == requested else { return }
                // Сбой ЭИОС не стирает уже показанную историю — только сообщает о нём.
                if revision == certificatesRevision { certificatesError = TimoraErrorText.describe(error) }
            }
        }
        let loadedTypes = (try? await types) ?? certificateTypes
        guard currentInstitution.id == institution, credentials == requested else { return }
        if !loadedTypes.isEmpty { certificateTypes = loadedTypes }
        certificatesState = .loaded
    }

    /// Выгружает день в Apple Календарь, если включена синхронизация в настройках.
    /// Повторная выгрузка заменяет прежние события этого дня, а не дублирует их.
    func timoraSyncCalendar(_ lessons: [Lesson], on day: Date) async {
        guard calendarSyncEnabled, !group.isEmpty else { return }
        do {
            _ = try await CalendarSync.sync(lessons, on: day, institution: currentInstitution.id,
                                            group: group, timeZone: TimoraClock.scheduleTimeZone)
        } catch CalendarExportError.accessDenied {
            setCalendarSyncEnabled(false)
            toast = "Нет доступа к Календарю — синхронизация выключена"
        } catch is CancellationError {
        } catch {
            toast = "Не удалось обновить события Timora в Календаре"
        }
    }

    /// Кладёт расписание на сегодня в App Group и просит виджет перерисоваться.
    /// Фоновое обновление (WidgetRefresh): сегодня и завтра — с сервера, затем снимок для виджета.
    func refreshForWidget() async {
        guard hasScheduleSource, widgetEnabled else { return }
        let today = Date.timoraNow
        if let fresh = try? await cachedLessons(for: today, force: true) { todayLessons = fresh }
        if let tomorrow = Calendar.current.date(byAdding: .day, value: 1, to: today) {
            _ = try? await cachedLessons(for: tomorrow, force: true)
        }
        timoraPublishWidget()
    }

    func timoraPublishWidget(force: Bool = false) {
        guard widgetEnabled else { return }
        publishWidget(todayLessons, force: force)
    }

    // MARK: Выбор группы

    /// Выбор группы на онбординге: сохраняем и подтягиваем данные.
    func timoraSelectGroup(_ studyGroup: StudyGroup) async {
        // `selectGroup` уже перезагружает расписание и экзамены под новую группу,
        // поэтому здесь дочитываем остальное из кэша, без повторного форс-запроса.
        await selectGroup(studyGroup)
        let generation = scheduleGeneration
        Task { [weak self] in
            guard let self, self.scheduleGeneration == generation else { return }
            await self.timoraLoadToday()
        }
    }

    // MARK: ЭИОС

    /// ЭИОС подключён, если пароль есть локально ИЛИ сохранён на сервере.
    var isEIOSConnected: Bool {
        let institution = UserDefaults.standard.string(forKey: "eios.credentials.institution") ?? AcademicInstitution.sibsutisID
        return currentInstitution.id == institution &&
            ((credentials.isComplete && credentialsVerified) || (eiosPasswordOnServer && !credentials.login.isEmpty))
    }

    /// Заново подтверждает данные ЭИОС на этом устройстве: вуз проверяет пару логин/пароль.
    /// Нужно, когда сервер перестал узнавать устройство (переустановили приложение) и ждёт подтверждения.
    func revalidateEIOSCredentials() async -> Bool {
        guard credentials.isComplete else { return false }
        return (try? await api.validateCredentials(credentials)) ?? false
    }

    /// Восстанавливает подключение ЭИОС по профилю с сервера: логин и признак
    /// сохранённого пароля. Сам пароль сервер не отдаёт — он подставит его при запросе.
    func restoreEIOS(login: String, passwordSaved: Bool, institution: String = AcademicInstitution.sibsutisID) {
        let clean = login.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !clean.isEmpty, institution == currentInstitution.id else { return }
        let previous = UserDefaults.standard.string(forKey: "eios.credentials.institution") ?? AcademicInstitution.sibsutisID
        if previous != institution && !passwordSaved { return }
        eiosPasswordOnServer = passwordSaved
        if credentials.login != clean || previous != institution {
            // Логин из профиля отличается от местного — старый пароль к нему не подходит,
            // иначе получилась бы пара «новый логин + чужой пароль» и вход бы отвергли.
            credentials = SibsutisCredentials(login: clean, password: "")
            credentialsVerified = false
            grades = []
            SecureCredentialStore.delete()
        }
        UserDefaults.standard.set(institution, forKey: "eios.credentials.institution")
        // Пароль на сервере, а оценок на экране ещё нет — подтягиваем сами (сначала из кэша).
        if isEIOSConnected, grades.isEmpty {
            restoreCachedGrades()
            Task { await loadGrades(force: false) }
        }
    }

    func timoraDisconnectEIOS() {
        SecureCredentialStore.delete()
        UserDefaults.standard.removeObject(forKey: "eios.credentials.institution")
        ReviewDemo.setActive(false)
        eiosPasswordOnServer = false
        credentials = SibsutisCredentials(login: "", password: "")
        credentialsVerified = false
        grades = []
        courseTasks = []
        courseTasksLoadedAt = nil
        ProtectedFileCache.removeNamespace(ProtectedFileCache.Namespace.courseTasks.rawValue)
        EiosStore.shared.forget()
        toast = "ЭИОС отключён"
    }

    // MARK: Выход из аккаунта

    /// Полная очистка данных студента на устройстве (кроме выбранного вуза).
    func timoraResetStudentData() {
        Task { await LessonNotifications.clear() }
        cancelScheduleRequests()
        for request in privateGradeRequests.values { request.cancel() }
        groupsRequestID = UUID()
        SecureCredentialStore.delete()
        ReviewDemo.setActive(false)
        ProtectedFileCache.removePrivateApplicationData()
        EiosStore.shared.forget()
        PracticeStore.shared.forget()
        MindStore.shared.forget()
        WidgetStore.clear()
        WidgetCenter.shared.reloadAllTimelines()
        purgeInMemoryCaches()
        credentials = SibsutisCredentials(login: "", password: "")
        credentialsVerified = false
        group = ""
        selectedStudyGroup = nil
        needsStudentGroupSetup = true
        lessons = []
        todayLessons = []
        exams = []
        grades = []
        courseTasks = []
        courseTasksLoadedAt = nil
        privateGrades = []
        privateGradeSheets = []
        gradesCache.removeAll()
        examsCache.removeAll()
        certificates = []
        changedSignaturesByDay = [:]
        homeState = .idle
        scheduleState = .idle
        studyState = .idle
        certificatesState = .idle
        UserDefaults.standard.removeObject(forKey: "student.group")
        UserDefaults.standard.removeObject(forKey: "selectedStudyGroup")
        favoriteLessons = []
        FavoriteLesson.clear()
        FriendsStore.shared.reset()
    }

    // MARK: Производные данные

    /// Все оценки: ЭИОС + подключённые частные таблицы.
    var timoraGrades: [Grade] { grades + privateGrades }

    /// Шкала оценок текущего студента: в СибГУТИ 0/1/2, где 2 — высшая.
    var timoraGradeScale: GradeScale { gradesDerived.scale }

    /// Средний балл по числовым оценкам. Зачёт — положительная оценка и считается высшим баллом шкалы
    /// (`Grade.numericValue`). Пересдачи, незачёты и стобалльные значения в среднее не входят —
    /// они отдельные отметки.
    var timoraAverageGrade: Double? { gradesDerived.average }

    /// Долги: незачёты и пересдачи, которые видно в разделе «Учёба».
    var timoraDebts: [Grade] { gradesDerived.debts }

    /// Сводка по предметам для экрана «Оценки».
    var timoraSubjects: [SubjectSummary] { gradesDerived.subjects }

    /// Периоды контроля из ЭИОС («1 семестр 2025/2026» и т. п.) — для фильтра по семестрам
    /// на экране «Оценки». Частные таблицы периода не имеют и в список не входят.
    var timoraGradePeriods: [String] {
        let source = grades
        if let gradePeriodsMemo { return gradePeriodsMemo }
        let periods = Set(
            source
                .map(\.sourceTitle)
                .filter { !$0.isEmpty && $0 != "ЭИОС" }
        )
        // Сначала новые учебные годы, внутри года — старший семестр первым.
        let sorted = periods
            .map { (period: $0, year: Self.academicYear(from: $0) ?? "") }
            .sorted { left, right in
                if left.year != right.year { return left.year > right.year }
                return left.period.localizedStandardCompare(right.period) == .orderedDescending
            }
            .map(\.period)
        _ = gradesDerived                  // тот же момент сброса, что и у остальных производных
        gradePeriodsMemo = sorted
        return sorted
    }

    /// Учебные годы, если их удаётся распознать в подписях периодов («2025/2026»).
    /// Если ЭИОС не пишет год в периоде — список пуст, и фильтр по годам просто не показывается.
    var timoraGradeYears: [String] {
        let years = Set(timoraGradePeriods.compactMap(Self.academicYear(from:)))
        return years.sorted(by: >)
    }

    /// Средний балл и предметы за выбранный период. `period` — точное значение из
    /// `timoraGradePeriods`; `year` — значение из `timoraGradeYears` (проверяется, если
    /// период не задан). Оба `nil` — за всё время обучения.
    func timoraGradesSummary(period: String? = nil, year: String? = nil) -> (subjects: [SubjectSummary], average: Double?) {
        let memoKey = "\(period ?? "")\u{1}\(year ?? "")"
        _ = gradesDerived
        if let memo = gradeSummaryMemo[memoKey] { return memo }
        var source = timoraGrades
        if let period {
            source = source.filter { $0.sourceTitle == period }
        } else if let year {
            source = source.filter { Self.academicYear(from: $0.sourceTitle) == year }
        }
        let derived = Self.computeGradesDerived(from: source, scale: timoraGradeScale)
        gradeSummaryMemo[memoKey] = (derived.subjects, derived.average)
        return (derived.subjects, derived.average)
    }

    private static func academicYear(from period: String) -> String? {
        guard let match = period.range(of: #"20\d{2}([-/]20\d{2})?"#, options: .regularExpression) else { return nil }
        return String(period[match]).replacingOccurrences(of: "-", with: "/")
    }

    /// Средний балл считается по предметам, а не по строкам зачётки: если по предмету
    /// уже есть итоговая оценка (экзамен/зачёт), промежуточные «контрольные точки»
    /// в средний балл не входят — иначе один предмет с 3 точками весит втрое больше.
    /// Долги: итоговый контроль (не «контрольная точка») без проходной отметки. Если за тот же период и вид контроля
    /// есть зачёт или оценка выше порога — пересдали, долга нет. Нули контрольных точек долгом не считаются.
    static func debts(in all: [Grade], scale: GradeScale) -> [Grade] {
        let finals = all.filter { !$0.isCheckpoint }
        let groups = Dictionary(grouping: finals, by: gradeControlKey)
        return groups.values.flatMap { group -> [Grade] in
            if group.contains(where: { $0.isPassing(scale: scale) }) { return [] }
            return Array(group.filter { $0.isFailing(scale: scale) }.prefix(1))
        }.sorted { $0.discipline < $1.discipline }
    }

    private static func gradeControlKey(_ grade: Grade) -> String {
        "\(grade.discipline)|\(grade.sourceTitle)|\(grade.controlType.lowercased())"
    }

    private static func computeGradesDerived(from all: [Grade], scale: GradeScale) -> GradesDerived {
        var byDiscipline: [String: [(grade: Grade, value: Double?)]] = [:]
        for grade in all {
            byDiscipline[grade.discipline, default: []].append((grade, Grade.numericValue(grade, scale: scale)))
        }
        var subjects: [SubjectSummary] = []
        var overallValues: [Double] = []
        for (discipline, pairs) in byDiscipline {
            let finals = pairs.filter { !$0.grade.isCheckpoint }
            let passed = Set(finals.lazy.filter { $0.grade.isPassing(scale: scale) }.map { gradeControlKey($0.grade) })
            let effective = finals.isEmpty ? pairs : finals.filter {
                !($0.grade.isFailing(scale: scale) && passed.contains(gradeControlKey($0.grade)))
            }
            let values = effective.compactMap(\.value)
            overallValues.append(contentsOf: values)
            subjects.append(
                SubjectSummary(
                    name: discipline.isEmpty ? "Без названия" : discipline,
                    average: values.isEmpty ? nil : values.reduce(0, +) / Double(values.count),
                    count: pairs.count,
                    grades: pairs.map(\.grade).sorted { $0.date > $1.date }
                )
            )
        }
        subjects.sort { $0.name.localizedStandardCompare($1.name) == .orderedAscending }
        return GradesDerived(
            scale: scale,
            average: overallValues.isEmpty ? nil : overallValues.reduce(0, +) / Double(overallValues.count),
            debts: Self.debts(in: all, scale: scale),
            subjects: subjects
        )
    }

    private var gradesDerived: GradesDerived {
        let official = grades
        let added = privateGrades
        let institution = currentInstitution.id
        if let gradesMemo { return gradesMemo }
        let all = official + added
        // В СибГУТИ шкала 0–2 (максимум 2), средний балл не выше 2. Угадывать шкалу по
        // числам нельзя: одна «3» (например, из частной таблицы) делала бы «2 — отлично» неудом.
        let scale: GradeScale
        switch institution {
        case AcademicInstitution.sibsutisID: scale = .sibsutis
        case "ngmu": scale = .fivePoint
        default: scale = GradeScale.detect(from: all)
        }
        let derived = Self.computeGradesDerived(from: all, scale: scale)
        gradesMemo = derived
        return derived
    }

    /// Предстоящие события сессии: пересдачи, экзамены, консультации.
    var timoraUpcomingExams: [Exam] {
        let all = exams
        let today = Calendar.current.startOfDay(for: .timoraNow)
        if let memo = upcomingExamsMemo, memo.day == today { return memo.result }
        let result = all
            .map { (exam: $0, date: $0.parsedDate, minutes: TimoraClock.minutes(from: $0.time)) }
            .filter { item in
                guard let date = item.date else { return item.exam.status != "past" }
                return date >= today
            }
            .sorted { left, right in
                let leftDate = left.date ?? .distantFuture
                let rightDate = right.date ?? .distantFuture
                if leftDate != rightDate { return leftDate < rightDate }
                let leftTime = left.minutes ?? Int.max
                let rightTime = right.minutes ?? Int.max
                if leftTime != rightTime { return leftTime < rightTime }
                return left.exam.discipline.localizedStandardCompare(right.exam.discipline) == .orderedAscending
            }
            .map(\.exam)
        upcomingExamsMemo = (today, result)
        return result
    }

    var timoraCourseDeadlines: [CourseTask] {
        courseTasks.filter { $0.due > 0 }.sorted { ($0.due, $0.id) < ($1.due, $1.id) }
    }

    /// «Ближайшие дедлайны»: события сессии и несданные работы из курсов ЭИОС по времени. Просроченные работы,
    /// которые ещё принимают, стоят первыми; работы без срока — только на экране «Задания ЭИОС».
    var timoraDeadlines: [DeadlineEntry] {
        let tasks = courseTasks
        _ = exams
        _ = clockMinute
        let minute = Int(Date.timoraNow.timeIntervalSince1970 / 60)
        if let memo = deadlinesMemo, memo.minute == minute { return memo.result }
        let entries = timoraUpcomingExams.map(DeadlineEntry.exam)
            + tasks.filter { $0.due > 0 }.map(DeadlineEntry.task)
        let result = entries
            .map { (entry: $0, moment: $0.moment) }
            .sorted { left, right in
                switch (left.moment, right.moment) {
                case let (l?, r?): return l < r
                case (nil, _?): return false
                case (_?, nil): return true
                default: return left.entry.title < right.entry.title
                }
            }
            .map(\.entry)
        deadlinesMemo = (minute, result)
        return result
    }

    /// Ближайший дедлайн на главной — первое, что ещё впереди: событие сессии или срок работы в ЭИОС.
    var timoraNextDeadline: DeadlineEntry? { timoraDeadlines.first { !$0.isOverdue } }

    /// Следующая пара сегодня + признак «идёт сейчас».
    var timoraNextLesson: (lesson: Lesson, isNow: Bool)? {
        let lessons = todayLessons
        _ = clockMinute
        let minutes = TimoraClock.currentMinutes()
        if let memo = nextLessonMemo, memo.minute == minutes { return memo.result }
        let ordered = lessons.compactMap { lesson in
            lesson.startMinutes.map { (lesson: lesson, start: $0) }
        }.sorted { $0.start < $1.start }
        let result: (lesson: Lesson, isNow: Bool)?
        if let current = ordered.first(where: { $0.start <= minutes && ($0.lesson.endMinutes ?? -1) > minutes }) {
            result = (current.lesson, true)
        } else {
            result = ordered.first { $0.start > minutes }.map { ($0.lesson, false) }
        }
        nextLessonMemo = (minutes, result)
        return result
    }

    /// Предзагружает завтрашний день: вечером расписание на завтра открывается сразу, даже без сети.
    func timoraPrefetchTomorrow() async {
        guard !group.isEmpty else { return }
        let tomorrow = Calendar.current.date(byAdding: .day, value: 1, to: .timoraNow) ?? .timoraNow
        _ = try? await cachedLessons(for: tomorrow, group: group)
        // Вечером виджет показывает завтрашний день — отдаём его сразу, как загрузили.
        timoraPublishWidget()
    }

    /// Дни недели (пн–сб) для полосы выбора дня в расписании.
    var timoraVisibleWeek: [Date] {
        let calendar = Calendar.current
        return (0..<6).compactMap { offset in
            calendar.date(byAdding: .day, value: offset, to: visibleWeekStartDate)
        }
    }

    /// Главная на iPad: ближайший день с парами после сегодняшнего — из кэша, при нужде из сети. Неделя вперёд, без воскресений.
    func timoraLoadUpcomingDay() async {
        guard !group.isEmpty else {
            upcomingStudyDay = nil
            return
        }
        let targetGroup = group
        let generation = scheduleGeneration
        let calendar = Calendar.current
        let today = Date.timoraNow
        for offset in 1...7 {
            guard let day = calendar.date(byAdding: .day, value: offset, to: today),
                  calendar.component(.weekday, from: day) != 1 else { continue }
            let lessons: [Lesson]
            if let cached = lessonCacheRecord(for: scheduleCacheKey(for: day, group: targetGroup)),
               !isScheduleStale(cached, for: day) {
                lessons = cached.value
            } else if let fresh = try? await cachedLessons(for: day, group: targetGroup) {
                lessons = fresh
            } else {
                continue
            }
            guard !Task.isCancelled, scheduleGeneration == generation, group == targetGroup,
                  AppStore.isSameDay(today, .timoraNow) else { return }
            if !lessons.isEmpty {
                upcomingStudyDay = UpcomingStudyDay(date: day, lessons: lessons)
                return
            }
        }
        if !Task.isCancelled, scheduleGeneration == generation, AppStore.isSameDay(today, .timoraNow) {
            upcomingStudyDay = nil
        }
    }

    /// Доска «Неделя» на iPad: сперва кэш (доска появляется сразу), потом сеть — для дней, которых нет
    /// или которые устарели. Дни грузятся параллельно; повторные запросы склеиваются в `cachedLessons`.
    func timoraLoadWeekBoard(force: Bool = false) async {
        guard hasScheduleSource else {
            weekBoardDays = [:]
            weekBoardPending = []
            return
        }
        let days = timoraVisibleWeek
        let targetGroup = group
        let institution = currentInstitution.id
        let generation = scheduleGeneration
        var known: [String: [Lesson]] = [:]
        var missing: [Date] = []
        for day in days {
            if let cached = lessonCacheRecord(for: scheduleCacheKey(for: day, group: targetGroup)) {
                known[NSKDate.key(day)] = cached.value
                if force || isScheduleStale(cached, for: day) { missing.append(day) }
            } else {
                missing.append(day)
            }
        }
        weekBoardDays = known
        weekBoardPending = Set(missing.filter { known[NSKDate.key($0)] == nil }.map { NSKDate.key($0) })
        guard !missing.isEmpty else { return }
        await withTaskGroup(of: (String, [Lesson]?).self) { tasks in
            for day in missing {
                tasks.addTask { @MainActor [weak self] in
                    let lessons = try? await self?.cachedLessons(for: day, group: targetGroup, force: force)
                    return (NSKDate.key(day), lessons)
                }
            }
            for await (key, lessons) in tasks {
                guard !Task.isCancelled, scheduleGeneration == generation, group == targetGroup,
                      currentInstitution.id == institution, timoraVisibleWeek == days else {
                    tasks.cancelAll()
                    break
                }
                if let lessons { weekBoardDays[key] = lessons }
                weekBoardPending.remove(key)
            }
        }
    }
}

// MARK: - Расписание преподавателя (TeacherSchedule.swift)
extension AppStore {
    /// Есть что показывать в расписании: учебная группа или включённый режим преподавателя.
    var hasScheduleSource: Bool { !group.isEmpty || teacherSchedule.isActive }

    /// Сохраняет настройки режима и сразу перестраивает расписание на экранах, в виджете и в напоминаниях.
    func applyTeacherSchedule(_ settings: TeacherScheduleSettings) async {
        let next = TeacherScheduleSettings(enabled: settings.enabled,
                                           name: settings.name.trimmingCharacters(in: .whitespacesAndNewlines),
                                           studentGroup: settings.studentGroup.trimmingCharacters(in: .whitespacesAndNewlines))
        guard next != teacherSchedule else { return }
        let sourceChanged = next.cacheSuffix != teacherSchedule.cacheSuffix
        next.save()
        teacherSchedule = next
        guard sourceChanged else { return }
        // Новый источник — новое поколение запросов: ответы для прежнего источника не попадут на экран.
        cancelScheduleRequests()
        lessons = []
        todayLessons = []
        weekBoardDays = [:]
        homeState = .idle
        scheduleState = .idle
        async let today: Void = timoraLoadToday()
        async let day: Void = timoraLoadSelectedDay()
        _ = await (today, day)
        Task { await prefetchScheduleRange() }
        Task { await rescheduleReminders() }
    }

    /// День в режиме преподавателя: его пары и — если он учится — пары его группы, объединённые для него.
    func teacherSourceLessons(for date: Date, settings: TeacherScheduleSettings, institutionID: String,
                              force: Bool) async throws -> [Lesson] {
        let monday = AppStore.weekStart(for: date)
        async let week = sharedTeacherWeek(settings.name, weekOf: monday, institutionID: institutionID, force: force)
        let studying: [Lesson] = settings.studentGroup.isEmpty
            ? [] : try await api.lessons(for: date, group: settings.studentGroup, institutionID: institutionID)
        let teaching = TeacherSchedule.lessons(in: try await week, on: date)
        return TeacherSchedule.merge(teaching: teaching, studying: studying, teacher: settings.name,
                                     studentGroup: settings.studentGroup)
    }

    /// Несколько дней разом (предзагрузка): недели преподавателя и диапазон группы — по одному запросу.
    /// Дни, которых нет в ответе, предзагрузка догрузит по одному.
    func sourceLessonsRange(for days: [Date], group: String, institutionID: String, source: TeacherScheduleSettings,
                            api: AppAPI) async throws -> [Date: [Lesson]]? {
        guard source.isActive else { return try await api.lessonsRange(for: days, group: group, institutionID: institutionID) }
        var weeks: [Date: [ScheduleDay]] = [:]
        for monday in Set(days.map { AppStore.weekStart(for: $0) }) {
            weeks[monday] = try? await sharedTeacherWeek(source.name, weekOf: monday, institutionID: institutionID, force: false)
        }
        var studying: [Date: [Lesson]] = [:]
        if !source.studentGroup.isEmpty {
            studying = try await api.lessonsRange(for: days, group: source.studentGroup, institutionID: institutionID) ?? [:]
        }
        var result: [Date: [Lesson]] = [:]
        for day in days {
            guard let week = weeks[AppStore.weekStart(for: day)] else { continue }
            if !source.studentGroup.isEmpty, studying[day] == nil { continue }
            result[day] = TeacherSchedule.merge(teaching: TeacherSchedule.lessons(in: week, on: day),
                                                studying: studying[day] ?? [], teacher: source.name,
                                                studentGroup: source.studentGroup)
        }
        return result
    }

    /// Неделя преподавателя: из кэша (тот же, что у экрана «Преподаватели»), иначе один общий запрос на всех,
    /// кто просит эту неделю. Сеть недоступна — устаревшая копия лучше пустого дня.
    private func sharedTeacherWeek(_ name: String, weekOf monday: Date, institutionID: String,
                                   force: Bool) async throws -> [ScheduleDay] {
        let key = "\(institutionID)|\(name.lowercased())|\(DateFormatter.cacheDate.string(from: monday))"
        if !force, let cached = teacherWeekRecord(for: key), !cached.isExpired { return cached.value }
        let task: Task<[ScheduleDay], Error>
        if let running = teacherWeekRequests[key] {
            task = running
        } else {
            let api = api
            task = Task { try await api.teacherWeek(for: name, weekOf: monday) }
            teacherWeekRequests[key] = task
        }
        do {
            let days = try await task.value
            if teacherWeekRequests[key] == task { teacherWeekRequests[key] = nil }
            storeTeacherWeek(days, key: key)
            trimTeacherWeekCache()
            return days
        } catch {
            if teacherWeekRequests[key] == task { teacherWeekRequests[key] = nil }
            if !(error is CancellationError), let stale = teacherWeekRecord(for: key) { return stale.value }
            throw error
        }
    }
}

// MARK: - Timora: преподаватели
extension AppStore {
    /// Список преподавателей вуза (кэшируется на 6 часов, как и раньше).
    func timoraLoadTeachers(force: Bool = false) async {
        guard teachersAvailable else {
            teachersLoadingMessage = "Для этого учебного заведения список преподавателей пока недоступен"
            return
        }
        if teachers.isEmpty { teachersLoadingMessage = "Загружаем преподавателей..." }
        do {
            teachers = try await cachedTeachers(force: force)
            teachersLoadingMessage = teachers.isEmpty ? "Преподаватели не найдены" : ""
        } catch {
            teachersLoadingMessage = teachers.isEmpty
                ? TimoraErrorText.describe(error)
                : "Преподаватели из кэша"
        }
    }
}

/// Ближайший учебный день после сегодняшнего — превью на главной iPad.
struct UpcomingStudyDay {
    let date: Date
    let lessons: [Lesson]

    /// «Завтра» или «Понедельник, 19 октября».
    var title: String {
        Calendar.current.isDateInTomorrow(date)
            ? "Завтра"
            : DateFormatter.timoraFullDay.string(from: date).capitalizedFirst
    }
}
