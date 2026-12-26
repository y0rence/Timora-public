import SwiftUI

// MARK: - Общие блоки

/// Заметка-плашка: предупреждение, недоступность, подсказка.
struct EiosNotice: View {
    let text: String
    var style: TimoraBadge.Style = .warning
    var icon: String?

    private var tint: Color {
        switch style {
        case .critical: return Timora.Color.critical
        case .positive: return Timora.Color.positive
        case .warning: return Timora.Color.warning
        case .neutral, .ink: return Timora.Color.inkSecondary
        }
    }

    private var symbol: String {
        if let icon { return icon }
        switch style {
        case .critical: return "exclamationmark.triangle"
        case .positive: return "checkmark.circle"
        case .warning: return "exclamationmark.circle"
        case .neutral, .ink: return "info.circle"
        }
    }

    var body: some View {
        HStack(alignment: .top, spacing: Timora.Spacing.s) {
            Image(systemName: symbol)
                .font(.system(size: 13, weight: .semibold))
                .padding(.top, 1.5)
            Text(text)
                .font(Timora.Font.callout)
                .fixedSize(horizontal: false, vertical: true)
        }
        .foregroundStyle(tint)
        .padding(.horizontal, Timora.Spacing.l)
        .padding(.vertical, Timora.Spacing.m)
        .frame(maxWidth: .infinity, alignment: .leading)
        .background(tint.opacity(0.09), in: RoundedRectangle(cornerRadius: Timora.Radius.medium, style: .continuous))
        .accessibilityElement(children: .combine)
    }
}

/// Текст из ЭИОС внутри экрана приложения: в карточке, высотой по содержимому, ссылки работают
/// и открываются здесь же. Сервер уже очистил разметку и переписал файлы на прокси Timora.
struct EiosHTMLBlock: View {
    let html: String
    var course: Int = 0
    var onFocus: (() -> Void)? = nil
    @State private var height: CGFloat = 0
    @Environment(EiosRouter.self) private var router
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    var body: some View {
        EiosHTMLView(html: html, fill: false, interactive: true, height: $height,
                     onLink: { router.open($0, course: course) }, onFocus: onFocus)
            .frame(height: max(height, 12))
            .animation(reduceMotion ? nil : .easeOut(duration: 0.2), value: height)
    }
}

extension EiosFormat {
    /// Текст без разметки — для коротких подписей (пояснения в списке курса).
    static func plain(_ html: String) -> String {
        var text = html.replacingOccurrences(of: "(?is)<(script|style)[^>]*>.*?</\\1>", with: " ",
                                             options: .regularExpression)
        text = text.replacingOccurrences(of: "(?s)<[^>]+>", with: " ", options: .regularExpression)
        let entities = ["&nbsp;": " ", "&amp;": "&", "&lt;": "<", "&gt;": ">", "&quot;": "\"", "&#39;": "'",
                        "&laquo;": "«", "&raquo;": "»", "&mdash;": "—", "&ndash;": "–"]
        for (entity, symbol) in entities { text = text.replacingOccurrences(of: entity, with: symbol) }
        return text.split(whereSeparator: \.isWhitespace).joined(separator: " ")
    }

    /// Текст с переносами строк — для материала, который уходит в ИИ: модели важны абзацы и список.
    static func plainKeepingLines(_ html: String) -> String {
        var text = html.replacingOccurrences(of: "(?is)<(script|style)[^>]*>.*?</\\1>", with: " ",
                                             options: .regularExpression)
        // Строчные теги (выделение, ссылки) убираем без пробела — иначе «слово</b>.» даёт отрыв точки.
        text = text.replacingOccurrences(
            of: "(?i)</?(span|b|i|u|strong|em|a|code|small|sup|sub|mark|font|label|abbr|cite|q|s|del|ins)(\\s[^>]*)?>",
            with: "", options: .regularExpression)
        text = text.replacingOccurrences(of: "(?i)</(p|li|div|h[1-6]|tr|table|blockquote|pre|ul|ol)>|<br\\s*/?>",
                                         with: "\n", options: .regularExpression)
        text = text.replacingOccurrences(of: "(?s)<[^>]+>", with: " ", options: .regularExpression)
        let entities = ["&nbsp;": " ", "&amp;": "&", "&lt;": "<", "&gt;": ">", "&quot;": "\"", "&#39;": "'",
                        "&laquo;": "«", "&raquo;": "»", "&mdash;": "—", "&ndash;": "–"]
        for (entity, symbol) in entities { text = text.replacingOccurrences(of: entity, with: symbol) }
        let lines = text.split(omittingEmptySubsequences: false, whereSeparator: \.isNewline)
            .map { $0.split(whereSeparator: \.isWhitespace).joined(separator: " ") }
            .filter { !$0.isEmpty }
        // Пробел перед знаком препинания остался от убранного тега — в тексте он лишний.
        return lines.joined(separator: "\n")
            .replacingOccurrences(of: "\\s+([,.;:!?])", with: "$1", options: .regularExpression)
    }

