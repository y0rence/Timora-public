// Прежний дизайн (6.5, ветка ios-6.5-baseline): копия экрана для переключателя «Дизайн» в профиле.
// Сгенерирована из коммита feeb30d — не править вручную; новый дизайн живёт в одноимённых файлах без суффикса Legacy.
import SwiftUI

/// Единственный экран профиля в приложении: аккаунт, подключения и сервисы.
struct ProfileViewLegacy: View {
    @Environment(AppStore.self) private var store
    @EnvironmentObject private var session: TimoraSession
    @EnvironmentObject private var attendance: AttendanceStore
    @EnvironmentObject private var notes: NotesStore
    @Environment(\.timoraServices) private var services
    @Environment(\.scenePhase) private var scenePhase
    @Environment(\.timoraContentWidth) private var contentWidth

    @State private var telegramState: TimoraLinkStateBoxLegacy = .init(state: .notLinked)
    @State private var vkState: TimoraLinkStateBoxLegacy = .init(state: .notLinked)
    @State private var confirmSignOut = false
    /// Аватар держим в состоянии: чтение файла в теле view било бы по производительности.
    @State private var avatar: UIImage?

    var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 0) {
                TimoraScreenTitle(title: "Профиль")
                    .padding(.top, Timora.Spacing.s)

                if isTwoColumn {
                    // iPad: слева — кто я и чем вхожу, справа — сервисы, настройки и выход.
                    HStack(alignment: .top, spacing: Timora.Spacing.xxl) {
                        VStack(alignment: .leading, spacing: Timora.Spacing.xxl) {
                            accountSection
                            connectionsGroup
                        }
                        .frame(maxWidth: .infinity, alignment: .topLeading)
                        VStack(alignment: .leading, spacing: Timora.Spacing.xxl) {
                            servicesSections
                            signOutButton
                        }
                        .frame(maxWidth: .infinity, alignment: .topLeading)
                    }
                    .padding(.top, Timora.Spacing.xl)
                } else {
                    accountSection
                        .padding(.top, Timora.Spacing.xl)
                    VStack(alignment: .leading, spacing: Timora.Spacing.xxl) {
                        connectionsGroup
                        servicesSections
                    }
                    .padding(.top, Timora.Spacing.xxl)
                    signOutButton
                        .padding(.top, Timora.Spacing.xxxl)
                }
            }
            .timoraScreenPadding(isTwoColumn ? .wide : .readable)
            .padding(.bottom, Timora.Spacing.xxl)
        }
        .timoraScreenBackground()
        .toolbar(.hidden, for: .navigationBar)
        .timoraStatusBarFade()
        .task {
            avatar = ProfileAvatar.load()
            telegramState = .init(state: await services.telegram.currentState())
            vkState = .init(state: await services.vk.currentState())
        }
        .onChange(of: scenePhase) { _, phase in
            // Фото могли поменять на экране редактирования — перечитываем при возврате.
            if phase == .active { avatar = ProfileAvatar.load() }
        }
        // Фото пришло из аккаунта (поменяли в мини-аппе или на другом телефоне).
        .onReceive(NotificationCenter.default.publisher(for: ProfileSync.avatarChanged)) { _ in
            avatar = ProfileAvatar.load()
        }
        .refreshable {
            telegramState = .init(state: await services.telegram.currentState())
            vkState = .init(state: await services.vk.currentState())
            await session.refreshProviderState(telegram: services.telegram, vk: services.vk)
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

    // MARK: Части профиля (iPhone — одна колонка, iPad — две)

    private var isTwoColumn: Bool { TimoraLayout.isTwoColumn(contentWidth: contentWidth) }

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

    private var connectionsGroup: some View {
        SettingsGroup(title: "Подключения", footer: "Один аккаунт Timora на все способы входа: группа, заметки и посещаемость общие.") {
            ProfileLink(id: "telegram") { TelegramConnectionView() } label: {
                SettingsRow(title: "Telegram", subtitle: "Мини-приложение, бот и уведомления",
                            systemImage: "paperplane", value: telegramState.state.title,
                            valueTint: telegramState.state.isLinked ? Timora.Color.positive : Timora.Color.inkSecondary,
                            chevron: true, brand: .telegram)
            }
            .buttonStyle(.plain)
            SettingsDivider()
            ProfileLink(id: "vk") { SocialConnectionView(network: .vk) } label: {
                SettingsRow(title: "ВКонтакте", subtitle: "Мини-приложение и уведомления",
                            systemImage: "person.2.wave.2", value: vkState.state.title,
                            valueTint: vkState.state.isLinked ? Timora.Color.positive : Timora.Color.inkSecondary,
                            chevron: true, brand: .vk)
            }
            .buttonStyle(.plain)
            SettingsDivider()
            if AppleSignIn.isAvailable {
                ProfileLink(id: "apple") { AppleConnectionView() } label: {
                    SettingsRow(title: "Apple ID", subtitle: "Вход через Apple, почту можно скрыть",
                                systemImage: "apple.logo",
                                value: session.isAppleLinked ? "Подключён" : "Не подключён",
                                valueTint: session.isAppleLinked ? Timora.Color.positive : Timora.Color.inkSecondary,
                                chevron: true, brand: .apple)
                }
                .buttonStyle(.plain)
                SettingsDivider()
            }
            // Google и Яндекс ID: подключено ли и подключить/отключить (social_auth.py на сервере).
            ForEach([AuthProvider.google, .yandex]) { provider in
                ProfileLink(id: "\(provider.rawValue)") { SocialProviderConnectionView(provider: provider) } label: {
                    SettingsRow(title: provider.title,
                                subtitle: provider == .google ? "Вход через аккаунт Google" : "Вход через аккаунт Яндекса",
                                systemImage: provider.systemImage,
                                value: session.isLinked(provider) ? "Подключён" : "Не подключён",
                                valueTint: session.isLinked(provider) ? Timora.Color.positive : Timora.Color.inkSecondary,
                                chevron: true, brand: provider == .google ? .google : .yandex)
                }
                .buttonStyle(.plain)
                SettingsDivider()
            }
            if store.eiosAvailable {
                ProfileLink(id: "eios") { EIOSConnectionView() } label: {
                    SettingsRow(title: "ЭИОС", subtitle: "Оценки, справки и данные профиля",
                                systemImage: "person.badge.key",
                                value: store.isEIOSConnected ? "Подключён" : "Не подключён",
                                valueTint: store.isEIOSConnected ? Timora.Color.positive : Timora.Color.inkSecondary,
                                chevron: true)
                }
                .buttonStyle(.plain)
            } else {
                ComingSoonRowLegacy(title: "ЭИОС", subtitle: "Оценки и справки \(store.currentInstitution.title) — скоро",
                              systemImage: "person.badge.key")
            }
            SettingsDivider()
            ProfileLink(id: "apps") { ConnectedAppsView() } label: {
                SettingsRow(title: "Подключённые приложения", subtitle: "Кому вы дали доступ через «Войти через Timora»",
                            systemImage: "app.connected.to.app.below.fill", chevron: true)
            }
            .buttonStyle(.plain)
        }
    }

    private var servicesSections: some View {
        VStack(alignment: .leading, spacing: Timora.Spacing.xxl) {
            // Посещаемость пока только в СибГУТИ: роль, подтверждение, отметки на парах.
            if showsAttendance {
                AttendanceProfileSection()
            }

            // Староста вне СибГУТИ: заявка, чтобы добавлять пары в расписание группы.
            StarostaApplyCardLegacy()

            // «Я преподаватель» (СибГУТИ): вход через ЭИОС, приглашения старост, журналы предметов.
            if store.currentInstitution.id == AcademicInstitution.sibsutisID {
                TeacherProfileSection()
            }

            SettingsGroup(title: "Сервисы") {
                if store.eiosAvailable {
                    ProfileLink(id: "faq") { FAQView() } label: {
                        SettingsRow(title: "FAQ и полезное", subtitle: "Корпуса, общежития, службы и карта",
                                    systemImage: "questionmark.circle", chevron: true)
                    }
                    .buttonStyle(.plain)
                    SettingsDivider()
                    ProfileLink(id: "certificates") { CertificatesViewLegacy() } label: {
                        SettingsRow(title: "Заказать справку", subtitle: "Справки об обучении и другие документы",
                                    systemImage: "doc.text", chevron: true)
                    }
                    .buttonStyle(.plain)
                } else {
                    // Карта корпусов и заказ справок сделаны под СибГУТИ — для остальных
                    // вузов это появится вместе с их ЭИОС.
                    ComingSoonRowLegacy(title: "FAQ и полезное", subtitle: "Корпуса, общежития и карта \(store.currentInstitution.title)",
                                  systemImage: "questionmark.circle")
                    SettingsDivider()
                    ComingSoonRowLegacy(title: "Заказать справку", subtitle: "Справки об обучении и другие документы",
                                  systemImage: "doc.text")
                }
            }

            // Вернуться к новому дизайну можно и отсюда (добавлено вручную, остальной файл — копия 6.5).
            SettingsGroup(title: "Дизайн") {
                DesignVersionRow()
            }

            SettingsGroup(title: "Приложение") {
                ProfileLink(id: "settings") { SettingsView() } label: {
                    SettingsRow(title: "Настройки", subtitle: "Расписание, уведомления, вид и данные",
                                systemImage: "gearshape", chevron: true)
                }
                .buttonStyle(.plain)
            }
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

extension ProfileViewLegacy {
    /// Посещаемость — только у СибГУТИ (сервер решает, доступна ли она).
    var showsAttendance: Bool {
        store.currentInstitution.id == AcademicInstitution.sibsutisID && attendance.roles.available
    }

    /// «@username · ID 1042» — короткий номер нужен старосте и поддержке.
    var accountSubtitle: String {
        [session.providerSubtitle, showsAttendance && attendance.roles.number > 0 ? "ID \(attendance.roles.number)" : ""]
            .filter { !$0.isEmpty }.joined(separator: " · ")
    }
}

/// Небольшая обёртка, чтобы хранить не-Equatable состояние привязки в @State.
struct TimoraLinkStateBoxLegacy: Equatable {
    let state: TelegramLinkState

    static func == (lhs: TimoraLinkStateBoxLegacy, rhs: TimoraLinkStateBoxLegacy) -> Bool {
        lhs.state == rhs.state
    }
}

/// Строка сервиса, который в выбранном вузе ещё не работает: выглядит как обычная,
/// но не ведёт никуда и помечена «Скоро».
private struct ComingSoonRowLegacy: View {
    let title: String
    let subtitle: String
    let systemImage: String

    var body: some View {
        SettingsRow(title: title, subtitle: subtitle, systemImage: systemImage, value: "Скоро")
            .opacity(0.6)
            .accessibilityHint("Раздел появится в одном из ближайших обновлений")
    }
}
