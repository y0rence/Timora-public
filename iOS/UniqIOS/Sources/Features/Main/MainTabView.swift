import SwiftUI

/// Основные вкладки Timora. Все второстепенные экраны открываются
/// через NavigationStack внутри своей вкладки, а не как отдельные табы.
enum TimoraTab: Int, CaseIterable, Identifiable {
    case home = 0
    case schedule = 1
    case study = 2
    /// Помощник Mind (бета): появляется перед профилем, только если его включили в настройках.
    case mind = 4
    case profile = 3

    var id: Int { rawValue }

    var title: String {
        switch self {
        case .home: return "Главная"
        case .schedule: return "Расписание"
        case .study: return "Учёба"
        case .mind: return "Mind"
        case .profile: return "Профиль"
        }
    }

    /// Код для статистики экранов (одинаковый на всех платформах).
    var screenCode: String {
        switch self {
        case .home: return "home"
        case .schedule: return "schedule"
        case .study: return "study"
        case .mind: return "mind"
        case .profile: return "profile"
        }
    }

    var systemImage: String {
        switch self {
        case .home: return "house"
        case .schedule: return "calendar"
        case .study: return "book"
        case .mind: return "sparkles"
        case .profile: return "person"
        }
    }

    /// Значок вкладки картинкой из ассетов — для вкладок со своим знаком (у Mind это «m»).
    /// В системном таб-баре значок может быть только системным символом или картинкой.
    var imageName: String? {
        switch self {
        case .mind: return "MindMark"
        default: return nil
        }
    }
}

struct MainTabView: View {
    @Environment(AppStore.self) private var store
    @EnvironmentObject private var router: TimoraRouter
    @EnvironmentObject private var attendance: AttendanceStore
    @EnvironmentObject private var notes: NotesStore
    @Environment(\.scenePhase) private var scenePhase
    /// iPad во весь экран или широкой частью Split View: всегда нижняя капсула и колонки на экранах.
    @Environment(\.horizontalSizeClass) private var sizeClass
    /// Когда последний раз подтягивали посещаемость и заметки: при запуске «экран появился»
    /// и «приложение стало активным» приходят вместе — второй запрос не нужен.
    @State private var sharedLoadedAt = Date.distantPast
    @State private var sharedLoadedScope: String?
    @State private var mindEditing = false

    private var selectedTab: TimoraTab {
        router.tab == .mind && !store.mindEnabled ? .home : router.tab
    }

    private var selection: Binding<TimoraTab> {
        Binding(get: { selectedTab }, set: { router.tab = $0 })
    }

    private var isClassic: Bool { store.tabBarStyleMode == .classic }
    private var isEditingMind: Bool { selectedTab == .mind && mindEditing }
    private var showsGlassTabBar: Bool { !isClassic && !isEditingMind }

    private var sharedScope: String { "\(store.currentInstitution.id)|\(store.group)" }

    var body: some View {
        content
            .tint(Timora.Color.ink)
            .timoraDebugScreens(router)
            // Карта открывается поверх вкладок — по ссылке timora://map и из FAQ.
            .fullScreenCover(isPresented: $router.showsMap) {
                NavigationStack {
                    CampusMapView(presentation: .full)
                        .toolbar {
                            ToolbarItem(placement: .topBarLeading) {
                                Button("Закрыть") { router.showsMap = false }
                            }
                        }
                }
            }
            // «Мои справки» — по нажатию на виджет справок.
            .sheet(isPresented: $router.showsCertificates) {
                NavigationStack {
                    DesignedCertificatesView()
                        .toolbar {
                            ToolbarItem(placement: .topBarLeading) {
                                Button("Закрыть") { router.showsCertificates = false }
                            }
                        }
                }
            }
            // «Войти через Timora»: стороннее приложение просит доступ — студент решает здесь.
            .sheet(item: $router.connectRequest) { request in
                NavigationStack { ConnectConsentView(code: request.code) }
            }
            .task {
                // Ссылка могла прийти до появления вкладок — применяем её здесь.
                router.applyPending()
                await store.timoraLoadStudy()
            }
            .task(id: store.clockScheduleDay) {
                await store.timoraLoadToday()
                guard !Task.isCancelled else { return }
                await store.timoraPrefetchTomorrow()
            }
            // Посещаемость и заметки — после расписания и при смене вуза или группы.
            .task(id: sharedScope) {
                await loadSharedFeatures()
            }
            .onChange(of: scenePhase) { _, phase in
                guard phase == .active else { return }
                Task { await loadSharedFeatures(refresh: true) }
            }
            // Выключили Mind в настройках, пока открыта его вкладка, — возвращаемся на главную.
            .onChange(of: store.mindEnabled) { _, on in
                if !on, router.tab == .mind { router.tab = .home }
            }
            // Включили или выключили VPN, сменили Wi-Fi на сотовую: на экране остаётся сохранённое,
            // свежее подтягивается по новой сети.
            .onReceive(NotificationCenter.default.publisher(for: NetworkWatcher.changed)) { _ in
                Task { await store.revalidateAfterNetworkChange() }
            }
            .onChange(of: router.tab, initial: true) { _, requested in
                if requested != selectedTab { router.tab = selectedTab }
            }
            .onChange(of: selectedTab, initial: true) { _, tab in
                if tab != .mind { mindEditing = false }
                store.trackScreen(tab.screenCode)
            }
    }

