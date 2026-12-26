import SwiftUI

// MARK: - Карточки и фон экрана

struct TimoraCardModifier: ViewModifier {
    var radius: CGFloat = Timora.Radius.card
    var shadow: Bool = false
    var stroke: Bool = true
    var fill: Color = Timora.Color.surface

    func body(content: Content) -> some View {
        content
            .background(fill)
            .clipShape(RoundedRectangle(cornerRadius: radius, style: .continuous))
            .overlay {
                if stroke {
                    RoundedRectangle(cornerRadius: radius, style: .continuous)
                        .strokeBorder(Timora.Color.border, lineWidth: 1)
                }
            }
            // Тень отбрасывает подложка-фигура, а не вся карточка с текстом: тень от
            // содержимого пересчитывается на каждом кадре прокрутки отдельным проходом
            // отрисовки, тень от фигуры — дёшево. Выглядит так же.
            .background {
                if shadow {
                    RoundedRectangle(cornerRadius: radius, style: .continuous)
                        .fill(fill)
                        .shadow(color: Timora.Shadow.card.color, radius: Timora.Shadow.card.radius, x: 0, y: Timora.Shadow.card.y)
                }
            }
    }
}

extension View {
    /// Белая карточка Timora: крупное скругление, тонкая обводка, мягкая тень.
    func timoraCard(
        radius: CGFloat = Timora.Radius.card,
        shadow: Bool = false,
        stroke: Bool = true,
        fill: Color = Timora.Color.surface
    ) -> some View {
        modifier(TimoraCardModifier(radius: radius, shadow: shadow, stroke: stroke, fill: fill))
    }

    /// Всегда тёмная карточка со светлым текстом (текущая пара, средний балл). Внутри включена «светлая» палитра:
    /// ink там графитовый, onInk — белый. Ночью поверхность #202024 чуть светлее фона и обведена тонкой границей,
    /// днём — плотный графит.
    func timoraDarkCard(radius: CGFloat = Timora.Radius.hero) -> some View {
        modifier(TimoraDarkCardModifier(radius: radius))
    }

    /// Тёмная «геройская» карточка (средний балл).
    func timoraInkCard(radius: CGFloat = Timora.Radius.hero) -> some View {
        background(Timora.Color.ink)
            .clipShape(RoundedRectangle(cornerRadius: radius, style: .continuous))
            // Тень — от фигуры, а не от содержимого (см. TimoraCardModifier).
            .background {
                RoundedRectangle(cornerRadius: radius, style: .continuous)
                    .fill(Timora.Color.ink)
                    .shadow(color: Timora.Shadow.card.color, radius: Timora.Shadow.card.radius, y: Timora.Shadow.card.y)
            }
    }

    /// Стандартный фон экрана внутри таб-бара. На обычном фоне — праздничное оформление, если оно включено
    /// (HolidayTheme.swift): оформление вкладки с учётом текущего праздника.
    func timoraScreenBackground(_ color: Color = Timora.Color.background) -> some View {
        background {
            ZStack {
                color.ignoresSafeArea()
                if color == Timora.Color.background { HolidayBackdrop() }
            }
        }
    }

    /// Подложка под статус-баром у вкладок без навигационной панели: при прокрутке текст
    /// уходит под неё и не наезжает на часы. В покое её не видно — она цвета фона.
    func timoraStatusBarFade(_ color: Color = Timora.Color.background) -> some View {
        overlay(alignment: .top) {
            VStack(spacing: 0) {
                // Нулевая полоска у края безопасной зоны; её фон дотягивается до верха экрана.
                Color.clear
                    .frame(height: 0)
                    .background(color.ignoresSafeArea(edges: .top))
                LinearGradient(colors: [color, color.opacity(0)], startPoint: .top, endPoint: .bottom)
                    .frame(height: 10.5)
            }
            .allowsHitTesting(false)
            .accessibilityHidden(true)
        }
    }

