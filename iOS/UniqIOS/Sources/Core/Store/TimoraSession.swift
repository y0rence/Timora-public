import AuthenticationServices
import CryptoKit
import Foundation
import SwiftUI

struct ProfileDraftStorage {
    let read: () -> Data?
    let write: (Data?) -> Void

    static let keychain = Self(read: { Keychain.load(account: "timora.profile.pending") }, write: { data in
        if let data { _ = Keychain.save(data, account: "timora.profile.pending") }
        else { Keychain.delete(account: "timora.profile.pending") }
    })
}

/// Состояние авторизации Timora: кто вошёл, каким способом и заполнен ли профиль.
@MainActor
final class TimoraSession: ObservableObject {
    @Published private(set) var account: TimoraAccount?
    @Published var isBusy = false
    @Published var errorMessage: String?
    /// Провайдер входа перестал подтверждать аккаунт: Apple ID отозван
    /// или Telegram отвязан/снята подписка на канал. Показываем это в профиле.
    @Published private(set) var providerWarning: String?
    /// Какие способы входа уже подтверждены у этого профиля — их показываем
    /// в профиле как подключённые, даже если вошли другим способом.
    @Published private(set) var linkedProviders: Set<AuthProvider> = []
    /// Только что вошли, и профиль аккаунта ещё грузится с сервера: вместо выбора вуза показываем загрузку.
    /// Если аккаунт уже знаком (вуз и группа есть на сервере), настройку не показываем вовсе.
    @Published private(set) var isRestoringAccount = false
    /// Нужно принять документы: показывается один раз на аккаунт, при любом способе входа (кроме гостя).
    @Published var consentRequired = false
    @Published private(set) var consentBusy = false
    /// Почта аккаунта по данным сервера (`EmailStatus`): nil — сервер ещё не спрашивали или он не ответил.
    @Published private(set) var emailStatus: EmailStatus?
    private static let consentAccountKey = "timora.consent.account"
    private static let consentReceiptKey = "timora.consent.receipt"
    private let consentDefaults: UserDefaults
    private var consentProfileID = ""
    private var consentRepairInFlight: Set<String> = []

    private struct ConsentReceipt: Codable {
        let session: String
        let profile: String
    }
    /// Гость: аккаунта нет, принятая версия документов хранится на телефоне.
    private static let consentGuestKey = "timora.consent.guest"
    /// CONSENT-01: версия документов, гостевое согласие на которую уже перенесено на аккаунт (переносим один раз).
    private static let consentCarriedKey = "timora.consent.guestCarried"
    /// CONSENT-02: версия документов, принятая на этом телефоне в аккаунте, — гостевой вход на нём не спрашивает.
    private static let consentAccountVersionKey = "timora.consent.accountVersion"
    /// CONSENT-01: перенос гостиного согласия на аккаунт уже идёт (профиля может ещё не быть — по id не отличить).
    private var consentCarryInFlight = false
    /// Профиль, пришедший прямо в ответе на вход (Google, Яндекс, Apple, ВКонтакте) — без лишнего запроса.
    private var signInProfile: RemoteProfile?
    /// Google и Яндекс ID, которые сервер уже принимает. Пока ключей провайдера на сервере нет, кнопок нет:
    /// появятся сами, без обновления приложения. Помним между запусками, чтобы экран входа не мигал.
    @Published private(set) var socialProviders: Set<AuthProvider> = TimoraSession.loadSocialProviders()
    private static let socialProvidersKey = "timora.auth.socialProviders"

    private let auth: AuthService
    private let sync: AccountSyncService
    private let profileDrafts: ProfileDraftStorage
    private struct PendingProfile: Codable {
        var id = UUID()
        let accountID: String
        let deviceID: String
        var firstName = ""
        var lastName = ""
        var email = ""
        var group = ""
        var institution = ""
        var forgetPassword = false
    }
    private var pendingProfile: PendingProfile?
    private var profileCredentials: SibsutisCredentials?
    private var profileUpload: Task<Void, Never>?
    private var profileUploadID: UUID?
    private var deletingProfile = false
    /// Сервер не связывает это устройство с входом через ЭИОС: после переустановки приложения у устройства
    /// новый идентификатор, своего профиля нет, а логин не подтверждён. Сохранённые данные ЭИОС проверяют
    /// ещё раз и логин отправляют в профиль (`RootView.relinkEiosAccount`), после чего профиль открывается.
    private(set) var eiosProofRequired = false

    init(auth: AuthService, sync: AccountSyncService = BackendAccountSyncService(),
         profileDrafts: ProfileDraftStorage = .keychain, consentDefaults: UserDefaults = .standard) {
        self.auth = auth
        self.consentDefaults = consentDefaults
        self.sync = sync
        self.profileDrafts = profileDrafts
        self.account = auth.currentAccount
    }

