import SwiftUI

enum ProfileTopic: String, CaseIterable, Identifiable {
    case attendance, schedule, notifications, widgets, appearance, privacy, connections, friends, services, about

    var id: String {
        switch self {
        case .schedule, .notifications, .widgets, .appearance, .about: return "settings-\(rawValue)"
        case .privacy: return "settings-data"
        default: return rawValue
        }
    }

    private var label: (title: String, subtitle: String, icon: String, keywords: String) {
        switch self {
        case .attendance: return ("Посещаемость", "Отметки на парах и подтверждение роли", "person.crop.circle.badge.checkmark", "отмечаться отметить геолокация код журнал староста пропуск")
        case .schedule: return ("Учёба и расписание", "Вуз, группа, окна и заметки", "calendar", "университет сменить занятия преподаватель")
        case .notifications: return ("Уведомления", "Пары, оценки и дедлайны", "bell", "пуш напоминания звонок")
        case .widgets: return ("Виджеты и календарь", "Расписание на экране «Домой» и в календаре", "square.grid.2x2", "виджет ipad экран завтра системный")
        case .appearance: return ("Оформление", "Тема, язык, анимации и панель вкладок", "paintbrush", "светлая тёмная темная цвет дизайн язык")
        case .privacy: return ("Приватность и данные", "Кэш, безопасность и удаление данных", "lock.shield", "память пароль очистить конфиденциальность биометрия")
        case .connections: return ("Подключения", "Способы входа, мессенджеры и ЭИОС", "link", "apple google яндекс telegram телеграм вконтакте аккаунт доступ привязать отвязать")
        case .friends: return ("Друзья", "Пользователи, заявки и расписание друзей", "person.2", "найти поиск добавить люди пользователь избранные id")
        case .services: return ("Сервисы университета", "Карта, справки и кабинет старосты", "building.columns", "помощь faq журнал аудитория поддержка преподаватель")
        case .about: return ("О Timora", "Подключение, сервер, реклама и версия", "info.circle", "vpn впн сеть регион реклама помощь обновление")
        }
    }

    var title: String { label.title }
    var subtitle: String { label.subtitle }
    var icon: String { label.icon }
    private static let commonWords: Set<String> = ["как", "где", "мне", "меня", "в", "на", "по", "для", "включить", "отключить"]

    func matches(_ query: String) -> Bool {
        let fields = label
        let text = "\(fields.title) \(fields.subtitle) \(fields.keywords) \(Tr.t(fields.title)) \(Tr.t(fields.subtitle))"
        return query.split(whereSeparator: \.isWhitespace)
            .filter { !Self.commonWords.contains($0.lowercased()) }
            .allSatisfy { text.localizedStandardContains($0) }
    }
}

/// Единственный экран профиля в приложении: аккаунт, подключения и сервисы.
struct ProfileView: View {
    @Environment(AppStore.self) private var store
    @EnvironmentObject private var session: TimoraSession
    @EnvironmentObject private var attendance: AttendanceStore
    @EnvironmentObject private var notes: NotesStore
    @Environment(\.scenePhase) private var scenePhase
    @Environment(\.openURL) private var openURL
    @EnvironmentObject private var router: TimoraRouter

    @State private var confirmSignOut = false
    @State private var query = ""
    @FocusState private var searchFocused: Bool
    /// Аватар держим в состоянии: чтение файла в теле view било бы по производительности.
    @State private var avatar: UIImage?
    @State private var avatarVersion = UUID()

