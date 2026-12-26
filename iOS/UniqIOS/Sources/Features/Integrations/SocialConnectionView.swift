import SwiftUI

/// Привязка соцсети из профиля: код в боте/сообществе + обязательная подписка.
/// Пока подписки нет, приложение честно показывает «Нужна подписка».
struct SocialConnectionView: View {
    let network: SocialNetwork

    @Environment(\.timoraServices) private var services
    @Environment(AppStore.self) private var store
    @Environment(\.openURL) private var openURL

    @State private var state: TelegramLinkState = .notLinked
    @State private var isWorking = false
    @State private var message: String?
    @State private var pollTask: Task<Void, Never>?

    private var service: TelegramLinkService {
        network == .vk ? services.vk : services.telegram
    }

    var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: Timora.Spacing.l) {
                TelegramLinkStatusCard(state: state, isWorking: isWorking, network: network)

                switch state {
                case .notLinked:
                    TimoraPrimaryButton(title: "Подключить \(network.title)", icon: network.systemImage, isLoading: isWorking) {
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
                    TimoraSecondaryButton(title: "Проверить подписку", icon: "arrow.clockwise") {
                        Task { await refresh() }
                    }
                case .linked:
                    TimoraSecondaryButton(title: "Отключить \(network.title)", icon: "xmark", tint: Timora.Color.critical) {
                        Task { await unlink() }
                    }
                case .unavailable(let reason):
                    TimoraStateCard(
                        icon: "wrench.and.screwdriver",
                        title: "Привязка недоступна",
                        message: reason,
                        actionTitle: "Повторить",
                        action: { Task { await refresh() } }
                    )
                }

                if let message {
                    TimoraStateCard(icon: "info.circle", title: "Не получилось", message: message)
                }

                TelegramHowItWorksCard(network: network)

                Button {
                    openURL(service.channelURL)
                } label: {
                    TimoraRow(
                        title: network == .vk ? "Сообщество Timora" : "Канал Timora",
                        subtitle: service.channelURL.absoluteString,
                        systemImage: "megaphone",
                        showsChevron: true
                    )
                }
                .buttonStyle(.plain)
            }
            .timoraScreenPadding()
            .padding(.top, Timora.Spacing.s)
            .padding(.bottom, Timora.Spacing.xxl)
        }
        .timoraScreenBackground()
        .navigationTitle(network.title)
        .navigationBarTitleDisplayMode(.inline)
        .task {
            await refresh()
            startPolling()
        }
        .onDisappear { pollTask?.cancel() }
    }

    private func startLinking() async {
        isWorking = true
        message = nil
        defer { isWorking = false }
        do {
            state = try await service.startLinking()
            startPolling()
        } catch {
            message = (error as? LocalizedError)?.errorDescription ?? "Не удалось начать привязку."
        }
    }

    private func refresh() async {
        let next = await service.currentState()
        // «Ждём подтверждения» не затираем, пока код ещё показан на экране.
        if case .awaitingConfirmation = state, case .notLinked = next { return }
        state = next
    }

    private func unlink() async {
        isWorking = true
        defer { isWorking = false }
        do {
            try await service.unlink()
            state = .notLinked
            store.toast = "\(network.title) отключён"
        } catch {
            message = (error as? LocalizedError)?.errorDescription ?? "Не удалось отключить \(network.title)."
        }
    }

    /// Пока экран открыт, опрашиваем статус — подписка подхватывается без действий пользователя.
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

/// Совместимость: экран Telegram — частный случай общего.
struct TelegramConnectionView: View {
    var body: some View { SocialConnectionView(network: .telegram) }
}
