import SwiftUI

/// Журнал предмета: строки — студенты, столбцы — прошедшие пары. Нажатие по клетке перебирает
/// отметки, по дате — «отметить всех «был»». ФИО и процент закреплены, даты листаются.
struct JournalView: View {
    let subject: AttSubject
    let share: (URL) -> Void

    @EnvironmentObject private var cabinet: CabinetStore
    @State private var columnToFill: Int?

    private static let rowHeight: CGFloat = 39.5
    private static let nameWidth: CGFloat = 134
    private static let cellWidth: CGFloat = 46
    private static let percentWidth: CGFloat = 41

    var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: Timora.Spacing.m) {
                VStack(alignment: .leading, spacing: 2.5) {
                    Text(Tr.subject(subject.discipline))
                        .font(Timora.Font.section)
                        .foregroundStyle(Timora.Color.ink)
                    Text(subject.label)
                        .font(Timora.Font.callout)
                        .foregroundStyle(Timora.Color.inkSecondary)
                }
                // Вид отметки предмета меняет только староста; у преподавателя — сразу журнал.
                if cabinet.teacherGroup.isEmpty { modePicker }
                content
            }
            .timoraScreenPadding()
            .padding(.vertical, Timora.Spacing.l)
        }
        .timoraScreenBackground()
        .navigationBarTitleDisplayMode(.inline)
        .task { await cabinet.openSubject(subject.id) }
        .refreshable { await cabinet.openSubject(subject.id) }
        .onDisappear { cabinet.closeSubject() }
        .confirmationDialog(fillTitle, isPresented: Binding(get: { columnToFill != nil }, set: { if !$0 { columnToFill = nil } }),
                            titleVisibility: .visible) {
            Button("Отметить всех «был»") {
                if let column = columnToFill { Task { await cabinet.markColumn(column) } }
            }
        } message: {
            Text("Заполнятся только пустые клетки — поставленные отметки не изменятся.")
        }
    }

    private var fillTitle: String {
        guard let column = columnToFill, let col = cabinet.journal?.columns[safeIndex: column] else { return "" }
        return "Пара \(AttText.shortDate(col.date)) в \(col.start)"
    }

    private var currentMode: String { cabinet.journal?.subject.mode ?? subject.mode }

    private var modePicker: some View {
        VStack(alignment: .leading, spacing: Timora.Spacing.s) {
            Text(currentMode.isEmpty
                 ? "Как отмечаются студенты (у группы — \((cabinet.overview?.checkinMode ?? .tap).short.lowercased())):"
                 : "Как отмечаются студенты:")
                .font(Timora.Font.caption)
                .foregroundStyle(Timora.Color.inkSecondary)
            ScrollView(.horizontal, showsIndicators: false) {
                HStack(spacing: Timora.Spacing.s) {
                    TimoraChip(title: "Как у группы", isSelected: currentMode.isEmpty) {
                        Task { await cabinet.setSubjectMode("") }
                    }
                    ForEach(CheckinMode.allCases) { mode in
                        TimoraChip(title: mode.short, isSelected: currentMode == mode.rawValue) {
                            Task { await cabinet.setSubjectMode(mode.rawValue) }
                        }
                    }
                }
            }
            .disabled(cabinet.busy)
        }
    }

    @ViewBuilder
    private var content: some View {
        if let error = cabinet.journalError {
            TimoraErrorState(message: error) { Task { await cabinet.openSubject(subject.id) } }
        } else if let journal = cabinet.journal {
            if journal.students.isEmpty {
                TimoraEmptyState(icon: "person.2", title: "В журнале никого", message: journal.subject.subgroup.isEmpty
                                 ? "Загрузите список группы во вкладке «Список»."
                                 : "Назначьте студентам «\(journal.subject.subgroup)» во вкладке «Список».")
            } else if journal.columns.isEmpty {
                TimoraEmptyState(icon: "calendar", title: "Пар ещё не было", message: "Столбцы появятся в день занятия.")
            } else {
                legend(journal)
                table(journal)
                Text("Нажмите на клетку, чтобы поставить отметку; на дату — чтобы отметить всех." + (journal.upcoming > 0
                     ? " Ещё \(journal.upcoming) \(TimoraPlural.pick(journal.upcoming, "пара появится", "пары появятся", "пар появятся")) в день занятия."
                     : ""))
                    .font(Timora.Font.caption)
                    .foregroundStyle(Timora.Color.inkSecondary)
                TimoraSecondaryButton(title: "Скачать журнал (.xlsx)", icon: "square.and.arrow.down") {
                    Task { if let url = await cabinet.export(subjectId: journal.subject.id) { share(url) } }
                }
                .disabled(cabinet.busy)
            }
        } else {
            TimoraSkeletonList(count: 5)
        }
    }

    private func legend(_ journal: Journal) -> some View {
        let scheme = journal.journalScheme
        let selfMarked = journal.students.contains { $0.via.contains { !$0.isEmpty } }
        return HStack(spacing: Timora.Spacing.m) {
            ForEach([("present", "был"), ("absent", "не был"), ("excused", "уважительная")], id: \.0) { status, word in
                Text("\(scheme.symbol(status).isEmpty ? "пусто" : scheme.symbol(status)) — \(word)")
            }
            if selfMarked {
                HStack(spacing: 3.5) {
                    Circle().fill(Timora.Color.positive).frame(width: 5, height: 5)
                    Text("сам")
                }
            }
        }
        .font(Timora.Font.caption)
        .foregroundStyle(Timora.Color.inkSecondary)
    }

    private func table(_ journal: Journal) -> some View {
        let scheme = journal.journalScheme
        return HStack(alignment: .top, spacing: 0) {
            // ФИО — закреплены слева.
            VStack(alignment: .leading, spacing: 0) {
                headerCell("Студент", width: Self.nameWidth, alignment: .leading)
                ForEach(journal.students) { student in
                    Text(student.fullName)
                        .font(Timora.Font.custom(12, .semibold))
                        .foregroundStyle(Timora.Color.ink)
                        .lineLimit(2)
                        .minimumScaleFactor(0.85)
                        .frame(width: Self.nameWidth - 8.5, height: Self.rowHeight, alignment: .leading)
                        .padding(.leading, 7.5)
                        .overlay(alignment: .bottom) { Rectangle().fill(Timora.Color.border).frame(height: 1) }
                }
            }
            .background(Timora.Color.surface)

            // Пар мало — колонки дат растягиваются на свободное место, иначе между ФИО и датами пустота.
            GeometryReader { proxy in
            let width = max(Self.cellWidth, proxy.size.width / CGFloat(max(journal.columns.count, 1)))
            ScrollView(.horizontal, showsIndicators: false) {
                VStack(alignment: .leading, spacing: 0) {
                    HStack(spacing: 0) {
                        ForEach(Array(journal.columns.enumerated()), id: \.offset) { index, column in
                            Button {
                                UIImpactFeedbackGenerator(style: .light).impactOccurred()
                                columnToFill = index
                            } label: {
                                VStack(spacing: 1) {
                                    Text(AttText.shortDate(column.date))
                                    Text(column.start).foregroundStyle(Timora.Color.inkTertiary)
                                }
                                .font(Timora.Font.custom(11.5, .semibold))
                                .foregroundStyle(Timora.Color.inkSecondary)
                                .frame(width: width, height: Self.rowHeight)
                            }
                            .buttonStyle(.plain)
                            .accessibilityLabel("Пара \(AttText.shortDate(column.date)) в \(column.start). Отметить всех")
                        }
                    }
                    .overlay(alignment: .bottom) { Rectangle().fill(Timora.Color.border).frame(height: 1) }
                    ForEach(Array(journal.students.enumerated()), id: \.element.id) { row, student in
                        HStack(spacing: 0) {
                            ForEach(Array(student.marks.enumerated()), id: \.offset) { column, mark in
                                cell(mark: mark, via: student.via[safeIndex: column] ?? "", scheme: scheme, width: width) {
                                    Task { await cabinet.cycle(row: row, column: column) }
                                }
                                .accessibilityLabel("\(student.fullName), \(AttText.shortDate(journal.columns[safeIndex: column]?.date ?? "")): \(MarkStatus(rawValue: mark)?.word ?? "пусто")")
                            }
                        }
                        .overlay(alignment: .bottom) { Rectangle().fill(Timora.Color.border).frame(height: 1) }
                    }
                }
            }
            // Чаще всего отмечают последнюю пару — таблица открывается на ней.
            .defaultScrollAnchor(.trailing)
            }
            .frame(height: Self.rowHeight * CGFloat(journal.students.count + 1))

            // Процент — закреплён справа.
            VStack(spacing: 0) {
                headerCell("%", width: Self.percentWidth, alignment: .center)
                ForEach(journal.students) { student in
                    Text(student.percent.map(String.init) ?? "—")
                        .font(Timora.Font.custom(12, .bold))
                        .foregroundStyle((student.percent ?? 100) < 70 ? Timora.Color.critical : Timora.Color.ink)
                        .frame(width: Self.percentWidth, height: Self.rowHeight)
                        .overlay(alignment: .bottom) { Rectangle().fill(Timora.Color.border).frame(height: 1) }
                }
            }
            .background(Timora.Color.surface)
        }
        .timoraCard(radius: Timora.Radius.medium)
    }

    private func headerCell(_ title: String, width: CGFloat, alignment: Alignment) -> some View {
        Text(title)
            .font(Timora.Font.custom(11.5, .bold))
            .foregroundStyle(Timora.Color.inkSecondary)
            .padding(.horizontal, 7.5)
            // Сначала ширина колонки, потом линия — иначе она короче колонки.
            .frame(width: width, height: Self.rowHeight, alignment: alignment)
            .overlay(alignment: .bottom) { Rectangle().fill(Timora.Color.border).frame(height: 1) }
    }

    private func cell(mark: String, via: String, scheme: JournalScheme, width: CGFloat, action: @escaping () -> Void) -> some View {
        Button(action: action) {
            Text(scheme.symbol(mark))
                .font(Timora.Font.custom(14.5, .bold))
                .foregroundStyle(color(mark))
                .frame(width: width, height: Self.rowHeight)
                .background(mark.isEmpty ? Color.clear : color(mark).opacity(0.08))
                .overlay(alignment: .topTrailing) {
                    if !via.isEmpty {
                        Circle().fill(Timora.Color.positive).frame(width: 4, height: 4).padding(4)
                    }
                }
                .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .contextMenu {
            if !via.isEmpty { Text(AttText.via(via)) }
        }
    }

    private func color(_ mark: String) -> Color {
        switch mark {
        case "present": return Timora.Color.positive
        case "absent": return Timora.Color.critical
        case "excused": return Timora.Color.warning
        default: return Timora.Color.inkSecondary
        }
    }
}

