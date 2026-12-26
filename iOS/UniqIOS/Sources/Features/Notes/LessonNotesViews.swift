import SwiftUI

/// Цвета заметок: мягкий жёлтый, в тёмной теме — приглушённый.
enum NoteColors {
    static let background = Color(UIColor { $0.userInterfaceStyle == .dark
        ? UIColor(red: 217 / 255, green: 164 / 255, blue: 65 / 255, alpha: 0.14) : UIColor(hex: 0xFFF6D8) })
    static let border = Color(UIColor { $0.userInterfaceStyle == .dark
        ? UIColor(red: 217 / 255, green: 164 / 255, blue: 65 / 255, alpha: 0.3) : UIColor(hex: 0xF0DFA6) })
    static let ink = Color(UIColor { $0.userInterfaceStyle == .dark ? UIColor(hex: 0xF0D08C) : UIColor(hex: 0x5B4712) })
}

/// Что открыть в листе заметки: новая к паре или правка существующей.
struct NoteEditorContext: Identifiable {
    let day: String
    let lesson: Lesson
    let note: LessonNote?
    var id: String { "\(day)|\(lesson.id)|\(note?.key ?? "new")" }
}

/// Заметки под сведениями о паре и кнопка «Заметка».
struct LessonNotesAccessory: View {
    let lesson: Lesson
    let notes: [LessonNote]
    var showsAddButton = true
    let open: (LessonNote?) -> Void

    @EnvironmentObject private var store: NotesStore

    var body: some View {
        VStack(alignment: .leading, spacing: 5) {
            ForEach(notes, id: \.key) { note in
                NoteBlock(note: note, movedFrom: note.start == lesson.start ? nil : note.start,
                          isEditable: !note.shared || store.canShare) { open(note) }
            }
            if showsAddButton && store.canWrite {
                Button {
                    UIImpactFeedbackGenerator(style: .light).impactOccurred()
                    open(nil)
                } label: {
                    // Как в Android: серая плашка на всю ширину карточки — заметна, но не спорит с самой парой.
                    HStack(spacing: Timora.Spacing.m) {
                        Image(systemName: "note.text")
                            .font(.system(size: 14, weight: .regular))
                        Text(notes.contains { !$0.shared } ? "Ещё заметка к паре" : "Добавить заметку к паре")
                            .font(Timora.Font.custom(14))
                        Spacer(minLength: 0)
                    }
                    .foregroundStyle(Timora.Color.inkTertiary)
                    .padding(.horizontal, Timora.Spacing.l)
                    .frame(maxWidth: .infinity, minHeight: 40, alignment: .leading)
                    .background(Timora.Color.surfaceMuted)
                    .clipShape(RoundedRectangle(cornerRadius: 14, style: .continuous))
                    .contentShape(RoundedRectangle(cornerRadius: 14, style: .continuous))
                }
                .buttonStyle(.plain)
                .accessibilityLabel(notes.isEmpty ? "Добавить заметку к паре" : "Добавить ещё заметку")
            }
        }
        .padding(.top, 2)
    }
}

struct NoteBlock: View {
    let note: LessonNote
    var movedFrom: String?
    var prefix = ""
    /// Заметку старосты правит только староста; остальным — просто текст.
    var isEditable = true
    let action: () -> Void

    var body: some View {
        Button(action: action) { content }
            .buttonStyle(.plain)
            .disabled(!isEditable)
            .accessibilityLabel(note.shared ? "\(note.author.isEmpty ? "Староста" : note.author): \(note.text)" : "Заметка: \(note.text)")
            .accessibilityHint(isEditable ? "Изменить или удалить" : "")
    }

    private var content: some View {
        VStack(alignment: .leading, spacing: 3.5) {
            if note.shared {
                Text("\(Image(systemName: "pin.fill")) \(note.author.isEmpty ? "Староста" : note.author)")
                    .font(Timora.Font.captionStrong)
                    .foregroundStyle(Timora.Color.positive)
                Text("\(prefix)\(note.text)")
                    .font(Timora.Font.custom(13, .medium))
                    .foregroundStyle(Timora.Color.ink)
                    .multilineTextAlignment(.leading)
                    .fixedSize(horizontal: false, vertical: true)
            } else {
                Text("\(Image(systemName: "note.text")) \(prefix)\(note.text)")
                    .font(Timora.Font.custom(13, .medium))
                    .foregroundStyle(NoteColors.ink)
                    .multilineTextAlignment(.leading)
                    .fixedSize(horizontal: false, vertical: true)
            }
            if let movedFrom {
                Text("Писали к паре в \(movedFrom), её перенесли")
                    .font(Timora.Font.caption)
                    .foregroundStyle((note.shared ? Timora.Color.inkSecondary : NoteColors.ink).opacity(0.75))
            }
        }
        .padding(.horizontal, Timora.Spacing.m)
        .padding(.vertical, 8)
        .frame(maxWidth: .infinity, alignment: .leading)
        .background(note.shared ? Timora.Color.surface : NoteColors.background)
        .clipShape(RoundedRectangle(cornerRadius: Timora.Radius.small, style: .continuous))
        .overlay {
            RoundedRectangle(cornerRadius: Timora.Radius.small, style: .continuous)
                .strokeBorder(note.shared ? Timora.Color.border : NoteColors.border, lineWidth: 1)
        }
        .overlay(alignment: .leading) {
            if note.shared {
                UnevenRoundedRectangle(topLeadingRadius: Timora.Radius.small, bottomLeadingRadius: Timora.Radius.small,
                                       style: .continuous)
                    .fill(Timora.Color.positive)
                    .frame(width: 3)
            }
        }
    }
}

