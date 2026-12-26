import SwiftUI

/// Адрес, который уходит на сервер, и черновая проверка — окончательную делает сервер.
enum EmailBinding {
    /// Без пробелов по краям и строчными: так адрес хранится и на устройстве, и на сервере.
    static func normalized(_ typed: String) -> String {
        typed.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
    }

    /// Похоже ли на адрес достаточно, чтобы разблокировать «Получить код».
    static func looksRight(_ address: String) -> Bool {
        let parts = address.split(separator: "@", omittingEmptySubsequences: false)
        return parts.count == 2 && !parts[0].isEmpty && !parts[0].contains(" ") && parts[1].contains(".")
    }
}

enum EmailBindingStep { case address, code, done }

/// Привязка почты кодом из письма: «ввели адрес → код на почте → подтвердили» (`/api/account/email/*`).
/// Подтверждённый адрес остаётся таковым, пока его не сменят в профиле.
struct EmailBindingView: View {
    @EnvironmentObject private var session: TimoraSession
    @Environment(\.dismiss) private var dismiss

    @State private var email = ""
    @State private var code = ""
    /// nil, пока при открытии неясно, подтверждён ли уже текущий адрес.
    @State private var step: EmailBindingStep?
    @State private var sentTo = ""
    @State private var isWorking = false
    @State private var problem: String?
    @State private var secondsLeft = 0
    @State private var countdown: Task<Void, Never>?

    /// Шаг, с которого экран открывается, — для отладочной ссылки `timora://debug/email/…`; обычно nil.
    var demoStep: EmailBindingStep? = nil
    private let codeLength = 6
    /// Столько секунд сервер не шлёт повторно.
    private let resendEvery = 60

    init(demoStep: EmailBindingStep? = nil) {
        self.demoStep = demoStep
        _step = State(initialValue: demoStep)
        // Шаг с кодом показываем так, будто письмо ушло на этот адрес.
        _email = State(initialValue: demoStep == nil || demoStep == .done ? "" : "anna@yandex.ru")
        _sentTo = State(initialValue: demoStep == .code ? "anna@yandex.ru" : "")
    }