    /// «5 дек», «5 дек 2026» (год — если не текущий).
    static func day(_ time: Int) -> String {
        guard time > 0 else { return "" }
        let date = Date(timeIntervalSince1970: TimeInterval(time))
        let sameYear = Calendar.current.isDate(date, equalTo: .timoraNow, toGranularity: .year)
        return sameYear ? DateFormatter.timoraShortDay.string(from: date)
            : DateFormatter.timoraDisplay("d MMM yyyy", template: "dMMMyyyy").string(from: date)
    }

    /// «5 дек 2026, 23:59».
    static func moment(_ time: Int) -> String {
        guard time > 0 else { return "" }
        let date = Date(timeIntervalSince1970: TimeInterval(time))
        return "\(DateFormatter.timoraLocalDate.string(from: date)), \(DateFormatter.timoraTime.string(from: date))"
    }

    /// Строка-факт для карточки условий («До 5 дек», «Попытки: без ограничения»).
    static func attempts(_ allowed: Int) -> String {
        allowed > 0 ? "\(allowed) \(TimoraPlural.pick(allowed, "попытка", "попытки", "попыток"))" : "без ограничения"
    }

    /// Баллы: «1 балл», «2 балла», «1,5 балла».
    static func points(_ value: Double?) -> String {
        guard let value else { return "" }
        let rounded = (value * 100).rounded() / 100
        let text = grade(rounded)
        let plural = rounded.truncatingRemainder(dividingBy: 1) == 0
            ? TimoraPlural.pick(Int(rounded), "балл", "балла", "баллов")
            : TimoraPlural.pick(2, "балл", "балла", "баллов")
        return "\(text) \(plural)"
    }

    /// Ограничение времени попытки: «45 минут», «1 час 30 минут».
    static func duration(_ seconds: Int) -> String {
        guard seconds > 0 else { return "" }
        let minutes = max(1, (seconds + 59) / 60)
        if minutes < 60 { return "\(minutes) \(TimoraPlural.pick(minutes, "минута", "минуты", "минут"))" }
        let hours = minutes / 60
        let rest = minutes % 60
        var parts = ["\(hours) \(TimoraPlural.pick(hours, "час", "часа", "часов"))"]
        if rest > 0 { parts.append("\(rest) \(TimoraPlural.pick(rest, "минута", "минуты", "минут"))") }
        return parts.joined(separator: " ")
    }

    /// «N мин» для таймера попытки.
    static func clock(_ seconds: Int) -> String {
        let total = max(0, seconds)
        let hours = total / 3600
        let minutes = (total % 3600) / 60
        let secs = total % 60
        return hours > 0 ? String(format: "%d:%02d:%02d", hours, minutes, secs) : String(format: "%02d:%02d", minutes, secs)
    }

    /// Адрес элемента на сайте ЭИОС — запасной путь для того, что приложение не умеет само.
    static func site(mod: String, cmid: Int) -> String { "https://eios.sibsutis.ru/mod/\(mod)/view.php?id=\(cmid)" }
}

// MARK: - Строки материалов

/// Файл курса: значок по типу, название, размер и дата.
struct EiosFileRow: View {
    let file: EiosFile
    let open: () -> Void

    private var subtitle: String {
        var parts: [String] = []
        if let size = file.sizeText { parts.append(size) }
        if file.modified > 0 { parts.append("изменён \(EiosFormat.day(file.modified))") }
        return parts.joined(separator: " · ")
    }

    var body: some View {
        Button(action: open) {
            HStack(spacing: Timora.Spacing.m + 2) {
                Image(systemName: file.symbol)
                    .font(.system(size: 14.5, weight: .medium))
                    .foregroundStyle(Timora.Color.ink)
                    .frame(width: Timora.Size.icon, height: Timora.Size.icon)
                    .background(Timora.Color.surfaceMuted)
                    .clipShape(RoundedRectangle(cornerRadius: Timora.Radius.small, style: .continuous))
                VStack(alignment: .leading, spacing: 2.5) {
                    Text(file.name)
                        .font(Timora.Font.headline)
                        .foregroundStyle(Timora.Color.ink)
                        .lineLimit(2)
                        .multilineTextAlignment(.leading)
                    if !subtitle.isEmpty {
                        Text(subtitle)
                            .font(Timora.Font.caption)
                            .foregroundStyle(Timora.Color.inkSecondary)
                    }
                }
                Spacer(minLength: Timora.Spacing.s)
                Image(systemName: "chevron.right")
                    .font(.system(size: 12, weight: .semibold))
                    .foregroundStyle(Timora.Color.inkTertiary)
            }
            .padding(.horizontal, Timora.Spacing.l - 2)
            .padding(.vertical, Timora.Spacing.m)
            .frame(minHeight: Timora.Size.row)
            .contentShape(Rectangle())
            .timoraCard(radius: Timora.Radius.medium)
        }
        .buttonStyle(.timoraPressable)
        .accessibilityElement(children: .combine)
        .accessibilityHint("Откроет файл в приложении")
    }
}

