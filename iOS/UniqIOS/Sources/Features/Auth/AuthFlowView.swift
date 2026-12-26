import AuthenticationServices
import SwiftUI

/// Почта, ЭИОС, внешние сервисы и гостевой режим.
struct AuthFlowView: View {
    var body: some View {
        NavigationStack {
            AuthMethodView()
        }
        .tint(Timora.Color.ink)
    }
}

struct AuthMethodView: View {
    @EnvironmentObject private var session: TimoraSession
    /// Какой из знаков сейчас в работе — на нём крутится индикатор, остальные ждут.
    @State private var working: BrandMark?
    /// Telegram и ВКонтакте — вход по коду в боте / сообществе (экран TelegramSignInView).
    @State private var codeNetwork: SocialNetwork?
    @State private var email = ""
    @State private var sentTo = ""
    @State private var code = ""
    @State private var resendAt = Date.distantPast
    @State private var emailWorking = false
    @FocusState private var emailField: EmailField?
    private enum EmailField { case address, code }

    private var isWorking: Bool { session.isBusy || working != nil || emailWorking }
    private var address: String { EmailBinding.normalized(email) }
    private var normalizedCode: String { String(code.filter { $0.isASCII && $0.isNumber }.prefix(6)) }

    /// Знаки в порядке, который задал владелец: ВКонтакте, Telegram, Google, Яндекс, Apple.
    /// Google и Яндекс видны всегда (просьба владельца 29.09); пока на сервере нет ключей провайдера,
    /// нажатие объясняет, что вход скоро заработает.
    private var marks: [BrandMark] {
        BrandMark.allCases.filter { $0 != .apple || AppleSignIn.isAvailable }
    }

    @Environment(\.horizontalSizeClass) private var sizeClass

    var body: some View {
        GeometryReader { proxy in
            if sizeClass == .regular, proxy.size.width >= AuthShowcase.sideBySideFrom {
                // iPad: слева — что умеет Timora, справа — вход. Места много: показываем, ради чего входить.
                HStack(spacing: 0) {
                    AuthShowcase()
                        .frame(width: (proxy.size.width * 0.42).rounded())
                    ScrollView {
                        options(showsBrand: false)
                            .timoraScreenPadding(.form, margin: Timora.Spacing.screenWide)
                            .frame(maxWidth: .infinity, minHeight: proxy.size.height, alignment: .center)
                    }
                }
            } else {
                ScrollView {
                    options(showsBrand: true)
                        .timoraScreenPadding(.form, margin: Timora.Spacing.screenWide)
                }
            }
        }
        .scrollDismissesKeyboard(.interactively)
        .timoraScreenBackground(Timora.Color.elevatedBackground)
        .toolbar(.hidden, for: .navigationBar)
        .navigationDestination(item: $codeNetwork) { network in TelegramSignInView(network: network) }
        .task { await session.refreshSocialProviders() }
    }

    /// Способы входа. Рядом с витриной iPad знак Timora уже есть слева — второй раз его не рисуем.
    private func options(showsBrand: Bool) -> some View {
        VStack(spacing: 0) {
            if showsBrand {
                VStack(spacing: Timora.Spacing.m) {
                    TimoraBrandMark(size: 44)
                    Text("Timora")
                        .font(Timora.Font.custom(25.5, .bold))
                        .foregroundStyle(Timora.Color.ink)
                }
                .padding(.top, 43)
            }

            // Заголовок крупнее остального текста, как на образце экрана входа.
            VStack(alignment: .leading, spacing: Timora.Spacing.s) {
                Text("Вход в Timora").font(Timora.Font.display)
                Text("Зайдите, чтобы получить доступ к расписанию, заметкам и карте")
                    .font(Timora.Font.custom(16))
                    .foregroundStyle(Timora.Color.inkSecondary)
            }
            .padding(.top, showsBrand ? 36 : Timora.Spacing.l)
            .frame(maxWidth: .infinity, alignment: .leading)

            // Вход по почте — на месте прежней плашки «Войти через ЭИОС»; сам ЭИОС теперь значок в ряду сервисов.
            emailForm
                .padding(.top, Timora.Spacing.xxl + Timora.Spacing.l)

            // Гостевой вход — обведённая строка во всю ширину: работает как прежняя широкая плашка.
            guestRow
                .padding(.top, Timora.Spacing.xxxl)

            TimoraDividerLabel(title: "Или через сервис")
                .padding(.top, Timora.Spacing.xxxl + Timora.Spacing.m)

            ViewThatFits(in: .horizontal) {
                serviceRow { eiosButton; ForEach(marks, content: markButton) }
                VStack(spacing: Timora.Spacing.m) {
                    serviceRow { eiosButton; ForEach(Array(marks.prefix(2)), content: markButton) }
                    serviceRow { ForEach(Array(marks.dropFirst(2)), content: markButton) }
                }
            }
            .padding(.top, Timora.Spacing.xxxl + Timora.Spacing.xs)

            if let error = session.errorMessage {
                Text(error)
                    .font(Timora.Font.caption)
                    .foregroundStyle(Timora.Color.critical)
                    .multilineTextAlignment(.center)
                    .frame(maxWidth: .infinity)
                    .padding(.top, Timora.Spacing.l)
            }

            // Коротко и кликабельно: сами документы открываются по нажатию.
            Text("Продолжая, вы соглашаетесь с [Политикой конфиденциальности](\(PrivacyLinks.policy.absoluteString)) и [условиями обработки персональных данных](\(ConsentPolicy.privacy.absoluteString)).")
                .font(Timora.Font.caption)
                .foregroundStyle(Timora.Color.inkTertiary)
                .tint(Timora.Color.inkSecondary)
                .multilineTextAlignment(.center)
                .fixedSize(horizontal: false, vertical: true)
                .padding(.top, Timora.Spacing.xxxl + Timora.Spacing.s)
                .padding(.bottom, Timora.Spacing.xxl)
        }
    }