    /// Роль и отметки (СибГУТИ), личные заметки. На новом устройстве заметки включаются сами,
    /// если они уже есть в аккаунте, — как в мини-аппе.
    private func loadSharedFeatures(refresh: Bool = false) async {
        let scope = sharedScope
        if refresh, sharedLoadedScope == scope, Date().timeIntervalSince(sharedLoadedAt) < 20 { return }
        if sharedLoadedScope != scope {
            attendance.reset()
            sharedLoadedScope = scope
        }
        sharedLoadedAt = Date()
        let institution = store.currentInstitution.id, group = store.group
        if institution == AcademicInstitution.sibsutisID {
            await attendance.loadRoles()
            guard !Task.isCancelled, scope == sharedScope else { return }
            await attendance.loadToday(force: refresh)
        }
        guard !Task.isCancelled, scope == sharedScope, !group.isEmpty else { return }
        if UserDefaults.standard.string(forKey: NotesStore.enabledKey) == nil, !refresh {
            let count = await notes.serverCount(institution: institution, group: group)
            guard !Task.isCancelled, scope == sharedScope else { return }
            notes.adoptServerNotes(count: count, institution: institution, group: group)
        } else {
            notes.load(institution: institution, group: group, force: refresh)
        }
    }

    private var content: some View {
        GeometryReader { proxy in
            ZStack(alignment: .bottom) {
                tabView
                    .environment(\.timoraContentWidth, sizeClass == .regular ? proxy.size.width : nil)
                if showsGlassTabBar {
                    LiquidGlassTabBar(tabs: store.visibleTabs, selection: selection,
                                      isDynamic: store.tabBarStyleMode == .dynamicLiquidGlass)
                        .frame(maxWidth: sizeClass == .regular ? TimoraLayout.tabBarMaxWidth : .infinity)
                        .ignoresSafeArea(.keyboard)
                }
            }
        }
    }

    // Системный контейнер держит навигацию каждой вкладки и показывает одну страницу.
    // Видимую нижнюю панель выбирает настройка, раскладка экранов остаётся адаптивной.
    private var tabView: some View {
        TabView(selection: selection) {
            ForEach(store.visibleTabs) { tab in
                tabPage(tab)
                    .environment(\.horizontalSizeClass, sizeClass)
                    .environment(\.timoraHolidayVisible, selectedTab == tab)
                    .safeAreaInset(edge: .bottom, spacing: 0) {
                        if showsGlassTabBar {
                            Color.clear.frame(height: max(0, store.tabBarStyleMode.reservedHeight - 40))
                        }
                    }
                    .toolbar(isClassic && !isEditingMind ? .visible : .hidden, for: .tabBar)
                    .tag(tab)
                    .tabItem {
                        if let imageName = tab.imageName {
                            Label(tab.title, image: imageName)
                        } else {
                            Label(tab.title, systemImage: tab.systemImage)
                        }
                    }
            }
        }
        .environment(\.horizontalSizeClass, .compact)
    }

    @ViewBuilder
    private func tabPage(_ tab: TimoraTab) -> some View {
        if tab == .profile {
            ProfileSplitView().environment(\.timoraHolidayTab, .profile)
        } else {
            NavigationStack {
                switch tab {
                case .home: DesignedHomeView(openTab: { router.tab = $0 })
                case .schedule: DesignedScheduleView()
                case .study: DesignedStudyView()
                case .mind:
                    MindView(isActive: selectedTab == .mind, onEditingChanged: { mindEditing = $0 })
                case .profile: EmptyView()
                }
            }
            .environment(\.timoraHolidayTab, tab)
        }
    }

}
