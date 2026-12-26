import SwiftUI

/// Съёмка для App Store: экраны, до которых иначе нужно дойти касаниями, открываются ссылкой
/// `xcrun simctl launch … -timora.openURL timora://debug/code` (или `…/grades`, `…/eios`, `…/practice`,
/// `…/session`, `…/mind`, `…/email`). Только Debug-сборка:
/// в релизе модификатор ничего не делает, а ссылка `timora://debug/…` игнорируется.
extension View {
    func timoraDebugScreens(_ router: TimoraRouter) -> some View {
        #if DEBUG
        return modifier(DebugScreens(router: router))
        #else
        return self
        #endif
    }
}

#if DEBUG
private struct DebugScreens: ViewModifier {
    @ObservedObject var router: TimoraRouter

    private var isOpen: Binding<Bool> {
        Binding(get: { router.debugScreen != nil }, set: { if !$0 { router.debugScreen = nil } })
    }

    /// Код для пары на весь экран — как у старосты (ответ приходит из демо-посещаемости на телефоне).
    private static let demoClass: TodayClass? = {
        let json = #"{"subjectId":1,"discipline":"Управление проектами","type":"Лекция","date":"2026-09-30","start":"13:45","end":"15:20","mode":"code","open":true,"closes":"14:05","present":7,"total":21}"#
        return try? JSONDecoder().decode(TodayClass.self, from: Data(json.utf8))
    }()

    func body(content: Content) -> some View {
        content.fullScreenCover(isPresented: isOpen) {
            switch router.debugScreen {
            case "code":
                if let entry = Self.demoClass { CodeScreenView(entry: entry) }
            case "grades":
                NavigationStack { GradesView() }
            case let name? where name == "eios" || name.hasPrefix("eios/"):
                EiosDebugScreen(route: String(name.dropFirst(4)))
            case let name? where name == "practice" || name.hasPrefix("practice/"):
                PracticeDebugScreen(route: String(name.dropFirst(8)))
            case "session":
                // Экзамены на главной — блок виден только в сессию, поэтому смотрим его здесь.
                SessionDebugScreen()
            case let name? where name == "mind" || name.hasPrefix("mind/"):
                MindDebugScreen(route: String(name.dropFirst(4)))
            case let name? where name == "email" || name.hasPrefix("email/"):
                EmailDebugScreen(route: String(name.dropFirst(5)))
            case "profile-edit":
                // Страница правки профиля (имя, почта, способы входа со статусами) в настоящем окружении.
                NavigationStack { EditProfileView() }
            default:
                EmptyView()
            }
        }
    }
}

/// `timora://debug/session` — строки предстоящих экзаменов на вымышленных данных.
private struct SessionDebugScreen: View {
    @Environment(\.dismiss) private var dismiss

    var body: some View {
        NavigationStack {
            ScrollView {
                VStack(alignment: .leading, spacing: Timora.Spacing.m) {
                    TimoraSectionTitle(title: "Предстоящие экзамены", trailing: "\(ReviewDemo.exams.count)")
                    ForEach(ReviewDemo.exams) { exam in
                        Button {} label: { SessionExamRow(exam: exam) }
                            .buttonStyle(.timoraPressable)
                    }
                }
                .timoraScreenPadding()
                .padding(.top, Timora.Spacing.l)
            }
            .timoraScreenBackground()
            .overlay(alignment: .topTrailing) {
                Button { dismiss() } label: {
                    Image(systemName: "xmark")
                        .font(.system(size: 14.5, weight: .semibold))
                        .foregroundStyle(Timora.Color.ink)
                        .frame(width: Timora.Size.icon, height: Timora.Size.icon)
                        .background(Timora.Color.surface, in: Circle())
                        .overlay(Circle().strokeBorder(Timora.Color.border, lineWidth: 1))
                }
                .buttonStyle(.plain)
                .accessibilityLabel("Закрыть")
                .padding(Timora.Spacing.l)
            }
        }
    }
}

/// Карточки и подготовка к тесту на вымышленных данных.
/// `timora://debug/practice` — лента наборов; `/deck/<id>` — набор; `/deck/<id>/<режим>` — сразу занятие
/// (flashcards, learn, test, write, match); `/lesson` — наборы пары; `/quiz` — подготовка к тесту;
/// `/editor` — новый набор.
private struct PracticeDebugScreen: View {
    let route: [String]
    @Environment(\.dismiss) private var dismiss

    init(route: String) {
        PracticeStore.shared.useDemo()
        self.route = route.split(separator: "/").map(String.init)
    }