    func timoraHideKeyboardOnTap() -> some View {
        onTapGesture {
            UIApplication.shared.sendAction(
                #selector(UIResponder.resignFirstResponder),
                to: nil,
                from: nil,
                for: nil
            )
        }
    }
}

// MARK: - Заголовки

struct TimoraBrandMark: View {
    var size: CGFloat = 46
    /// На тёмной подложке (витрина входа на iPad) знак рисуется светлым.
    var color: Color = Timora.Color.ink

    var body: some View {
        ZStack {
            RoundedRectangle(cornerRadius: size * 0.24, style: .continuous)
                .strokeBorder(color, lineWidth: max(2.5, size * 0.08))
                .frame(width: size * 0.86, height: size * 0.72)
                .offset(y: size * 0.08)

            HStack(spacing: size * 0.34) {
                Capsule().fill(color)
                    .frame(width: size * 0.085, height: size * 0.24)
                Capsule().fill(color)
                    .frame(width: size * 0.085, height: size * 0.24)
            }
            .offset(y: -size * 0.33)

            Image(systemName: "checkmark")
                .font(.system(size: size * 0.34, weight: .bold))
                .foregroundStyle(color)
                .offset(y: size * 0.1)
        }
        .frame(width: size, height: size)
        .accessibilityHidden(true)
    }
}

/// Маленькая надпись «Timora» в верхней части основных вкладок.
struct TimoraWordmark: View {
    var body: some View {
        Text("Timora")
            .font(Timora.Font.custom(17, .bold))
            .foregroundStyle(Timora.Color.ink)
            .frame(maxWidth: .infinity, alignment: .leading)
            .accessibilityAddTraits(.isHeader)
    }
}

/// Крупный заголовок экрана с необязательным подзаголовком.
struct TimoraScreenTitle: View {
    let title: String
    var subtitle: String?

    var body: some View {
        VStack(alignment: .leading, spacing: 2.5) {
            Text(title)
                .font(Timora.Font.display)
                .foregroundStyle(Timora.Color.ink)
            if let subtitle, !subtitle.isEmpty {
                Text(subtitle)
                    .font(Timora.Font.body)
                    .foregroundStyle(Timora.Color.inkSecondary)
                    .fixedSize(horizontal: false, vertical: true)
            }
        }
        .frame(maxWidth: .infinity, alignment: .leading)
        .accessibilityElement(children: .combine)
        .accessibilityAddTraits(.isHeader)
    }
}

/// Заголовок секции внутри экрана.
struct TimoraSectionTitle: View {
    let title: String
    var trailing: String?

    var body: some View {
        HStack(alignment: .firstTextBaseline) {
            Text(title)
                .font(Timora.Font.section)
                .foregroundStyle(Timora.Color.ink)
            Spacer(minLength: Timora.Spacing.s)
            if let trailing, !trailing.isEmpty {
                Text(trailing)
                    .font(Timora.Font.caption)
                    .foregroundStyle(Timora.Color.inkSecondary)
            }
        }
        .accessibilityAddTraits(.isHeader)
    }
}

/// Приглушённая подпись-разделитель («Подключения», «Сервисы»).
struct TimoraSectionLabel: View {
    let title: String

    var body: some View {
        Text(title)
            .font(Timora.Font.headline)
            .foregroundStyle(Timora.Color.inkSecondary)
            .frame(maxWidth: .infinity, alignment: .leading)
    }
}

struct TimoraOverline: View {
    let text: String

    var body: some View {
        Text(text.uppercased())
            .font(Timora.Font.overline)
            .tracking(0.6)
            .foregroundStyle(Timora.Color.inkSecondary)
    }
}

// MARK: - Кнопки

struct TimoraPrimaryButton: View {
    let title: String
    var icon: String?
    var isLoading = false
    var isDisabled = false
    let action: () -> Void

