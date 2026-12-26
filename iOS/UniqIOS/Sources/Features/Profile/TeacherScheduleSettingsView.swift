import SwiftUI

/// Настройки → Расписание → «Расписание преподавателя» (TeacherSchedule.swift).
///
/// Включил → ввёл ФИО → выбрал себя из преподавателей вуза: главная, «Расписание», виджет и напоминания показывают
/// его пары. «Я ещё учусь» → номер группы: её пары добавляются к его расписанию и обводятся красным.
/// Изменения применяются сразу; учебная группа в «Учёбе» (оценки, сессия, посещаемость) не меняется.
struct TeacherScheduleSettingsView: View {
    @Environment(AppStore.self) private var store
    @State private var draft = TeacherScheduleSettings()
    @State private var nameQuery = ""
    @State private var groupQuery = ""
    @State private var pickingGroup = false
    @FocusState private var nameFocused: Bool

    var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: Timora.Spacing.xl) {
                SettingsGroup(title: "Режим", footer: modeFooter) {
                    SettingsToggleRow(title: "Расписание преподавателя",
                                      subtitle: "Ваши пары на главной, в «Расписании» и виджете",
                                      systemImage: "person.crop.rectangle.stack",
                                      isOn: Binding(get: { draft.enabled }, set: { on in
                                          draft.enabled = on
                                          if on, draft.name.isEmpty { nameFocused = true }
                                          apply()
                                      }))
                }

                if draft.enabled {
                    teacherSection
                    studentSection
                    legend
                }
            }
            .timoraScreenPadding()
            .padding(.vertical, Timora.Spacing.l)
        }
        .scrollDismissesKeyboard(.interactively)
        .timoraScreenBackground()
        .navigationTitle("Расписание преподавателя")
        .navigationBarTitleDisplayMode(.inline)
        .onAppear { draft = store.teacherSchedule }
        .task { await store.timoraLoadTeachers() }
    }

    private var modeFooter: String {
        guard draft.enabled else {
            return "Для преподавателей: расписание строится по вашему ФИО. Оценки, сессия и посещаемость остаются по учебной группе."
        }
        return draft.name.isEmpty
            ? "Найдите себя в списке ниже — без этого режим не включится."
            : "Включено: \(draft.name)\(draft.studentGroup.isEmpty ? "" : " + группа \(draft.studentGroup)")."
    }

    // MARK: ФИО преподавателя

    private var teacherSection: some View {
        VStack(alignment: .leading, spacing: Timora.Spacing.s) {
            Text("Преподаватель")
                .font(Timora.Font.headline)
                .foregroundStyle(Timora.Color.inkSecondary)
                .padding(.leading, Timora.Spacing.xs)
            if !draft.name.isEmpty, nameQuery.isEmpty {
                selectedRow(title: draft.name, subtitle: "Так ваше ФИО записано в расписании вуза", systemImage: "person.fill.checkmark") {
                    nameQuery = ""
                    nameFocused = true
                }
            }
            TimoraTextField(label: draft.name.isEmpty ? "Ваше ФИО" : "Сменить преподавателя",
                            placeholder: "Иванов Иван Иванович", text: $nameQuery, icon: "magnifyingglass",
                            contentType: .name, submitLabel: .search)
                .focused($nameFocused)
            let found = TeacherName.search(nameQuery, in: store.teachers)
            if !nameQuery.trimmingCharacters(in: .whitespaces).isEmpty {
                if found.isEmpty {
                    Text(store.teachers.isEmpty && !store.teachersLoadingMessage.isEmpty
                         ? store.teachersLoadingMessage
                         : "Не нашли такого преподавателя. Введите фамилию — в расписании ФИО часто сокращено: «Иванов И. И.».")
                        .font(Timora.Font.caption)
                        .foregroundStyle(Timora.Color.inkSecondary)
                        .padding(.horizontal, Timora.Spacing.xs)
                } else {
                    VStack(spacing: 0) {
                        ForEach(Array(found.enumerated()), id: \.element.id) { index, teacher in
                            if index > 0 { SettingsDivider() }
                            Button {
                                draft.name = teacher.name
                                nameQuery = ""
                                nameFocused = false
                                apply()
                            } label: {
                                SettingsRow(title: teacher.name, subtitle: teacher.subjects.prefix(2).joined(separator: ", "),
                                            systemImage: "person", value: teacher.name == draft.name ? "Вы" : nil)
                            }
                            .buttonStyle(.plain)
                        }
                    }
                    .timoraCard(radius: Timora.Radius.large)
                }
            }
        }
    }

    // MARK: Своя группа

    private var studentSection: some View {
        VStack(alignment: .leading, spacing: Timora.Spacing.s) {
            Text("Я ещё учусь")
                .font(Timora.Font.headline)
                .foregroundStyle(Timora.Color.inkSecondary)
                .padding(.leading, Timora.Spacing.xs)
            if !draft.studentGroup.isEmpty {
                selectedRow(title: "Группа \(draft.studentGroup)", subtitle: "Её пары — в вашем расписании, обведены красным",
                            systemImage: "person.3.fill", actionTitle: "Убрать") {
                    draft.studentGroup = ""
                    apply()
                }
            } else if !pickingGroup {
                Button {
                    pickingGroup = true
                    Task { await store.fetchGroups() }
                } label: {
                    SettingsRow(title: "Добавить расписание группы",
                                subtitle: "Если вы параллельно учитесь — пары объединятся только для вас",
                                systemImage: "plus.circle", chevron: true)
                }
                .buttonStyle(.plain)
                .timoraCard(radius: Timora.Radius.large)
            }
            if pickingGroup, draft.studentGroup.isEmpty {
                TimoraSearchField(placeholder: "Номер группы, например ИП-514", text: $groupQuery)
                let groups = groupQuery.trimmingCharacters(in: .whitespaces).isEmpty
                    ? suggestedGroups : Array(store.filteredStudyGroups(query: groupQuery).prefix(20))
                if !groups.isEmpty {
                    VStack(spacing: 0) {
                        ForEach(Array(groups.enumerated()), id: \.element.name) { index, group in
                            if index > 0 { SettingsDivider() }
                            Button {
                                draft.studentGroup = group.name
                                groupQuery = ""
                                pickingGroup = false
                                apply()
                            } label: {
                                SettingsRow(title: group.name, subtitle: group.subtitle, systemImage: "person.3")
                            }
                            .buttonStyle(.plain)
                        }
                    }
                    .timoraCard(radius: Timora.Radius.large)
                }
            }
        }
    }

    /// Пока ничего не введено — своя учебная группа и избранные.
    private var suggestedGroups: [StudyGroup] {
        var result: [StudyGroup] = []
        if let own = store.selectedStudyGroup { result.append(own) }
        for group in store.favoriteStudyGroups where !result.contains(where: { $0.name == group.name }) { result.append(group) }
        return Array(result.prefix(6))
    }

    // MARK: Как это выглядит

    private var legend: some View {
        SettingsGroup(title: "Как это выглядит",
                      footer: "Пары вашей группы, которые ведёте вы сами, отмечены как ваши и не повторяются. Если пара как студент совпала по времени с вашей парой, в карточке будет предупреждение.") {
            VStack(alignment: .leading, spacing: Timora.Spacing.m) {
                legendRow(title: "Вы ведёте", subtitle: "Группы: ИП-514, ИП-515", studying: false)
                legendRow(title: "Вы студент", subtitle: "Пара вашей группы", studying: true)
            }
            .padding(Timora.Spacing.l)
        }
    }

    private func legendRow(title: String, subtitle: String, studying: Bool) -> some View {
        HStack(spacing: Timora.Spacing.m) {
            VStack(alignment: .leading, spacing: 2) {
                Text(title).font(Timora.Font.calloutStrong).foregroundStyle(Timora.Color.ink)
                Text(subtitle).font(Timora.Font.caption).foregroundStyle(Timora.Color.inkSecondary)
            }
            Spacer(minLength: 0)
        }
        .padding(Timora.Spacing.m)
        .timoraCard(radius: Timora.Radius.medium)
        .lessonOriginFrame(studying ? .studying : .teaching, radius: Timora.Radius.medium)
    }

    private func selectedRow(title: String, subtitle: String, systemImage: String, actionTitle: String = "Сменить",
                             action: @escaping () -> Void) -> some View {
        HStack(spacing: Timora.Spacing.m) {
            SettingsRow(title: title, subtitle: subtitle, systemImage: systemImage)
            Button(actionTitle, action: action)
                .font(Timora.Font.captionStrong)
                .foregroundStyle(Timora.Color.inkSecondary)
                .padding(.trailing, Timora.Spacing.l)
        }
        .timoraCard(radius: Timora.Radius.large)
    }

    private func apply() {
        let settings = draft
        Task { await store.applyTeacherSchedule(settings) }
    }
}


/// Пометка на главной и в «Расписании»: включено расписание преподавателя (и чьё).
struct TeacherScheduleBadge: View {
    let settings: TeacherScheduleSettings

    var body: some View {
        Label(settings.studentGroup.isEmpty ? "Расписание преподавателя · \(settings.name)"
                                            : "\(settings.name) + группа \(settings.studentGroup)",
              systemImage: "person.crop.rectangle.stack")
            .font(Timora.Font.captionStrong)
            .foregroundStyle(Timora.Color.inkSecondary)
            .lineLimit(1)
            .padding(.horizontal, 11)
            .padding(.vertical, 5)
            .background(Capsule().fill(Timora.Color.surfaceMuted))
            .accessibilityLabel("Включено расписание преподавателя: \(settings.name)")
    }
}