    var body: some View {
        ScrollView {
            LazyVStack(alignment: .leading, spacing: Timora.Spacing.xl) {
                TimoraScreenTitle(title: "Профиль")
                searchField
                if query.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
                    accountSection
                    profileSections
                    signOutButton
                } else {
                    searchResults
                }
            }
            .timoraScreenPadding()
            .padding(.vertical, Timora.Spacing.l)
        }
        .scrollDismissesKeyboard(.interactively)
        .timoraScreenBackground()
        .toolbar(.hidden, for: .navigationBar)
        .timoraStatusBarFade()
        .task(id: avatarVersion) {
            let image = await Task.detached(priority: .utility) { ProfileAvatar.load() }.value
            if !Task.isCancelled { avatar = image }
        }
        .onChange(of: scenePhase) { _, phase in
            if phase == .active { avatarVersion = UUID() }
        }
        .onReceive(NotificationCenter.default.publisher(for: ProfileSync.avatarChanged)) { _ in
            avatarVersion = UUID()
        }
        .confirmationDialog("Выйти из аккаунта?", isPresented: $confirmSignOut, titleVisibility: .visible) {
            Button("Выйти", role: .destructive) {
                AccountErasure.signOut(store: store, session: session, attendance: attendance, notes: notes)
            }
            Button("Выйти и удалить аккаунт", role: .destructive) {
                Task {
                    _ = await AccountErasure.deleteAccount(store: store, session: session, attendance: attendance, notes: notes)
                }
            }
            Button("Отмена", role: .cancel) { }
        } message: {
            Text("«Выйти» очистит данные на устройстве. «Удалить аккаунт» дополнительно сотрёт профиль и привязки на сервере — восстановить их будет нельзя.")
        }
    }


    private var accountSection: some View {
        VStack(alignment: .leading, spacing: 0) {
            ProfileLink(id: "account") { EditProfileView() } label: { accountCard }
                .buttonStyle(.plain)

            if let warning = session.providerWarning {
                ProfileLink(id: "telegram") { TelegramConnectionView() } label: {
                    TimoraOfflineNotice(message: warning)
                }
                .buttonStyle(.plain)
                .padding(.top, Timora.Spacing.m)
            }
        }
    }

    private var searchField: some View {
        HStack(spacing: Timora.Spacing.s) {
            Image(systemName: "magnifyingglass")
                .foregroundStyle(Timora.Color.inkSecondary)
                .accessibilityHidden(true)
            TextField(Tr.t("Поиск по профилю"), text: $query)
                .autocorrectionDisabled()
                .focused($searchFocused)
                .submitLabel(.search)
                .onSubmit { searchFocused = false }
                .accessibilityIdentifier("profile.search")
            if !query.isEmpty {
                Button("Очистить поиск", systemImage: "xmark.circle.fill") { query = "" }
                    .labelStyle(.iconOnly)
                    .buttonStyle(.plain)
            }
        }
        .padding(.horizontal, Timora.Spacing.l)
        .frame(minHeight: 48)
        .timoraCard(radius: Timora.Radius.control)
    }

    private var topics: [ProfileTopic] {
        ProfileTopic.allCases.filter { $0 != .attendance || showsAttendance }
    }

    private var matchingTopics: [ProfileTopic] { topics.filter { $0.matches(query) } }

    private var searchResults: some View {
        Group {
            if matchingTopics.isEmpty {
                TimoraEmptyState(icon: "magnifyingglass", title: "Ничего не найдено",
                                 message: "Попробуйте «посещаемость», «группа» или «виджеты».")
            } else {
                SettingsGroup(title: "Результаты поиска") {
                    topicRows(matchingTopics)
                }
            }
        }
    }

    private var profileSections: some View {
        Group {
            if showsAttendance { AttendanceProfileSection(compact: true) }
            SettingsGroup(title: "Настройки") {
                topicRows([.schedule, .notifications, .widgets, .appearance, .privacy])
            }
            SettingsGroup(title: "Аккаунт и сервисы") {
                topicRows([.connections, .friends, .services, .about])
            }
        }
    }

    private func topicRows(_ topics: [ProfileTopic]) -> some View {
        ForEach(topics) { topic in
            if topic != topics.first { SettingsDivider() }
            ProfileLink(id: topic.id, onOpen: { searchFocused = false }) { destination(topic) } label: {
                SettingsRow(title: topic.title, subtitle: topic.subtitle,
                            systemImage: topic.icon, chevron: true)
            }
            .buttonStyle(.plain)
        }
    }

    @ViewBuilder
    private func destination(_ topic: ProfileTopic) -> some View {
        switch topic {
        case .attendance: ProfileSectionPage(title: topic.title) { AttendanceProfileSection() }
        case .connections: ProfileConnectionsView()
        case .friends: FriendsView()
        case .services:
            ProfileSectionPage(title: topic.title) {
                StarostaApplyCard()
                if store.currentInstitution.id == AcademicInstitution.sibsutisID { TeacherProfileSection() }
                serviceGroup
            }
        case .schedule: SettingsView(focus: .schedule)
        case .notifications: SettingsView(focus: .notifications)
        case .widgets: SettingsView(focus: .widgets)
        case .appearance: SettingsView(focus: .appearance)
        case .privacy: SettingsView(focus: .data)
        case .about: SettingsView(focus: .about)
        }
    }

    private var serviceGroup: some View {
        SettingsGroup(title: "Сервисы") {
            if store.eiosAvailable {
                ProfileLink(id: "faq") { FAQView() } label: {
                    SettingsRow(title: "FAQ и полезное", subtitle: "Корпуса, общежития и службы",
                                systemImage: "questionmark.circle", chevron: true)
                }
                .buttonStyle(.plain)
                SettingsDivider()
                // Карта корпусов — вкладка-оверлей приложения (router), тот же вход, что и «На карте» в паре.
                Button { router.showsMap = true } label: {
                    SettingsRow(title: "Карта университета", subtitle: "Корпуса, аудитории и места",
                                systemImage: "map", chevron: true)
                }
                .buttonStyle(.plain)
                SettingsDivider()
                ProfileLink(id: "certificates") { CertificatesView() } label: {
                    SettingsRow(title: "Заказать справку", subtitle: "Справки об обучении и другие документы",
                                systemImage: "doc.text", chevron: true)
                }
                .buttonStyle(.plain)
            } else {
                // Карта корпусов и заказ справок сделаны под СибГУТИ — для остальных
                // вузов это появится вместе с их ЭИОС.
                ComingSoonRow(title: "FAQ и полезное", subtitle: "Корпуса, общежития и карта \(store.currentInstitution.title)",
                              systemImage: "questionmark.circle")
                SettingsDivider()
                ComingSoonRow(title: "Заказать справку", subtitle: "Справки об обучении и другие документы",
                              systemImage: "doc.text")
            }
            SettingsDivider()
            Button { openURL(AppConfig.supportURL) } label: {
                SettingsRow(title: "Обращения и поддержка", subtitle: "Написать команде Timora в Telegram",
                            systemImage: "lifepreserver", external: true)
            }
            .buttonStyle(.plain)
        }
    }

    private var signOutButton: some View {
        Button {
            confirmSignOut = true
        } label: {
            Text("Выйти из аккаунта")
                .font(Timora.Font.headline)
                .foregroundStyle(Timora.Color.critical)
                .frame(maxWidth: .infinity)
                .frame(height: Timora.Size.control)
                .timoraCard(radius: Timora.Radius.control)
        }
        .buttonStyle(.plain)
        .disabled(session.isBusy)
    }

    private var accountCard: some View {
        HStack(spacing: Timora.Spacing.l) {
            Group {
                if let avatar {
                    Image(uiImage: avatar)
                        .resizable()
                        .scaledToFill()
                } else {
                    Text(session.initials)
                        .font(Timora.Font.custom(22, .semibold))
                        .foregroundStyle(Timora.Color.onInk)
                        .background(Timora.Color.ink)
                }
            }
            .frame(width: 57, height: 57)
            .background(Timora.Color.ink)
            .clipShape(Circle())

            VStack(alignment: .leading, spacing: 3.5) {
                HStack(spacing: 5) {
                    Text(session.displayName)
                        .font(Timora.Font.custom(19.5, .bold))
                        .foregroundStyle(Timora.Color.ink)
                    if showsAttendance { VerifyBadge(badge: attendance.roles.badge, size: 16) }
                }
                Text(store.group.isEmpty ? "Группа не выбрана" : "Группа \(store.group)")
                    .font(Timora.Font.callout)
                    .foregroundStyle(Timora.Color.inkSecondary)
                if !accountSubtitle.isEmpty {
                    Text(accountSubtitle)
                        .font(Timora.Font.caption)
                        .foregroundStyle(Timora.Color.inkTertiary)
                        .lineLimit(1)
                }
                // Гостю — ненавязчивое объяснение, зачем вообще нужен аккаунт.
                if session.provider == .guest {
                    Text("Сохраните данные, чтобы не потерять доступ")
                        .font(Timora.Font.caption)
                        .foregroundStyle(Timora.Color.inkSecondary)
                        .fixedSize(horizontal: false, vertical: true)
                }
            }
            Spacer(minLength: 0)
            Image(systemName: "chevron.right")
                .font(.system(size: 12, weight: .semibold))
                .foregroundStyle(Timora.Color.inkTertiary)
        }
        .padding(Timora.Spacing.l)
        .frame(maxWidth: .infinity, alignment: .leading)
        .timoraCard(radius: Timora.Radius.card, shadow: true)
        .accessibilityElement(children: .combine)
        .accessibilityHint("Изменить имя, фото и группу")
    }
}

