import SwiftUI

/// Состояние сетевого экрана. Ни один экран Timora не показывает бесконечный ProgressView:
/// либо данные, либо явный empty/error/offline с действием «Повторить».
enum TimoraLoadState: Equatable {
    case idle
    case loading
    case loaded
    case empty
    case offline(cached: Bool)
    case failed(String)

    var isLoading: Bool { self == .loading }
}

/// Универсальная карточка состояния: иконка, заголовок, пояснение и действие.
struct TimoraStateCard: View {
    let icon: String
    let title: String
    var message: String = ""
    var actionTitle: String?
    var action: (() -> Void)?

    var body: some View {
        VStack(spacing: Timora.Spacing.m) {
            Image(systemName: icon)
                .font(.system(size: 24, weight: .medium))
                .foregroundStyle(Timora.Color.ink)
            Text(title)
                .font(Timora.Font.cardTitle)
                .foregroundStyle(Timora.Color.ink)
                .multilineTextAlignment(.center)
            if !message.isEmpty {
                Text(message)
                    .font(Timora.Font.callout)
                    .foregroundStyle(Timora.Color.inkSecondary)
                    .multilineTextAlignment(.center)
                    .fixedSize(horizontal: false, vertical: true)
            }
            if let actionTitle, let action {
                Button(actionTitle, action: action)
                    .font(Timora.Font.calloutStrong)
                    .foregroundStyle(Timora.Color.ink)
                    .padding(.top, Timora.Spacing.xs)
            }
        }
        .frame(maxWidth: .infinity)
        .padding(Timora.Spacing.xxl + 4)
        .timoraCard(radius: Timora.Radius.large)
        .accessibilityElement(children: .combine)
    }
}

/// Пустое состояние.
struct TimoraEmptyState: View {
    var icon: String = "tray"
    let title: String
    var message: String = ""
    var actionTitle: String?
    var action: (() -> Void)?

    var body: some View {
        TimoraStateCard(icon: icon, title: title, message: message, actionTitle: actionTitle, action: action)
    }
}

/// Ошибка загрузки с обязательным «Повторить».
struct TimoraErrorState: View {
    let message: String
    var retry: () -> Void

    var body: some View {
        TimoraStateCard(
            icon: "exclamationmark.triangle",
            title: "Не удалось загрузить",
            message: message,
            actionTitle: "Повторить",
            action: retry
        )
    }
}

/// Полоска «нет сети / показаны сохранённые данные».
///
/// С `issue` текст зависит от причины (ConnectionIssue): нет интернета, VPN не пускает к Timora, сервер молчит
/// или ответил ошибкой. Для VPN — кнопка «Как исправить» с инструкцией (VPNHelpSheet).
struct TimoraOfflineNotice: View {
    var message: String = "Нет сети — показаны сохранённые данные"
    var issue: ConnectionIssue?
    var cached: Bool = true
    var what: String = "данные"
    var retry: (() -> Void)?
    @State private var showsVPNHelp = false

    init(message: String = "Нет сети — показаны сохранённые данные", retry: (() -> Void)? = nil) {
        self.message = message
        self.retry = retry
    }

    init(issue: ConnectionIssue, cached: Bool, what: String = "данные", retry: (() -> Void)? = nil) {
        self.issue = issue
        self.cached = cached
        self.what = what
        self.retry = retry
    }

    private var text: String { issue?.notice(cached: cached, what: what) ?? message }

    var body: some View {
        VStack(alignment: .leading, spacing: Timora.Spacing.s) {
            HStack(spacing: Timora.Spacing.s) {
                Image(systemName: issue?.icon ?? "wifi.slash")
                    .font(.system(size: 12, weight: .semibold))
                    .foregroundStyle(Timora.Color.warning)
                Text(text)
                    .font(Timora.Font.caption)
                    .foregroundStyle(Timora.Color.inkSecondary)
                Spacer(minLength: Timora.Spacing.s)
                if let retry {
                    Button("Обновить", action: retry)
                        .font(Timora.Font.captionStrong)
                        .foregroundStyle(Timora.Color.ink)
                }
            }
            if issue == .vpnBlocks {
                Button("Как исправить") { showsVPNHelp = true }
                    .font(Timora.Font.captionStrong)
                    .foregroundStyle(Timora.Color.ink)
            }
        }
        .padding(.horizontal, Timora.Spacing.l)
        .padding(.vertical, Timora.Spacing.m)
        .timoraCard(radius: Timora.Radius.medium, fill: Timora.Color.warning.opacity(0.08))
        .accessibilityElement(children: .combine)
        .sheet(isPresented: $showsVPNHelp) { VPNHelpSheet() }
    }
}

// MARK: - Skeleton

/// Бегущий блик по заглушке: все блоки берут фазу из общих часов, поэтому блик идёт по списку одной волной.
private struct TimoraShimmer: ViewModifier {
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @Environment(\.colorScheme) private var scheme