    /// Гость — обведённая капсула во всю ширину: значок, название и шеврон справа.
    private var guestRow: some View {
        Button { signInAsGuest() } label: {
            HStack(spacing: Timora.Spacing.l) {
                Image(systemName: "person")
                    .font(.system(size: 20, weight: .regular))
                Text("Продолжить как гость")
                    .font(Timora.Font.custom(16, .bold))
                Spacer(minLength: 0)
                Image(systemName: "chevron.right")
                    .font(.system(size: 15, weight: .semibold))
            }
            .foregroundStyle(Timora.Color.ink)
            .padding(.horizontal, Timora.Spacing.xl)
            .frame(maxWidth: .infinity, minHeight: Timora.Size.control)
            .overlay(Capsule().strokeBorder(Timora.Color.border, lineWidth: 1))
            .contentShape(Capsule())
        }
        .buttonStyle(.plain)
        .disabled(isWorking)
        .accessibilityLabel("Продолжить как гость")
    }

    /// Ряд знаков сервисов по центру строки; уже, чем шесть знаков, — раскладка в два ряда (снаружи).
    private func serviceRow<Content: View>(@ViewBuilder content: () -> Content) -> some View {
        HStack(spacing: Timora.Spacing.m) { content() }
            .fixedSize(horizontal: true, vertical: false)
            .frame(maxWidth: .infinity)
    }

    private var emailForm: some View {
        VStack(alignment: .leading, spacing: Timora.Spacing.l) {
            if sentTo.isEmpty {
                TimoraTextField(placeholder: "Электронная почта", text: $email, icon: "envelope",
                                keyboard: .emailAddress, contentType: .emailAddress, submitLabel: .send,
                                onSubmit: sendEmailCode, outlined: true)
                    .focused($emailField, equals: .address)
            } else {
                Text("Код отправлен на \(sentTo)")
                    .font(Timora.Font.custom(14))
                    .foregroundStyle(Timora.Color.inkSecondary)
                TimoraTextField(placeholder: "Код из письма", text: $code,
                                icon: "number", keyboard: .numberPad, contentType: .oneTimeCode,
                                submitLabel: .go, onSubmit: verifyEmail, outlined: true)
                    .focused($emailField, equals: .code)
                    .onChange(of: code) { _, value in
                        if value != normalizedCode { code = normalizedCode }
                    }
            }

            AuthPrimaryButton(title: sentTo.isEmpty ? "Получить код" : "Войти", icon: "arrow.right",
                              isLoading: emailWorking,
                              isDisabled: isWorking || (sentTo.isEmpty ? !EmailBinding.looksRight(address) : normalizedCode.count != 6)) {
                if sentTo.isEmpty { sendEmailCode() }
                else { verifyEmail() }
            }
            if !sentTo.isEmpty {
                ViewThatFits(in: .horizontal) {
                    HStack { changeEmail; Spacer(); resendEmail }
                    VStack(alignment: .leading, spacing: Timora.Spacing.s) { changeEmail; resendEmail }
                }
                .font(Timora.Font.calloutStrong)
            }
        }
    }

    private var changeEmail: some View {
        Button("Изменить почту") {
            sentTo = ""
            code = ""
            session.errorMessage = nil
            emailField = .address
        }
        .disabled(isWorking)
    }