    private var close: some View {
        Button { dismiss() } label: {
            Image(systemName: "xmark")
                .font(.system(size: 14.5, weight: .semibold))
                .foregroundStyle(Timora.Color.ink)
                .frame(width: Timora.Size.icon, height: Timora.Size.icon)
                .background(Timora.Color.surface, in: Circle())
                .overlay(Circle().strokeBorder(Timora.Color.border, lineWidth: 1))
        }
        .buttonStyle(.plain)
        .accessibilityLabel("Закрыть")
        .padding(.trailing, Timora.Spacing.l)
    }

    var body: some View {
        Group {
            switch route.first {
            case "deck":
                deck
            case "lesson":
                LessonFlashcardsView(scope: .lesson("2026-12-04|10:00|English", owner: "demo", institution: "demo", group: "demo"))
            case "quiz":
                QuizPracticeView(isModal: true)
            case "editor":
                DeckEditorView(target: DeckEditorTarget(scope: .own(owner: "demo"))) { _ in }
            default:
                FlashcardsHomeView()
                    .overlay(alignment: .topTrailing) { close.padding(.top, Timora.Spacing.l) }
            }
        }
        .onDisappear { PracticeStore.shared.forget() }
    }

    @ViewBuilder
    private var deck: some View {
        if route.count > 1, let deck = PracticeDemo.decks().first(where: { $0.id == route[1] }) {
            let scope = PracticeScope.own(owner: "demo")
            if route.count > 2, let mode = StudyMode(rawValue: route[2]) {
                StudySessionView(target: StudySessionTarget(deck: deck, cards: deck.cards ?? [], key: deck.id,
                                                           mode: mode, options: StudyOptions()))
            } else {
                NavigationStack { DeckView(deck: deck, scope: scope) }
            }
        } else {
            Text("Нет такого набора")
        }
    }
}
/// Раздел «Задания и тесты ЭИОС» на вымышленных данных. У экрана своя навигация, поэтому он не в NavigationStack.
/// `timora://debug/eios` — список работ; далее `/courses`, `/course/<id>`, `/work/<id>`, `/module/<курс>/<элемент>`,
/// `/attempt/<курс>/<элемент>` (сразу прохождение теста), `/attempt/<курс>/<элемент>/tutor` (то же с подсказкой Mind),
/// `/review/<курс>/<элемент>/<попытка>`.
private struct EiosDebugScreen: View {
    let focus: String?
    let path: [EiosDestination]
    let segment: EiosHubView.Segment?
    @Environment(\.dismiss) private var dismiss

    init(route: String) {
        // Демо-режим включаем до первой отрисовки: раздел сразу открывается на вымышленных данных.
        EiosStore.shared.useDemo()
        let parts = route.split(separator: "/").map(String.init)
        let numbers = parts.dropFirst().compactMap(Int.init)
        var path: [EiosDestination] = []
        var focus: String?
        var segment: EiosHubView.Segment?
        switch parts.first {
        case "courses":
            segment = .courses
        case "course":
            path = numbers.last.map { [.course($0)] } ?? []
        case "work":
            focus = parts.count > 1 ? parts[1] : nil
        case "module", "attempt":
            if numbers.count == 2 {
                if parts.first == "attempt" { EiosStore.shared.debugAttempt = true }
                path = [.module(course: numbers[0], cmid: numbers[1], known: nil)]
                // `/tutor`: у вопросов видна кнопка Mind, подсказка первого открывается сама — тоже без сети.
                if parts.last == "tutor" {
                    EiosStore.shared.debugTutor = true
                    MindStore.shared.useDemo(history: false)
                }
            }
        case "review":
            if numbers.count == 3 {
                path = [.review(course: numbers[0], cmid: numbers[1], quiz: numbers[1], attempt: numbers[2])]
            }
        default:
            break
        }
        self.path = path
        self.focus = focus
        self.segment = segment
    }

    var body: some View {
        EiosHubView(focus: focus, debugPath: path, debugSegment: segment)
            .onDisappear {
                EiosStore.shared.forget()
                MindStore.shared.forgetDemo()
            }
            .overlay(alignment: .topTrailing) {
                Button { dismiss() } label: {
                    Image(systemName: "xmark")
                        .font(.system(size: 14.5, weight: .semibold))
                        .foregroundStyle(Timora.Color.ink)
                        .frame(width: Timora.Size.icon, height: Timora.Size.icon)
                        .background(Timora.Color.surface, in: Circle())
                        .overlay(Circle().strokeBorder(Timora.Color.border, lineWidth: 1))
                }
                .buttonStyle(.plain)
                .accessibilityLabel("Закрыть")
                .padding(.trailing, Timora.Spacing.l)
                .padding(.top, Timora.Spacing.xs)
            }
    }
}