    func body(content: Content) -> some View {
        if reduceMotion || !TimoraMotion.enabled {
            content
        } else {
            TimelineView(.animation) { context in
                let period = 1.5
                let phase = context.date.timeIntervalSinceReferenceDate.truncatingRemainder(dividingBy: period) / period
                content.overlay {
                    GeometryReader { geo in
                        let band = max(geo.size.width * 0.55, 40)
                        LinearGradient(
                            colors: [.clear, Color.white.opacity(scheme == .dark ? 0.09 : 0.55), .clear],
                            startPoint: .leading, endPoint: .trailing
                        )
                        .frame(width: band)
                        .offset(x: -band + phase * (geo.size.width + band))
                    }
                    .allowsHitTesting(false)
                }
            }
        }
    }
}

extension View {
    /// Серая заглушка с переливом: на время загрузки вместо пустого экрана.
    func timoraShimmer() -> some View { modifier(TimoraShimmer()) }
}

/// Мерцающий прямоугольник-заглушка на время первой загрузки.
struct TimoraSkeletonBlock: View {
    var height: CGFloat = 14
    var width: CGFloat?
    var radius: CGFloat = 7.5

    var body: some View {
        RoundedRectangle(cornerRadius: radius, style: .continuous)
            .fill(Timora.Color.surfaceMuted)
            .frame(width: width, height: height)
            .frame(maxWidth: width == nil ? .infinity : nil, alignment: .leading)
            .timoraShimmer()
            .clipShape(RoundedRectangle(cornerRadius: radius, style: .continuous))
            .accessibilityHidden(true)
    }
}

/// Какую карточку изображает заглушка: контуры повторяют будущий макет, чтобы список не «прыгал» при появлении данных.
enum TimoraSkeletonStyle {
    case lesson
    case grade
    case certificate
    case row
}

/// Скелетон карточки занятия/оценки/справки.
struct TimoraSkeletonRow: View {
    var style: TimoraSkeletonStyle = .row

    var body: some View {
        content
            .padding(.horizontal, Timora.Spacing.l)
            .padding(.vertical, Timora.Spacing.m)
            .frame(maxWidth: .infinity, minHeight: minHeight, alignment: .topLeading)
            .timoraCard(radius: Timora.Radius.medium)
    }

    private var minHeight: CGFloat {
        switch style {
        case .lesson: return 66
        case .grade: return 64
        case .certificate: return 66
        case .row: return 75
        }
    }

    @ViewBuilder
    private var content: some View {
        switch style {
        case .lesson:
            HStack(alignment: .top, spacing: Timora.Spacing.m) {
                VStack(alignment: .leading, spacing: 5) {
                    TimoraSkeletonBlock(height: 13, width: 36)
                    TimoraSkeletonBlock(height: 10, width: 30)
                }
                .frame(width: 44, alignment: .leading)
                TimoraSkeletonBlock(height: 38, width: 3, radius: 1.5)
                VStack(alignment: .leading, spacing: 6) {
                    TimoraSkeletonBlock(height: 14, width: 170)
                    TimoraSkeletonBlock(height: 10, width: 120)
                    TimoraSkeletonBlock(height: 9, width: 90)
                }
                Spacer(minLength: 0)
            }
        case .grade:
            HStack(spacing: Timora.Spacing.m) {
                TimoraSkeletonBlock(height: 40, width: 40, radius: 11)
                VStack(alignment: .leading, spacing: 6) {
                    TimoraSkeletonBlock(height: 13, width: 160)
                    TimoraSkeletonBlock(height: 10, width: 100)
                }
                Spacer(minLength: 0)
                TimoraSkeletonBlock(height: 22, width: 34, radius: 11)
            }
        case .certificate:
            HStack(spacing: Timora.Spacing.m) {
                TimoraSkeletonBlock(height: 34, width: 34, radius: 10)
                VStack(alignment: .leading, spacing: 6) {
                    TimoraSkeletonBlock(height: 13, width: 150)
                    TimoraSkeletonBlock(height: 10, width: 110)
                }
                Spacer(minLength: 0)
                TimoraSkeletonBlock(height: 20, width: 70, radius: 10)
            }
        case .row:
            HStack(alignment: .top, spacing: Timora.Spacing.l) {
                TimoraSkeletonBlock(height: 12, width: 37.5)
                VStack(alignment: .leading, spacing: Timora.Spacing.s) {
                    TimoraSkeletonBlock(height: 13, width: 144.5)
                    TimoraSkeletonBlock(height: 10, width: 93.5)
                }
                Spacer()
            }
        }
    }
}

/// Список заглушек. Когда приходят данные, он плавно растворяется, а настоящие карточки проступают на его месте
/// (родитель держит ветки в одном контейнере с `.animation(_, value: состояние)`).
struct TimoraSkeletonList: View {
    var count: Int = 3
    var style: TimoraSkeletonStyle = .row

    var body: some View {
        VStack(spacing: Timora.Spacing.m) {
            ForEach(0..<count, id: \.self) { _ in
                TimoraSkeletonRow(style: style)
            }
        }
        .transition(.opacity)
        .accessibilityElement(children: .ignore)
        .accessibilityLabel("Загрузка")
    }
}
