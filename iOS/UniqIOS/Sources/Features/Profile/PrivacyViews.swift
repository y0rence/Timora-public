import SwiftUI

/// Документы о персональных данных — те же, что указаны в App Store Connect.
enum PrivacyLinks {
    static let policy = URL(string: "https://mytimora.ru/app/privacy.html")!
    static let choices = URL(string: "https://mytimora.ru/app/privacy-choices.html")!
}

/// Выход и удаление аккаунта: один порядок действий для профиля и настроек.
@MainActor
enum AccountErasure {
    /// Стирает с телефона всё, что относится к человеку: пароль ЭИОС, кэши оценок и расписания,
    /// заметки, посещаемость, фото профиля, профиль и токен сессии. Выбранный вуз остаётся.
    static func clearDevice(store: AppStore, session: TimoraSession, attendance: AttendanceStore, notes: NotesStore) {
        store.timoraResetStudentData()
        attendance.reset()
        notes.reset()
        ProfileSync.reset()
        // Только с телефона: при обычном выходе фото в аккаунте остаётся.
        ProfileAvatar.clear(syncing: false)
        session.signOut()
    }

    /// Выход без удаления аккаунта на сервере.
    static func signOut(store: AppStore, session: TimoraSession, attendance: AttendanceStore, notes: NotesStore) {
        Task { await PushManager.shared.unregister() }
        clearDevice(store: store, session: session, attendance: attendance, notes: notes)
    }

    /// Удаляет аккаунт на сервере, затем — всё на телефоне. → удалось ли.
    static func deleteAccount(store: AppStore, session: TimoraSession, attendance: AttendanceStore,
                              notes: NotesStore) async -> Bool {
        let owner = TimoraDeviceID.current
        guard await session.forgetRemoteProfile() else {
            store.toast = session.errorMessage
            return false
        }
        let libraryRemoved = await TextbookPDFCache.shared.eraseLibrary(owner: owner)
        await PushManager.shared.unregister()
        clearDevice(store: store, session: session, attendance: attendance, notes: notes)
        store.toast = libraryRemoved ? "Аккаунт удалён. Данные стёрты с сервера и \(TimoraDevice.genitive)"
            : "Аккаунт удалён. Часть файлов учебников осталась на устройстве."
        return true
    }
}

/// «Удалить аккаунт»: что именно удалится — до нажатия, подтверждение — отдельным шагом,
/// итог — сообщением. Работает и для гостя: у него на сервере есть привязка устройства и группа.
struct DeleteAccountView: View {
    @Environment(AppStore.self) private var store
    @EnvironmentObject private var session: TimoraSession
    @EnvironmentObject private var notes: NotesStore
    @EnvironmentObject private var attendance: AttendanceStore
    @Environment(\.openURL) private var openURL

    @State private var confirms = false
    @State private var deleting = false

    private let serverItems = [
        "Профиль: имя, фамилия, почта, фото",
        "Привязки Telegram, ВКонтакте и ЭИОС",
        "Пароль ЭИОС, если он хранился на сервере",
        "Заметки к парам и заметки старосты",
        "Роль, ФИО и история в учёте посещаемости",
        "Настройки и регистрация для уведомлений"
    ]
    private let deviceItems = [
        "Пароль ЭИОС в Keychain и токен входа",
        "Сохранённые оценки, расписание и справки",
        "Фото профиля и настройки аккаунта"
    ]

    var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: Timora.Spacing.xxl) {
                Text("Аккаунт и связанные с ним данные будут удалены безвозвратно. Восстановить их не получится — только войти заново и начать с нуля.")
                    .font(Timora.Font.body)
                    .foregroundStyle(Timora.Color.inkSecondary)
                    .fixedSize(horizontal: false, vertical: true)

                list(title: "С сервера Timora", items: serverItems)
                list(title: "С этого \(TimoraDevice.genitive)", items: deviceItems)

                Text("Из резервных копий сервера данные исчезнут в течение 30 дней. Отметки посещаемости, которые староста уже поставил в журнал группы, удаляются по запросу в поддержку.")
                    .font(Timora.Font.caption)
                    .foregroundStyle(Timora.Color.inkTertiary)
                    .fixedSize(horizontal: false, vertical: true)

                VStack(spacing: Timora.Spacing.s) {
                    TimoraPrimaryButton(title: "Удалить аккаунт", icon: "trash", isLoading: deleting,
                                        isDisabled: deleting) { confirms = true }
                    TimoraSecondaryButton(title: "Как ещё управлять данными", icon: "hand.raised") {
                        openURL(PrivacyLinks.choices)
                    }
                }
            }
            .timoraScreenPadding()
            .padding(.vertical, Timora.Spacing.l)
        }
        .timoraScreenBackground()
        .navigationTitle("Удаление аккаунта")
        .navigationBarTitleDisplayMode(.inline)
        .alert("Удалить аккаунт навсегда?", isPresented: $confirms) {
            Button("Удалить", role: .destructive) { delete() }
            Button("Отмена", role: .cancel) { }
        } message: {
            Text("Профиль, привязки, заметки и данные посещаемости сотрутся с сервера и \(TimoraDevice.genitive).")
        }
    }

    private func list(title: String, items: [String]) -> some View {
        SettingsGroup(title: title) {
            ForEach(Array(items.enumerated()), id: \.offset) { index, item in
                if index > 0 { SettingsDivider() }
                HStack(alignment: .firstTextBaseline, spacing: Timora.Spacing.m) {
                    Image(systemName: "xmark.circle")
                        .font(.system(size: 13, weight: .medium))
                        .foregroundStyle(Timora.Color.critical)
                    Text(item)
                        .font(Timora.Font.body)
                        .foregroundStyle(Timora.Color.ink)
                        .fixedSize(horizontal: false, vertical: true)
                    Spacer(minLength: 0)
                }
                .padding(.horizontal, Timora.Spacing.l)
                .padding(.vertical, Timora.Spacing.m)
            }
        }
    }

    private func delete() {
        deleting = true
        Task {
            _ = await AccountErasure.deleteAccount(store: store, session: session, attendance: attendance, notes: notes)
            deleting = false
        }
    }
}