    private var resendEmail: some View {
        TimelineView(.periodic(from: .now, by: 1)) { context in
            let seconds = max(0, Int(ceil(resendAt.timeIntervalSince(context.date))))
            Button(seconds > 0 ? "Новый код через \(seconds) с" : "Отправить код снова", action: sendEmailCode)
                .disabled(isWorking || seconds > 0)
        }
    }

    private func sendEmailCode() {
        let target = sentTo.isEmpty ? address : sentTo
        guard !isWorking, EmailBinding.looksRight(target) else { return }
        emailWorking = true
        session.errorMessage = nil
        Task {
            defer { emailWorking = false }
            do {
                let seconds = try await session.requestEmailSignInCode(target)
                sentTo = target
                resendAt = Date().addingTimeInterval(TimeInterval(seconds))
                code = ""
                emailField = .code
            } catch {
                session.errorMessage = TimoraAppError.describe(error)
            }
        }
    }

    private func verifyEmail() {
        guard !isWorking, !sentTo.isEmpty, normalizedCode.count == 6 else { return }
        emailWorking = true
        session.errorMessage = nil
        Task {
            defer { emailWorking = false }
            do {
                try await session.signInWithEmail(sentTo, code: normalizedCode)
            } catch {
                session.errorMessage = TimoraAppError.describe(error)
            }
        }
    }

    /// Вход через ЭИОС — знак Moodle (его выбрал владелец) в одном ряду с сервисами. Раньше здесь была
    /// широкая плашка; по нажатию открывается весь экран входа: вуз, логин и пароль.
    private var eiosButton: some View {
        NavigationLink { EIOSSignInView() } label: {
            serviceRing { EIOSBrandCircle(size: 38) }
        }
        .buttonStyle(BrandButtonStyle())
        .disabled(isWorking)
        .accessibilityLabel("Войти через ЭИОС")
    }

    /// Круглый знак сервиса: нажатие запускает вход, пока идёт вход — на знаке индикатор.
    private func markButton(_ mark: BrandMark) -> some View {
        Button { start(mark) } label: {
            serviceRing {
                BrandCircle(mark: mark, size: 38)
                    .overlay {
                        if working == mark {
                            Circle().fill(.black.opacity(0.35))
                            ProgressView().tint(.white)
                        }
                    }
            }
        }
        .buttonStyle(BrandButtonStyle())
        .disabled(isWorking)
        .accessibilityLabel("Войти через \(mark.title)")
    }

    /// Знак сервиса в тонкой окружности — как на образце экрана входа.
    private func serviceRing<Content: View>(@ViewBuilder content: () -> Content) -> some View {
        content()
            .frame(width: 46, height: 46)
            .overlay(Circle().strokeBorder(Timora.Color.border, lineWidth: 1))
            .contentShape(Circle())
    }

    private func start(_ mark: BrandMark) {
        session.errorMessage = nil
        switch mark {
        case .telegram:
            codeNetwork = .telegram
        case .vk:
            codeNetwork = .vk
        case .google, .yandex:
            working = mark
            Task {
                await session.signInWithSocial(mark == .google ? .google : .yandex)
                working = nil
            }
        case .apple:
            working = mark
            Task {
                await session.signInWithApple()
                working = nil
            }
        }
    }

    private func signInAsGuest() {
        Task { await session.completeGuestSignIn() }
    }
}

/// Кнопка экрана входа — капсула с крупной подписью и стрелкой справа. Активная — контрастная; неактивная
/// (почта ещё не заполнена) — приглушённая, но подпись остаётся яркой и читаемой.
private struct AuthPrimaryButton: View {
    let title: String
    var icon: String?
    var isLoading = false
    var isDisabled = false
    let action: () -> Void

    var body: some View {
        Button(action: action) {
            HStack(spacing: Timora.Spacing.s) {
                Text(title).font(Timora.Font.custom(16, .bold))
                if isLoading {
                    ProgressView().tint(isDisabled ? Timora.Color.ink : Timora.Color.onInk)
                } else if let icon {
                    Image(systemName: icon).font(.system(size: 16, weight: .semibold))
                }
            }
            .foregroundStyle(isDisabled ? Timora.Color.ink : Timora.Color.onInk)
            .frame(maxWidth: .infinity)
            .frame(height: Timora.Size.control)
            .background(isDisabled ? Timora.Color.surfaceMuted : Timora.Color.ink)
            .clipShape(Capsule())
        }
        .buttonStyle(.plain)
        // Не .disabled: система дополнительно гасит текст, и подпись неактивной кнопки станет нечитаемой.
        .allowsHitTesting(!(isDisabled || isLoading))
        .accessibilityAddTraits(isDisabled ? .isStaticText : [])
    }
}

struct EIOSBrandCircle: View {
    var size: CGFloat