    /// Идентификаторы текущего входа — по ним сервер узнаёт человека на любом устройстве.
    private var identity: AccountIdentity {
        var identity = AccountIdentity()
        guard let account else { return identity }
        switch account.provider {
        case .telegram:
            identity.telegramUsername = account.identity
        case .vk:
            identity.vkId = Int(account.identity)
        case .apple:
            identity.appleId = account.identity
        case .google, .yandex, .email:
            break   // после подтверждения входа сервер узнаёт профиль по устройству
        case .eios:
            // Демо-аккаунт для проверки App Store живёт только на устройстве — общего профиля на сервере у него нет.
            if !ReviewDemo.isDemoLogin(account.identity) { identity.eiosLogin = account.identity }
        case .guest:
            break   // гостя сервер знает только по deviceId — он уже в AccountIdentity
        }
        return identity
    }

    /// Подтягивает профиль с сервера: имя, фамилию и группу, введённые на другом устройстве.
    @discardableResult
    func pullRemoteProfile(store: AppStore? = nil) async -> RemoteProfile? {
        guard let accountID = account?.id else { return nil }
        await retryPendingProfile()
        guard !Task.isCancelled, account?.id == accountID else { return nil }
        let requested = identity
        let fetched: RemoteProfile?
        do {
            fetched = try await sync.fetch(identity: requested)
            guard !Task.isCancelled, account?.id == accountID else { return nil }
            eiosProofRequired = false
        } catch {
            guard !Task.isCancelled, account?.id == accountID else { return nil }
            // 403 при входе через ЭИОС — сервер не связывает это устройство с логином, а не сбой сети.
            eiosProofRequired = !requested.eiosLogin.isEmpty && error as? AccountSyncError == .server(403)
            return nil
        }
        guard let remote = fetched, !Task.isCancelled, account?.id == accountID else { return nil }
        await apply(remote, store: store)
        return !Task.isCancelled && account?.id == accountID ? remote : nil
    }

    /// Раскладывает профиль с сервера: имя и почта, вуз и группа (если своих ещё нет), ЭИОС и подключения.
    /// `adoptSchedule: false` — вуз и группу решает вызывающий (после входа это делает `AppStore.adoptAccount`).
    func apply(_ remote: RemoteProfile, store: AppStore? = nil, adoptSchedule: Bool = true) async {
        adoptEmailStatus(remote)
        let accountID = account?.id
        if let current = account {
            var account = current
            if account.firstName.isEmpty, !remote.firstName.isEmpty { account.firstName = remote.firstName }
            if account.lastName.isEmpty, !remote.lastName.isEmpty { account.lastName = remote.lastName }
            if account.email.isEmpty, !remote.email.isEmpty { account.email = remote.email }
            // Сохраняем, только если имя есть и сохранение удалось. Раньше `try?` превращал
            // ошибку («имя пустое» у гостя) в nil — и гостя выкидывало на экран входа
            // при каждом запуске, как только у его устройства появлялся профиль на сервере.
            if account != current, account.isProfileComplete, !account.firstName.isEmpty,
               let updated = try? auth.updateProfile(firstName: account.firstName, lastName: account.lastName,
                                                     email: account.email) {
                self.account = updated
            }
        }
        // Вуз и группа, выбранные в мини-аппе, подхватываются и в приложении: сначала вуз
        // (у групп разных вузов свои расписания), потом группа.
        if adoptSchedule, let store, store.needsInstitutionSetup, let id = remote.institution, !id.isEmpty,
           let institution = store.institutions.first(where: { $0.id == id }) {
            store.chooseInstitution(institution)
        }
        if adoptSchedule, let store, store.group.isEmpty, !remote.group.isEmpty,
           remote.institution?.isEmpty != false || remote.institution == store.currentInstitution.id {
            await store.timoraSelectGroup(StudyGroup(name: remote.group))
        }
        guard !Task.isCancelled, account?.id == accountID else { return }
        // Профиль один на все входы: если ЭИОС уже подключали (здесь, в мини-аппе
        // или на другом устройстве), восстанавливаем его без повторного ввода.
        if let store, !remote.eiosLogin.isEmpty {
            store.restoreEIOS(login: remote.eiosLogin, passwordSaved: remote.hasEiosPassword,
                              institution: remote.eiosInstitution ?? AcademicInstitution.sibsutisID)
        }
        if linkedProviders != remote.connectedProviders {
            linkedProviders = remote.connectedProviders
        }
    }

    // MARK: Восстановление аккаунта после входа

    /// Профиль аккаунта с сервера как есть — ничего не раскладывая.
    func fetchRemoteProfile() async throws -> RemoteProfile? {
        guard account != nil else { return nil }
        return try await sync.fetch(identity: identity)
    }

    /// Профиль из ответа на вход — один раз: дальше он обновляется обычным запросом.
    func takeSignInProfile() -> RemoteProfile? {
        defer { signInProfile = nil }
        return signInProfile
    }

