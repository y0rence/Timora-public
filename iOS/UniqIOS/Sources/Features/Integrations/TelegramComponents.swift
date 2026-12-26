import SwiftUI

// Общие карточки Telegram: используются и на входе в приложение, и в профиле.
struct TelegramLinkStatusCard: View {
    let state: TelegramLinkState
    var isWorking = false
    var network: SocialNetwork = .telegram

    var body: some View {
        HStack(spacing: Timora.Spacing.l) {
            // Знак сервиса; когда привязка готова — зелёная галочка.
            Group {
                if state.isLinked {
                    Image(systemName: "checkmark.circle.fill")
                        .font(.system(size: 18.5))
                        .foregroundStyle(Timora.Color.positive)
                        .frame(width: 39.5, height: 39.5)
                        .background(Timora.Color.surfaceMuted)
                        .clipShape(RoundedRectangle(cornerRadius: Timora.Radius.small, style: .continuous))
                } else {
                    BrandCircle(mark: network == .vk ? .vk : .telegram, size: 39.5)
                }
            }
            VStack(alignment: .leading, spacing: 2.5) {
                Text("Статус")
                    .font(Timora.Font.caption)
                    .foregroundStyle(Timora.Color.inkSecondary)
                Text(state.title)
                    .font(Timora.Font.cardTitle)
                    .foregroundStyle(Timora.Color.ink)
            }
            Spacer(minLength: 0)
            if isWorking { ProgressView().controlSize(.small) }
        }
        .padding(Timora.Spacing.l)
        .frame(maxWidth: .infinity, alignment: .leading)
        .timoraCard(radius: Timora.Radius.card, shadow: true)
        .accessibilityElement(children: .combine)
    }
}

struct TelegramCodeCard: View {
    let code: String
    let deepLink: URL?
    var network: SocialNetwork = .telegram
    let openURL: (URL) -> Void

    @State private var isCopied = false

    var body: some View {
        VStack(alignment: .leading, spacing: Timora.Spacing.m) {
            TimoraOverline(text: network == .vk ? "Шаг 1 · код для сообщества" : "Шаг 1 · код для бота")

            // Код копируется тапом по нему и кнопкой — вводить руками не нужно.
            Button(action: copyCode) {
                HStack(spacing: Timora.Spacing.m) {
                    Text(code)
                        .font(Timora.Font.custom(28, .bold))
                        .tracking(6)
                        .foregroundStyle(Timora.Color.ink)
                        .textSelection(.enabled)
                    Spacer(minLength: 0)
                    Image(systemName: isCopied ? "checkmark.circle.fill" : "doc.on.doc")
                        .font(.system(size: 17, weight: .semibold))
                        .foregroundStyle(isCopied ? Timora.Color.positive : Timora.Color.inkSecondary)
                }
                .padding(.horizontal, Timora.Spacing.l)
                .padding(.vertical, Timora.Spacing.m)
                .frame(maxWidth: .infinity)
                .background(Timora.Color.surfaceMuted)
                .clipShape(RoundedRectangle(cornerRadius: Timora.Radius.medium, style: .continuous))
            }
            .buttonStyle(.plain)
            .accessibilityLabel("Код привязки")
            .accessibilityValue(code)
            .accessibilityHint("Дважды коснитесь, чтобы скопировать")

            Text(isCopied
                 ? (network == .vk ? "Код скопирован — отправьте его сообществу Timora." : "Код скопирован — вставьте его в чат с ботом.")
                 : network == .vk
                   ? "Нажмите на код, чтобы скопировать, и отправьте его сообществу Timora. Код действует 15 минут."
                   : "Нажмите на код, чтобы скопировать. Через «Открыть бота» он подставится сам. Код действует 15 минут.")
                .font(Timora.Font.caption)
                .foregroundStyle(isCopied ? Timora.Color.positive : Timora.Color.inkSecondary)
                .fixedSize(horizontal: false, vertical: true)

            if let deepLink {
                TimoraPrimaryButton(title: network.botTitle, icon: "paperplane") {
                    openURL(deepLink)
                }
            }

            TimoraSecondaryButton(
                title: isCopied ? "Скопировано" : "Скопировать код",
                icon: isCopied ? "checkmark" : "doc.on.doc"
            ) {
                copyCode()
            }
        }
        .padding(Timora.Spacing.l)
        .frame(maxWidth: .infinity, alignment: .leading)
        .timoraCard(radius: Timora.Radius.card)
    }