/// Заметки к парам, которых в этот день уже нет (пару отменили).
struct OrphanNotesCard: View {
    let notes: [LessonNote]
    let open: (LessonNote) -> Void

    @EnvironmentObject private var store: NotesStore

    var body: some View {
        VStack(alignment: .leading, spacing: Timora.Spacing.s) {
            TimoraOverline(text: "Заметки к парам, которых в этот день уже нет")
            ForEach(notes, id: \.key) { note in
                NoteBlock(note: note, prefix: "\(note.start) · \(note.name): ", isEditable: !note.shared || store.canShare) { open(note) }
            }
        }
        .padding(Timora.Spacing.l)
        .frame(maxWidth: .infinity, alignment: .leading)
        .timoraCard(radius: Timora.Radius.medium)
    }
}

/// Лист заметки: текст до 500 знаков и к какой паре показать.
struct NoteEditorSheet: View {
    let context: NoteEditorContext

    @EnvironmentObject private var notes: NotesStore
    @Environment(AppStore.self) private var store
    @Environment(\.dismiss) private var dismiss

    @State private var text = ""
    @State private var targets: [NotesStore.Target?] = []
    @State private var searching = true
    @State private var choice = 0
    @State private var confirmsDelete = false
    @State private var shared = false
    @FocusState private var focused: Bool

    /// Переключатель «Для всей группы» — только старосте с включёнными «Заметками старосты».
    private var canShare: Bool { notes.isGroupEnabled && notes.canShare }
    /// Заметку нельзя перевести из личной в групповую и обратно — это разные списки.
    private var shareLocked: Bool { context.note != nil || !notes.isEnabled }

    private static let titles = ["Эта пара", "Следующая", "Через одну"]