/// Элемент раздела курса. Состояние задания и теста — то же, что в «Заданиях и тестах».
struct EiosModuleRow: View {
    let module: EiosModule
    var status: EiosWork?

    private var subtitle: String {
        if module.type == "label" { return module.name.isEmpty ? "" : EiosFormat.plain(module.description) }
        var parts = [module.typeName]
        switch module.type {
        case "resource":
            if let size = module.files.first?.sizeText { parts.append(size) }
            if module.files.count > 1 {
                parts.append("\(module.files.count) \(TimoraPlural.pick(module.files.count, "файл", "файла", "файлов"))")
            }
        case "folder":
            parts.append("\(module.files.count) \(TimoraPlural.pick(module.files.count, "файл", "файла", "файлов"))")
        case "url":
            if let host = URL(string: module.link)?.host(percentEncoded: false) { parts.append(host) }
        default:
            break
        }
        if let date = module.dates.first, date.time > 0, !date.label.isEmpty {
            parts.append("\(date.label): \(EiosFormat.day(date.time))")
        }
        return parts.filter { !$0.isEmpty }.joined(separator: " · ")
    }

    /// Пояснение в курсе — это просто текст между материалами: показываем его самого, без заголовка.
    private var title: String {
        if !module.name.isEmpty { return module.name }
        if module.type == "label" { return EiosFormat.plain(module.description) }
        return module.typeName
    }

