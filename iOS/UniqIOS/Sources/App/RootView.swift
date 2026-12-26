import SwiftUI

/// Вход, настройка вуза и основные вкладки.
struct RootView: View {
    @Environment(AppStore.self) private var store
    @EnvironmentObject private var session: TimoraSession
    @EnvironmentObject private var notes: NotesStore
    @EnvironmentObject private var router: TimoraRouter
    /// Профиль из аккаунта тянем при запуске и при возврате в приложение, но не чаще раза в минуту.
    @State private var profilePulledAt = Date.distantPast
    @State private var profileRestoreFailed = false
    @Environment(\.timoraServices) private var services
    @Environment(\.scenePhase) private var scenePhase

    var body: some View {
        ZStack(alignment: .bottom) {
            // Баннер — часть раскладки, а не наложение: иначе он закрывал шапку экрана.
            VStack(spacing: 0) {
                if let notice = store.visibleMaintenance {
                    MaintenanceBanner(notice: notice) {
                        withAnimation(.easeInOut(duration: 0.22)) { store.dismissMaintenance() }
                    }
                    .timoraScreenPadding()
                    .padding(.top, Timora.Spacing.xs)
                    .padding(.bottom, Timora.Spacing.s)
                    .transition(.move(edge: .top).combined(with: .opacity))
                }
                if profileRestoreFailed && session.isAuthenticated {
                    HStack {
                        Text("Не удалось загрузить профиль").font(.footnote)
                        Spacer()
                        Button("Повторить") { Task { await restoreAccount() } }
                            .font(.footnote.weight(.semibold))
                    }
                    .timoraScreenPadding()
                    .padding(.vertical, 8)
                }
                content
            }
                .animation(.easeInOut(duration: 0.22), value: store.needsInstitutionSetup)
                .animation(.easeInOut(duration: 0.22), value: session.isAuthenticated)
                .animation(.easeInOut(duration: 0.22), value: store.group.isEmpty)
                .animation(.easeInOut(duration: 0.22), value: session.needsProfileSetup)

            if let toast = store.toast {
                TimoraToast(text: toast)
                    .padding(.bottom, 30.5)
                    .transition(.move(edge: .bottom).combined(with: .opacity))
                    .zIndex(10)
            }
        }
        .animation(.spring(response: 0.3, dampingFraction: 0.9), value: store.toast)
        // Документы — один раз на аккаунт, при любом способе входа. Закрыть экран можно только ответом.
        .fullScreenCover(isPresented: Binding(
            get: { session.isAuthenticated && session.consentRequired && !session.isRestoringAccount },
            set: { _ in }
        )) {
            ConsentView()
                .environmentObject(session)
                .interactiveDismissDisabled()
        }
        .onChange(of: store.toast) { _, value in
            guard value != nil else { return }
            Task {
                try? await Task.sleep(for: .seconds(2.2))
                if store.toast == value { store.toast = nil }
            }
        }
        // Провайдер входа мог отозвать доступ, пока приложение было свёрнуто.
        .animation(.easeInOut(duration: 0.25), value: store.visibleMaintenance)
        .task {
            Task(priority: .utility) { await TextbookPDFCache.shared.pruneAll() }
            // Гость, вошедший до появления экрана документов, принимает их при следующем запуске.
            session.evaluateLocalConsent()
            // Связываем стор и сессию: пароль ЭИОС отправляет тот, у кого есть аккаунт.
            store.onCredentialsSynced = { credentials in
                session.pushProfile(
                    group: store.group,
                    eiosLogin: credentials.login,
                    eiosPassword: credentials.password
                )
            }
        }
        // Вошли (любым способом): знакомый аккаунт открывается сразу, новому — вуз, группа, имя.
        .task(id: session.account?.id) {
            MindStore.shared.configureHistory(accountID: session.account?.id)
        }
        .onChange(of: session.isAuthenticated) { wasSignedIn, isSignedIn in
            guard !wasSignedIn && isSignedIn else { return }
            session.evaluateLocalConsent()
            Task { await restoreAccount() }
        }
        .onChange(of: scenePhase) { _, phase in
            if phase == .background {
                store.stopClock()
                TimoraEndpoints.stopMonitoring()
            }
        }
        .task(id: scenePhase) {
            guard scenePhase == .active else { return }
            TimoraEndpoints.startMonitoring()
            store.startClock()
            async let route: Void = TimoraEndpoints.ensureReachable()
            async let status: Void = store.refreshServiceStatus()
            async let ads: Void = store.refreshAds()
            async let providers: Void = session.refreshProviderState(telegram: services.telegram, vk: services.vk)
            async let social: Void = session.refreshSocialProviders()
            async let profile: Void = pullProfile()
            async let schedule: Void = store.revalidateScheduleOnForeground()
            async let push: Void = PushManager.shared.syncRegistration()
            async let revocations: Void = SessionToken.retryRevocations()
            _ = await (route, status, ads, providers, social, profile, schedule, push, revocations)
        }
        .onChange(of: [store.currentInstitution.id, store.group]) { _, _ in
            guard scenePhase == .active else { return }
            Task { await PushManager.shared.syncRegistration() }
        }
        .onReceive(NotificationCenter.default.publisher(for: UIApplication.significantTimeChangeNotification)) { _ in
            guard scenePhase == .active else { return }
            store.stopClock()
            store.startClock()
        }
        .onReceive(NotificationCenter.default.publisher(for: NetworkWatcher.changed)) { _ in
            guard scenePhase == .active else { return }
            Task {
                async let profile: Void = session.retryPendingProfile()
                async let push: Void = PushManager.shared.syncRegistration()
                async let revocations: Void = SessionToken.retryRevocations()
                _ = await (profile, push, revocations)
            }
        }
        // Староста добавил, изменил или убрал пару: расписание в кэше устарело.
        .onReceive(NotificationCenter.default.publisher(for: .timoraGroupLessonsChanged)) { _ in
            Task { await store.invalidateSchedule() }
        }
        .onReceive(NotificationCenter.default.publisher(for: AppleSignIn.revocationNotification)) { _ in
            Task { await session.refreshProviderState(telegram: services.telegram, vk: services.vk) }
        }
        // Тап по пушу об оценке: открываем «Учёба» тем же путём, что и ссылки timora://.
        .onReceive(NotificationCenter.default.publisher(for: .timoraPushRoute)) { note in
            guard let url = note.object as? URL else { return }
            router.schedule(url)
        }
    }

