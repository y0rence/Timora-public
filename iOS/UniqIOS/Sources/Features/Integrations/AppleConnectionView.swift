import AuthenticationServices
import SwiftUI

/// «Apple ID» в разделе «Подключения» профиля: подключён ли вход через Apple и кнопка, чтобы подключить.
/// Подключение добавляет Apple к текущему профилю — группа, заметки и посещаемость остаются общими.
struct AppleConnectionView: View {
    @EnvironmentObject private var session: TimoraSession
    @State private var nonce = AppleSignIn.makeNonce()
    @State private var isWorking = false

    var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 0) {
                TimoraScreenTitle(title: "Apple ID", subtitle: "Вход без пароля — почту можно скрыть")
                    .padding(.top, Timora.Spacing.s)

                HStack(spacing: Timora.Spacing.m) {
                    Image(systemName: "apple.logo")
                        .font(.system(size: 18, weight: .medium))
                        .foregroundStyle(Timora.Color.onInk)
                        .frame(width: 41, height: 41)
                        .background(Timora.Color.ink)
                        .clipShape(RoundedRectangle(cornerRadius: Timora.Radius.small, style: .continuous))
                    VStack(alignment: .leading, spacing: 2) {
                        Text("Вход через Apple").font(Timora.Font.headline).foregroundStyle(Timora.Color.ink)
                        Text(session.isAppleLinked ? "Подключён" : "Не подключён")
                            .font(Timora.Font.caption)
                            .foregroundStyle(session.isAppleLinked ? Timora.Color.positive : Timora.Color.inkSecondary)
                    }
                    Spacer(minLength: 0)
                }
                .padding(Timora.Spacing.l)
                .frame(maxWidth: .infinity, alignment: .leading)
                .timoraCard(radius: Timora.Radius.card, shadow: true)
                .padding(.top, Timora.Spacing.xl)

                Text(explanation)
                    .font(Timora.Font.caption)
                    .foregroundStyle(Timora.Color.inkSecondary)
                    .fixedSize(horizontal: false, vertical: true)
                    .padding(.top, Timora.Spacing.l)

                if !session.isAppleLinked {
                    SignInWithAppleButton(.continue) { request in
                        request.requestedScopes = [.email]
                        request.nonce = AppleSignIn.sha256(nonce)
                        AppleSignIn.rememberNonce(nonce)
                    } onCompletion: { result in
                        switch result {
                        case .success(let authorization):
                            isWorking = true
                            let used = nonce
                            Task {
                                // Сервер проверяет подпись Apple и добавляет Apple ID к этому аккаунту.
                                _ = await session.completeAppleLink(authorization, nonce: used)
                                nonce = AppleSignIn.makeNonce()
                                isWorking = false
                            }
                        case .failure(let error):
                            if (error as? ASAuthorizationError)?.code != .canceled {
                                session.errorMessage = "Не удалось подключить Apple ID. Попробуйте ещё раз."
                            }
                        }
                    }
                    .signInWithAppleButtonStyle(.black)
                    .frame(height: Timora.Size.control)
                    .clipShape(RoundedRectangle(cornerRadius: Timora.Radius.control, style: .continuous))
                    .disabled(isWorking)
                    .padding(.top, Timora.Spacing.xl)
                }

                if let error = session.errorMessage {
                    Text(error)
                        .font(Timora.Font.caption)
                        .foregroundStyle(Timora.Color.critical)
                        .padding(.top, Timora.Spacing.m)
                }
            }
            .timoraScreenPadding()
            .padding(.bottom, Timora.Spacing.xxl)
        }
        .timoraScreenBackground()
        .navigationTitle("Apple ID")
        .navigationBarTitleDisplayMode(.inline)
        .onDisappear { session.errorMessage = nil }
    }

    private var explanation: String {
        if session.isAppleLinked {
            return "Входить в Timora можно через Apple на этом и других устройствах — профиль тот же. "
                + "Отключить вход: Настройки iPhone → ваше имя → Вход с Apple → Timora."
        }
        return "Подключите Apple ID, чтобы входить без пароля и кода из бота. Apple передаёт только имя и почту, "
            + "а почту можно скрыть — тогда Timora получит служебный адрес Apple."
    }
}