    var body: some View {
        HStack(alignment: .top, spacing: Timora.Spacing.m + 2) {
            Image(systemName: !module.available && module.restriction.isEmpty ? "lock" : module.symbol)
                .font(.system(size: 14.5, weight: .medium))
                .foregroundStyle(module.completed ? Timora.Color.positive : Timora.Color.ink)
                .frame(width: Timora.Size.icon, height: Timora.Size.icon)
                .background(module.completed ? Timora.Color.positive.opacity(0.12) : Timora.Color.surfaceMuted)
                .clipShape(RoundedRectangle(cornerRadius: Timora.Radius.small, style: .continuous))
                .padding(.top, 1)

            VStack(alignment: .leading, spacing: 3) {
                Text(title)
                    .font(module.type == "label" ? Timora.Font.callout : Timora.Font.headline)
                    .foregroundStyle(Timora.Color.ink)
                    .lineLimit(module.type == "label" ? 3 : 2)
                    .multilineTextAlignment(.leading)
                if !subtitle.isEmpty {
                    Text(subtitle)
                        .font(Timora.Font.caption)
                        .foregroundStyle(Timora.Color.inkSecondary)
                        .lineLimit(2)
                        .multilineTextAlignment(.leading)
                }
                if !module.available, !module.restriction.isEmpty {
                    Text(module.restriction)
                        .font(Timora.Font.caption)
                        .foregroundStyle(Timora.Color.warning)
                        .lineLimit(2)
                }
            }
            Spacer(minLength: Timora.Spacing.s)

            if let status, status.actionable || status.status == "graded" || status.status == "finished" {
                let badge = status.badge
                if !badge.text.isEmpty { TimoraBadge(text: badge.text, style: badge.style) }
            } else if module.completed {
                Image(systemName: "checkmark.circle.fill")
                    .font(.system(size: 15))
                    .foregroundStyle(Timora.Color.positive)
            } else if module.available {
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
        .accessibilityElement(children: .combine)
    }
}

// MARK: - Курс

/// Разделы курса с материалами: файлы, папки, страницы, книги, ссылки, задания и тесты.
struct EiosCourseView: View {
    let courseID: Int
    @Environment(EiosRouter.self) private var router
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @State private var content: EiosCourseContent?
    @State private var state: TimoraLoadState = .idle
    @State private var openSummaries: Set<Int> = []
    private let eios = EiosStore.shared

    private var course: EiosCourse? { eios.work?.courses.first { $0.id == courseID } }

    var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 0) {
                switch state {
                case .idle, .loading:
                    TimoraSkeletonList(count: 4)
                        .padding(.top, Timora.Spacing.l)
                case .failed(let message):
                    TimoraErrorState(message: message) { Task { await load(force: true) } }
                        .padding(.top, Timora.Spacing.l)
                case .empty:
                    TimoraEmptyState(icon: "tray", title: "В курсе пока пусто",
                                     message: "Когда преподаватель добавит материалы, они появятся здесь.")
                        .padding(.top, Timora.Spacing.xxl)
                default:
                    if let content { sections(content) }
                }
            }
            .timoraScreenPadding()
            .padding(.bottom, Timora.Spacing.xxl)
        }
        .refreshable { await load(force: true) }
        .timoraScreenBackground()
        .navigationTitle(course?.name ?? "Курс")
        .navigationBarTitleDisplayMode(.inline)
        .task(id: courseID) { await load(force: false) }
    }

    private func load(force: Bool) async {
        if !force, content != nil { return }
        if content == nil { state = .loading }
        do {
            let value = try await eios.content(course: courseID, force: force)
            guard !Task.isCancelled else { return }
            content = value
            state = value.sections.isEmpty ? .empty : .loaded
        } catch {
            guard !Task.isCancelled, content == nil else { return }
            state = .failed(EiosAPIError.describe(error))
        }
    }

    @ViewBuilder
    private func sections(_ content: EiosCourseContent) -> some View {
        VStack(alignment: .leading, spacing: 0) {
            if let course, !course.summary.isEmpty || course.progress != nil {
                header(course)
                    .padding(.top, Timora.Spacing.l)
            }
            ForEach(content.sections) { section in
                TimoraSectionTitle(title: section.name, trailing: "\(section.modules.count)")
                    .padding(.top, Timora.Spacing.xxl)
                    .padding(.bottom, Timora.Spacing.m)
                VStack(alignment: .leading, spacing: Timora.Spacing.m) {
                    if !section.restriction.isEmpty {
                        EiosNotice(text: section.restriction, style: .warning)
                    }
                    if !section.summary.isEmpty { summary(section) }
                    if section.modules.isEmpty {
                        Text("В разделе пока нет материалов.")
                            .font(Timora.Font.callout)
                            .foregroundStyle(Timora.Color.inkTertiary)
                    }
                }
                if !section.modules.isEmpty {
                    VStack(spacing: Timora.Spacing.s) {
                        ForEach(section.modules) { module in
                            Button {
                                guard module.available || !module.restriction.isEmpty else { return }
                                router.open(module, course: courseID)
                            } label: {
                                EiosModuleRow(module: module, status: eios.work?.items.first {
                                    $0.cmid == module.id && $0.courseId == courseID
                                })
                            }
                            .buttonStyle(.timoraPressable)
                            .disabled(!module.available && module.restriction.isEmpty)
                        }
                    }
                    .padding(.top, Timora.Spacing.s)
                }
            }
        }
    }

    /// Обложка курса и прогресс прохождения.
    @ViewBuilder
    private func header(_ course: EiosCourse) -> some View {
        EiosCourseHeader(course: course)
    }

    @ViewBuilder
    private func summary(_ section: EiosSection) -> some View {
        if openSummaries.contains(section.id) {
            VStack(alignment: .leading, spacing: Timora.Spacing.s) {
                EiosHTMLBlock(html: section.summary, course: courseID)
                Button {
                    withAnimation(reduceMotion ? nil : .snappy) { openSummaries.remove(section.id) }
                } label: {
                    Label("Свернуть", systemImage: "chevron.up")
                        .font(Timora.Font.captionStrong)
                        .foregroundStyle(Timora.Color.ink)
                }
                .buttonStyle(.plain)
            }
            .padding(Timora.Spacing.l)
            .frame(maxWidth: .infinity, alignment: .leading)
            .timoraCard(radius: Timora.Radius.medium)
            .transition(.opacity)
        } else {
            Button {
                withAnimation(reduceMotion ? nil : .snappy) { openSummaries.insert(section.id) }
            } label: {
                Label("Описание раздела", systemImage: "text.alignleft")
                    .font(Timora.Font.captionStrong)
                    .foregroundStyle(Timora.Color.ink)
            }
            .buttonStyle(.plain)
        }
    }
}

/// Шапка курса: обложка, краткое имя и прогресс; описание курса — по нажатию.
private struct EiosCourseHeader: View {
    let course: EiosCourse
    @State private var cover: UIImage?
    @State private var showsSummary = false
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    private let eios = EiosStore.shared