    var body: some View {
        Image("EIOSMoodleMark")
            .resizable()
            .scaledToFit()
            .padding(size * 0.05)
            .frame(width: size, height: size)
            .background(.white, in: Circle())
            .clipShape(Circle())
            .overlay(Circle().strokeBorder(Timora.Color.ink.opacity(0.13)))
            .accessibilityHidden(true)
    }
}

/// Нажатие на знак сервиса: лёгкое уменьшение, как у системных кнопок.
private struct BrandButtonStyle: ButtonStyle {
    func makeBody(configuration: Configuration) -> some View {
        configuration.label
            .scaleEffect(configuration.isPressed ? 0.92 : 1)
            .opacity(configuration.isPressed ? 0.85 : 1)
            .animation(.easeOut(duration: 0.12), value: configuration.isPressed)
    }
}

/// Витрина Timora слева от входа на iPad: тёмная панель с тем, что даёт приложение.
private struct AuthShowcase: View {
    /// С этой ширины окна витрина и вход стоят рядом; уже — привычный экран в одну колонку.
    static let sideBySideFrom: CGFloat = 900

    private let features: [(icon: String, title: String, text: String)] = [
        ("calendar", "Вся неделя сразу", "Пары, окна и переносы — на iPad неделя целиком, столбцами"),
        ("chart.bar.doc.horizontal", "Оценки и сессия", "Зачётка ЭИОС, средний балл, экзамены и пересдачи"),
        ("note.text", "Заметки к парам", "Что принести и что задали — рядом с нужной парой"),
        ("checkmark.seal", "Посещаемость", "Отметка на паре кодом или у корпуса, журнал старосты"),
        ("square.grid.2x2", "Виджеты", "Ближайшая пара и справки на экране «Домой»"),
        ("lock.shield", "Данные под защитой", "Шифрование, вход через Apple, Telegram, ВКонтакте"),
    ]

    var body: some View {
        GeometryReader { proxy in
            ScrollView {
                VStack(alignment: .leading, spacing: 0) {
                    HStack(spacing: Timora.Spacing.m) {
                        TimoraBrandMark(size: 40, color: Timora.Color.onInk)
                        Text("Timora")
                            .font(Timora.Font.custom(28, .bold))
                            .foregroundStyle(Timora.Color.onInk)
                    }
                    Text("Расписание, оценки и справки — в одном приложении")
                        .font(Timora.Font.custom(26, .bold))
                        .foregroundStyle(Timora.Color.onInk)
                        .fixedSize(horizontal: false, vertical: true)
                        .padding(.top, Timora.Spacing.xxxl)
                    Text("Для студентов Новосибирска, Томска, Кемерово и Екатеринбурга")
                        .font(Timora.Font.body)
                        .foregroundStyle(Timora.Color.onInk.opacity(0.65))
                        .padding(.top, Timora.Spacing.m)

                    VStack(alignment: .leading, spacing: Timora.Spacing.xl) {
                        ForEach(features, id: \.title) { feature in
                            HStack(alignment: .top, spacing: Timora.Spacing.l) {
                                Image(systemName: feature.icon)
                                    .font(.system(size: 15, weight: .semibold))
                                    .foregroundStyle(Timora.Color.onInk)
                                    .frame(width: 36, height: 36)
                                    .background(Timora.Color.onInk.opacity(0.12))
                                    .clipShape(RoundedRectangle(cornerRadius: Timora.Radius.small, style: .continuous))
                                VStack(alignment: .leading, spacing: 2) {
                                    Text(feature.title)
                                        .font(Timora.Font.headline)
                                        .foregroundStyle(Timora.Color.onInk)
                                    Text(feature.text)
                                        .font(Timora.Font.caption)
                                        .foregroundStyle(Timora.Color.onInk.opacity(0.65))
                                        .fixedSize(horizontal: false, vertical: true)
                                }
                            }
                            .accessibilityElement(children: .combine)
                        }
                    }
                    .padding(.top, Timora.Spacing.xxxl + Timora.Spacing.l)

                    Text("iPhone · iPad · Telegram · ВКонтакте · mytimora.ru")
                        .font(Timora.Font.caption)
                        .foregroundStyle(Timora.Color.onInk.opacity(0.45))
                        .padding(.top, Timora.Spacing.xxxl + Timora.Spacing.l)
                }
                .padding(.horizontal, 44)
                .padding(.vertical, 56)
                .frame(maxWidth: 520, alignment: .leading)
                // По центру по высоте, у левого края: витрина уравновешивает форму входа справа.
                .frame(maxWidth: .infinity, minHeight: proxy.size.height, alignment: .leading)
            }
            .scrollBounceBehavior(.basedOnSize)
        }
        .background(Timora.Color.ink.ignoresSafeArea())
    }
}