extension Array {
    /// Элемент по индексу или nil — для таблиц, которые меняются, пока их листают.
    subscript(safeIndex index: Int) -> Element? { indices.contains(index) ? self[index] : nil }
}

/// «Код для пары» на весь экран: показать в аудитории. Экран не гаснет, пока открыт.
/// Код остаётся крупным — его должно быть видно с последнего ряда; вокруг него — пара, аудитория, время до смены
/// кода и сколько человек уже отметилось.
struct CodeScreenView: View {
    @StateObject private var model: CodeScreenModel
    @Environment(\.dismiss) private var dismiss
    @Environment(AppStore.self) private var store
    @State private var copied = false

    init(entry: TodayClass) {
        _model = StateObject(wrappedValue: CodeScreenModel(entry: entry))
    }

    /// Аудитория пары — из сегодняшнего расписания (по времени и названию), если она там есть.
    private var room: String {
        let entry = model.entry
        return store.todayLessons.first {
            $0.start == entry.start && $0.name.localizedCaseInsensitiveCompare(entry.discipline) == .orderedSame
        }?.roomText ?? ""
    }

    var body: some View {
        VStack(spacing: 0) {
            HStack {
                Spacer()
                TimoraIconButton(systemImage: "xmark", accessibilityTitle: "Закрыть") { dismiss() }
            }
            lessonHeader
                .padding(.top, Timora.Spacing.s)
            Spacer(minLength: Timora.Spacing.l)
            if let screen = model.screen {
                codeBlock(screen)
                Spacer(minLength: Timora.Spacing.l)
                attendanceBlock(screen)
            } else if let error = model.error {
                Text(error)
                    .font(Timora.Font.body)
                    .foregroundStyle(Timora.Color.critical)
                    .multilineTextAlignment(.center)
                    .padding(.top, Timora.Spacing.l)
                Spacer()
            } else {
                ProgressView().padding(.top, Timora.Spacing.xl)
                Spacer()
            }
            Label("Код обновляется сам — ничего нажимать не нужно. Покажите экран в аудитории: одногруппники вводят код в Timora, в карточке пары на главной.",
                  systemImage: "arrow.triangle.2.circlepath")
                .font(Timora.Font.caption)
                .foregroundStyle(Timora.Color.inkSecondary)
                .multilineTextAlignment(.leading)
                .padding(.top, Timora.Spacing.l)
        }
        .padding(.vertical, Timora.Spacing.screen)
        .timoraScreenPadding()
        .timoraScreenBackground()
        .task { await model.run() }
        .onAppear { UIApplication.shared.isIdleTimerDisabled = true }
        .onDisappear { UIApplication.shared.isIdleTimerDisabled = false }
    }