    var body: some View {
        VStack(alignment: .leading, spacing: Timora.Spacing.m) {
            HStack(alignment: .top, spacing: Timora.Spacing.l) {
                Group {
                    if let cover {
                        Image(uiImage: cover).resizable().scaledToFill()
                    } else {
                        ZStack {
                            LinearGradient(colors: [Timora.Color.surfaceMuted, Timora.Color.surface],
                                           startPoint: .topLeading, endPoint: .bottomTrailing)
                            Image(systemName: "graduationcap")
                                .font(.system(size: 20, weight: .medium))
                                .foregroundStyle(Timora.Color.ink)
                        }
                    }
                }
                .frame(width: 64, height: 64)
                .clipShape(RoundedRectangle(cornerRadius: Timora.Radius.medium, style: .continuous))
                .overlay {
                    RoundedRectangle(cornerRadius: Timora.Radius.medium, style: .continuous)
                        .strokeBorder(Timora.Color.border, lineWidth: 1)
                }
                .task(id: course.image) {
                    guard !course.image.isEmpty else { return }
                    cover = await eios.image(course.image)
                }

                VStack(alignment: .leading, spacing: Timora.Spacing.s) {
                    if !course.short.isEmpty {
                        Text(course.short)
                            .font(Timora.Font.captionStrong)
                            .foregroundStyle(Timora.Color.inkSecondary)
                            .lineLimit(1)
                    }
                    HStack(spacing: Timora.Spacing.s) {
                        if course.favourite {
                            Label("Избранный", systemImage: "star.fill")
                        }
                        if course.past {
                            Label("Курс завершён", systemImage: "checkmark.seal")
                        }
                    }
                    .font(Timora.Font.caption)
                    .foregroundStyle(course.favourite ? Timora.Color.warning : Timora.Color.inkSecondary)
                    if let progress = course.progress {
                        VStack(alignment: .leading, spacing: Timora.Spacing.s) {
                            Text("Пройдено \(progress)%")
                                .font(Timora.Font.captionStrong)
                                .foregroundStyle(Timora.Color.ink)
                                .monospacedDigit()
                            GeometryReader { geometry in
                                ZStack(alignment: .leading) {
                                    Capsule().fill(Timora.Color.surfaceMuted)
                                    Capsule().fill(Timora.Color.ink)
                                        .frame(width: progress == 0 ? 0 : max(4, geometry.size.width * CGFloat(progress) / 100))
                                }
                            }
                            .frame(height: 6)
                            .animation(.easeOut(duration: 0.5), value: progress)
                        }
                    }
                }
                Spacer(minLength: 0)
            }
            if !course.summary.isEmpty {
                if showsSummary {
                    EiosHTMLBlock(html: course.summary, course: course.id)
                        .padding(Timora.Spacing.l)
                        .frame(maxWidth: .infinity, alignment: .leading)
                        .timoraCard(radius: Timora.Radius.medium)
                        .transition(.opacity)
                }
                Button(showsSummary ? "Свернуть описание" : "О курсе") {
                    withAnimation(reduceMotion ? nil : .snappy) { showsSummary.toggle() }
                }
                .font(Timora.Font.captionStrong)
                .foregroundStyle(Timora.Color.ink)
                .buttonStyle(.plain)
            }
        }
    }
}

// MARK: - Элемент курса

/// Любой элемент курса: приложение показывает его само, а то, что работает только на сайте, —
/// описанием и кнопкой во встроенный браузер.
struct EiosModuleView: View {
    let course: Int
    let cmid: Int
    /// Элемент уже известен из списка курса — тогда лишний запрос не нужен.
    var known: EiosModule?
    @Environment(EiosRouter.self) private var router
    @State private var loaded: EiosModule?
    @State private var state: TimoraLoadState = .idle
    @State private var linkOpened = false
    private let eios = EiosStore.shared

    private var module: EiosModule? { loaded ?? known }

    var body: some View {
        Group {
            if let module {
                EiosModuleBody(module: module, course: course, linkOpened: $linkOpened)
            } else {
                switch state {
                case .failed(let message):
                    ScrollView {
                        TimoraErrorState(message: message) { Task { await load() } }
                            .padding(.top, Timora.Spacing.xxl)
                            .timoraScreenPadding()
                    }
                    .refreshable { await load() }
                default:
                    ScrollView {
                        VStack(alignment: .leading, spacing: Timora.Spacing.m) {
                            Text("Открываем материал…")
                                .font(Timora.Font.caption)
                                .foregroundStyle(Timora.Color.inkTertiary)
                            TimoraSkeletonList(count: 2)
                        }
                        .timoraScreenPadding()
                        .padding(.top, Timora.Spacing.l)
                    }
                }
            }
        }
        .timoraScreenBackground()
        .navigationTitle(title)
        .navigationBarTitleDisplayMode(.inline)
        .task(id: "\(course):\(cmid)") { await load() }
    }

    private var title: String {
        if let module, !module.name.isEmpty { return module.name }
        return module?.typeName ?? "Материал"
    }

    private func load() async {
        guard module == nil, state != .loading else { return }
        state = .loading
        do {
            let value = try await eios.module(course: course, cmid: cmid)
            guard !Task.isCancelled else { return }
            loaded = value
            state = .loaded
        } catch {
            guard !Task.isCancelled else { return }
            state = .failed(EiosAPIError.describe(error))
        }
    }
}

/// Содержимое элемента по его типу.
private struct EiosModuleBody: View {
    let module: EiosModule
    let course: Int
    @Binding var linkOpened: Bool
    @Environment(EiosRouter.self) private var router