    /// Восстанавливает профиль или открывает настройку нового аккаунта.
    private enum RestoreResult {
        case profile(RemoteProfile)
        case missing
        case unavailable
    }

    private func restoreAccount() async {
        guard let signedIn = session.account else { return }
        profileRestoreFailed = false
        func stillSignedIn() -> Bool {
            guard let current = session.account else { return false }
            return current.id == signedIn.id && current.provider == signedIn.provider && current.identity == signedIn.identity
        }
        defer { if stillSignedIn() { session.finishRestoringAccount() } }
        if session.isGuest {
            session.evaluateLocalConsent()
            return
        }
        let result: RestoreResult
        if let remote = session.takeSignInProfile() {
            result = .profile(remote)
        } else {
            result = await withTimeout(seconds: 8) {
                do {
                    if let profile = try await session.fetchRemoteProfile() { return RestoreResult.profile(profile) }
                    return RestoreResult.missing
                } catch {
                    return RestoreResult.unavailable
                }
            } ?? .unavailable
        }
        guard stillSignedIn(), !Task.isCancelled else { return }
        let remote: RemoteProfile
        switch result {
        case .profile(let profile):
            remote = profile
        case .missing:
            session.requireConsentForNewAccount()
            if session.consentRequired { store.beginOnboarding() }
            return
        case .unavailable:
            profileRestoreFailed = true
            return
        }
        session.evaluateConsent(remote)
        await session.apply(remote, store: store, adoptSchedule: false)
        guard stillSignedIn(), !Task.isCancelled else { return }
        profilePulledAt = Date()
        if !(await store.adoptAccount(group: remote.group, institutionID: remote.institution)) {
            guard stillSignedIn(), !Task.isCancelled else { return }
            store.beginOnboarding()
        }
        guard stillSignedIn(), !Task.isCancelled else { return }
        ProfileSync.apply(remote.settings, store: store, notes: notes)
        ProfileSync.applyLanguage(remote.language)
        await ProfileSync.applyAvatar(remote.avatar)
    }

    /// Общий профиль: имя, вуз и группа — в TimoraSession; настройки и фото — ProfileSync.
    private func pullProfile() async {
        guard session.isAuthenticated, !session.isRestoringAccount,
              Date().timeIntervalSince(profilePulledAt) > 60 else { return }
        var remote = await session.pullRemoteProfile(store: store)
        if remote == nil, await relinkEiosAccount() {
            remote = await session.pullRemoteProfile(store: store)
        }
        guard let remote else { return }
        profileRestoreFailed = false
        profilePulledAt = Date()
        session.evaluateConsent(remote)
        ProfileSync.apply(remote.settings, store: store, notes: notes)
        ProfileSync.applyLanguage(remote.language)
        await ProfileSync.applyAvatar(remote.avatar)
        restoreEiosLink(remote)
    }

    /// Привязывает устройство после повторной проверки данных ЭИОС.
    private func relinkEiosAccount() async -> Bool {
        guard session.eiosProofRequired, session.account?.provider == .eios, !ReviewDemo.isActive,
              await store.revalidateEIOSCredentials() else { return false }
        session.pushProfile(group: store.group, eiosLogin: store.credentials.login,
                            eiosPassword: store.credentials.password)
        await session.retryPendingProfile()
        return true
    }

