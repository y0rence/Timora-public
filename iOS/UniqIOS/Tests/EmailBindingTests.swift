import SwiftUI
import XCTest
@testable import UniqIOS

/// Профиль с сервера для проверок привязки почты. Не внутри тестового класса: он изолирован под главный актёр,
/// а заглушка синхронизации вызывает функцию из своих методов.
private func emailProfile(_ email: String, verified: Bool? = nil, binding: Bool? = nil) -> RemoteProfile {
    RemoteProfile(id: "email-tests", firstName: "Анна", lastName: "Смирнова", email: email, group: "", eiosLogin: "",
                  hasEiosPassword: false, telegramId: nil, telegramUsername: "", vkId: nil, appleId: "",
                  hasAvatar: false, emailVerified: verified, emailBinding: binding)
}

/// Привязка почты кодом из письма: что профиль знает о почте, что сессия делает с подтверждённым адресом, экран.
@MainActor
final class EmailBindingTests: XCTestCase {
    private final class EmailAuthStub: AuthService {
        var currentAccount: TimoraAccount?

        init(email: String) {
            currentAccount = TimoraAccount(provider: .guest, identity: "email-tests", firstName: "Анна",
                                           lastName: "Смирнова", email: email)
        }

        func signIn(provider: AuthProvider, identity: String, email: String?, suggestedName: String?) async throws -> TimoraAccount {
            currentAccount!
        }

        func updateProfile(firstName: String, lastName: String, email: String?) throws -> TimoraAccount {
            guard var account = currentAccount, firstName.count >= 2 else { throw AuthError.emptyName }
            account.firstName = firstName
            account.lastName = lastName
            if let email { account.email = email.trimmingCharacters(in: .whitespacesAndNewlines).lowercased() }
            currentAccount = account
            return account
        }

        func signOut() { currentAccount = nil }
    }

    private final class EmailSyncStub: AccountSyncService {
        var remote: RemoteProfile
        var fetchFails = false
        var updates: [AccountProfileUpdate] = []
        var sentTo: [String] = []
        var confirmed: [String] = []

        init(remote: RemoteProfile) { self.remote = remote }

        func sync(identity: AccountIdentity, profile: AccountProfileUpdate) async throws -> RemoteProfile {
            updates.append(profile)
            return remote
        }

        func fetch(identity: AccountIdentity) async throws -> RemoteProfile? {
            if fetchFails { throw URLError(.notConnectedToInternet) }
            return remote
        }

        func forget(identity: AccountIdentity) async throws {}

        func sendEmailCode(identity: AccountIdentity, email: String) async throws -> Bool {
            sentTo.append(email)
            return true
        }

        func confirmEmail(identity: AccountIdentity, email: String, code: String) async throws -> RemoteProfile {
            confirmed.append(code)
            remote = emailProfile(email, verified: true, binding: true)
            return remote
        }
    }

    private let drafts = ProfileDraftStorage(read: { nil }, write: { _ in })

    private func session(email: String, remote: RemoteProfile) -> (TimoraSession, EmailSyncStub, EmailAuthStub) {
        let auth = EmailAuthStub(email: email)
        let sync = EmailSyncStub(remote: remote)
        return (TimoraSession(auth: auth, sync: sync, profileDrafts: drafts), sync, auth)
    }

    // ── адрес ──────────────────────────────────────────────────────────────

    func testAddressIsTrimmedAndLowercased() {
        XCTAssertEqual(EmailBinding.normalized("  Anna.Smirnova@Yandex.RU \n"), "anna.smirnova@yandex.ru")
    }

    func testRoughCheckLetsAnAddressThroughAndStopsObviousGarbage() {
        for address in ["anna@yandex.ru", "a@nsmu.ru", "student.name+timora@gmail.com"] {
            XCTAssertTrue(EmailBinding.looksRight(address), address)
        }
        for address in ["", "anna", "anna@", "@yandex.ru", "anna@yandex", "anna smith@yandex.ru", "a@@x.y"] {
            XCTAssertFalse(EmailBinding.looksRight(address), address)
        }
    }

    // ── профиль ────────────────────────────────────────────────────────────

    func testProfileReadsWhatTheServerSaysAboutTheEmail() throws {
        let json = #"{"id":"p1","firstName":"Анна","lastName":"","email":"a@yandex.ru","group":"","eiosLogin":"","hasEiosPassword":false,"telegramUsername":"","appleId":"","hasAvatar":false,"emailVerified":true,"emailBinding":true}"#
        let profile = try JSONDecoder().decode(RemoteProfile.self, from: Data(json.utf8))
        XCTAssertEqual(profile.emailStatus, EmailStatus(binding: true, verified: true))
    }

    func testOldServerLeavesTheEmailStatusUnknown() {
        XCTAssertNil(emailProfile("a@yandex.ru").emailStatus)
    }

    // ── сессия ─────────────────────────────────────────────────────────────

    func testConfirmedAddressIsRememberedOnTheDeviceAndSentToTheServer() async throws {
        let (session, sync, auth) = session(email: "old@yandex.ru", remote: emailProfile("old@yandex.ru", binding: true))
        // Сервер возвращает адрес как вписали; на устройстве он хранится без пробелов по краям и строчными буквами — как и поле профиля раньше.
        try await session.confirmEmail(" Anna@Yandex.RU ", code: "012345")
        XCTAssertEqual(sync.confirmed, ["012345"])
        XCTAssertEqual(session.account?.email, "anna@yandex.ru")
        XCTAssertEqual(auth.currentAccount?.email, "anna@yandex.ru")
        XCTAssertEqual(session.emailStatus, EmailStatus(binding: true, verified: true))
        // Профиль уезжает на сервер ещё раз — уже с подтверждённым адресом.
        await session.retryPendingProfile()
        XCTAssertFalse(sync.updates.isEmpty)
        XCTAssertTrue(sync.updates.allSatisfy { $0.email == "anna@yandex.ru" }, "\(sync.updates.map(\.email))")
    }

