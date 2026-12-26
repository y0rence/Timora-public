import SwiftUI

/// Откуда открыли редактор пар старосты: из кабинета (список) или из карточки пары в расписании (сразу её форма).
struct GroupLessonsContext: Identifiable {
    let id = UUID()
    /// Пара, которую открыть сразу; 0 — показать список.
    var focusID = 0
    /// День, который смотрит человек: «Убрать только этот день» относится к нему.
    var focusDay = Date()
}

/// Редактор «пар старосты». Расписание вуза обновляется позже, чем меняются пары: староста или заместитель
/// добавляет пару сам, и она появляется у всей группы — в приложении, мини-аппе и боте — с подписью «добавил староста».
struct GroupLessonsSheet: View {
    let context: GroupLessonsContext

    @Environment(AppStore.self) private var store
    @Environment(\.dismiss) private var dismiss
    @StateObject private var cabinet = CabinetStore()
    @State private var draft: GroupLessonDraft?
    @State private var opened = false
    @State private var saving = false
    @State private var message: String?
    @State private var asksRemove = false

    private var institution: String { store.currentInstitution.id }
    private var group: String { store.group }

    var body: some View {
        NavigationStack {
            ScrollView {
                VStack(alignment: .leading, spacing: Timora.Spacing.l) {
                    Text(draft == nil
                         ? "Расписание вуза обновляется позже — добавьте пару сами, её увидит вся группа."
                         : "Пару увидит вся группа — в приложении, мини-аппе и боте, с подписью «добавил староста».")
                        .font(Timora.Font.caption)
                        .foregroundStyle(Timora.Color.inkSecondary)
                        .fixedSize(horizontal: false, vertical: true)
                    if let message {
                        Text(message)
                            .font(Timora.Font.caption)
                            .foregroundStyle(Timora.Color.critical)
                            .fixedSize(horizontal: false, vertical: true)
                    }
                    if draft != nil {
                        form
                    } else {
                        list
                    }
                }
                .timoraScreenPadding()
                .padding(.vertical, Timora.Spacing.l)
            }
            .scrollDismissesKeyboard(.interactively)
            .timoraScreenBackground()
            .navigationTitle(title)
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) {
                    Button(draft == nil ? "Закрыть" : "Назад") {
                        if draft == nil || context.focusID > 0 { dismiss() } else { draft = nil; message = nil }
                    }
                }
            }
        }
        .task {
            await cabinet.loadGroupLessons(institution: institution, group: group)
            openFocused()
        }
        .onChange(of: cabinet.toast) { _, text in
            guard let text, !text.isEmpty else { return }
            store.toast = text
            cabinet.toast = nil
        }
        .confirmationDialog(removeQuestion, isPresented: $asksRemove, titleVisibility: .visible) {
            Button("Только этот день") { remove(day: removalDay) }
            Button("Убрать совсем", role: .destructive) { remove(day: "") }
            Button("Отмена", role: .cancel) {}
        }
    }

    private var title: String {
        guard let draft else { return "Пары группы" }
        return draft.id == 0 ? "Новая пара" : "Изменить пару"
    }

    // MARK: Список

    @ViewBuilder
    private var list: some View {
        if let items = cabinet.groupLessons {
            if items.isEmpty {
                Text("Пока ничего не добавлено.")
                    .font(Timora.Font.callout)
                    .foregroundStyle(Timora.Color.inkSecondary)
            } else {
                ForEach(items) { entry in
                    Button { message = nil; draft = GroupLessonDraft(entry: entry) } label: {
                        HStack(spacing: Timora.Spacing.m) {
                            VStack(alignment: .leading, spacing: 2.5) {
                                Text(Tr.subject(entry.name))
                                    .font(Timora.Font.calloutStrong)
                                    .foregroundStyle(Timora.Color.ink)
                                Text(entry.timeText)
                                    .font(Timora.Font.caption)
                                    .foregroundStyle(Timora.Color.inkSecondary)
                                Text(entry.whenText)
                                    .font(Timora.Font.caption)
                                    .foregroundStyle(Timora.Color.inkTertiary)
                            }
                            Spacer(minLength: 0)
                            Image(systemName: "chevron.right")
                                .font(.system(size: 12, weight: .semibold))
                                .foregroundStyle(Timora.Color.inkTertiary)
                        }
                        .padding(Timora.Spacing.l)
                        .frame(maxWidth: .infinity, alignment: .leading)
                        .timoraCard(radius: Timora.Radius.medium)
                    }
                    .buttonStyle(.plain)
                }
            }
            TimoraPrimaryButton(title: "Добавить пару", icon: "plus") {
                message = nil
                draft = GroupLessonDraft(date: context.focusID > 0 ? context.focusDay : store.selectedDate)
            }
        } else if let error = cabinet.groupLessonsError {
            TimoraErrorState(message: error) {
                Task { await cabinet.loadGroupLessons(institution: institution, group: group) }
            }
        } else {
            TimoraSkeletonList(count: 2)
        }
    }

    // MARK: Форма

    @ViewBuilder
    private var form: some View {
        if let current = draft {
            let binding = Binding<GroupLessonDraft>(get: { draft ?? current }, set: { draft = $0 })
            VStack(alignment: .leading, spacing: Timora.Spacing.l) {
                TimoraTextField(label: "Название", placeholder: "Например: Базы данных",
                                text: limited(binding.name, 120))
                TimoraTextField(label: "Тип", placeholder: "Лекция, практика…", text: limited(binding.type, 40))
                chips(["Лекция", "Практика", "Лабораторная работа"], selected: binding.wrappedValue.type) { binding.wrappedValue.type = $0 }
                TimoraTextField(label: "Преподаватель", placeholder: "Иванов И. И.", text: limited(binding.teacher, 120))
                TimoraTextField(label: "Аудитория", placeholder: "а.422", text: limited(binding.room, 40))

                HStack(spacing: Timora.Spacing.m) {
                    pickerRow("Начало", selection: binding.startTime, components: .hourAndMinute)
                    pickerRow("Конец", selection: binding.endTime, components: .hourAndMinute)
                }
                pickerRow("Дата", selection: binding.date, components: .date)

                Text("Как часто")
                    .font(Timora.Font.captionStrong)
                    .foregroundStyle(Timora.Color.inkSecondary)
                ScrollView(.horizontal, showsIndicators: false) {
                    HStack(spacing: Timora.Spacing.s) {
                        ForEach(GroupLessonRepeat.allCases) { option in
                            TimoraChip(title: option.title, isSelected: binding.wrappedValue.repeating == option) {
                                binding.wrappedValue.repeating = option
                            }
                        }
                    }
                }
                if binding.wrappedValue.repeating != .once {
                    let weekday = GroupLessonDates.weekday.string(from: binding.wrappedValue.date)
                    Text(binding.wrappedValue.repeating == .weekly ? "Каждую неделю, \(weekday)" : "Раз в две недели, \(weekday)")
                        .font(Timora.Font.caption)
                        .foregroundStyle(Timora.Color.inkSecondary)
                    Toggle("Повторять до даты", isOn: binding.hasUntil)
                        .font(Timora.Font.body)
                        .tint(Timora.Color.ink)
                    if binding.wrappedValue.hasUntil {
                        pickerRow("До", selection: binding.until, components: .date)
                    }
                    Text("Без даты пара повторяется, пока вы её не уберёте.")
                        .font(Timora.Font.caption)
                        .foregroundStyle(Timora.Color.inkTertiary)
                }

                TimoraPrimaryButton(title: "Сохранить", isLoading: saving, isDisabled: !current.isValid) { save(current) }
                if current.id > 0 {
                    TimoraSecondaryButton(title: "Убрать пару", tint: Timora.Color.critical) {
                        if current.repeating == .once { remove(day: "") } else { asksRemove = true }
                    }
                }
            }
        }
    }

    private func limited(_ binding: Binding<String>, _ limit: Int) -> Binding<String> {
        Binding(get: { binding.wrappedValue }, set: { binding.wrappedValue = String($0.prefix(limit)) })
    }

    private func chips(_ values: [String], selected: String, pick: @escaping (String) -> Void) -> some View {
        ScrollView(.horizontal, showsIndicators: false) {
            HStack(spacing: Timora.Spacing.s) {
                ForEach(values, id: \.self) { value in
                    TimoraChip(title: value, isSelected: selected == value) { pick(value) }
                }
            }
        }
    }

    private func pickerRow(_ title: String, selection: Binding<Date>, components: DatePickerComponents) -> some View {
        HStack(spacing: Timora.Spacing.s) {
            Text(title)
                .font(Timora.Font.body)
                .foregroundStyle(Timora.Color.ink)
            Spacer(minLength: 0)
            DatePicker(title, selection: selection, displayedComponents: components)
                .labelsHidden()
                .environment(\.locale, Tr.locale)
        }
        .padding(.horizontal, Timora.Spacing.l)
        .frame(height: Timora.Size.field)
        .timoraCard(radius: Timora.Radius.medium, shadow: true)
    }

    // MARK: Действия

    /// Открыли из карточки пары — сразу её форма, как только список загрузился.
    private func openFocused() {
        guard !opened, context.focusID > 0, let items = cabinet.groupLessons else { return }
        opened = true
        if let entry = items.first(where: { $0.id == context.focusID }) { draft = GroupLessonDraft(entry: entry) }
    }

    private func save(_ value: GroupLessonDraft) {
        saving = true
        message = nil
        Task {
            let error = await cabinet.saveGroupLesson(value, institution: institution, group: group)
            saving = false
            if let error { message = error } else if context.focusID > 0 { dismiss() } else { draft = nil }
        }
    }

    private func remove(day: String) {
        guard let value = draft, value.id > 0 else { return }
        saving = true
        message = nil
        Task {
            let error = await cabinet.deleteGroupLesson(id: value.id, day: day, institution: institution, group: group)
            saving = false
            if let error { message = error } else if context.focusID > 0 { dismiss() } else { draft = nil }
        }
    }

    /// День, к которому относится «Только этот день»: открытый в расписании или ближайший у правила.
    private var removalDay: String {
        if context.focusID > 0 { return GroupLessonDates.iso.string(from: context.focusDay) }
        if let draft, let entry = cabinet.groupLessons?.first(where: { $0.id == draft.id }), !entry.next.isEmpty {
            return entry.next
        }
        return GroupLessonDates.iso.string(from: context.focusDay)
    }

    private var removeQuestion: String {
        let name = draft?.name ?? "Пару"
        let day = GroupLessonDates.day(removalDay).map { GroupLessonDates.dayMonth.string(from: $0) } ?? "этот день"
        return "Убрать «\(name)» только \(day) или совсем?"
    }
}
