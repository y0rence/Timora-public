import SwiftUI

/// Вход через Telegram или ВКонтакте: одноразовый код в боте Telegram или в сообществе ВКонтакте
/// (как было всегда — просьба владельца 29.09) и подписка на канал или сообщество Timora.
struct TelegramSignInView: View {
    var network: SocialNetwork = .telegram
    @Environment(\.timoraServices) private var services
    @EnvironmentObject private var session: TimoraSession
    @Environment(\.openURL) private var openURL

    @State private var state: TelegramLinkState = .notLinked
    @State private var isWorking = false
    @State private var message: String?
    @State private var pollTask: Task<Void, Never>?

    var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: Timora.Spacing.l) {
                TimoraScreenTitle(
                    title: "Вход через \(network.title)",
                    // Подписка на канал и сообщество необязательна (27.10.2026) — только подтверждение аккаунта.
                    subtitle: network == .vk
                        ? "Отправьте код сообществу Timora — и вход готов"
                        : "Подтвердите аккаунт в боте — и вход готов"
                )

                TelegramLinkStatusCard(state: state, isWorking: isWorking, network: network)

                switch state {
                case .notLinked:
                    TimoraPrimaryButton(title: "Получить код", icon: "paperplane", isLoading: isWorking) {
                        Task { await startLinking() }
                    }
                case .awaitingConfirmation(let code, let deepLink):
                    TelegramCodeCard(code: code, deepLink: deepLink, network: network, openURL: { openURL($0) })
                    TelegramSubscriptionCard(channelURL: service.channelURL, isRequired: false, network: network) {
                        openURL(service.channelURL)
                    }
                case .awaitingSubscription:
                    TelegramSubscriptionCard(channelURL: service.channelURL, isRequired: true, network: network) {
                        openURL(service.channelURL)
                    }
                    TimoraSecondaryButton(title: "Я подписался — проверить", icon: "arrow.clockwise") {
                        Task { await refresh() }
                    }
                case .linked:
                    TimoraStateCard(
                        icon: "checkmark.circle.fill",
                        title: "\(network.title) подтверждён",
                        message: "Продолжаем настройку профиля."
                    )
                case .unavailable(let reason):
                    TimoraStateCard(
                        icon: "wrench.and.screwdriver",
                        title: "Вход через \(network.title) недоступен",
                        message: reason,
                        actionTitle: "Повторить",
                        action: { Task { await refresh() } }
                    )
                }

                if let message {
                    TimoraStateCard(icon: "info.circle", title: "Не получилось", message: message)
                }

                TelegramHowItWorksCard(network: network)
            }
            .timoraScreenPadding(.form, margin: Timora.Spacing.screenWide)
            .padding(.top, Timora.Spacing.s)
            .padding(.bottom, Timora.Spacing.xxl)
        }
        .timoraScreenBackground(Timora.Color.elevatedBackground)
        .navigationTitle(network.title)
        .navigationBarTitleDisplayMode(.inline)
        .task {
            await refresh()
            startPolling()
        }
        .onDisappear { pollTask?.cancel() }
    }

    private var service: TelegramLinkService {
        network == .vk ? services.vk : services.telegram
    }

    private func startLinking() async {
        isWorking = true
        message = nil
        defer { isWorking = false }
        do {
            state = try await service.startLinking()
            startPolling()
        } catch {
            message = (error as? LocalizedError)?.errorDescription ?? "Не удалось получить код."
        }
    }

    private func refresh() async {
        let next = await service.currentState()
        if case .awaitingConfirmation = state, case .notLinked = next { return }
        state = next
        if case .linked(let username) = next {
            pollTask?.cancel()
            if network == .vk {
                await session.completeVKCodeSignIn(name: username)
            } else {
                await session.completeTelegramSignIn(username: username)
            }
        }
    }

    private func startPolling() {
        pollTask?.cancel()
        pollTask = Task {
            while !Task.isCancelled {
                try? await Task.sleep(for: .seconds(4))
                guard !Task.isCancelled else { return }
                await refresh()
                if state.isLinked { return }
            }
        }
    }
}