    func finishRestoringAccount() {
        isRestoringAccount = false
    }

    // MARK: Согласие на документы

    var isGuest: Bool { account?.isGuest == true }

    /// Гость и демо-аккаунт App Review: профиля на сервере у них нет — принятые документы храним на телефоне.
    private var consentIsLocal: Bool {
        guard let account else { return false }
        return account.isGuest || (account.provider == .eios && ReviewDemo.isDemoLogin(account.identity))
    }

    private var consentSession: String? {
        guard let account else { return nil }
        let fields = [account.id, account.provider.rawValue, account.identity]
        guard let data = try? JSONEncoder().encode(fields) else { return nil }
        return SHA256.hash(data: data).map { String(format: "%02x", $0) }.joined()
    }

    private var currentConsentReceipt: ConsentReceipt? {
        guard let saved = consentDefaults.data(forKey: Self.consentReceiptKey),
              let receipt = try? JSONDecoder().decode(ConsentReceipt.self, from: saved),
              receipt.session == consentSession else { return nil }
        return receipt
    }

    private func rememberConsent(profileID: String) {
        guard let session = consentSession else { return }
        if let data = try? JSONEncoder().encode(ConsentReceipt(session: session, profile: profileID)) {
            consentDefaults.set(data, forKey: Self.consentReceiptKey)
        }
        if !profileID.isEmpty { consentDefaults.set(profileID, forKey: Self.consentAccountKey) }
        // CONSENT-02: документы этой версии человек уже принял на этом телефоне (в аккаунте) — гостя на нём не спрашиваем.
        if consentDefaults.string(forKey: Self.consentAccountVersionKey) != ConsentPolicy.version {
            consentDefaults.set(ConsentPolicy.version, forKey: Self.consentAccountVersionKey)
        }
    }

    /// Согласие подтверждает либо сервер, либо квитанция, сохранённая после подтверждения.
    func evaluateConsent(_ remote: RemoteProfile) {
        guard account != nil else { consentRequired = false; return }
        if consentIsLocal { evaluateLocalConsent(); return }
        guard !remote.id.isEmpty else { return }
        consentProfileID = remote.id
        let receipt = currentConsentReceipt
        let local = consentDefaults.string(forKey: Self.consentAccountKey) ?? ""
        let receivedHere = receipt.map { $0.profile.isEmpty || $0.profile == remote.id } ?? false
        // CONSENT-01: сервер согласия не знает, а гость на этом телефоне документы этой версии уже принял —
        // переносим его согласие на аккаунт без экрана (те же запросы, что и кнопка «Принять и продолжить»).
        if remote.consent == nil, guestConsentToCarry {
            startGuestConsentTransfer()
            return
        }
        switch ConsentPolicy.decide(serverHasConsent: remote.consent != nil,
                                    localAccountId: receivedHere ? remote.id : local, profileId: remote.id) {
        case .skip:
            rememberConsent(profileID: remote.id)
            consentRequired = false
        case .skipAndUpload:
            consentRequired = false
            guard let session = consentSession, consentRepairInFlight.insert(remote.id).inserted else { return }
            let identity = self.identity
            Task {
                defer { consentRepairInFlight.remove(remote.id) }
                guard consentSession == session, (try? await sync.acceptConsent(identity: identity)) == true,
                      consentSession == session, !Task.isCancelled else { return }
                rememberConsent(profileID: remote.id)
            }
        case .ask:
            consentRequired = true
        }
    }

    /// Вызывается после ответа сервера об отсутствии профиля.
    func requireConsentForNewAccount() {
        guard account != nil else { return }
        if consentIsLocal { evaluateLocalConsent(); return }
        // CONSENT-01: документы уже приняты гостем на этом телефоне — новый аккаунт получит согласие без экрана.
        if currentConsentReceipt == nil, guestConsentToCarry {
            startGuestConsentTransfer()
            return
        }
        consentRequired = currentConsentReceipt == nil
    }

    func evaluateLocalConsent() {
        guard consentIsLocal else { return }
        // CONSENT-02: документы этой версии могли принять и в аккаунте на этом телефоне — гостя тоже не спрашиваем.
        consentRequired = consentDefaults.string(forKey: Self.consentGuestKey) != ConsentPolicy.version
            && consentDefaults.string(forKey: Self.consentAccountVersionKey) != ConsentPolicy.version
    }

    /// CONSENT-01: гость принял документы этой версии на этом телефоне, и это согласие ещё не перенесено на аккаунт.
    private var guestConsentToCarry: Bool {
        consentDefaults.string(forKey: Self.consentGuestKey) == ConsentPolicy.version
            && consentDefaults.string(forKey: Self.consentCarriedKey) != ConsentPolicy.version
    }

    private func startGuestConsentTransfer() {
        consentRequired = false
        guard let session = consentSession, !consentCarryInFlight else { return }
        consentCarryInFlight = true
        Task {
            defer { consentCarryInFlight = false }
            guard consentSession == session else { return }
            await carryGuestConsent(session: session)
        }
    }

