import SwiftUI

/// Частные таблицы успеваемости (Google Sheets): преподаватель ведёт оценки в таблице,
/// студент указывает ФИО и ссылку — приложение достаёт только свою строку.
/// Экран использует уже существующую логику `AppStore` (парсинг, кэш, фолбэк через бэкенд).
struct PrivateSheetsView: View {
    @Environment(AppStore.self) private var store
    @State private var fullName = ""
    @State private var url = ""
    @State private var isAdding = false

    var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 0) {
                Text("Добавьте ссылку на таблицу и своё ФИО — Timora найдёт вашу строку и покажет оценки вместе с остальными.")
                    .font(Timora.Font.callout)
                    .foregroundStyle(Timora.Color.inkSecondary)
                    .fixedSize(horizontal: false, vertical: true)
                    .padding(.top, Timora.Spacing.s)

                VStack(spacing: Timora.Spacing.l) {
                    TimoraTextField(
                        label: "ФИО",
                        placeholder: "Как записано в таблице",
                        text: $fullName,
                        icon: "person",
                        contentType: .name
                    )
                    TimoraTextField(
                        label: "Ссылка на Google-таблицу",
                        placeholder: "https://docs.google.com/spreadsheets/…",
                        text: $url,
                        icon: "link",
                        keyboard: .URL
                    )
                    TimoraPrimaryButton(
                        title: "Добавить таблицу",
                        isLoading: isAdding,
                        isDisabled: fullName.isEmpty || url.isEmpty
                    ) {
                        add()
                    }
                }
                .padding(.top, Timora.Spacing.xl)

                TimoraSectionTitle(title: "Подключённые таблицы", trailing: "\(store.privateGradeSheets.count)")
                    .padding(.top, Timora.Spacing.xxxl)
                    .padding(.bottom, Timora.Spacing.m)

                if store.privateGradeSheets.isEmpty {
                    TimoraEmptyState(
                        icon: "tablecells",
                        title: "Таблиц пока нет",
                        message: "Добавьте первую таблицу — оценки из неё появятся в разделе «Оценки»."
                    )
                } else {
                    VStack(spacing: Timora.Spacing.m) {
                        ForEach(store.privateGradeSheets) { sheet in
                            SheetRow(sheet: sheet)
                        }
                    }
                }
            }
            .timoraScreenPadding()
            .padding(.bottom, Timora.Spacing.xxl)
        }
        .scrollDismissesKeyboard(.interactively)
        .timoraScreenBackground()
        .navigationTitle("Частные таблицы")
        .navigationBarTitleDisplayMode(.inline)
    }

    private func add() {
        isAdding = true
        Task {
            let added = await store.addPrivateGradeSheet(fullName: fullName, url: url)
            if added {
                fullName = ""
                url = ""
            }
            isAdding = false
        }
    }
}

private struct SheetRow: View {
    let sheet: PrivateGradeSheet
    @Environment(AppStore.self) private var store

    var body: some View {
        VStack(alignment: .leading, spacing: Timora.Spacing.s) {
            HStack(spacing: Timora.Spacing.m) {
                Image(systemName: sheet.status.systemImage)
                    .font(.system(size: 14.5, weight: .medium))
                    .foregroundStyle(sheet.status == .failed ? Timora.Color.critical : Timora.Color.ink)
                VStack(alignment: .leading, spacing: 2.5) {
                    Text(sheet.resolvedTitle)
                        .font(Timora.Font.headline)
                        .foregroundStyle(Timora.Color.ink)
                        .lineLimit(2)
                    Text(sheet.fullName)
                        .font(Timora.Font.caption)
                        .foregroundStyle(Timora.Color.inkSecondary)
                }
                Spacer(minLength: 0)
            }

            Text(sheet.status == .failed ? sheet.errorMessage : sheet.status.title)
                .font(Timora.Font.caption)
                .foregroundStyle(sheet.status == .failed ? Timora.Color.critical : Timora.Color.inkTertiary)
                .fixedSize(horizontal: false, vertical: true)

            HStack(spacing: Timora.Spacing.l) {
                Button("Обновить") {
                    Task { await store.refreshPrivateGradeSheet(id: sheet.id) }
                }
                .font(Timora.Font.captionStrong)
                .foregroundStyle(Timora.Color.ink)

                Button("Удалить") {
                    Task { await store.removePrivateGradeSheet(sheet) }
                }
                .font(Timora.Font.captionStrong)
                .foregroundStyle(Timora.Color.critical)
            }
            .buttonStyle(.plain)
        }
        .padding(Timora.Spacing.l)
        .frame(maxWidth: .infinity, alignment: .leading)
        .timoraCard(radius: Timora.Radius.medium)
    }
}