    var body: some View {
        Group {
            if !module.available, !module.restriction.isEmpty {
                ScrollView {
                    VStack(alignment: .leading, spacing: Timora.Spacing.m) {
                        EiosNotice(text: module.restriction, style: .warning, icon: "lock")
                        if !module.description.isEmpty {
                            EiosHTMLBlock(html: module.description, course: course)
                                .padding(Timora.Spacing.l)
                                .frame(maxWidth: .infinity, alignment: .leading)
                                .timoraCard(radius: Timora.Radius.medium)
                        }
                    }
                    .timoraScreenPadding()
                    .padding(.top, Timora.Spacing.l)
                }
            } else {
                switch module.type {
                case "resource":
                    if module.files.count == 1, let file = module.files.first {
                        EiosFileView(file: file)
                    } else {
                        EiosFileListView(title: "Файлы", files: module.files, course: course)
                    }
                case "folder":
                    EiosFileListView(title: "Папка", files: module.files, course: course, grouped: true)
                case "page", "book":
                    EiosPageView(course: course, cmid: module.id, name: module.name)
                case "label":
                    EiosLabelView(module: module, course: course)
                case "url":
                    EiosLinkView(module: module, course: course, linkOpened: $linkOpened)
                case "quiz":
                    EiosQuizView(course: course, cmid: module.id, fallbackTitle: module.name)
                case "assign":
                    EiosAssignmentView(course: course, cmid: module.id, fallbackTitle: module.name)
                default:
                    EiosSiteModuleView(module: module, course: course)
                }
            }
        }
        .toolbar {
            if module.native, module.type != "url" {
                ToolbarItem(placement: .topBarTrailing) {
                    Button {
                        router.openSite(module.site.isEmpty ? EiosFormat.site(mod: module.type, cmid: module.id) : module.site)
                    } label: {
                        Image(systemName: "safari")
                    }
                    .accessibilityLabel("Открыть на сайте ЭИОС")
                }
            }
        }
    }
}

/// Папка или несколько файлов одного элемента.
private struct EiosFileListView: View {
    let title: String
    let files: [EiosFile]
    let course: Int
    var grouped = false
    @Environment(EiosRouter.self) private var router

    private var folders: [(name: String, files: [EiosFile])] {
        guard grouped else { return [(name: "", files: files.sorted { $0.name.localizedCaseInsensitiveCompare($1.name) == .orderedAscending })] }
        let order = ["", "/"]
        var seen: [String] = []
        var buckets: [String: [EiosFile]] = [:]
        for file in files {
            let path = file.path == "/" ? "" : file.path.trimmingCharacters(in: CharacterSet(charactersIn: "/"))
            if buckets[path] == nil { seen.append(path) }
            buckets[path, default: []].append(file)
        }
        return seen
            .sorted { a, b in
                let ia = order.firstIndex(of: a) ?? order.count, ib = order.firstIndex(of: b) ?? order.count
                return ia == ib ? a.localizedCaseInsensitiveCompare(b) == .orderedAscending : ia < ib
            }
            .map { (name: $0, files: buckets[$0]!.sorted { $0.name.localizedCaseInsensitiveCompare($1.name) == .orderedAscending }) }
    }

    var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 0) {
                if files.isEmpty {
                    TimoraEmptyState(icon: "folder", title: "Папка пуста", message: "Файлы появятся, когда преподаватель их добавит.")
                        .padding(.top, Timora.Spacing.xxl)
                }
                ForEach(Array(folders.enumerated()), id: \.offset) { index, folder in
                    if !folder.name.isEmpty {
                        TimoraSectionTitle(title: folder.name)
                            .padding(.top, index == 0 ? Timora.Spacing.l : Timora.Spacing.xxl)
                            .padding(.bottom, Timora.Spacing.m)
                    } else if index == 0, !grouped {
                        TimoraSectionTitle(title: "\(files.count) \(TimoraPlural.pick(files.count, "файл", "файла", "файлов"))")
                            .padding(.top, Timora.Spacing.l)
                            .padding(.bottom, Timora.Spacing.m)
                    }
                    VStack(spacing: Timora.Spacing.s) {
                        ForEach(folder.files) { file in
                            EiosFileRow(file: file) { router.sheet = .file(file) }
                        }
                    }
                    .padding(.top, index == 0 ? 0 : Timora.Spacing.s)
                }
            }
            .timoraScreenPadding()
            .padding(.bottom, Timora.Spacing.xxl)
        }
        .timoraScreenBackground()
    }
}

/// Пояснение в курсе: текст, картинки и ссылки.
private struct EiosLabelView: View {
    let module: EiosModule
    let course: Int

    var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: Timora.Spacing.m) {
                EiosHTMLBlock(html: module.description, course: course)
                    .padding(Timora.Spacing.l)
                    .frame(maxWidth: .infinity, alignment: .leading)
                    .timoraCard(radius: Timora.Radius.medium)
            }
            .timoraScreenPadding()
            .padding(.top, Timora.Spacing.l)
            .padding(.bottom, Timora.Spacing.xxl)
        }
        .timoraScreenBackground()
    }
}