extension ProfileView {
    /// Посещаемость — только у СибГУТИ (сервер решает, доступна ли она).
    var showsAttendance: Bool {
        store.currentInstitution.id == AcademicInstitution.sibsutisID
            && (attendance.roles.available || !attendance.rolesLoaded || attendance.rolesError != nil)
    }

    /// «@username · ID 1042» — короткий номер нужен старосте и поддержке.
    var accountSubtitle: String {
        [session.providerSubtitle, showsAttendance && attendance.roles.number > 0 ? "ID \(attendance.roles.number)" : ""]
            .filter { !$0.isEmpty }.joined(separator: " · ")
    }
}

struct ProfileSectionPage<Content: View>: View {
    let title: String
    @ViewBuilder let content: () -> Content

    var body: some View {
        ScrollView {
            LazyVStack(alignment: .leading, spacing: Timora.Spacing.xl, content: content)
                .timoraScreenPadding()
                .padding(.vertical, Timora.Spacing.l)
        }
        .timoraScreenBackground()
        .navigationTitle(title)
        .navigationBarTitleDisplayMode(.inline)
    }
}

private struct ProfileConnectionsView: View {
    @Environment(AppStore.self) private var store
    @EnvironmentObject private var session: TimoraSession
    @Environment(\.timoraServices) private var services
    @State private var telegramState = TimoraLinkStateBox(state: .notLinked)
    @State private var vkState = TimoraLinkStateBox(state: .notLinked)
    @State private var unavailableProvider: AuthProvider?