    /// При 404 сначала привязываем профиль к устройству. Квитанция сохраняется после подтверждения.
    private func carryGuestConsent(session: String) async {
        let requested = identity
        var profileID = consentProfileID
        do {
            let accepted: Bool
            do {
                accepted = try await sync.acceptConsent(identity: requested)
            } catch AccountSyncError.notFound {
                guard consentSession == session, !Task.isCancelled else { return }
                let update = AccountProfileUpdate(firstName: account?.firstName ?? "", lastName: account?.lastName ?? "",
                                                  email: account?.email ?? "",
                                                  group: UserDefaults.standard.string(forKey: "student.group") ?? "")
                let created = try await sync.sync(identity: requested, profile: update)
                guard consentSession == session, !Task.isCancelled else { return }
                profileID = created.id
                accepted = try await sync.acceptConsent(identity: requested)
            }
            guard accepted, consentSession == session, !Task.isCancelled else { return }
            rememberConsent(profileID: profileID)
            consentDefaults.set(ConsentPolicy.version, forKey: Self.consentCarriedKey)
        } catch {
            // Сеть или сервер: согласие осталось неперенесённым — перенесём при следующей проверке профиля.
        }
    }

    func acceptConsent() async {
        guard !consentBusy, let session = consentSession else { return }
        if consentIsLocal {
            consentDefaults.set(ConsentPolicy.version, forKey: Self.consentGuestKey)
            errorMessage = nil
            consentRequired = false
            return
        }
        consentBusy = true
        defer { consentBusy = false }
        let requestedIdentity = identity
        var profileID = consentProfileID
        do {
            let accepted: Bool
            do {
                accepted = try await sync.acceptConsent(identity: requestedIdentity)
            } catch AccountSyncError.notFound {
                guard consentSession == session, !Task.isCancelled else { return }
                let update = AccountProfileUpdate(firstName: account?.firstName ?? "", lastName: account?.lastName ?? "",
                                                  email: account?.email ?? "",
                                                  group: UserDefaults.standard.string(forKey: "student.group") ?? "")
                let created = try await sync.sync(identity: requestedIdentity, profile: update)
                guard consentSession == session, !Task.isCancelled else { return }
                profileID = created.id
                accepted = try await sync.acceptConsent(identity: requestedIdentity)
            }
            guard consentSession == session else { return }
            guard accepted else {
                errorMessage = "Сервер не подтвердил согласие. Попробуйте ещё раз."
                return
            }
            rememberConsent(profileID: profileID)
            errorMessage = nil
            consentRequired = false
        } catch {
            guard consentSession == session, !Task.isCancelled else { return }
            errorMessage = (error as? LocalizedError)?.errorDescription ?? "Не удалось сохранить согласие. Проверьте интернет."
        }
    }

    /// «Не принимаю»: выходим из аккаунта (данные на сервере не трогаем — их удаляют в настройках), остаётся гость.
    func declineConsent() {
        consentRequired = false
        signOut()
    }

    /// Отправляет профиль на сервер, чтобы он был одинаковым везде.
    func pushProfile(group: String, eiosLogin: String = "", eiosPassword: String = "") {
        guard let account, !deletingProfile, !ReviewDemo.isActive else { return }
        restorePendingProfile()
        var draft = PendingProfile(accountID: account.id, deviceID: TimoraDeviceID.current)
        draft.firstName = account.firstName
        draft.lastName = account.lastName
        draft.email = account.email
        draft.group = group
        draft.institution = group.isEmpty ? "" : (UserDefaults.standard.string(forKey: "student.institution") ?? "")
        draft.forgetPassword = pendingProfile?.forgetPassword ?? false
        if !eiosLogin.isEmpty, !ReviewDemo.isDemoLogin(eiosLogin) {
            let password = ProfileSyncSettings.storePasswordOnServer ? eiosPassword : ""
            profileCredentials = SibsutisCredentials(login: eiosLogin, password: password)
            if !password.isEmpty { draft.forgetPassword = false }
        }
        persistPendingProfile(draft)
        startProfileUpload()
    }

    /// Убирает пароль ЭИОС с сервера, оставляя остальной профиль.
    func forgetRemotePassword() {
        guard let account, !deletingProfile, !ReviewDemo.isActive else { return }
        restorePendingProfile()
        var draft = pendingProfile ?? PendingProfile(accountID: account.id, deviceID: TimoraDeviceID.current)
        draft.id = UUID()
        draft.forgetPassword = true
        profileCredentials = nil
        persistPendingProfile(draft)
        startProfileUpload()
    }

    func retryPendingProfile() async {
        restorePendingProfile()
        startProfileUpload()
        await profileUpload?.value
    }

