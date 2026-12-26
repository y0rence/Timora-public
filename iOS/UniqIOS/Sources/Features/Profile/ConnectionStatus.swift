import SwiftUI

/// Состояние подключения — три понятных варианта вместо россыпи «Недоступно» и «Не подключён»:
/// «Подключён», «Подключить» (можно сделать прямо сейчас) и «Временно недоступно» (сервер не настроен, ждать).
/// Промежуточные шаги («Ждёт подтверждения», «Нужна подписка») показываются отдельной подписью.
enum ConnectionStatus: Equatable {
    case connected(String? = nil)
    case connect
    case unavailable
    case pending(String)

    init(_ state: SocialLinkState) {
        switch state {
        case .notLinked: self = .connect
        case .awaitingConfirmation, .awaitingSubscription: self = .pending(state.title)
        case .linked(let username): self = .connected(username.isEmpty ? nil : "@\(username)")
        // Сбой запроса статуса — не «недоступно»: сервис работает, тап откроет настоящее состояние.
        case .unavailable: self = .connect
        }
    }

    init(isConnected: Bool) { self = isConnected ? .connected() : .connect }

    /// Статус длиннее короткой капсулы: в строке он ставится под описанием.
    var isLong: Bool {
        switch self {
        case .unavailable, .pending: return true
        case .connected, .connect: return false
        }
    }
}

/// Капсула статуса в конце строки подключения.
struct ConnectionStatusPill: View {
    let status: ConnectionStatus

    var body: some View {
        HStack(spacing: 4) {
            if let icon { Image(systemName: icon).font(.system(size: 10.5, weight: .bold)) }
            Text(text)
                .font(Timora.Font.custom(11, .semibold))
                .lineLimit(1)
        }
        .foregroundStyle(tint)
        .padding(.horizontal, Timora.Spacing.s)
        .frame(height: 22)
        .background(background, in: Capsule())
        .overlay { if case .connect = status { Capsule().strokeBorder(Timora.Color.border, lineWidth: 1) } }
        .fixedSize()
        .accessibilityLabel(text)
    }

    private var text: String {
        switch status {
        case .connected(let name): return name ?? "Подключён"
        case .connect: return "Подключить"
        case .unavailable: return "Временно недоступно"
        case .pending(let text): return text
        }
    }

    private var icon: String? {
        switch status {
        case .connected: return "checkmark"
        case .unavailable: return "clock"
        case .pending: return "hourglass"
        case .connect: return nil
        }
    }

    private var tint: Color {
        switch status {
        case .connected: return Timora.Color.positive
        case .connect: return Timora.Color.ink
        case .unavailable: return Timora.Color.inkTertiary
        case .pending: return Timora.Color.warning
        }
    }

    private var background: Color {
        switch status {
        case .connected: return Timora.Color.positive.opacity(0.14)
        case .connect: return Timora.Color.surface
        case .unavailable: return Timora.Color.surfaceMuted
        case .pending: return Timora.Color.warning.opacity(0.14)
        }
    }
}