    var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: Timora.Spacing.l) {
                switch step {
                case .address: addressStep
                case .code: codeStep
                case .done: doneStep
                case nil:
                    ProgressView()
                        .frame(maxWidth: .infinity)
                        .padding(.top, Timora.Spacing.xxxl)
                }
                if step != .done, let problem {
                    Text(problem)
                        .font(Timora.Font.caption)
                        .foregroundStyle(Timora.Color.critical)
                }
            }
            .timoraScreenPadding()
            .padding(.bottom, Timora.Spacing.xxl)
        }
        .scrollDismissesKeyboard(.interactively)
        .timoraScreenBackground()
        .navigationTitle("Почта")
        .navigationBarTitleDisplayMode(.inline)
        .onAppear(perform: start)
        .onChange(of: code) { _, value in
            // На цифровой клавиатуре нет «Готово»: шесть цифр введены — отправляем сами.
            if value.count == codeLength { confirm() }
        }
        .onDisappear { countdown?.cancel() }
    }

    private var addressStep: some View {
        Group {
            Text("Пришлём на адрес код из письма — так мы убедимся, что ящик ваш.")
                .font(Timora.Font.callout)
                .foregroundStyle(Timora.Color.inkSecondary)
            TimoraTextField(
                label: "Email",
                placeholder: "student@example.com",
                text: $email,
                icon: "envelope",
                keyboard: .emailAddress,
                contentType: .emailAddress,
                submitLabel: .send,
                onSubmit: requestCode
            )
            TimoraPrimaryButton(title: "Получить код", isLoading: isWorking, isDisabled: !isAddressReady) {
                requestCode()
            }
        }
    }

    private var codeStep: some View {
        Group {
            Text("Мы отправили код из шести цифр на \(sentTo)")
                .font(Timora.Font.callout)
                .foregroundStyle(Timora.Color.inkSecondary)
            TimoraTextField(
                label: "Код из письма",
                placeholder: String(repeating: "0", count: codeLength),
                text: $code,
                icon: "envelope.open",
                keyboard: .numberPad,
                contentType: .oneTimeCode
            )
            .onChange(of: code) { _, value in
                let digits = value.filter(\.isNumber)
                if digits != value { code = digits }
                else if digits.count > codeLength { code = String(digits.prefix(codeLength)) }
            }
            TimoraPrimaryButton(title: "Подтвердить", isLoading: isWorking, isDisabled: code.count < codeLength) {
                confirm()
            }
            HStack(spacing: Timora.Spacing.l) {
                Button(secondsLeft > 0 ? "Повторно через \(secondsLeft) с" : "Отправить код ещё раз") {
                    requestCode()
                }
                .disabled(secondsLeft > 0 || isWorking)
                Button("Изменить адрес") {
                    step = .address
                }
            }
            .font(Timora.Font.calloutStrong)
            .foregroundStyle(Timora.Color.ink)
            .frame(maxWidth: .infinity)
        }
    }

    private var doneStep: some View {
        Group {
            VStack(spacing: Timora.Spacing.m) {
                Image(systemName: "checkmark.circle.fill")
                    .font(.system(size: 44))
                    .foregroundStyle(Timora.Color.positive)
                    .padding(.bottom, Timora.Spacing.xs)
                Text(session.account?.email.isEmpty == false ? session.account!.email : sentTo)
                    .font(Timora.Font.cardTitle)
                    .foregroundStyle(Timora.Color.ink)
                    .textSelection(.enabled)
                Text("Почта подтверждена")
                    .font(Timora.Font.callout)
                    .foregroundStyle(Timora.Color.inkSecondary)
            }
            .frame(maxWidth: .infinity)
            .padding(.vertical, Timora.Spacing.xxl)
            .timoraCard(radius: Timora.Radius.card, shadow: true)
            TimoraPrimaryButton(title: "Готово") { dismiss() }
            Button("Сменить почту") {
                email = ""
                code = ""
                step = .address
            }
            .font(Timora.Font.calloutStrong)
            .foregroundStyle(Timora.Color.ink)
            .frame(maxWidth: .infinity)
        }
    }

    private var isAddressReady: Bool {
        EmailBinding.looksRight(address)
    }

    private var address: String {
        EmailBinding.normalized(email)
    }

    /// При открытии неясно, подтверждён ли уже адрес, — спрашиваем сервер (обычно он уже ответил экрану профиля).
    private func start() {
        // Демо-шаг с кодом показываем так, будто письмо только что ушло: идёт минутный отсчёт.
        if demoStep == .code, secondsLeft == 0 { startCountdown() }
        guard step == nil else { return }
        Task {
            if session.emailStatus == nil { await session.loadEmailStatus() }
            guard step == nil else { return }
            let current = session.account?.email ?? ""
            if session.emailStatus?.verified == true, !current.isEmpty {
                step = .done
            } else {
                email = current
                step = .address
            }
        }
    }

    private func requestCode() {
        guard !isWorking, isAddressReady else { return }
        isWorking = true
        problem = nil
        Task {
            defer { isWorking = false }
            do {
                sentTo = address
                if try await session.sendEmailCode(to: sentTo) {
                    code = ""
                    step = .code
                    startCountdown()
                } else {
                    // Сервер уже считает этот адрес подтверждённым — письма не было.
                    await session.loadEmailStatus()
                    step = .done
                }
            } catch {
                problem = (error as? LocalizedError)?.errorDescription ?? "Не получилось отправить письмо. Проверьте интернет."
            }
        }
    }

    private func confirm() {
        guard !isWorking, code.count == codeLength else { return }
        isWorking = true
        problem = nil
        Task {
            defer { isWorking = false }
            do {
                try await session.confirmEmail(sentTo, code: code)
                countdown?.cancel()
                step = .done
            } catch {
                problem = (error as? LocalizedError)?.errorDescription ?? "Не получилось подтвердить почту. Проверьте интернет."
            }
        }
    }

    private func startCountdown() {
        countdown?.cancel()
        secondsLeft = resendEvery
        countdown = Task {
            while secondsLeft > 0, !Task.isCancelled {
                try? await Task.sleep(for: .seconds(1))
                if !Task.isCancelled { secondsLeft -= 1 }
            }
        }
    }
}