    private func copyCode() {
        UIPasteboard.general.copyShortLived(code)
        UINotificationFeedbackGenerator().notificationOccurred(.success)
        withAnimation { isCopied = true }
        Task {
            try? await Task.sleep(for: .seconds(3))
            withAnimation { isCopied = false }
        }
    }
}

struct TelegramSubscriptionCard: View {
    let channelURL: URL
    let isRequired: Bool
    var network: SocialNetwork = .telegram
    let subscribe: () -> Void

    var body: some View {
        VStack(alignment: .leading, spacing: Timora.Spacing.m) {
            TimoraOverline(text: isRequired ? "Остался шаг · подписка" : "Шаг 2 · подписка")
            Text("Подпишитесь на \(network.subscriptionTarget)")
                .font(Timora.Font.cardTitle)
                .foregroundStyle(Timora.Color.ink)
            Text("Без подписки на \(network.subscriptionTarget) привязка не активируется. Если отписаться — \(network.title) отключится.")
                .font(Timora.Font.caption)
                .foregroundStyle(Timora.Color.inkSecondary)
                .fixedSize(horizontal: false, vertical: true)
            TimoraPrimaryButton(title: "Подписаться", icon: "megaphone", action: subscribe)
        }
        .padding(Timora.Spacing.l)
        .frame(maxWidth: .infinity, alignment: .leading)
        .timoraCard(radius: Timora.Radius.card, shadow: isRequired)
        .overlay {
            if isRequired {
                RoundedRectangle(cornerRadius: Timora.Radius.card, style: .continuous)
                    .strokeBorder(Timora.Color.warning.opacity(0.5), lineWidth: 1.5)
            }
        }
    }
}

struct TelegramHowItWorksCard: View {
    var network: SocialNetwork = .telegram

    var body: some View {
        VStack(alignment: .leading, spacing: Timora.Spacing.s) {
            Label("Как это работает", systemImage: "list.number")
                .font(Timora.Font.headline)
                .foregroundStyle(Timora.Color.ink)
            Text(network == .vk
                 ? "1. Приложение получает одноразовый код с сервера.\n2. Вы отправляете его сообществу Timora или открываете мини-приложение ВК.\n3. Сервер проверяет подписку на сообщество.\n4. После подписки привязка активируется.\n\nПосле привязки группа, фото, настройки, заметки и посещаемость станут общими с мини-приложением ВК."
                 : "1. Приложение получает одноразовый код с сервера.\n2. Вы открываете бота — он связывает аккаунт с этим устройством.\n3. Бот проверяет подписку на канал Timora.\n4. После подписки вход завершается.\n\nПосле привязки группа, фото, настройки, заметки и посещаемость станут общими с мини-приложением Telegram.")
                .font(Timora.Font.caption)
                .foregroundStyle(Timora.Color.inkSecondary)
                .fixedSize(horizontal: false, vertical: true)
        }
        .padding(Timora.Spacing.l)
        .frame(maxWidth: .infinity, alignment: .leading)
        .timoraCard(radius: Timora.Radius.medium)
    }
}

extension UIPasteboard {
    /// Одноразовые коды (привязка Telegram, код отметки на паре) — только на этом устройстве и на 5 минут:
    /// без «Универсального буфера» на Mac/iPad и без кода, который часами лежит в буфере для любого приложения.
    func copyShortLived(_ text: String, lifetime: TimeInterval = 300) {
        setItems([["public.utf8-plain-text": text]],
                 options: [.localOnly: true, .expirationDate: Date().addingTimeInterval(lifetime)])
    }
}