    var body: some View {
        Button(action: action) {
            HStack(spacing: Timora.Spacing.s) {
                if isLoading {
                    ProgressView().tint(Timora.Color.onInk)
                } else if let icon {
                    Image(systemName: icon).font(.system(size: 13.5, weight: .semibold))
                }
                Text(title).font(Timora.Font.custom(14.5, .bold))
            }
            // Активная кнопка тёмная; неактивная — серая, но с читаемым текстом, а не «растворённая» в фоне.
            .foregroundStyle(isDisabled ? Timora.Color.inkSecondary : Timora.Color.onInk)
            .frame(maxWidth: .infinity)
            .frame(height: Timora.Size.control)
            .background(isDisabled ? Timora.Color.surfaceMuted : Timora.Color.ink)
            .clipShape(RoundedRectangle(cornerRadius: Timora.Radius.control, style: .continuous))
            .overlay {
                if isDisabled {
                    RoundedRectangle(cornerRadius: Timora.Radius.control, style: .continuous)
                        .strokeBorder(Timora.Color.border, lineWidth: 1)
                }
            }
        }
        .buttonStyle(.plain)
        // Не .disabled: система дополнительно гасит текст, и подпись неактивной кнопки становилась нечитаемой.
        .allowsHitTesting(!(isDisabled || isLoading))
        .accessibilityAddTraits(isDisabled ? .isStaticText : [])
    }
}

struct TimoraSecondaryButton: View {
    let title: String
    var icon: String?
    var tint: Color = Timora.Color.ink
    let action: () -> Void

    var body: some View {
        Button(action: action) {
            HStack(spacing: Timora.Spacing.s) {
                if let icon {
                    Image(systemName: icon).font(.system(size: 13.5, weight: .semibold))
                }
                Text(title).font(Timora.Font.headline)
            }
            .foregroundStyle(tint)
            .frame(maxWidth: .infinity)
            .frame(height: Timora.Size.control)
            .timoraCard(radius: Timora.Radius.control)
        }
        .buttonStyle(.plain)
    }
}

/// Круглая иконочная кнопка в шапке экрана.
struct TimoraIconButton: View {
    let systemImage: String
    var accessibilityTitle: String
    let action: () -> Void

    var body: some View {
        Button(action: action) {
            Image(systemName: systemImage)
                .font(.system(size: 14.5, weight: .semibold))
                .foregroundStyle(Timora.Color.ink)
                .frame(width: Timora.Size.icon, height: Timora.Size.icon)
                .background(Timora.Color.surface)
                .clipShape(Circle())
                .overlay(Circle().strokeBorder(Timora.Color.border, lineWidth: 1))
        }
        .buttonStyle(.plain)
        .accessibilityLabel(accessibilityTitle)
    }
}

// MARK: - Поля ввода

struct TimoraTextField: View {
    var label: String?
    let placeholder: String
    @Binding var text: String
    var icon: String?
    var isSecure = false
    var keyboard: UIKeyboardType = .default
    var contentType: UITextContentType?
    var submitLabel: SubmitLabel = .return
    var onSubmit: (() -> Void)?
    /// Экран входа: поле без карточки — прозрачная капсула с обводкой, крупный текст и черта после значка.
    var outlined = false

    var body: some View {
        VStack(alignment: .leading, spacing: 6.5) {
            if let label {
                Text(label)
                    .font(Timora.Font.captionStrong)
                    .foregroundStyle(Timora.Color.inkSecondary)
            }
            let field = HStack(spacing: Timora.Spacing.m) {
                if let icon {
                    Image(systemName: icon)
                        .font(.system(size: outlined ? 17 : 13.5))
                        .foregroundStyle(outlined ? Timora.Color.ink : Timora.Color.inkSecondary)
                    if outlined {
                        Rectangle().fill(Timora.Color.border).frame(width: 1, height: 26)
                    }
                }
                Group {
                    if isSecure {
                        SecureField(placeholder, text: $text)
                    } else {
                        TextField(placeholder, text: $text)
                    }
                }
                .font(Timora.Font.custom(outlined ? 16 : 14.5))
                .foregroundStyle(Timora.Color.ink)
                .keyboardType(keyboard)
                .textContentType(contentType)
                .submitLabel(submitLabel)
                .onSubmit { onSubmit?() }
                .textInputAutocapitalization(keyboard == .emailAddress ? .never : .sentences)
                .autocorrectionDisabled(keyboard == .emailAddress || isSecure)
            }
            .padding(.horizontal, Timora.Spacing.xl)
            .frame(height: Timora.Size.field)
            if outlined {
                field.overlay(Capsule().strokeBorder(Timora.Color.border, lineWidth: 1))
            } else {
                field.timoraCard(radius: Timora.Radius.medium, shadow: true)
            }
        }
    }
}