    private func restorePendingProfile() {
        guard pendingProfile == nil, let account,
              let data = profileDrafts.read(),
              let draft = try? JSONDecoder().decode(PendingProfile.self, from: data),
              draft.accountID == account.id, draft.deviceID == TimoraDeviceID.current else { return }
        pendingProfile = draft
    }

    private func persistPendingProfile(_ draft: PendingProfile?) {
        pendingProfile = draft
        profileDrafts.write(draft.flatMap { try? JSONEncoder().encode($0) })
    }

    private func startProfileUpload() {
        guard profileUpload == nil, pendingProfile != nil, !deletingProfile else { return }
        let id = UUID()
        profileUploadID = id
        profileUpload = Task { [weak self] in await self?.uploadPendingProfile(id: id) }
    }

    private func uploadPendingProfile(id: UUID) async {
        defer {
            if profileUploadID == id { profileUpload = nil; profileUploadID = nil }
        }
        while let draft = pendingProfile, !Task.isCancelled, !deletingProfile,
              account?.id == draft.accountID, TimoraDeviceID.current == draft.deviceID {
            var identity = self.identity
            let credentials = profileCredentials
            if let credentials { identity.eiosLogin = credentials.login }
            let password = ProfileSyncSettings.storePasswordOnServer && !draft.forgetPassword ? credentials?.password ?? "" : ""
            let update = AccountProfileUpdate(firstName: draft.firstName, lastName: draft.lastName,
                                              email: draft.email, group: draft.group, institution: draft.institution,
                                              eiosPassword: password, forgetEiosPassword: draft.forgetPassword)
            do {
                try await sync.sync(identity: identity, profile: update)
            } catch {
                if pendingProfile?.id == draft.id { return }
                continue
            }
            guard !Task.isCancelled, profileUploadID == id, account?.id == draft.accountID else { return }
            if pendingProfile?.id == draft.id {
                persistPendingProfile(nil)
                profileCredentials = nil
            }
        }
    }

    /// Удаляет профиль с сервера — вызывается при выходе с очисткой данных.
    func forgetRemoteProfile() async -> Bool {
        guard account != nil, !isBusy else { return false }
        isBusy = true
        deletingProfile = true
        errorMessage = nil
        defer { isBusy = false; deletingProfile = false }
        profileUpload?.cancel()
        await profileUpload?.value
        do {
            // Keep the current identity/token until deletion is confirmed. A
            // concurrent sign-out rotates the device ID and used to revoke the
            // token before this request reached the server.
            try await sync.forget(identity: identity)
            persistPendingProfile(nil)
            profileCredentials = nil
            return true
        } catch {
            errorMessage = "Не удалось удалить аккаунт. Проверьте соединение и повторите попытку."
            return false
        }
    }

    /// Apple ID подключён: вошли через Apple или он уже привязан к этому профилю на сервере.
    var isAppleLinked: Bool { isLinked(.apple) }

    /// Способ входа подключён: через него вошли сейчас или он уже привязан к профилю на сервере.
    func isLinked(_ provider: AuthProvider) -> Bool {
        account?.provider == provider || linkedProviders.contains(provider)
    }

    /// Подключает Google или Яндекс ID к текущему профилю (из «Подключений»). Вход при этом не меняется.
    func linkSocial(_ provider: AuthProvider) async -> Bool {
        guard account != nil else { return false }
        errorMessage = nil
        do {
            let result = try await SocialSignIn.signIn(provider, purpose: .link)
            linkedProviders = (result.profile?.connectedProviders ?? linkedProviders).union([provider])
            return true
        } catch SocialSignIn.Error.cancelled {
            return false
        } catch {
            errorMessage = (error as? LocalizedError)?.errorDescription ?? "Не удалось подключить \(provider.title)."
            return false
        }
    }

    /// Отключает Google, Яндекс или Apple от профиля. Способ, которым вошли сейчас, отключить нельзя.
    func unlinkSocial(_ provider: AuthProvider) async -> Bool {
        guard let accountID = account?.id, account?.provider != provider else { return false }
        errorMessage = nil
        do {
            let profile = try await SocialSignIn.unlink(provider)
            guard !Task.isCancelled, account?.id == accountID else { return false }
            linkedProviders = profile?.connectedProviders ?? linkedProviders.subtracting([provider])
            return true
        } catch {
            guard !Task.isCancelled, account?.id == accountID else { return false }
            errorMessage = (error as? LocalizedError)?.errorDescription ?? "Не удалось отключить \(provider.title)."
            return false
        }
    }

