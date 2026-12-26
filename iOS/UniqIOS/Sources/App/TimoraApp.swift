import OSLog
import BackgroundTasks
import SwiftUI

@main
struct TimoraApp: App {
    @UIApplicationDelegateAdaptor(PushAppDelegate.self) private var pushDelegate
    @State private var store = AppStore(api: NativeAPI())
    @StateObject private var session = TimoraSession(auth: LocalAuthService())
    @StateObject private var router = TimoraRouter()
    /// Посещаемость и заметки — общие с мини-аппами, живут отдельно от AppStore,
    /// чтобы их обновления не перерисовывали остальные экраны.
    @StateObject private var attendance = AttendanceStore()
    @StateObject private var notes = NotesStore()
    @Environment(\.scenePhase) private var scenePhase
    @AppStorage(AppearanceMode.storageKey) private var appearance = AppearanceMode.system.rawValue

    init() {
        // Пояс вуза — до любых дат: «сегодня» и запросы расписания считаются в нём (TimoraZone).
        TimoraZone.applyStored()
        // Язык интерфейса: выбор из профиля или язык телефона. До первого экрана — иначе он мигнёт по-русски.
        TimoraDesign.registerDefault()
        Tr.start()
        RemoteSubjects.install()
        TimoraAppearance.apply()
        LegacyDataCleanup.run()
        ProtectedFileCache.upgradeStrictProtection()
        // Падения и зависания — на сервер (MetricKit). В тестах не подписываемся: там нет настоящих отчётов.
        if !Self.isUnitTestHost { CrashReporter.shared.start(api: NativeAPI()) }
    }

    /// Приложение запущено хостом для unit-тестов. Тогда оно не открывает экраны и не ходит
    /// на боевой сервер: иначе стартовые запросы получали настоящий токен сессии прямо во время
    /// тестов (тест подменяет сеть и ждал свой токен — падал через раз) и плодили на сервере
    /// лишние сессии устройств, которые попадали в статистику.
    private static let isUnitTestHost = ProcessInfo.processInfo.environment["XCTestConfigurationFilePath"] != nil

    var body: some Scene {
        WindowGroup {
            if Self.isUnitTestHost {
                Color.clear
            } else {
                appContent
            }
        }
        .commands { keyboardCommands }
        // Фоновое обновление виджета: iOS иногда будит приложение, оно освежает сегодня и завтра и
        // пересобирает снимок — виджет не застывает на дне последнего открытия приложения.
        .backgroundTask(.appRefresh(WidgetRefresh.identifier)) {
            WidgetRefresh.schedule()
            await store.refreshForWidget()
        }
    }

    /// iPad с клавиатурой: разделы и расписание без касаний. Зажатый ⌘ показывает этот список.
    private var ready: Bool { session.isAuthenticated && !store.group.isEmpty }

    @CommandsBuilder
    private var keyboardCommands: some Commands {
        CommandMenu(Tr.t("Разделы")) {
            ForEach(TimoraTab.allCases) { tab in
                Button(tab.title) { router.tab = tab }
                    .keyboardShortcut(KeyEquivalent(Character("\(tab.rawValue + 1)")), modifiers: .command)
                    .disabled(!ready)
            }
            Divider()
            Button("Карта") { router.showsMap = true }
                .keyboardShortcut("m", modifiers: [.command, .shift])
                .disabled(!ready)
        }
        CommandMenu(Tr.t("Расписание")) {
            scheduleCommands.disabled(!ready)
        }
    }

    @ViewBuilder
    private var scheduleCommands: some View {
        Group {
            Button("Сегодня") { openSchedule { await store.timoraGoToToday() } }
                .keyboardShortcut("t", modifiers: .command)
            Button("Предыдущий день") { openSchedule { await store.timoraSelectDate(shifted(days: -1)) } }
                .keyboardShortcut(.leftArrow, modifiers: .command)
            Button("Следующий день") { openSchedule { await store.timoraSelectDate(shifted(days: 1)) } }
                .keyboardShortcut(.rightArrow, modifiers: .command)
            Button("Предыдущая неделя") { openSchedule { await store.timoraShiftWeek(by: -1) } }
                .keyboardShortcut(.leftArrow, modifiers: [.command, .option])
            Button("Следующая неделя") { openSchedule { await store.timoraShiftWeek(by: 1) } }
                .keyboardShortcut(.rightArrow, modifiers: [.command, .option])
            Divider()
            Button("Обновить") {
                openSchedule {
                    await store.invalidateSchedule()
                    await store.timoraLoadWeekBoard(force: true)
                }
            }
            .keyboardShortcut("r", modifiers: .command)
        }
    }

