import SwiftUI

/// Таблицы группы: староста или заместитель добавляет Google Таблицу один раз, и она появляется в «Моих таблицах»
/// у всей группы с пометкой «от старосты». Пока студент не введёт своё ФИО для этой таблицы, у него горит жёлтый «!».
struct GroupSheetsSheet: View {
    @Environment(AppStore.self) private var appStore
    @EnvironmentObject private var session: TimoraSession
    @Environment(\.dismiss) private var dismiss
    @State private var store = StudySheetsStore.shared
    @State private var items: [StudySheetsStore.GroupSheet] = []
    @State private var url = ""
    @State private var title = ""
    @State private var saving = false
    @State private var error = ""
    @State private var loaded = false

    var body: some View {
        NavigationStack {
            Form {
                Section {
                    TextField("https://docs.google.com/spreadsheets/d/…", text: $url)
                        .keyboardType(.URL).textInputAutocapitalization(.never).autocorrectionDisabled()
                    TextField("Название: например, Физика, рейтинг", text: $title)
                } header: { Text("Новая таблица для группы") } footer: {
                    Text("Доступ к таблице — «Всем, у кого есть ссылка» (просмотр) или «Опубликовать в интернете». Она появится в «Моих таблицах» у каждого студента группы; своё ФИО каждый вводит сам.")
                }
                if !error.isEmpty {
                    Section { Text(error).foregroundStyle(Timora.Color.critical) }
                }
                Section {
                    Button(saving ? "Добавляем…" : "Добавить группе") { add() }
                        .disabled(saving || url.trimmingCharacters(in: .whitespaces).isEmpty)
                }
                if !items.isEmpty {
                    Section("Уже добавлено") {
                        ForEach(items) { item in
                            HStack {
                                Image(systemName: "tablecells").foregroundStyle(Timora.Color.inkSecondary)
                                Text(item.title)
                                Spacer()
                                Button(role: .destructive) { remove(item) } label: { Image(systemName: "trash") }
                                    .buttonStyle(.borderless)
                            }
                        }
                    }
                } else if loaded {
                    Section { Text("Пока ничего не добавлено.").foregroundStyle(Timora.Color.inkSecondary) }
                }
            }
            .navigationTitle("Таблицы группы")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar { ToolbarItem(placement: .cancellationAction) { Button("Закрыть") { dismiss() } } }
            .task { await reload() }
        }
    }

    private func configure() {
        store.configure(StudySheetsScope(owner: session.account?.id ?? TimoraDeviceID.current,
                                        institution: appStore.currentInstitution.id, group: appStore.group))
    }

    private func reload() async {
        configure()
        items = (try? await store.groupSheets()) ?? items
        loaded = true
    }

    private func add() {
        saving = true
        error = ""
        Task {
            defer { saving = false }
            configure()
            do {
                try await store.addGroupSheet(url: url.trimmingCharacters(in: .whitespacesAndNewlines),
                                              title: title.trimmingCharacters(in: .whitespacesAndNewlines))
                url = ""
                title = ""
                appStore.toast = "Таблицу увидит вся группа"
                await reload()
            } catch {
                self.error = TimoraAppError.describe(error)
            }
        }
    }

    private func remove(_ item: StudySheetsStore.GroupSheet) {
        Task {
            configure()
            do {
                try await store.removeGroupSheet(item.id)
                await reload()
            } catch {
                self.error = TimoraAppError.describe(error)
            }
        }
    }
}
