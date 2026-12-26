import SwiftUI

/// Подключение ЭИОС. Логин и пароль уходят только в наш бэкенд для запроса к ЭИОС
/// и сохраняются на устройстве в Keychain (`SecureCredentialStore`) — не в UserDefaults
/// и не в аналитике.
struct EIOSConnectionView: View {
    @Environment(AppStore.self) private var store
    @Environment(\.dismiss) private var dismiss
    @State private var login = ""
    @State private var password = ""
    @State private var isConnecting = false
    @State private var errorMessage: String?

    var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 0) {
                if store.isEIOSConnected {
                    connectedState
                } else {
                    form
                }

                securityNote
                    .padding(.top, Timora.Spacing.xxl)
            }
            .timoraScreenPadding()
            .padding(.bottom, Timora.Spacing.xxl)
        }
        .scrollDismissesKeyboard(.interactively)
        .timoraScreenBackground()
        .navigationTitle("ЭИОС")
        .navigationBarTitleDisplayMode(.inline)
        .onAppear { login = store.credentials.login }
    }

    private var connectedState: some View {
        VStack(alignment: .leading, spacing: Timora.Spacing.l) {
            HStack(spacing: Timora.Spacing.m) {
                Image(systemName: "checkmark.circle.fill")
                    .font(.system(size: 20.5))
                    .foregroundStyle(Timora.Color.positive)
                VStack(alignment: .leading, spacing: 2.5) {
                    Text("ЭИОС подключён")
                        .font(Timora.Font.cardTitle)
                        .foregroundStyle(Timora.Color.ink)
                    Text(store.credentials.login)
                        .font(Timora.Font.caption)
                        .foregroundStyle(Timora.Color.inkSecondary)
                }
                Spacer(minLength: 0)
            }
            Text("Оценки и справки синхронизируются с вашим аккаунтом ЭИОС.")
                .font(Timora.Font.callout)
                .foregroundStyle(Timora.Color.inkSecondary)
                .fixedSize(horizontal: false, vertical: true)

            HStack(spacing: Timora.Spacing.m) {
                TimoraSecondaryButton(title: "Обновить оценки", icon: "arrow.clockwise") {
                    Task { await store.refreshGrades() }
                }
                TimoraSecondaryButton(title: "Отключить", icon: "xmark", tint: Timora.Color.critical) {
                    store.timoraDisconnectEIOS()
                }
            }
        }
        .padding(Timora.Spacing.xl)
        .frame(maxWidth: .infinity, alignment: .leading)
        .timoraCard(radius: Timora.Radius.card, shadow: true)
        .padding(.top, Timora.Spacing.s)
    }

    private var form: some View {
        VStack(alignment: .leading, spacing: Timora.Spacing.l) {
            Text("Войдите с теми же логином и паролем, что и на сайте вуза.")
                .font(Timora.Font.callout)
                .foregroundStyle(Timora.Color.inkSecondary)
                .fixedSize(horizontal: false, vertical: true)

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
                onSubmit: connect
            )

            if let errorMessage {
                Text(errorMessage)
                    .font(Timora.Font.caption)
                    .foregroundStyle(Timora.Color.critical)
            }

            TimoraPrimaryButton(
                title: "Подключить",
                isLoading: isConnecting,
                isDisabled: login.isEmpty || password.isEmpty,
                action: connect
            )
        }
        .padding(.top, Timora.Spacing.s)
    }

    private var securityNote: some View {
        VStack(alignment: .leading, spacing: Timora.Spacing.s) {
            Label("Как хранятся данные", systemImage: "lock.shield")
                .font(Timora.Font.headline)
                .foregroundStyle(Timora.Color.ink)
            Text("Логин и пароль хранятся в Keychain этого \(TimoraDevice.genitive) и — зашифрованными — в вашем аккаунте Timora, чтобы оценки открывались и в мини-аппах. Хранить только на \(TimoraDevice.prepositional) — Настройки → Аккаунт.")
                .font(Timora.Font.caption)
                .foregroundStyle(Timora.Color.inkSecondary)
                .fixedSize(horizontal: false, vertical: true)
        }
        .padding(Timora.Spacing.l)
        .frame(maxWidth: .infinity, alignment: .leading)
        .timoraCard(radius: Timora.Radius.medium)
    }

    private func connect() {
        guard !isConnecting else { return }
        isConnecting = true
        errorMessage = nil
        Task {
            defer { isConnecting = false }
            guard await store.saveCredentials(login: login, password: password) else {
                errorMessage = store.toast ?? "Не удалось подключить ЭИОС"
                return
            }
            password = ""
            dismiss()
        }
    }
}