    /// Команды расписания открывают его вкладку — иначе день менялся бы незаметно.
    private func openSchedule(_ action: @escaping @MainActor () async -> Void) {
        router.tab = .schedule
        Task { await action() }
    }

    private func shifted(days: Int) -> Date {
        Calendar.current.date(byAdding: .day, value: days, to: store.selectedDate) ?? store.selectedDate
    }

    private var appContent: some View {
        RootView()
            .modifier(HolidayCalendarMonitor())
            .environment(store)
            .environmentObject(session)
            .environmentObject(router)
            .environmentObject(attendance)
            .environmentObject(notes)
            .onOpenURL { router.schedule($0) }
            .environment(\.timoraServices, TimoraServices.shared)
            // Системные элементы (выбор даты, названия месяцев) говорят на языке интерфейса.
            .environment(\.locale, Tr.locale)
            // Палитра Timora адаптивная (см. TimoraTheme): по умолчанию приложение следует
            // телефону, а в настройках можно выбрать всегда светлую или тёмную тему.
            .tint(Timora.Color.ink)
            .onAppear { AppearanceMode.apply() }
            .onChange(of: appearance) { _, _ in AppearanceMode.apply() }
            .onChange(of: scenePhase) { _, phase in
                switch phase {
                case .active:
                    // Процесс мог быть запущен в фоне на заблокированном телефоне (обновление виджета):
                    // пароль ЭИОС и приватные оценки тогда не читались.
                    store.unlockProtectedData()
                    AppearanceMode.apply()
                    AppLock.shared.didBecomeActive()
                case .background:
                    AppLock.shared.didEnterBackground()
                    WidgetRefresh.schedule()
                default:
                    break
                }
            }
            // Блокировка приложения (Face ID / код телефона), если её включили в настройках.
            .overlay {
                if AppLock.shared.isLocked {
                    AppLockView(lock: AppLock.shared)
                        .transition(.opacity)
                }
            }
            .animation(.easeInOut(duration: 0.2), value: AppLock.shared.isLocked)
            // Когда включена блокировка, скрываем данные и в системном переключателе.
            .overlay {
                if scenePhase != .active && AppLock.shared.enabled {
                    ZStack {
                        Timora.Color.background.ignoresSafeArea()
                        Text("Timora")
                            .font(Timora.Font.custom(28, .bold))
                            .foregroundStyle(Timora.Color.ink)
                    }
                    .accessibilityHidden(true)
                }
            }
            .task {
                store.unlockProtectedData()
                store.timoraBootstrap()
                store.startClock()
                // Стартовый экран разбираем до сетевых вызовов: иначе вкладки успевают
                // появиться и забрать пустой маршрут, а ссылка приходит уже после них.
                // Задаётся при запуске — удобно для UI-тестов и отладки
                // (`xcrun simctl launch … -timora.openURL "timora://map"`).
                if let launch = UserDefaults.standard.string(forKey: "timora.openURL"),
                   let url = URL(string: launch) {
                    router.schedule(url)
                }
                #if DEBUG
                // Тот же приём, что и выше: запуск в нужном состоянии для UI-проверок.
                // `xcrun simctl launch … -timora.debugAccount guest`
                if UserDefaults.standard.string(forKey: "timora.debugAccount") == "guest",
                   !session.isAuthenticated {
                    await session.completeGuestSignIn()
                }
                // Демо-аккаунт App Review (офлайн, вымышленные данные) — для проверки экранов и скриншотов iPad.
                if UserDefaults.standard.string(forKey: "timora.debugAccount") == "demo",
                   !session.isAuthenticated,
                   await store.saveCredentials(login: ReviewDemo.login, password: ReviewDemo.password) {
                    await session.completeEIOSSignIn(login: ReviewDemo.login)
                    _ = session.saveProfile(firstName: "Иван", lastName: "Иванов")
                }
                #endif
                // Токен устройства: дальше запросы идут с ним, а не с общим ключом.
                // Смена сети (VPN, Wi-Fi ↔ сотовая) — свежие соединения и выбор сервера заново.
                NetworkWatcher.start()
                await TimoraEndpoints.prepareForLaunch()
                await SessionToken.ensure()
                PushManager.shared.configure()
            }
    }
}

/// Сервисы, у которых нет собственного состояния: привязка Telegram и ВК, справочник мест.
final class TimoraServices {
    static let shared = TimoraServices()