    func testSavingTheNameLaterKeepsTheConfirmedAddress() async throws {
        let (session, sync, _) = session(email: "old@yandex.ru", remote: emailProfile("old@yandex.ru", binding: true))
        try await session.confirmEmail("anna@yandex.ru", code: "012345")
        XCTAssertTrue(session.saveProfile(firstName: "Анна", lastName: "Иванова", email: nil))
        await session.retryPendingProfile()
        XCTAssertEqual(session.account?.email, "anna@yandex.ru")
        // Отправки до и после сохранения имени могут слиться в одну — важно, что ни одна не увезла старый адрес.
        XCTAssertFalse(sync.updates.isEmpty)
        XCTAssertTrue(sync.updates.allSatisfy { $0.email == "anna@yandex.ru" }, "\(sync.updates.map(\.email))")
    }

    func testConfirmedServerAddressWinsOverTheOneTypedOnTheDevice() async {
        let (session, sync, _) = session(email: "typed@yandex.ru", remote: emailProfile("anna@yandex.ru", verified: true, binding: true))
        await session.apply(sync.remote)
        XCTAssertEqual(session.account?.email, "anna@yandex.ru")
        XCTAssertEqual(session.emailStatus, EmailStatus(binding: true, verified: true))
        // Иначе следующая отправка профиля вернула бы на сервер непроверенный адрес и сняла подтверждение.
        XCTAssertTrue(session.saveProfile(firstName: "Анна", lastName: "Смирнова", email: nil))
        await session.retryPendingProfile()
        XCTAssertFalse(sync.updates.isEmpty)
        XCTAssertTrue(sync.updates.allSatisfy { $0.email == "anna@yandex.ru" }, "\(sync.updates.map(\.email))")
    }

    func testUnconfirmedServerAddressDoesNotReplaceTheLocalOne() async {
        let (session, sync, _) = session(email: "typed@yandex.ru", remote: emailProfile("server@yandex.ru", verified: false, binding: true))
        await session.apply(sync.remote)
        XCTAssertEqual(session.account?.email, "typed@yandex.ru")
        XCTAssertEqual(session.emailStatus, EmailStatus(binding: true, verified: false))
    }

    func testStatusIsAskedWhenTheProfileScreenOpens() async {
        let (online, sync, _) = session(email: "a@yandex.ru", remote: emailProfile("a@yandex.ru", verified: false, binding: true))
        XCTAssertNil(online.emailStatus)
        await online.loadEmailStatus()
        XCTAssertEqual(online.emailStatus, EmailStatus(binding: true, verified: false))
        // Сервер не ответил — остаётся прежнее текстовое поле, экран не висит на «уточняем».
        sync.fetchFails = true
        let offline = TimoraSession(auth: EmailAuthStub(email: "a@yandex.ru"), sync: sync, profileDrafts: drafts)
        await offline.loadEmailStatus()
        XCTAssertEqual(offline.emailStatus, EmailStatus(binding: false, verified: false))
    }

    func testSigningOutForgetsWhatTheServerSaid() async {
        let (session, _, _) = session(email: "a@yandex.ru", remote: emailProfile("a@yandex.ru", verified: true, binding: true))
        await session.loadEmailStatus()
        XCTAssertEqual(session.emailStatus?.verified, true)
        session.signOut()
        XCTAssertNil(session.emailStatus)
    }

    func testCodeGoesToTheServerAsTyped() async throws {
        let (session, sync, _) = session(email: "", remote: emailProfile("", binding: true))
        let sent = try await session.sendEmailCode(to: "anna@yandex.ru")
        XCTAssertTrue(sent)
        XCTAssertEqual(sync.sentTo, ["anna@yandex.ru"])
    }

    // ── экран ──────────────────────────────────────────────────────────────

    func testEveryStepRenders() {
        for step in [EmailBindingStep.address, .code, .done] {
            let (session, _, _) = session(email: "anna@yandex.ru",
                                          remote: emailProfile("anna@yandex.ru", verified: step == .done, binding: true))
            // Без NavigationStack: навигации нужно окно, ImageRenderer обходит без него и падает.
            let renderer = ImageRenderer(content: EmailBindingView(demoStep: step).environmentObject(session))
            renderer.proposedSize = ProposedViewSize(width: 393, height: 720)
            XCTAssertNotNil(renderer.uiImage, "\(step)")
        }
    }

    func testProfileEditorRendersWithBoundAndWithFreeEmail() {
        let store = AppStore(api: StubAPI())
        let bound = session(email: "anna@yandex.ru", remote: emailProfile("anna@yandex.ru", verified: true, binding: true)).0
        let free = session(email: "anna@yandex.ru", remote: emailProfile("anna@yandex.ru")).0
        for session in [bound, free] {
            let renderer = ImageRenderer(content: EditProfileView()
                .environmentObject(session)
                .environment(store))
            renderer.proposedSize = ProposedViewSize(width: 393, height: 1100)
            XCTAssertNotNil(renderer.uiImage)
        }
    }
}