    var body: some View {
        ProfileSectionPage(title: "Подключения") { connectionsGroup }
            .task { await loadStates() }
            .refreshable {
                await loadStates()
                await session.refreshProviderState(telegram: services.telegram, vk: services.vk)
            }
    }

    private func loadStates() async {
        async let telegram = services.telegram.currentState()
        async let vk = services.vk.currentState()
        let states = await (telegram, vk)
        guard !Task.isCancelled else { return }
        telegramState = .init(state: states.0)
        vkState = .init(state: states.1)
    }

    /// Одно целое: способы входа и связанные сервисы — одна группа, одни и те же статусы и жесты.
    /// Apple, Google и Яндекс открывают ваш аккаунт Timora на любом устройстве; Telegram, ВКонтакте и ЭИОС добавляют
    /// уведомления, мини-приложения, оценки и справки.
    private var connectionsGroup: some View {
        SettingsGroup(title: "Подключения",
                      footer: "Вход через Apple, Google или Яндекс открывает ваш аккаунт Timora на любом устройстве. Telegram, ВКонтакте и ЭИОС добавляют к нему уведомления, мини-приложения, оценки и справки.") {
            if AppleSignIn.isAvailable {
                ProfileLink(id: "apple") { AppleConnectionView() } label: {
                    SettingsRow(title: "Apple ID", subtitle: "Вход через Apple",
                                systemImage: "apple.logo",
                                status: ConnectionStatus(isConnected: session.isAppleLinked),
                                chevron: true, brand: .apple)
                }
                .buttonStyle(.plain)
                SettingsDivider()
            }
            // Google и Яндекс: подключить можно, когда сервер умеет этот вход; иначе — объяснение, что ждать.
            ForEach([AuthProvider.google, .yandex]) { provider in
                providerRow(provider)
                SettingsDivider()
            }
            ProfileLink(id: "telegram") { TelegramConnectionView() } label: {
                SettingsRow(title: "Telegram", subtitle: "Уведомления и мини-приложение",
                            systemImage: "paperplane", status: ConnectionStatus(telegramState.state),
                            chevron: true, brand: .telegram)
            }
            .buttonStyle(.plain)
            SettingsDivider()
            ProfileLink(id: "vk") { SocialConnectionView(network: .vk) } label: {
                SettingsRow(title: "ВКонтакте", subtitle: "Уведомления и мини-приложение",
                            systemImage: "person.2.wave.2", status: ConnectionStatus(vkState.state),
                            chevron: true, brand: .vk)
            }
            .buttonStyle(.plain)
            SettingsDivider()
            if store.eiosAvailable {
                ProfileLink(id: "eios") { EIOSConnectionView() } label: {
                    SettingsRow(title: "ЭИОС", subtitle: "Оценки и справки",
                                systemImage: "person.badge.key",
                                status: ConnectionStatus(isConnected: store.isEIOSConnected),
                                chevron: true)
                }
                .buttonStyle(.plain)
            } else {
                ComingSoonRow(title: "ЭИОС", subtitle: "Оценки и справки \(store.currentInstitution.title) — скоро",
                              systemImage: "person.badge.key")
            }
            SettingsDivider()
            ProfileLink(id: "apps") { ConnectedAppsView() } label: {
                SettingsRow(title: "Подключённые приложения", subtitle: "Кому вы дали доступ через «Войти через Timora»",
                            systemImage: "app.connected.to.app.below.fill", chevron: true)
            }
            .buttonStyle(.plain)
        }
        .sheet(item: $unavailableProvider) { provider in
            ConnectionUnavailableSheet(provider: provider)
                .presentationDetents([.medium])
                .presentationDragIndicator(.visible)
        }
    }