    /// Подключение Apple ID из профиля: сервер проверяет подпись Apple и добавляет Apple к этому аккаунту.
    /// `nonce` — сырое значение, SHA-256 которого ушёл в запрос к Apple.
    func completeAppleLink(_ authorization: ASAuthorization, nonce: String) async -> Bool {
        guard account != nil else { return false }
        errorMessage = nil
        guard let data = AppleSignIn.parse(authorization) else {
            errorMessage = "Apple вернул неизвестный тип учётных данных."
            return false
        }
        if let token = AppleSignIn.identityToken {
            do {
                let result = try await SocialSignIn.verifyApple(identityToken: token, nonce: nonce,
                                                                 email: data.email ?? "", purpose: .link)
                linkedProviders = (result.profile?.connectedProviders ?? linkedProviders).union([.apple])
                return true
            } catch SocialSignIn.Error.unavailable {
                // Сервер ещё без проверки Apple — подключаем прежним способом.
            } catch {
                errorMessage = (error as? LocalizedError)?.errorDescription ?? "Не удалось подключить Apple ID."
                return false
            }
        }
        return await linkApple(userID: data.userID, email: data.email)
    }

    /// Подключает Apple ID к текущему профилю. Способ входа не меняется: Apple просто добавляется
    /// к Telegram, ВКонтакте или ЭИОС, и дальше можно входить и через него.
    func linkApple(userID: String, email: String?) async -> Bool {
        guard account != nil, !userID.isEmpty else { return false }
        var identity = self.identity
        identity.appleId = userID
        // Пустые поля сервер не затирает: почту Apple подставляем, только если своей в профиле нет.
        let update = AccountProfileUpdate(email: account?.email.isEmpty == true ? (email ?? "") : "")
        do {
            let remote = try await sync.sync(identity: identity, profile: update)
            linkedProviders = remote.connectedProviders.union([.apple])
            errorMessage = nil
            return true
        } catch {
            errorMessage = "Не удалось подключить Apple ID. Проверьте соединение и попробуйте ещё раз."
            return false
        }
    }

    /// Перечитывает, какие из Google и Яндекса сервер уже умеет.
    func refreshSocialProviders() async {
        guard let fresh = await SocialSignIn.availableProviders(), fresh != socialProviders else { return }
        socialProviders = fresh
        UserDefaults.standard.set(fresh.map(\.rawValue).sorted(), forKey: Self.socialProvidersKey)
    }

    private static func loadSocialProviders() -> Set<AuthProvider> {
        Set((UserDefaults.standard.stringArray(forKey: socialProvidersKey) ?? []).compactMap(AuthProvider.init(rawValue:)))
    }

    var isAuthenticated: Bool { account != nil }
    /// После входа просим имя и фамилию — до этого в основное приложение не пускаем.
    var needsProfileSetup: Bool { account?.isProfileComplete == false }

    var displayName: String { account?.displayName ?? "Студент" }
    var initials: String { account?.initials ?? "С" }
    var providerSubtitle: String { account?.providerSubtitle ?? "" }
    var provider: AuthProvider? { account?.provider }

    /// Вход через ЭИОС: логин уже проверен бэкендом (`POST /api/auth/check`).
    func completeEIOSSignIn(login: String) async {
        await signIn(provider: .eios, identity: login, email: nil, suggestedName: nil)
    }

    /// Вход через Telegram: аккаунт связан ботом и подписка на канал подтверждена.
    func completeTelegramSignIn(username: String) async {
        await signIn(provider: .telegram, identity: username, email: nil, suggestedName: nil)
    }

    /// Вход через ВКонтакте по коду в сообществе (как в Telegram): бот подтвердил аккаунт и связал его с устройством.
    /// Сервер узнаёт человека по этой привязке, поэтому числовой id здесь не нужен — только имя для профиля.
    func completeVKCodeSignIn(name: String) async {
        await signIn(provider: .vk, identity: "", email: nil, suggestedName: name.isEmpty ? nil : name)
        providerWarning = nil
    }

    /// Вход через ВКонтакте: личность подтверждена VK ID, привязка создана бэкендом.
    func completeVKSignIn(profile: VKAuth.Profile) async {
        signInProfile = profile.account
        await signIn(
            provider: .vk,
            identity: String(profile.userId),
            email: nil,
            suggestedName: profile.fullName.isEmpty ? nil : profile.fullName
        )
        // Подписка на сообщество необязательна (27.10.2026) — вход работает и без неё.
        providerWarning = nil
    }

    /// Вход без регистрации. Личность не подтверждается: аккаунт привязан к устройству,
    /// профиль на сервере заводится по deviceId. Позже гость может подключить ЭИОС,
    /// Telegram или ВКонтакте — профиль при этом сохранится.
    func completeGuestSignIn() async {
        await signIn(provider: .guest, identity: TimoraDeviceID.current, email: nil, suggestedName: nil)
        providerWarning = nil
    }

    /// Вход через Apple. identityToken уже сохранён в Keychain (`AppleSignIn.parse`).
    /// `profile` — аккаунт, который сервер открыл после проверки подписи Apple.
    func completeAppleSignIn(userID: String, fullName: String?, email: String?, profile: RemoteProfile? = nil) async {
        signInProfile = profile
        await signIn(provider: .apple, identity: userID, email: email, suggestedName: fullName)
        providerWarning = nil
    }