    /// Название пары, время и аудитория: староста сразу видит, что за пара открыта.
    private var lessonHeader: some View {
        VStack(spacing: Timora.Spacing.s) {
            TimoraOverline(text: "Код для пары")
            Text(Tr.subject(model.entry.discipline))
                .font(Timora.Font.title)
                .foregroundStyle(Timora.Color.ink)
                .multilineTextAlignment(.center)
                .fixedSize(horizontal: false, vertical: true)
            HStack(spacing: Timora.Spacing.l) {
                Label("\(model.entry.start) — \(model.entry.end)", systemImage: "clock")
                if !room.isEmpty { Label("ауд. \(room)", systemImage: "mappin.and.ellipse") }
                if !model.entry.subgroup.isEmpty { Label(model.entry.subgroup, systemImage: "person.2") }
            }
            .font(Timora.Font.callout)
            .foregroundStyle(Timora.Color.inkSecondary)
        }
    }

    private func codeBlock(_ screen: CodeScreen) -> some View {
        VStack(spacing: Timora.Spacing.l) {
            Text(screen.code)
                .font(.system(size: 88, weight: .heavy, design: .rounded))
                .monospacedDigit()
                .tracking(14)
                .minimumScaleFactor(0.6)
                .lineLimit(1)
                .foregroundStyle(Timora.Color.ink)
                .contentTransition(.numericText())
                .animation(.easeInOut(duration: 0.25), value: screen.code)
                .accessibilityLabel("Код \(screen.code.map(String.init).joined(separator: " "))")

            // Сколько осталось до смены кода: полоска + число; в последние 5 секунд — тёплый цвет.
            VStack(spacing: Timora.Spacing.s) {
                GeometryReader { proxy in
                    ZStack(alignment: .leading) {
                        Capsule().fill(Timora.Color.surfaceMuted)
                        Capsule().fill(model.secondsLeft <= 5 ? Timora.Color.warning : Timora.Color.ink)
                            .frame(width: proxy.size.width * CGFloat(model.secondsLeft) / CGFloat(max(screen.period, 1)))
                            .animation(.linear(duration: 1), value: model.secondsLeft)
                    }
                }
                .frame(height: 8)
                Text("Сменится через \(model.secondsLeft) с")
                    .font(Timora.Font.callout)
                    .monospacedDigit()
                    .foregroundStyle(Timora.Color.inkSecondary)
            }

            Button {
                UIPasteboard.general.copyShortLived(screen.code)
                UINotificationFeedbackGenerator().notificationOccurred(.success)
                copied = true
                Task {
                    try? await Task.sleep(for: .seconds(1.6))
                    copied = false
                }
            } label: {
                Label(copied ? "Скопировано" : "Скопировать код", systemImage: copied ? "checkmark" : "doc.on.doc")
                    .font(Timora.Font.calloutStrong)
                    .foregroundStyle(Timora.Color.ink)
                    .padding(.horizontal, Timora.Spacing.xl)
                    .frame(height: 40)
                    .timoraCard(radius: 20, stroke: true)
            }
            .buttonStyle(.plain)
            .accessibilityHint("Копирует текущие четыре цифры")
        }
    }