/// Ссылка из курса: открывается во встроенном браузере сразу, экран остаётся запасной кнопкой.
private struct EiosLinkView: View {
    let module: EiosModule
    let course: Int
    @Binding var linkOpened: Bool
    @Environment(EiosRouter.self) private var router

    var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: Timora.Spacing.m) {
                if let url = URL(string: module.link), !module.link.isEmpty {
                    VStack(alignment: .leading, spacing: Timora.Spacing.s) {
                        Text(module.name)
                            .font(Timora.Font.cardTitle)
                            .foregroundStyle(Timora.Color.ink)
                        Text(url.absoluteString)
                            .font(Timora.Font.caption)
                            .foregroundStyle(Timora.Color.inkSecondary)
                            .lineLimit(3)
                    }
                    .padding(Timora.Spacing.l)
                    .frame(maxWidth: .infinity, alignment: .leading)
                    .timoraCard(radius: Timora.Radius.medium)
                    TimoraPrimaryButton(title: "Открыть ссылку", icon: "arrow.up.right.square") {
                        router.openSite(module.link)
                    }
                } else {
                    EiosNotice(text: "У ссылки нет адреса, который можно открыть.", style: .warning)
                }
                if !module.description.isEmpty {
                    EiosHTMLBlock(html: module.description, course: course)
                        .padding(Timora.Spacing.l)
                        .frame(maxWidth: .infinity, alignment: .leading)
                        .timoraCard(radius: Timora.Radius.medium)
                }
            }
            .timoraScreenPadding()
            .padding(.top, Timora.Spacing.l)
            .padding(.bottom, Timora.Spacing.xxl)
        }
        .timoraScreenBackground()
        .task {
            // Открыли один раз: после закрытия браузера экран не навязывает ссылку заново.
            guard !linkOpened else { return }
            linkOpened = true
            router.openSite(module.link)
        }
    }
}

/// Элемент, который работает только на сайте ЭИОС (форум, вебинар, интерактив): описание здесь,
/// сам — во встроенном браузере поверх приложения.
private struct EiosSiteModuleView: View {
    let module: EiosModule
    let course: Int
    @Environment(EiosRouter.self) private var router

    private var site: String {
        module.site.isEmpty ? EiosFormat.site(mod: module.type, cmid: module.id) : module.site
    }

    var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: Timora.Spacing.m) {
                EiosNotice(text: "Этот элемент курса работает только на сайте ЭИОС. Он откроется поверх приложения — выходить из Timora не нужно.",
                           style: .neutral, icon: "safari")
                if !module.description.isEmpty {
                    EiosHTMLBlock(html: module.description, course: course)
                        .padding(Timora.Spacing.l)
                        .frame(maxWidth: .infinity, alignment: .leading)
                        .timoraCard(radius: Timora.Radius.medium)
                }
                TimoraPrimaryButton(title: "Открыть на сайте ЭИОС", icon: "arrow.up.right.square") {
                    router.openSite(site)
                }
            }
            .timoraScreenPadding()
            .padding(.top, Timora.Spacing.l)
            .padding(.bottom, Timora.Spacing.xxl)
        }
        .timoraScreenBackground()
    }
}

// MARK: - Страница и книга

/// Страница курса или книга: текст в оформлении Timora, у книги — выбор главы.
struct EiosPageView: View {
    let course: Int
    let cmid: Int
    var name: String = ""
    @Environment(EiosRouter.self) private var router
    @EnvironmentObject private var session: TimoraSession
    @State private var page: EiosPage?
    @State private var state: TimoraLoadState = .idle
    @State private var chapter = 0
    @State private var height: CGFloat = 0
    @State private var showsQuiz = false
    @State private var deckEditor: DeckEditorTarget?
    @State private var materialText = ""
    private let eios = EiosStore.shared

    var body: some View {
        ScrollViewReader { proxy in
            ScrollView {
                VStack(alignment: .leading, spacing: Timora.Spacing.m) {
                    switch state {
                    case .idle, .loading:
                        VStack(alignment: .leading, spacing: Timora.Spacing.m) {
                            Text("Открываем…")
                                .font(Timora.Font.caption)
                                .foregroundStyle(Timora.Color.inkTertiary)
                            TimoraSkeletonList(count: 2)
                        }
                        .padding(.top, Timora.Spacing.l)
                        .id("top")
                    case .failed(let message):
                        TimoraErrorState(message: message) { Task { await load(force: true) } }
                            .padding(.top, Timora.Spacing.xxl)
                            .id("top")
                    default:
                        if let page { content(page).id("top") }
                    }
                }
                .timoraScreenPadding()
                .padding(.bottom, Timora.Spacing.xxl)
            }
            .refreshable { await load(force: true) }
            .onChange(of: chapter) { _, _ in
                proxy.scrollTo("top", anchor: .top)
            }
        }
        .timoraScreenBackground()
        .navigationTitle(name.isEmpty ? (page?.name ?? "") : name)
        .navigationBarTitleDisplayMode(.inline)
        .task(id: "\(course):\(cmid)") { await load(force: false) }
        .toolbar {
            // Из материала страницы можно составить тренировочный тест или набор карточек — прямо здесь.
            if !materialText.isEmpty {
                ToolbarItem(placement: .topBarTrailing) {
                    Menu {
                        Button("Составить тест по материалу", systemImage: "list.clipboard") { showsQuiz = true }
                        Button("Карточки по материалу", systemImage: "rectangle.on.rectangle") {
                            deckEditor = DeckEditorTarget(scope: .own(owner: session.account?.id ?? TimoraDeviceID.current),
                                                          seedText: materialText)
                        }
                    } label: { Image(systemName: "sparkles") }
                        .accessibilityLabel("Работа с материалом")
                }
            }
        }
        .sheet(isPresented: $showsQuiz) {
            QuizPracticeView(initialSource: materialText, isModal: true)
        }
        .sheet(item: $deckEditor) { target in DeckEditorView(target: target) { _ in } }
    }