    /// Вход через Apple целиком: системный запрос, проверка на сервере и вход в аккаунт.
    func signInWithApple() async {
        errorMessage = nil
        let nonce = AppleSignIn.makeNonce()
        let authorization: ASAuthorization
        do {
            authorization = try await AppleAuthorizationFlow.run(scopes: [.fullName, .email], nonce: nonce)
        } catch {
            // Отмену пользователем ошибкой не считаем; системный текст Apple («error 1000») человеку ничего не скажет.
            let code = (error as? ASAuthorizationError)?.code
            if code != .canceled {
                errorMessage = code == .unknown
                    ? "Не удалось войти через Apple. Проверьте, что на устройстве выполнен вход в Apple ID, и попробуйте ещё раз."
                    : "Не удалось войти через Apple. Попробуйте ещё раз."
            }
            return
        }
        guard let data = AppleSignIn.parse(authorization) else {
            errorMessage = "Apple вернул неизвестный тип учётных данных."
            return
        }
        isBusy = true
        var profile: RemoteProfile?
        if let token = AppleSignIn.identityToken {
            let parts = (data.fullName ?? "").split(separator: " ", maxSplits: 1).map(String.init)
            do {
                let result = try await SocialSignIn.verifyApple(
                    identityToken: token, nonce: nonce,
                    firstName: parts.first ?? "", lastName: parts.count > 1 ? parts[1] : "", email: data.email ?? "")
                profile = result.profile
            } catch SocialSignIn.Error.rejected(let text) {
                isBusy = false
                errorMessage = text
                return
            } catch {
                // Сервер недоступен или ещё без проверки Apple: входим как раньше, профиль подтянется позже.
            }
        }
        isBusy = false
        await completeAppleSignIn(userID: data.userID, fullName: data.fullName, email: data.email, profile: profile)
    }

    func requestEmailSignInCode(_ address: String) async throws -> Int {
        struct Sent: Decodable { let resendAfter: Int }
        let reply: Sent = try await TimoraAppClient.shared.post("auth/email/start", [
            "device_id": TimoraDeviceID.current, "email": address
        ], timeout: 30, prefix: "api/")
        return reply.resendAfter
    }

    func signInWithEmail(_ address: String, code: String) async throws {
        let remote: RemoteProfile = try await TimoraAppClient.shared.post("auth/email/confirm", [
            "device_id": TimoraDeviceID.current, "email": address, "code": code
        ], timeout: 30, prefix: "api/")
        signInProfile = remote
        let fullName = [remote.firstName, remote.lastName].filter { !$0.isEmpty }.joined(separator: " ")
        await signIn(provider: .email, identity: remote.id, email: remote.email,
                     suggestedName: fullName.isEmpty ? nil : fullName)
    }

    /// Вход через Google или Яндекс ID: системное окно входа, сервер открывает аккаунт.
    func signInWithSocial(_ provider: AuthProvider) async {
        errorMessage = nil
        do {
            let result = try await SocialSignIn.signIn(provider)
            signInProfile = result.profile
            await signIn(provider: provider, identity: result.subject,
                         email: result.email.isEmpty ? nil : result.email,
                         suggestedName: result.fullName.isEmpty ? nil : result.fullName)
            providerWarning = nil
        } catch SocialSignIn.Error.cancelled {
            // Закрыли окно — не ошибка.
        } catch {
            errorMessage = (error as? LocalizedError)?.errorDescription ?? "Не удалось войти через \(provider.title)."
        }
    }

    /// Перепроверяет, подтверждает ли провайдер вход. Вызывается при старте и возврате в приложение.
    func refreshProviderState(telegram: TelegramLinkService, vk: TelegramLinkService? = nil) async {
        guard let account else { return }
        switch account.provider {
        case .guest:
            providerWarning = nil
        case .apple:
            let state = await AppleSignIn.credentialState(for: account.identity)
            guard !Task.isCancelled, self.account?.id == account.id else { return }
            switch state {
            case .revoked, .notFound:
                // Apple ID отозван — вход больше не подтверждён, выходим честно.
                providerWarning = nil
                signOut()
            default:
                providerWarning = nil
            }
        case .vk:
            guard let vk else { return }
            let state = await vk.currentState()
            guard !Task.isCancelled, self.account?.id == account.id else { return }
            switch state {
            case .linked:
                providerWarning = nil
            case .awaitingSubscription:
                providerWarning = "Подписка на сообщество Timora снята — ВКонтакте отключён"
            case .unavailable:
                providerWarning = nil
            default:
                providerWarning = "ВКонтакте отвязан — подключите заново в профиле"
            }
        case .telegram:
            let state = await telegram.currentState()
            guard !Task.isCancelled, self.account?.id == account.id else { return }
            switch state {
            case .linked:
                providerWarning = nil
            case .awaitingSubscription:
                providerWarning = "Подписка на канал Timora снята — Telegram отключён"
            case .unavailable:
                providerWarning = nil      // сервер недоступен: не пугаем зря
            default:
                providerWarning = "Telegram отвязан — подключите заново в профиле"
            }
        case .eios, .google, .yandex, .email:
            providerWarning = nil
        }
    }