    /// Сколько человек уже отметилось и до какого времени открыта отметка.
    private func attendanceBlock(_ screen: CodeScreen) -> some View {
        VStack(alignment: .leading, spacing: Timora.Spacing.m) {
            HStack(alignment: .firstTextBaseline) {
                Text("Отметились")
                    .font(Timora.Font.headline)
                    .foregroundStyle(Timora.Color.ink)
                Spacer()
                HStack(alignment: .firstTextBaseline, spacing: 3) {
                    Text("\(screen.present)")
                        .font(Timora.Font.custom(26, .bold))
                        .monospacedDigit()
                        .contentTransition(.numericText(value: Double(screen.present)))
                    Text("из \(screen.total)")
                        .font(Timora.Font.callout)
                        .foregroundStyle(Timora.Color.inkSecondary)
                }
                .foregroundStyle(Timora.Color.ink)
                .animation(.snappy, value: screen.present)
            }
            GeometryReader { proxy in
                ZStack(alignment: .leading) {
                    Capsule().fill(Timora.Color.surfaceMuted)
                    Capsule().fill(Timora.Color.positive)
                        .frame(width: proxy.size.width * CGFloat(screen.total > 0 ? min(1, Double(screen.present) / Double(screen.total)) : 0))
                        .animation(.snappy, value: screen.present)
                }
            }
            .frame(height: 8)
            Label(screen.open ? "Отметка открыта до \(AttText.time(screen.closes))" : "Сейчас отметка закрыта",
                  systemImage: screen.open ? "lock.open" : "lock")
                .font(Timora.Font.caption)
                .foregroundStyle(Timora.Color.inkSecondary)
        }
        .padding(Timora.Spacing.l)
        .frame(maxWidth: .infinity, alignment: .leading)
        .timoraCard(radius: Timora.Radius.large, shadow: true)
        .accessibilityElement(children: .combine)
    }
}