    let telegram: TelegramLinkService = BackendTelegramLinkService(network: .telegram)
    let vk: TelegramLinkService = BackendTelegramLinkService(network: .vk)
    /// Места, карта города и маршруты — с нашего бэкенда (данные OpenStreetMap).
    let places: CampusPlaceService = BackendCampusPlaceService()
}

private struct TimoraServicesKey: EnvironmentKey {
    static let defaultValue = TimoraServices.shared
}

extension EnvironmentValues {
    var timoraServices: TimoraServices {
        get { self[TimoraServicesKey.self] }
        set { self[TimoraServicesKey.self] = newValue }
    }
}

/// Тема оформления из настроек. По умолчанию — как на телефоне. Хранится на устройстве:
/// у мини-аппов свой выбор, там «Системная» — как в мессенджере.
enum AppearanceMode: String, CaseIterable, Identifiable {
    case system, light, dark

    static let storageKey = "timora.appearance"

    var id: String { rawValue }

    var title: String {
        switch self {
        case .system: return "Системная"
        case .light: return "Светлая"
        case .dark: return "Тёмная"
        }
    }

    var subtitle: String {
        switch self {
        case .system: return "Как в настройках \(TimoraDevice.genitive)"
        case .light: return "Всегда светлая"
        case .dark: return "Всегда тёмная"
        }
    }

    var interfaceStyle: UIUserInterfaceStyle {
        switch self {
        case .system: return .unspecified
        case .light: return .light
        case .dark: return .dark
        }
    }

    static var current: AppearanceMode {
        AppearanceMode(rawValue: UserDefaults.standard.string(forKey: storageKey) ?? "") ?? .system
    }

    /// Тему задаём окнам, а не через `.preferredColorScheme`: тот не всегда возвращает
    /// «Системную» без перезапуска, а окно передаёт тему и листам, и алертам.
    @MainActor
    static func apply(_ mode: AppearanceMode = .current) {
        for scene in UIApplication.shared.connectedScenes {
            (scene as? UIWindowScene)?.windows.forEach { $0.overrideUserInterfaceStyle = mode.interfaceStyle }
        }
    }
}

/// Общая настройка системных контейнеров под дизайн Timora.
enum TimoraAppearance {
    static func apply() {
        // Цвета берём динамическими: UIKit-оформление настраивается один раз при
        // запуске, и статический снимок остался бы светлым после смены темы.
        let surface = UIColor { $0.userInterfaceStyle == .dark ? UIColor(hex: 0x17171A) : .white }
        let border = UIColor { $0.userInterfaceStyle == .dark ? UIColor(hex: 0x2B2B32) : UIColor(hex: 0xE2E2E4) }
        let ink = UIColor { $0.userInterfaceStyle == .dark ? UIColor(hex: 0xF2F2F4) : UIColor(hex: 0x141414) }

        let tabBar = UITabBarAppearance()
        tabBar.configureWithOpaqueBackground()
        tabBar.backgroundColor = surface
        tabBar.shadowColor = border
        UITabBar.appearance().standardAppearance = tabBar
        UITabBar.appearance().scrollEdgeAppearance = tabBar

        let navigationBar = UINavigationBarAppearance()
        navigationBar.configureWithTransparentBackground()
        navigationBar.backgroundColor = .clear
        navigationBar.shadowColor = .clear
        navigationBar.titleTextAttributes = [.foregroundColor: ink]
        navigationBar.largeTitleTextAttributes = [.foregroundColor: ink]
        UINavigationBar.appearance().standardAppearance = navigationBar
        UINavigationBar.appearance().scrollEdgeAppearance = navigationBar
        UINavigationBar.appearance().compactAppearance = navigationBar
    }
}


/// Запрос фонового обновления для виджета (BGAppRefreshTask). Когда именно разбудить, решает iOS;
/// просим не раньше чем через час — чаще расписание не меняется, а частые запросы система всё равно урежет.
enum WidgetRefresh {
    static let identifier = "ru.timora.ios.widget-refresh"

    static func schedule() {
        let request = BGAppRefreshTaskRequest(identifier: identifier)
        request.earliestBeginDate = Date(timeIntervalSinceNow: 3600)
        do {
            try BGTaskScheduler.shared.submit(request)
        } catch {
            Logger(subsystem: "ru.timora.ios", category: "widget-refresh")
                .error("Фоновое обновление не запланировано: \((error as NSError).code)")
        }
    }
}