    /// Сохраняет профиль: имя, фамилию и (по желанию) email.
    func saveProfile(firstName: String, lastName: String, email: String? = nil) -> Bool {
        do {
            account = try auth.updateProfile(firstName: firstName, lastName: lastName, email: email)
            errorMessage = nil
            pushProfile(group: UserDefaults.standard.string(forKey: "student.group") ?? "")
            return true
        } catch {
            errorMessage = (error as? LocalizedError)?.errorDescription ?? "Не удалось сохранить имя."
            return false
        }
    }

    /// Уточняет у сервера, подтверждена ли почта и можно ли привязать её кодом из письма.
    /// Экран профиля зовёт это при открытии. Сервер не ответил — почта остаётся обычным полем, как раньше.
    func loadEmailStatus() async {
        if ReviewDemo.isActive {
            emailStatus = EmailStatus(binding: false, verified: false)
            return
        }
        guard account != nil else { return }
        let accountID = account?.id
        if let remote = try? await sync.fetch(identity: identity), account?.id == accountID {
            adoptEmailStatus(remote)
        } else if emailStatus == nil {
            emailStatus = EmailStatus(binding: false, verified: false)
        }
    }

    /// Привязка почты: просит сервер выслать на адрес код из письма. false — адрес уже подтверждён, письма не было.
    func sendEmailCode(to email: String) async throws -> Bool {
        try await sync.sendEmailCode(identity: identity, email: email)
    }

    /// Привязка почты: сверяет код. Сервер записывает адрес в профиль, и приложение запоминает его тоже —
    /// иначе следующая отправка профиля (смена группы, вход в ЭИОС) увезла бы прежний адрес и сняла подтверждение.
    func confirmEmail(_ email: String, code: String) async throws {
        let remote = try await sync.confirmEmail(identity: identity, email: email, code: code)
        adoptEmailStatus(remote)
        guard !remote.email.isEmpty else { return }
        rememberEmail(remote.email)
        // Отправляем профиль ещё раз: запрос, ушедший до подтверждения, мог довезти старый адрес.
        pushProfile(group: UserDefaults.standard.string(forKey: "student.group") ?? "")
    }

    /// Запоминает адрес на устройстве и в черновике, который ждёт отправки.
    private func rememberEmail(_ typed: String) {
        let email = EmailBinding.normalized(typed)
        guard let current = account,
              let updated = try? auth.updateProfile(firstName: current.firstName, lastName: current.lastName,
                                                    email: email) else { return }
        account = updated
        if pendingProfile != nil {
            pendingProfile?.email = email
            persistPendingProfile(pendingProfile)
        }
    }

    /// Берёт из профиля сервера сведения о почте. Подтверждённый адрес — главный: если на устройстве вписан
    /// другой, следующая отправка профиля сняла бы с него подтверждение.
    private func adoptEmailStatus(_ remote: RemoteProfile) {
        guard let status = remote.emailStatus else { return }
        emailStatus = status
        if status.verified, let current = account, !remote.email.isEmpty,
           current.email.lowercased() != remote.email.lowercased() {
            rememberEmail(remote.email)
        }
    }

    func signOut() {
        profileUpload?.cancel()
        profileUpload = nil
        profileUploadID = nil
        profileCredentials = nil
        persistPendingProfile(nil)
        consentProfileID = ""
        consentDefaults.removeObject(forKey: Self.consentReceiptKey)
        consentRequired = false
        auth.signOut()
        AppleSignIn.clear()
        // Сессию устройства на сервере тоже закрываем — токен больше не должен работать.
        MindStore.shared.forget()
        SessionToken.signOut()
        account = nil
        providerWarning = nil
        linkedProviders = []
        signInProfile = nil
        isRestoringAccount = false
        emailStatus = nil
        errorMessage = nil
    }

    private func signIn(provider: AuthProvider, identity: String, email: String?, suggestedName: String?) async {
        isBusy = true
        errorMessage = nil
        defer { isBusy = false }
        do {
            // До появления аккаунта: RootView сразу покажет загрузку профиля, а не выбор вуза.
            isRestoringAccount = account == nil
            let previousConsentSession = consentSession
            account = try await auth.signIn(
                provider: provider,
                identity: identity,
                email: email,
                suggestedName: suggestedName
            )
            if consentSession != previousConsentSession {
                consentProfileID = ""
                consentRequired = false
            }
        } catch {
            isRestoringAccount = false
            signInProfile = nil
            errorMessage = (error as? LocalizedError)?.errorDescription ?? "Не удалось выполнить вход."
        }
    }
}