struct TimoraSearchField: View {
    let placeholder: String
    @Binding var text: String

    var body: some View {
        HStack(spacing: Timora.Spacing.m) {
            Image(systemName: "magnifyingglass")
                .font(.system(size: 13.5))
                .foregroundStyle(Timora.Color.inkSecondary)
            TextField(placeholder, text: $text)
                .font(Timora.Font.custom(14.5))
                .foregroundStyle(Timora.Color.ink)
                .textInputAutocapitalization(.never)
                .autocorrectionDisabled()
            if !text.isEmpty {
                Button {
                    text = ""
                } label: {
                    Image(systemName: "xmark.circle.fill")
                        .font(.system(size: 13.5))
                        .foregroundStyle(Timora.Color.inkTertiary)
                }
                .buttonStyle(.plain)
                .accessibilityLabel("Очистить поиск")
            }
        }
        .padding(.horizontal, Timora.Spacing.l + 2)
        .frame(height: Timora.Size.search)
        .timoraCard(radius: Timora.Radius.control)
    }
}

// MARK: - Строки и чипы

/// Строка-действие: иконка, заголовок, подпись, статус справа.
struct TimoraRow<Leading: View>: View {
    let title: String
    var subtitle: String = ""
    var trailingText: String?
    var trailingTint: Color = Timora.Color.ink
    var showsChevron = false
    @ViewBuilder var leading: () -> Leading

    var body: some View {
        HStack(spacing: Timora.Spacing.m + 2) {
            leading()
                .frame(width: Timora.Size.icon, height: Timora.Size.icon)
                .background(Timora.Color.surfaceMuted)
                .clipShape(RoundedRectangle(cornerRadius: Timora.Radius.small, style: .continuous))
            VStack(alignment: .leading, spacing: 2.5) {
                Text(title)
                    .font(Timora.Font.headline)
                    .foregroundStyle(Timora.Color.ink)
                    .multilineTextAlignment(.leading)
                if !subtitle.isEmpty {
                    Text(subtitle)
                        .font(Timora.Font.caption)
                        .foregroundStyle(Timora.Color.inkSecondary)
                        .multilineTextAlignment(.leading)
                        .lineLimit(2)
                }
            }
            Spacer(minLength: Timora.Spacing.s)
            if let trailingText {
                Text(trailingText)
                    .font(Timora.Font.captionStrong)
                    .foregroundStyle(trailingTint)
            }
            if showsChevron {
                Image(systemName: "chevron.right")
                    .font(.system(size: 12, weight: .semibold))
                    .foregroundStyle(Timora.Color.inkTertiary)
            }
        }
        .padding(.horizontal, Timora.Spacing.l - 2)
        .padding(.vertical, Timora.Spacing.m)
        .frame(minHeight: Timora.Size.row)
        .contentShape(Rectangle())
        .timoraCard(radius: Timora.Radius.medium)
    }
}

extension TimoraRow where Leading == AnyView {
    /// Удобный инициализатор со стандартной SF Symbol слева.
    init(
        title: String,
        subtitle: String = "",
        systemImage: String,
        trailingText: String? = nil,
        trailingTint: Color = Timora.Color.ink,
        showsChevron: Bool = false
    ) {
        self.init(
            title: title,
            subtitle: subtitle,
            trailingText: trailingText,
            trailingTint: trailingTint,
            showsChevron: showsChevron
        ) {
            AnyView(
                Image(systemName: systemImage)
                    .font(.system(size: 14.5, weight: .medium))
                    .foregroundStyle(Timora.Color.ink)
            )
        }
    }
}

