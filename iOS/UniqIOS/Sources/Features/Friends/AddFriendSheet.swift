import SwiftUI

/// Добавить друга: по ID Timora (запрос, после подтверждения — ФИО, фото и расписание) или вручную (имя, вуз, группа).
struct AddFriendSheet: View {
    enum Mode: String, CaseIterable { case byID = "По ID", manual = "Вручную" }

    @Environment(AppStore.self) private var store
    @Environment(\.dismiss) private var dismiss
    @State private var mode: Mode = .byID
    @State private var number = ""
    @State private var result: String?
    @State private var sending = false
    @State private var name = ""
    @State private var institutionID = ""
    @State private var groupQuery = ""
    @State private var groups: [StudyGroup] = []
    @State private var loadingGroups = false
    @State private var chosenGroup = ""

    var body: some View {
        NavigationStack {
            ScrollView {
                VStack(alignment: .leading, spacing: Timora.Spacing.l) {
                    Picker("Как добавить", selection: $mode) {
                        ForEach(Mode.allCases, id: \.self) { Text($0.rawValue).tag($0) }
                    }
                    .pickerStyle(.segmented)

                    if mode == .byID { byID } else { manual }
                }
                .timoraScreenPadding()
                .padding(.vertical, Timora.Spacing.l)
            }
            .scrollDismissesKeyboard(.interactively)
            .timoraScreenBackground(Timora.Color.elevatedBackground)
            .navigationTitle("Добавить друга")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .topBarLeading) { Button("Закрыть") { dismiss() } }
            }
        }
        .onAppear { if institutionID.isEmpty { institutionID = store.currentInstitution.id } }
    }

    // MARK: По ID

    private var byID: some View {
        VStack(alignment: .leading, spacing: Timora.Spacing.l) {
            TimoraTextField(label: "ID друга", placeholder: "Например, 1177", text: $number, icon: "number",
                            keyboard: .numberPad)
            Text("ID есть в профиле Timora, под именем. Друг получит запрос в «Друзьях» (и в боте, если он подключён). После подтверждения подтянутся его ФИО, фото и расписание.")
                .font(Timora.Font.caption)
                .foregroundStyle(Timora.Color.inkSecondary)
                .fixedSize(horizontal: false, vertical: true)
            TimoraPrimaryButton(title: "Отправить запрос", isLoading: sending, isDisabled: Int(number.trimmed) == nil) {
                guard let value = Int(number.trimmed) else { return }
                sending = true
                Task {
                    result = await FriendsStore.shared.request(number: value)
                    sending = false
                    number = ""
                }
            }
            if let result {
                Text(result)
                    .font(Timora.Font.calloutStrong)
                    .foregroundStyle(Timora.Color.ink)
                    .padding(Timora.Spacing.l)
                    .frame(maxWidth: .infinity, alignment: .leading)
                    .timoraCard(radius: Timora.Radius.large)
            }
        }
    }

    // MARK: Вручную

    private var manual: some View {
        VStack(alignment: .leading, spacing: Timora.Spacing.l) {
            TimoraTextField(label: "Имя", placeholder: "Аня Петрова", text: $name, icon: "person", contentType: .name)
            VStack(alignment: .leading, spacing: 6.5) {
                Text("Учебное заведение")
                    .font(Timora.Font.captionStrong)
                    .foregroundStyle(Timora.Color.inkSecondary)
                Menu {
                    ForEach(store.availableInstitutions.filter(\.isEnabled)) { institution in
                        Button(institution.title) {
                            institutionID = institution.id
                            chosenGroup = ""
                            groups = []
                            Task { await loadGroups() }
                        }
                    }
                } label: {
                    HStack {
                        Text(AcademicInstitution.title(for: institutionID))
                            .font(Timora.Font.custom(14.5))
                            .foregroundStyle(Timora.Color.ink)
                        Spacer()
                        Image(systemName: "chevron.up.chevron.down")
                            .font(.system(size: 12, weight: .semibold))
                            .foregroundStyle(Timora.Color.inkTertiary)
                    }
                    .padding(.horizontal, Timora.Spacing.xl)
                    .frame(height: Timora.Size.field)
                    .timoraCard(radius: Timora.Radius.medium, shadow: true)
                }
            }
            if chosenGroup.isEmpty {
                TimoraSearchField(placeholder: "Группа, например ИП-514", text: $groupQuery)
                if loadingGroups {
                    ProgressView().frame(maxWidth: .infinity)
                }
                let found = filteredGroups
                if !found.isEmpty {
                    VStack(spacing: 0) {
                        ForEach(Array(found.enumerated()), id: \.element.name) { index, group in
                            if index > 0 { Divider().padding(.leading, Timora.Spacing.l) }
                            Button {
                                chosenGroup = group.name
                                groupQuery = ""
                            } label: {
                                HStack {
                                    Text(group.name).font(Timora.Font.calloutStrong).foregroundStyle(Timora.Color.ink)
                                    Spacer()
                                    Text(group.course.map { "\($0) курс" } ?? "")
                                        .font(Timora.Font.caption).foregroundStyle(Timora.Color.inkTertiary)
                                }
                                .padding(.horizontal, Timora.Spacing.l)
                                .frame(minHeight: 44)
                                .contentShape(Rectangle())
                            }
                            .buttonStyle(.plain)
                        }
                    }
                    .timoraCard(radius: Timora.Radius.large)
                }
            } else {
                HStack {
                    Label("Группа \(chosenGroup)", systemImage: "person.3.fill")
                        .font(Timora.Font.calloutStrong)
                        .foregroundStyle(Timora.Color.ink)
                    Spacer()
                    Button("Сменить") { chosenGroup = "" }
                        .font(Timora.Font.captionStrong)
                        .foregroundStyle(Timora.Color.inkSecondary)
                }
                .padding(Timora.Spacing.l)
                .timoraCard(radius: Timora.Radius.large)
            }
            TimoraPrimaryButton(title: "Добавить", isDisabled: name.trimmed.isEmpty || chosenGroup.isEmpty) {
                FriendsStore.shared.addManual(name: name, institutionID: institutionID, group: chosenGroup)
                dismiss()
            }
            Text("Такой друг хранится только на этом устройстве: видно его расписание, но не фото.")
                .font(Timora.Font.caption)
                .foregroundStyle(Timora.Color.inkTertiary)
        }
        .task(id: institutionID) { await loadGroups() }
    }

    private var filteredGroups: [StudyGroup] {
        let query = groupQuery.trimmed.uppercased().replacingOccurrences(of: " ", with: "")
        guard !query.isEmpty else { return Array(groups.prefix(12)) }
        return Array(groups.filter { $0.name.replacingOccurrences(of: " ", with: "").contains(query) }.prefix(30))
    }

    private func loadGroups() async {
        guard !institutionID.isEmpty, groups.isEmpty else { return }
        loadingGroups = true
        defer { loadingGroups = false }
        let wanted = institutionID
        let list = (try? await NativeAPI().groups(institutionID: wanted)) ?? []
        if wanted == institutionID { groups = list }
    }
}

private extension String {
    var trimmed: String { trimmingCharacters(in: .whitespacesAndNewlines) }
}