    /// Синхронизирует подключение ЭИОС с разрешения пользователя.
    private func restoreEiosLink(_ remote: RemoteProfile) {
        guard !ReviewDemo.isActive,
              ProfileSync.needsEiosLink(remoteLogin: remote.eiosLogin, localLogin: store.credentials.login,
                                        connected: store.credentials.isComplete && store.credentialsVerified)
        else { return }
        session.pushProfile(group: store.group, eiosLogin: store.credentials.login,
                            eiosPassword: store.credentials.password)
    }

    @ViewBuilder
    private var content: some View {
        // Порядок шагов: вход → вуз → группа → имя (если провайдер его не дал). После любого входа
        // вуз и группа спрашиваются всегда — даже если профиль на сервере их уже знает (их подставим
        // выбранными, студенту останется подтвердить).
        if !session.isAuthenticated {
            AuthFlowView()
        } else if session.isRestoringAccount {
            RestoringAccountView()
        } else if store.needsInstitutionSetup || store.onboardingStep == .institution {
            InstitutionSelectionView(mode: .onboarding)
        } else if store.group.isEmpty || store.onboardingStep == .group {
            GroupSelectionView(mode: .onboarding)
        } else if session.needsProfileSetup {
            ProfileSetupView()
        } else {
            MainTabView()
        }
    }
}


/// Пока после входа грузится профиль аккаунта: вместо мигающего выбора вуза — спокойная загрузка.
private struct RestoringAccountView: View {
    var body: some View {
        VStack(spacing: Timora.Spacing.l) {
            TimoraBrandMark(size: 44)
            ProgressView()
            Text("Загружаем ваш профиль…")
                .font(Timora.Font.callout)
                .foregroundStyle(Timora.Color.inkSecondary)
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity)
        .timoraScreenBackground(Timora.Color.elevatedBackground)
    }
}

/// Результат операции или nil, если она не уложилась в срок (медленная сеть не должна держать экран загрузки).
@MainActor
func withTimeout<T>(seconds: Double, _ operation: @escaping @MainActor () async -> T) async -> T? {
    let result = TimeoutResult<T>()
    return await withTaskCancellationHandler {
        await withCheckedContinuation { continuation in
            guard !Task.isCancelled else { continuation.resume(returning: nil); return }
            result.continuation = continuation
            result.operation = Task { result.finish(await operation()) }
            result.timer = Task {
                do { try await Task.sleep(for: .seconds(seconds)) }
                catch { return }
                result.finish(nil)
            }
        }
    } onCancel: {
        Task { @MainActor in result.finish(nil) }
    }
}

@MainActor
private final class TimeoutResult<Value> {
    var continuation: CheckedContinuation<Value?, Never>?
    var operation: Task<Void, Never>?
    var timer: Task<Void, Never>?

    func finish(_ value: Value?) {
        guard let continuation else { return }
        self.continuation = nil
        operation?.cancel()
        timer?.cancel()
        operation = nil
        timer = nil
        continuation.resume(returning: value)
    }
}

/// Баннер о технических работах — в том же языке, что и карточки Timora:
/// та же подложка, тот же радиус, приглушённый акцент вместо тревожного цвета.
/// Закрывается крестиком; вернётся, только если сообщение изменится или неполадка
/// начнётся заново — состояние приходит с сервера.
private struct MaintenanceBanner: View {
    let notice: MaintenanceNotice
    let onDismiss: () -> Void

    var body: some View {
        HStack(alignment: .top, spacing: Timora.Spacing.m) {
            Image(systemName: "wrench.adjustable")
                .font(.system(size: 12, weight: .semibold))
                .foregroundStyle(Timora.Color.ink)
                .frame(width: 25, height: 25)
                .background(Timora.Color.surfaceMuted)
                .clipShape(RoundedRectangle(cornerRadius: Timora.Radius.small, style: .continuous))

            VStack(alignment: .leading, spacing: 2) {
                Text(notice.title)
                    .font(Timora.Font.calloutStrong)
                    .foregroundStyle(Timora.Color.ink)
                Text(notice.message)
                    .font(Timora.Font.caption)
                    .foregroundStyle(Timora.Color.inkSecondary)
                    .fixedSize(horizontal: false, vertical: true)
            }

            Spacer(minLength: Timora.Spacing.xs)

            Button(action: onDismiss) {
                Image(systemName: "xmark")
                    .font(.system(size: 11.5, weight: .bold))
                    .foregroundStyle(Timora.Color.inkTertiary)
                    .frame(width: 25, height: 25)
                    .contentShape(Rectangle())
            }
            .buttonStyle(.plain)
            .accessibilityLabel("Скрыть сообщение")
        }
        .padding(.horizontal, Timora.Spacing.m)
        .padding(.vertical, Timora.Spacing.m)
        .timoraCard(radius: Timora.Radius.medium)
        .accessibilityElement(children: .contain)
    }
}