struct TimoraChip: View {
    let title: String
    var isSelected: Bool
    let action: () -> Void

    var body: some View {
        Button(action: action) {
            Text(title)
                .font(Timora.Font.captionStrong)
                .foregroundStyle(isSelected ? Timora.Color.onInk : Timora.Color.ink)
                .padding(.horizontal, Timora.Spacing.l)
                .frame(height: 30.5)
                .background(isSelected ? Timora.Color.ink : Timora.Color.surface)
                .clipShape(Capsule())
                .overlay {
                    if !isSelected { Capsule().strokeBorder(Timora.Color.border, lineWidth: 1) }
                }
        }
        .buttonStyle(.plain)
    }
}

/// Небольшой статус-бейдж («Замена», «через 2 дня», «Оффлайн»).
struct TimoraBadge: View {
    let text: String
    var style: Style = .neutral

    enum Style { case neutral, ink, positive, warning, critical }

    var body: some View {
        Text(text)
            .font(Timora.Font.custom(10.5, .bold))
            .foregroundStyle(foreground)
            .padding(.horizontal, Timora.Spacing.m)
            .frame(height: 21.5)
            .background(background)
            .clipShape(Capsule())
            .overlay {
                if style == .neutral { Capsule().strokeBorder(Timora.Color.border, lineWidth: 1) }
            }
    }

    private var foreground: Color {
        switch style {
        case .neutral: return Timora.Color.inkSecondary
        case .ink: return Timora.Color.onInk
        case .positive: return Timora.Color.positive
        case .warning: return Timora.Color.warning
        case .critical: return Timora.Color.critical
        }
    }

    private var background: Color {
        switch style {
        case .neutral: return Timora.Color.surface
        case .ink: return Timora.Color.ink
        case .positive: return Timora.Color.positive.opacity(0.12)
        case .warning: return Timora.Color.warning.opacity(0.14)
        case .critical: return Timora.Color.critical.opacity(0.1)
        }
    }
}

struct TimoraDividerLabel: View {
    let title: String

    var body: some View {
        HStack(spacing: Timora.Spacing.m) {
            Rectangle().fill(Timora.Color.border).frame(height: 1)
            Text(title)
                // Надпись между линиями всегда в одну строку: переносится — линии разъезжаются.
                .lineLimit(1)
                .fixedSize()
                .font(Timora.Font.captionStrong)
                .foregroundStyle(Timora.Color.inkSecondary)
            Rectangle().fill(Timora.Color.border).frame(height: 1)
        }
    }
}

// MARK: - Тост

struct TimoraToast: View {
    let text: String

    var body: some View {
        Text(text)
            .font(Timora.Font.calloutStrong)
            .foregroundStyle(Timora.Color.onInk)
            .multilineTextAlignment(.center)
            .padding(.horizontal, Timora.Spacing.xl)
            .padding(.vertical, Timora.Spacing.m)
            .background(Timora.Color.ink)
            .clipShape(Capsule())
            .shadow(color: .black.opacity(0.14), radius: 12, y: 6)
            .padding(.horizontal, Timora.Spacing.xxl)
    }
}


struct TimoraDarkCardModifier: ViewModifier {
    let radius: CGFloat
    @Environment(\.colorScheme) private var scheme

    func body(content: Content) -> some View {
        let isDark = scheme == .dark
        content
            .environment(\.colorScheme, .light)
            .background {
                let shape = RoundedRectangle(cornerRadius: radius, style: .continuous)
                shape.fill(isDark ? Color(hex: 0x202024) : Color(hex: 0x141414))
                    .overlay {
                        if isDark { shape.strokeBorder(Color(hex: 0x35353D), lineWidth: 1) }
                    }
            }
    }
}
