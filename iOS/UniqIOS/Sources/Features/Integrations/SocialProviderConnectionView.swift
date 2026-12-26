import SwiftUI

/// «Google» и «Яндекс ID» в разделе «Подключения» профиля: подключён ли вход и кнопки «Подключить» / «Отключить».
/// Подключение добавляет сервис к текущему профилю — группа, заметки и посещаемость остаются общими, а входить
/// можно будет и через него, на любом устройстве.
struct SocialProviderConnectionView: View {
    let provider: AuthProvider
    @EnvironmentObject private var session: TimoraSession
    @State private var isWorking = false
    @State private var confirmsUnlink = false

    private var mark: BrandMark { provider == .google ? .google : .yandex }
    private var isLinked: Bool { session.isLinked(provider) }
    /// Способ, которым вошли сейчас, отключить нельзя — иначе на этом телефоне не останется входа.
    private var isCurrentSignIn: Bool { session.provider == provider }

    var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 0) {
                TimoraScreenTitle(title: provider.title, subtitle: subtitle)
                    .padding(.top, Timora.Spacing.s)

                HStack(spacing: Timora.Spacing.m) {
                    BrandCircle(mark: mark, size: 41)
                    VStack(alignment: .leading, spacing: 2) {
                        Text("Вход через \(provider.title)").font(Timora.Font.headline).foregroundStyle(Timora.Color.ink)
                        Text(isLinked ? "Подключён" : "Не подключён")
                            .font(Timora.Font.caption)
                            .foregroundStyle(isLinked ? Timora.Color.positive : Timora.Color.inkSecondary)
                    }
                    Spacer(minLength: 0)
                    if isWorking { ProgressView().controlSize(.small) }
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

                if !isLinked {
                    Button { link() } label: {
                        HStack(spacing: Timora.Spacing.m) {
                            BrandCircle(mark: mark, size: 26)
                            Text("Подключить \(provider.title)").font(Timora.Font.headline)
                        }
                        .foregroundStyle(Timora.Color.ink)
                        .frame(maxWidth: .infinity)
                        .frame(height: Timora.Size.control)
                        .timoraCard(radius: Timora.Radius.control)
                    }
                    .buttonStyle(.plain)
                    .disabled(isWorking)
                    .padding(.top, Timora.Spacing.xl)
                } else if !isCurrentSignIn {
                    TimoraSecondaryButton(title: "Отключить \(provider.title)", icon: "xmark", tint: Timora.Color.critical) {
                        confirmsUnlink = true
                    }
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
        .navigationTitle(provider.title)
        .navigationBarTitleDisplayMode(.inline)
        .onDisappear { session.errorMessage = nil }
        .confirmationDialog("Отключить \(provider.title)?", isPresented: $confirmsUnlink, titleVisibility: .visible) {
            Button("Отключить", role: .destructive) { unlink() }
            Button("Отмена", role: .cancel) {}
        } message: {
            Text("Входить через \(provider.title) будет нельзя. Профиль, группа и заметки останутся.")
        }
    }

    private var subtitle: String {
        provider == .google ? "Вход через аккаунт Google" : "Вход через аккаунт Яндекса"
    }

    private var explanation: String {
        if isLinked {
            return isCurrentSignIn
                ? "Вы вошли через \(provider.title). На другом \(TimoraDevice.prepositional) войдите так же — откроется этот же профиль: вуз, группа и настройки подтянутся сами."
                : "Входить в Timora можно и через \(provider.title) — на этом и других устройствах откроется этот же профиль."
        }
        return "Подключите \(provider.title), чтобы входить без пароля и кода из бота. Timora получит только имя, почту и номер аккаунта — пароль остаётся у \(provider == .google ? "Google" : "Яндекса")."
    }

    private func link() {
        isWorking = true
        Task {
            _ = await session.linkSocial(provider)
            isWorking = false
        }
    }

    private func unlink() {
        isWorking = true
        Task {
            _ = await session.unlinkSocial(provider)
            isWorking = false
        }
    }
}