    /// Текст страницы (вступление и все главы книги) без разметки — материал для ИИ.
    private func material(_ page: EiosPage) -> String {
        let html = ([page.intro] + page.chapters.map(\.html)).filter { !$0.isEmpty }.joined(separator: "\n")
        return String(PracticeMaterial.plainText(html).prefix(PracticeMaterial.limit))
    }

    private func load(force: Bool) async {
        if !force, page != nil { return }
        if page == nil { state = .loading }
        do {
            let value = try await eios.page(course: course, cmid: cmid)
            guard !Task.isCancelled else { return }
            page = value
            materialText = material(value)
            chapter = min(chapter, max(0, value.chapters.count - 1))
            state = (value.html.isEmpty && value.chapters.isEmpty) ? .empty : .loaded
        } catch {
            guard !Task.isCancelled, page == nil else { return }
            state = .failed(EiosAPIError.describe(error))
        }
    }

    @ViewBuilder
    private func content(_ page: EiosPage) -> some View {
        if page.chapters.count > 1 {
            chapterPicker(page.chapters)
        }
        if !page.intro.isEmpty {
            EiosHTMLBlock(html: page.intro, course: course)
                .padding(Timora.Spacing.l)
                .frame(maxWidth: .infinity, alignment: .leading)
                .timoraCard(radius: Timora.Radius.medium)
        }
        let html = page.chapters.isEmpty ? page.html : page.chapters[min(chapter, page.chapters.count - 1)].html
        if !html.isEmpty {
            EiosHTMLBlock(html: html, course: course)
                .padding(Timora.Spacing.l)
                .frame(maxWidth: .infinity, alignment: .leading)
                .timoraCard(radius: Timora.Radius.medium)
        } else if state != .empty {
            Text("Страница пустая.")
                .font(Timora.Font.callout)
                .foregroundStyle(Timora.Color.inkSecondary)
        }
        if state == .empty {
            TimoraEmptyState(icon: "doc.text", title: "Страница пустая", message: "Материал ещё не заполнен.")
        }
        if page.chapters.count > 1 {
            HStack(spacing: Timora.Spacing.m) {
                if chapter > 0 {
                    TimoraSecondaryButton(title: "Предыдущая", icon: "chevron.left") { chapter -= 1 }
                }
                if chapter < page.chapters.count - 1 {
                    TimoraSecondaryButton(title: "Следующая", icon: "chevron.right") { chapter += 1 }
                }
            }
        }
    }

    /// Главы книги — горизонтальной лентой названий.
    private func chapterPicker(_ chapters: [EiosChapter]) -> some View {
        ScrollView(.horizontal, showsIndicators: false) {
            HStack(spacing: Timora.Spacing.s) {
                ForEach(Array(chapters.enumerated()), id: \.offset) { index, item in
                    Button {
                        UISelectionFeedbackGenerator().selectionChanged()
                        withAnimation(.snappy) { chapter = index }
                    } label: {
                        HStack(spacing: Timora.Spacing.s) {
                            if index < 10 { Text("\(index + 1)").font(Timora.Font.captionStrong) }
                            Text(item.title)
                                .font(Timora.Font.captionStrong)
                                .lineLimit(1)
                        }
                        .foregroundStyle(chapter == index ? Timora.Color.onInk : Timora.Color.ink)
                        .padding(.horizontal, Timora.Spacing.l)
                        .frame(height: 30.5)
                        .background(chapter == index ? Timora.Color.ink : Timora.Color.surface, in: Capsule())
                        .overlay {
                            if chapter != index { Capsule().strokeBorder(Timora.Color.border, lineWidth: 1) }
                        }
                    }
                    .buttonStyle(.plain)
                    .accessibilityAddTraits(chapter == index ? .isSelected : [])
                }
            }
        }
        .accessibilityLabel("Главы")
    }
}