/// Mind на вымышленных данных — без сети и без настоящей модели.
/// `timora://debug/mind` — диалог; `/welcome` — первый экран со знаком и подсказками.
private struct MindDebugScreen: View {
    @Environment(\.dismiss) private var dismiss

    @State private var store: MindStore

    init(route: String) {
        let store = MindStore(storesHistory: false)
        store.useDemo(history: route.split(separator: "/").first != "welcome")
        _store = State(initialValue: store)
    }

    var body: some View {
        MindView(onClose: { dismiss() }, store: store)
            .onDisappear { store.stop() }
    }
}

/// Привязка почты на вымышленном аккаунте — без сети: письмо не уходит, подходит любой код из шести цифр.
/// `timora://debug/email` — ввод адреса; `/code` — ввод кода; `/done` — уже подтверждённая почта.
private struct EmailDebugScreen: View {
    @Environment(\.dismiss) private var dismiss
    @StateObject private var session: TimoraSession
    private let step: EmailBindingStep?

    init(route: String) {
        let verified = route.hasPrefix("done")
        step = verified ? .done : (route.hasPrefix("code") ? .code : nil)
        _session = StateObject(wrappedValue: TimoraSession(
            auth: EmailDebugAuth(email: verified ? "anna@yandex.ru" : "old@yandex.ru"),
            sync: EmailDebugSync(verified: verified, email: verified ? "anna@yandex.ru" : "old@yandex.ru"),
            profileDrafts: ProfileDraftStorage(read: { nil }, write: { _ in })
        ))
    }

    var body: some View {
        NavigationStack {
            EmailBindingView(demoStep: step)
                .toolbar {
                    ToolbarItem(placement: .topBarLeading) {
                        Button { dismiss() } label: {
                            Image(systemName: "xmark")
                                .font(.system(size: 14.5, weight: .semibold))
                                .foregroundStyle(Timora.Color.ink)
                                .frame(width: Timora.Size.icon, height: Timora.Size.icon)
                                .background(Timora.Color.surface, in: Circle())
                                .overlay(Circle().strokeBorder(Timora.Color.border, lineWidth: 1))
                        }
                        .buttonStyle(.plain)
                        .accessibilityLabel("Закрыть")
                    }
                }
        }
        .environmentObject(session)
    }
}

private final class EmailDebugAuth: AuthService {
    var currentAccount: TimoraAccount?

    init(email: String) {
        currentAccount = TimoraAccount(provider: .guest, identity: "debug-email", firstName: "Анна",
                                       lastName: "Смирнова", email: email)
    }

    func signIn(provider: AuthProvider, identity: String, email: String?, suggestedName: String?) async throws -> TimoraAccount {
        currentAccount!
    }

    func updateProfile(firstName: String, lastName: String, email: String?) throws -> TimoraAccount {
        var account = currentAccount ?? TimoraAccount(provider: .guest, identity: "debug-email")
        account.firstName = firstName
        account.lastName = lastName
        if let email { account.email = email }
        currentAccount = account
        return account
    }

    func signOut() { currentAccount = nil }
}

private final class EmailDebugSync: AccountSyncService {
    private var verified: Bool
    private var email: String

    init(verified: Bool, email: String) {
        self.verified = verified
        self.email = email
    }

    private var profile: RemoteProfile {
        RemoteProfile(id: "debug-email", firstName: "Анна", lastName: "Смирнова", email: email, group: "", eiosLogin: "",
                      hasEiosPassword: false, telegramId: nil, telegramUsername: "", vkId: nil, appleId: "",
                      hasAvatar: false, emailVerified: verified, emailBinding: true)
    }

    func sync(identity: AccountIdentity, profile: AccountProfileUpdate) async throws -> RemoteProfile { self.profile }
    func fetch(identity: AccountIdentity) async throws -> RemoteProfile? { profile }
    func forget(identity: AccountIdentity) async throws {}

    func sendEmailCode(identity: AccountIdentity, email: String) async throws -> Bool {
        self.email = email
        return true
    }

    func confirmEmail(identity: AccountIdentity, email: String, code: String) async throws -> RemoteProfile {
        verified = true
        self.email = email
        return profile
    }
}

#endif
