import SwiftUI

/// Вход через ЭИОС: логин и пароль проверяются бэкендом (`POST /api/auth/check`)
/// и сохраняются в Keychain. Это же подключает оценки и справки.
struct EIOSSignInView: View {
    @Environment(AppStore.self) private var store
    @EnvironmentObject private var session: TimoraSession
    @State private var login = ""
    @State private var password = ""
    @State private var isWorking = false
    @State private var errorMessage: String?
    @State private var institutionID = ""

    private var institutions: [AcademicInstitution] {
        store.availableInstitutions.filter { $0.isEnabled && $0.supportsEios }
    }

    private var institution: AcademicInstitution? {
        institutions.first { $0.id == institutionID }
    }

    var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 0) {
                EIOSBrandCircle(size: 54)
                    .padding(.bottom, Timora.Spacing.m)

                TimoraScreenTitle(
                    title: "Вход через ЭИОС",
                    subtitle: "Те же логин и пароль, что на сайте вуза"
                )
                .padding(.top, Timora.Spacing.s)

                VStack(spacing: Timora.Spacing.l) {
                    VStack(alignment: .leading, spacing: Timora.Spacing.s) {
                        Text("Учебное заведение").font(Timora.Font.captionStrong)
                        Picker("Учебное заведение", selection: $institutionID) {
                            Text("Выберите вуз").tag("")
                            ForEach(institutions) { Text($0.title).tag($0.id) }
                        }
                        .frame(maxWidth: .infinity, alignment: .leading)
                        .padding(.horizontal, Timora.Spacing.m)
                        .frame(minHeight: 44)
                        .timoraCard(radius: Timora.Radius.medium)
                        .disabled(isWorking)
                    }
                    TimoraTextField(
                        label: "Логин",
                        placeholder: "Логин ЭИОС",
                        text: $login,
                        icon: "person",
                        contentType: .username,
                        submitLabel: .next
                    )
                    TimoraTextField(
                        label: "Пароль",
                        placeholder: "••••••••",
                        text: $password,
                        icon: "lock",
                        isSecure: true,
                        contentType: .password,
                        submitLabel: .go,
                        onSubmit: signIn
                    )
                }
                .padding(.top, Timora.Spacing.xxl)

                TimoraPrimaryButton(
                    title: "Войти",
                    isLoading: isWorking,
                    isDisabled: institution == nil || login.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty || password.isEmpty,
                    action: signIn
                )
                .padding(.top, Timora.Spacing.xxl)

                if let errorMessage {
                    Text(errorMessage)
                        .font(Timora.Font.caption)
                        .foregroundStyle(Timora.Color.critical)
                        .padding(.top, Timora.Spacing.m)
                        .accessibilityLabel("Ошибка входа: " + errorMessage)
                }

                VStack(alignment: .leading, spacing: Timora.Spacing.s) {
                    Label("Что происходит с паролем", systemImage: "lock.shield")
                        .font(Timora.Font.headline)
                        .foregroundStyle(Timora.Color.ink)
                    Text("Пароль хранится в Keychain этого \(TimoraDevice.genitive) и — зашифрованным — в вашем аккаунте Timora, чтобы оценки открывались и в мини-аппах Telegram и ВК. В логи он не попадает. Хранить только на \(TimoraDevice.prepositional) — Настройки → Аккаунт.")
                        .font(Timora.Font.caption)
                        .foregroundStyle(Timora.Color.inkSecondary)
                        .fixedSize(horizontal: false, vertical: true)
                }
                .padding(Timora.Spacing.l)
                .frame(maxWidth: .infinity, alignment: .leading)
                .timoraCard(radius: Timora.Radius.medium)
                .padding(.top, Timora.Spacing.xxl)
            }
            .timoraScreenPadding(.form, margin: Timora.Spacing.screenWide)
            .padding(.bottom, Timora.Spacing.xxl)
        }
        .scrollDismissesKeyboard(.interactively)
        .timoraScreenBackground(Timora.Color.elevatedBackground)
        .navigationTitle("ЭИОС")
        .navigationBarTitleDisplayMode(.inline)
        .onAppear(perform: preselectInstitution)
        .task {
            await store.fetchInstitutions()
            preselectInstitution()
        }
    }

    private func preselectInstitution() {
        guard institutionID.isEmpty else { return }
        if let current = store.selectedInstitution, institutions.contains(where: { $0.id == current.id }) {
            institutionID = current.id
        } else if institutions.count == 1, let only = institutions.first {
            institutionID = only.id
        }
    }

    private func signIn() {
        guard !isWorking, let institution,
              !login.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty, !password.isEmpty else { return }
        isWorking = true
        errorMessage = nil
        Task {
            defer { isWorking = false }
            store.chooseInstitution(institution)
            guard await store.saveCredentials(login: login, password: password) else {
                errorMessage = store.toast ?? "Не удалось войти в ЭИОС"
                return
            }
            let verified = store.credentials
            await session.completeEIOSSignIn(login: verified.login)
            // Демо-аккаунт для проверки App Store на сервер не отправляем.
            if ReviewDemo.isActive { session.pushProfile(group: store.group) }
            else { session.pushProfile(group: store.group, eiosLogin: verified.login, eiosPassword: verified.password) }
            password = ""
        }
    }
}