    /// Google и Яндекс: подключить можно, когда сервер умеет этот вход (SocialProviderConnectionView сам
    /// предлагает «Подключить»); иначе — серая плашка и объяснение вместо экрана подключения.
    @ViewBuilder
    private func providerRow(_ provider: AuthProvider) -> some View {
        let brand: BrandMark = provider == .google ? .google : .yandex
        let subtitle = provider == .google ? "Вход через Google" : "Вход через Яндекс ID"
        if session.isLinked(provider) || session.socialProviders.contains(provider) {
            ProfileLink(id: provider.rawValue) { SocialProviderConnectionView(provider: provider) } label: {
                SettingsRow(title: provider.title, subtitle: subtitle, systemImage: provider.systemImage,
                            status: session.isLinked(provider) ? ConnectionStatus.connected() : .connect,
                            chevron: true, brand: brand)
            }
            .buttonStyle(.plain)
        } else {
            Button { unavailableProvider = provider } label: {
                SettingsRow(title: provider.title, subtitle: subtitle, systemImage: provider.systemImage,
                            status: .unavailable, chevron: true, brand: brand)
            }
            .buttonStyle(.plain)
        }
    }

}

/// Небольшая обёртка, чтобы хранить не-Equatable состояние привязки в @State.
struct TimoraLinkStateBox: Equatable {
    let state: TelegramLinkState

    static func == (lhs: TimoraLinkStateBox, rhs: TimoraLinkStateBox) -> Bool {
        lhs.state == rhs.state
    }
}

/// Строка сервиса, который в выбранном вузе ещё не работает: выглядит как обычная,
/// но не ведёт никуда и помечена «Скоро».
private struct ComingSoonRow: View {
    let title: String
    let subtitle: String
    let systemImage: String

    var body: some View {
        SettingsRow(title: title, subtitle: subtitle, systemImage: systemImage, value: "Скоро")
            .opacity(0.6)
            .accessibilityHint("Раздел появится в одном из ближайших обновлений")
    }
}


/// Почему вход через Google или Яндекс сейчас недоступен и что делать.
struct ConnectionUnavailableSheet: View {
    let provider: AuthProvider
    @Environment(\.dismiss) private var dismiss

    var body: some View {
        VStack(alignment: .leading, spacing: Timora.Spacing.l) {
            HStack(spacing: Timora.Spacing.m) {
                BrandRowIcon(mark: provider == .google ? .google : .yandex)
                VStack(alignment: .leading, spacing: 2) {
                    Text(provider.title).font(Timora.Font.cardTitle).foregroundStyle(Timora.Color.ink)
                    ConnectionStatusPill(status: .unavailable)
                }
            }
            Text("Вход через \(provider.title) временно отключён: мы дорабатываем его на сервере, чтобы он работал надёжно и безопасно.")
                .font(Timora.Font.callout)
                .foregroundStyle(Timora.Color.ink)
                .fixedSize(horizontal: false, vertical: true)
            Text("Пока войти и сохранить данные можно через Apple ID, Telegram, ВКонтакте или ЭИОС — это тот же аккаунт Timora. Как только вход через \(provider.title) заработает, он появится здесь с кнопкой «Подключить», обновление приложения не потребуется.")
                .font(Timora.Font.caption)
                .foregroundStyle(Timora.Color.inkSecondary)
                .fixedSize(horizontal: false, vertical: true)
            Spacer(minLength: 0)
            TimoraPrimaryButton(title: "Понятно") { dismiss() }
        }
        .padding(Timora.Spacing.xl)
        .timoraScreenBackground()
    }
}