    var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: Timora.Spacing.m) {
                VStack(spacing: 3.5) {
                    Text(context.note?.shared == true ? "Заметка для группы" : context.note == nil ? "Новая заметка" : "Заметка")
                        .font(Timora.Font.section)
                        .foregroundStyle(Timora.Color.ink)
                    Text([context.lesson.name, context.lesson.type].filter { !$0.isEmpty }.joined(separator: " · "))
                        .font(Timora.Font.caption)
                        .foregroundStyle(Timora.Color.inkSecondary)
                        .multilineTextAlignment(.center)
                }
                .frame(maxWidth: .infinity)
                .padding(.top, Timora.Spacing.l)

                ZStack(alignment: .topLeading) {
                    TextEditor(text: $text)
                        .font(Timora.Font.body)
                        .scrollContentBackground(.hidden)
                        .focused($focused)
                        .frame(minHeight: 98)
                        .onChange(of: text) { _, value in
                            if value.count > NotesStore.maxLength { text = String(value.prefix(NotesStore.maxLength)) }
                        }
                    if text.isEmpty {
                        Text("Например: принести отчёт по лабе №3")
                            .font(Timora.Font.body)
                            .foregroundStyle(Timora.Color.inkTertiary)
                            .padding(.top, 7.5)
                            .padding(.leading, 4)
                            .allowsHitTesting(false)
                    }
                }
                .padding(Timora.Spacing.s)
                .timoraCard(radius: Timora.Radius.medium)

                Text("\(text.count) / \(NotesStore.maxLength)")
                    .font(Timora.Font.caption)
                    .foregroundStyle(Timora.Color.inkTertiary)
                    .frame(maxWidth: .infinity, alignment: .trailing)

                TimoraOverline(text: "Показать у пары")
                HStack(spacing: 5) {
                    ForEach(0..<3, id: \.self) { index in targetButton(index) }
                }

                if canShare {
                    Toggle(isOn: $shared) {
                        VStack(alignment: .leading, spacing: 2) {
                            Text("Для всей группы").font(Timora.Font.headline).foregroundStyle(Timora.Color.ink)
                            Text("Увидят одногруппники с включёнными «Заметками старосты»")
                                .font(Timora.Font.caption).foregroundStyle(Timora.Color.inkSecondary)
                        }
                    }
                    .tint(Timora.Color.toggleOn)
                    .disabled(shareLocked)
                    .padding(.horizontal, Timora.Spacing.l)
                    .padding(.vertical, Timora.Spacing.m)
                    .timoraCard(radius: Timora.Radius.medium)
                }

                Text(shared ? "👥 Заметку увидят подтверждённые студенты группы, у которых включены «Заметки старосты»."
                     : "🔒 Заметки видите только вы — ни староста, ни одногруппники их не видят.")
                    .font(Timora.Font.caption)
                    .foregroundStyle(Timora.Color.inkTertiary)
                    .multilineTextAlignment(.center)
                    .frame(maxWidth: .infinity)
                    .padding(.vertical, Timora.Spacing.s)

                TimoraPrimaryButton(title: "Сохранить", isLoading: notes.isSaving,
                                    isDisabled: text.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty) { save() }
                HStack(spacing: Timora.Spacing.m) {
                    if context.note != nil {
                        TimoraSecondaryButton(title: confirmsDelete ? "Точно удалить?" : "Удалить",
                                              tint: confirmsDelete ? Timora.Color.critical : Timora.Color.ink) { delete() }
                    }
                    TimoraSecondaryButton(title: "Отмена") { dismiss() }
                }
            }
            .timoraScreenPadding()
            .padding(.bottom, Timora.Spacing.l)
        }
        .scrollDismissesKeyboard(.interactively)
        .timoraScreenBackground()
        .task { await prepare() }
    }

    private func targetButton(_ index: Int) -> some View {
        let target = targets.indices.contains(index) ? targets[index] : nil
        let hint = target?.label ?? (index > 0 && searching ? "ищем…" : "нет в расписании")
        let selected = choice == index
        return Button {
            UISelectionFeedbackGenerator().selectionChanged()
            choice = index
        } label: {
            VStack(spacing: 2.5) {
                Text(Self.titles[index])
                    .font(Timora.Font.custom(12, .semibold))
                    .foregroundStyle(Timora.Color.ink)
                Text(hint)
                    .font(Timora.Font.custom(11.5, .medium))
                    .foregroundStyle(Timora.Color.inkSecondary)
                    .multilineTextAlignment(.center)
                    .lineLimit(2)
                    .minimumScaleFactor(0.85)
            }
            .frame(maxWidth: .infinity, minHeight: 52)
            .padding(.horizontal, 3.5)
            .background(selected ? Timora.Color.surface : Timora.Color.surfaceMuted)
            .clipShape(RoundedRectangle(cornerRadius: 12.5, style: .continuous))
            .overlay {
                RoundedRectangle(cornerRadius: 12.5, style: .continuous)
                    .strokeBorder(selected ? Timora.Color.ink : Color.clear, lineWidth: 1.5)
            }
        }
        .buttonStyle(.plain)
        .disabled(target == nil)
        .opacity(target == nil ? 0.45 : 1)
        .accessibilityAddTraits(selected ? .isSelected : [])
    }

    private func prepare() async {
        text = context.note?.text ?? ""
        shared = context.note?.shared ?? (!notes.isEnabled && canShare)
        let this = NotesStore.Target(date: context.day, start: context.lesson.start, name: context.lesson.name,
                                     type: context.lesson.type)
        targets = [this, nil, nil]
        if context.note == nil { focused = true }
        let found = await notes.nextTargets(after: context.lesson, on: context.day,
                                            institution: store.currentInstitution.id, group: store.group)
        targets = [this, found.first, found.count > 1 ? found[1] : nil]
        searching = false
    }

    private func save() {
        guard let chosen = targets.indices.contains(choice) ? targets[choice] : nil else { return }
        let value = text.trimmingCharacters(in: .whitespacesAndNewlines)
        Task {
            if let error = await notes.save(text: value, to: chosen, editing: context.note, shared: shared,
                                            institution: store.currentInstitution.id, group: store.group) {
                store.toast = error
            } else {
                UINotificationFeedbackGenerator().notificationOccurred(.success)
                store.toast = (shared ? "Заметка для группы сохранена" : "Заметка сохранена")
                    + (choice > 0 ? " · \(chosen.label)" : "")
                dismiss()
            }
        }
    }

    private func delete() {
        guard let note = context.note else { return }
        guard confirmsDelete else {
            UIImpactFeedbackGenerator(style: .light).impactOccurred()
            confirmsDelete = true
            return
        }
        Task {
            if let error = await notes.delete(note, institution: store.currentInstitution.id, group: store.group) {
                store.toast = error
            } else {
                store.toast = "Заметка удалена"
                dismiss()
            }
        }
    }
}
