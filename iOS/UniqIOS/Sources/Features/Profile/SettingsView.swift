import SwiftUI
import WidgetKit

/// Настройки, разложенные по смыслу: от того, что студент меняет чаще всего (вуз, группа,
/// вид расписания), к редкому (память, аккаунт, реклама). Каждый раздел — одна карточка,
/// строки через тонкие разделители, пояснение — под карточкой, как в системных настройках iOS.
/// Зависимые пункты («Окна на главной», «За сколько предупреждать») видны, только когда
/// включён главный переключатель.
/// Какой раздел настроек открыть: профиль ведёт в каждый отдельным пунктом, `.all` — всё подряд, как раньше.
enum SettingsFocus: String, Hashable {
    case all, schedule, notifications, widgets, appearance, data, about

    var title: String {
        switch self {
        case .all: return "Настройки"
        case .schedule: return "Учёба и расписание"
        case .notifications: return "Уведомления"
        case .widgets: return "Виджеты и календарь"
        case .appearance: return "Оформление"
        case .data: return "Приватность и данные"
        case .about: return "О Timora"
        }
    }
}

struct SettingsView: View {
    var focus: SettingsFocus = .all

    @Environment(AppStore.self) private var store
    @EnvironmentObject private var session: TimoraSession
    @EnvironmentObject private var notes: NotesStore
    @EnvironmentObject private var attendance: AttendanceStore
    @Environment(\.openURL) private var openURL

    @State private var showsAdsSheet = false
    @State private var showsFeedback = false
    @State private var confirmsClearCache = false
    /// Когда виджет переходит на завтра (минуты после последней пары; nil — после полуночи).
    @State private var widgetDelay = WidgetStore.tomorrowDelayMinutes
    @AppStorage(AppearanceMode.storageKey) private var appearance = AppearanceMode.system.rawValue
    @AppStorage(TimoraMotion.storageKey) private var animationsOn = true

    private var appearanceMode: AppearanceMode { AppearanceMode(rawValue: appearance) ?? .system }
    @Environment(\.timoraHolidayCalendar) private var holidayCalendar
    @AppStorage(HolidayCalendar.enabledKey) private var holidaysOn = HolidayCalendar.enabledByDefault
    @AppStorage(HolidayCalendar.modeKey) private var holidayMode = "auto"
    @AppStorage(HolidayCalendar.pickKey) private var holidayPick = "newyear"
    private var manualHoliday: Holiday? { holidayMode == "manual" ? Holiday(rawValue: holidayPick) : nil }

    var body: some View {
        ScrollView {
            LazyVStack(alignment: .leading, spacing: Timora.Spacing.xxl) {
                if focus == .all || focus == .schedule {
                    studySection
                    scheduleSection
                }
                if focus == .all || focus == .notifications {
                    notificationsSection
                }
                if focus == .all || focus == .widgets {
                    mindSection
                    integrationsSection
                }
                if focus == .all || focus == .appearance { appearanceSection }
                if focus == .about { aboutSection }
                if focus == .all || focus == .about { ServerSettingsSection() }
                if focus == .all || focus == .data {
                    storageSection
                    // Пароль ЭИОС есть смысл хранить, только когда ЭИОС подключён.
                    if store.eiosAvailable, store.isEIOSConnected { accountSection }
                    privacySection
                }
                if focus == .all || focus == .about {
                    timoraSection
                    aboutFooter
                }
            }
            .timoraScreenPadding()
            .padding(.top, Timora.Spacing.s)
            .padding(.bottom, Timora.Spacing.xxl)
        }
        .timoraScreenBackground()
        .navigationTitle(focus.title)
        .navigationBarTitleDisplayMode(.inline)
        .sheet(isPresented: $showsAdsSheet) {
            AdsDisableSheet(
                keep: { showsAdsSheet = false },
                disable: {
                    showsAdsSheet = false
                    Task { await store.setAdsEnabled(false) }
                }
            )
        }
        .sheet(isPresented: $showsFeedback) {
            FeedbackSheet()
                .presentationDetents([.medium, .large])
        }
        .confirmationDialog("Очистить кэш?", isPresented: $confirmsClearCache, titleVisibility: .visible) {
            Button("Очистить", role: .destructive, action: clearCache)
        } message: {
            Text("Сохранённое расписание и оценки удалятся с \(TimoraDevice.genitive) и загрузятся заново. Настройки, заметки и вход останутся.")
        }
    }

    // MARK: Учёба

    private var studySection: some View {
        SettingsGroup(title: "Учёба", footer: "Расписание, сессия и оценки загружаются для выбранных вуза и группы.") {
            NavigationLink { InstitutionSelectionView(mode: .change) } label: {
                SettingsRow(title: "Учебное заведение", systemImage: "building.columns",
                            value: store.currentInstitution.title, chevron: true)
            }
            .buttonStyle(.plain)
            SettingsDivider()
            NavigationLink { GroupSelectionView(mode: .change) } label: {
                SettingsRow(title: "Учебная группа", systemImage: "person.3",
                            value: store.group.isEmpty ? "Не выбрана" : store.group, chevron: true)
            }
            .buttonStyle(.plain)
            if store.currentInstitution.id == AcademicInstitution.sibsutisID {
                SettingsDivider()
                SettingsToggleRow(title: "Я преподаватель", subtitle: "Вход через ЭИОС, приглашения старост и журналы в профиле",
                                  systemImage: "graduationcap",
                                  isOn: Binding(get: { store.teacherModeEnabled }, set: { value in
                                      store.setTeacherModeEnabled(value)
                                      ProfileSync.push("teacherMode", value)
                                  }))
            }
        }
    }

    // MARK: Расписание

    private var scheduleSection: some View {
        SettingsGroup(title: "Расписание", footer: "Заметки к парам хранятся в аккаунте Timora зашифрованными — их видите только вы, в приложении и мини-аппах.") {
            if store.teachersAvailable {
                NavigationLink { TeacherScheduleSettingsView() } label: {
                    SettingsRow(title: "Расписание преподавателя",
                                subtitle: "Ваши пары по ФИО, а если учитесь — вместе с парами вашей группы",
                                systemImage: "person.crop.rectangle.stack",
                                value: store.teacherSchedule.isActive ? "Вкл." : "Выкл.", chevron: true)
                }
                .buttonStyle(.plain)
                SettingsDivider()
            }
            SettingsToggleRow(title: "Друзья на главной",
                              subtitle: "Вместо «Ближайшего дедлайна» — кто из друзей сейчас на паре",
                              systemImage: "person.2",
                              isOn: Binding(get: { FriendsStore.shared.isEnabled }, set: { FriendsStore.shared.setEnabled($0) }))
            if FriendsStore.shared.isEnabled {
                SettingsDivider()
                NavigationLink { FriendsView() } label: {
                    SettingsRow(title: "Друзья", subtitle: "Добавить по ID или вручную, избранные — на главной",
                                systemImage: "person.2", chevron: true, isNested: true)
                }
                .buttonStyle(.plain)
            }
            SettingsDivider()
            SettingsToggleRow(title: "Листать дни свайпом", subtitle: "Влево — следующий день, вправо — предыдущий",
                              systemImage: "hand.draw",
                              isOn: Binding(get: { store.swipeDaysEnabled }, set: { store.setSwipeDaysEnabled($0) }))
            SettingsDivider()
            SettingsToggleRow(title: "Кнопка «Где аудитория»", subtitle: "На карточке пары на главной и в свайпе карточек расписания",
                              systemImage: "map",
                              isOn: Binding(get: { store.roomButtonEnabled }, set: { store.setRoomButtonEnabled($0) }))
            SettingsDivider()
            SettingsToggleRow(title: "Окна между парами", subtitle: "Свободные промежутки в расписании",
                              systemImage: "cup.and.saucer",
                              isOn: Binding(get: { store.windowsEnabled }, set: { value in
                                  withAnimation(.easeInOut(duration: 0.2)) { store.setWindowsEnabled(value) }
                                  ProfileSync.push("windows", value)
                              }))
            if store.windowsEnabled {
                SettingsDivider()
                SettingsToggleRow(title: "Окна на главной", subtitle: "Показывать их и в списке «Сегодня»",
                                  systemImage: "house", isNested: true,
                                  isOn: Binding(get: { store.windowsOnHomeEnabled }, set: { store.setWindowsOnHomeEnabled($0) }))
            }
            SettingsDivider()
            SettingsToggleRow(title: "Подсветка замен", subtitle: "Отмечать пары, которые изменились",
                              systemImage: "sparkle",
                              isOn: Binding(get: { store.highlightChangesEnabled }, set: { value in
                                  store.setHighlightChangesEnabled(value)
                                  ProfileSync.push("highlightChanges", value)
                              }))
            SettingsDivider()
            SettingsToggleRow(title: "Сколько осталось до конца пары", subtitle: "Минуты рядом с «Идёт сейчас» на главной",
                              systemImage: "timer",
                              isOn: Binding(get: { store.showsLessonCountdown }, set: { value in
                                  store.showsLessonCountdown = value
                                  ProfileSync.push("lessonCountdown", value)
                              }))
            SettingsDivider()
            SettingsToggleRow(title: "Заметки к парам", subtitle: "Кнопка «Заметка» у каждой пары",
                              systemImage: "note.text",
                              isOn: Binding(get: { notes.isEnabled }, set: { on in
                                  notes.setEnabled(on, institution: store.currentInstitution.id, group: store.group)
                                  ProfileSync.push("notes", on)
                                  if on { store.toast = "Готово: у каждой пары в расписании появилась кнопка «Заметка»" }
                              }))
            if store.currentInstitution.id == AcademicInstitution.sibsutisID {
                SettingsDivider()
                SettingsToggleRow(title: "Заметки старосты", subtitle: groupNotesSubtitle,
                                  systemImage: "pin",
                                  isOn: Binding(get: { notes.isGroupEnabled }, set: { on in
                                      notes.setGroupEnabled(on, institution: store.currentInstitution.id, group: store.group)
                                      ProfileSync.push("groupNotes", on)
                                      if on { store.toast = "Заметки старосты появятся у пар в расписании" }
                                  }))
            }
        }
    }

    // MARK: Уведомления

    private var notificationsSection: some View {
        SettingsGroup(title: "Уведомления", footer: "Напоминания ставятся на \(TimoraDevice.prepositional) и приходят даже без интернета.") {
            SettingsToggleRow(title: "Напоминать о парах", subtitle: reminderSubtitle, systemImage: "bell.badge",
                              isOn: Binding(get: { store.lessonRemindersEnabled }, set: { value in
                                  Task { _ = await store.setLessonReminders(value) }
                              }))
            if store.lessonRemindersEnabled {
                SettingsDivider()
                Menu {
                    ForEach(LessonNotifications.leadOptions, id: \.self) { minutes in
                        Button {
                            Task { await store.setReminderLead(minutes) }
                        } label: {
                            Label("За \(minutes) \(TimoraPlural.pick(minutes, "минуту", "минуты", "минут"))",
                                  systemImage: store.reminderLeadMinutes == minutes ? "checkmark" : "")
                        }
                    }
                } label: {
                    SettingsRow(title: "За сколько предупреждать", systemImage: "clock.arrow.circlepath",
                                value: "\(store.reminderLeadMinutes) мин", chevron: true, isNested: true)
                }
                .buttonStyle(.plain)
            }
            SettingsDivider()
            SettingsToggleRow(title: "Изменения в расписании", subtitle: "Пуш, когда пару перенесли или заменили",
                              systemImage: "bell",
                              isOn: Binding(get: { store.pushEnabled }, set: { newValue in
                                  store.setPushEnabled(newValue)
                                  if newValue {
                                      Task {
                                          if !(await PushManager.shared.enable()) {
                                              store.setPushEnabled(false)
                                              store.toast = "Разрешите уведомления в настройках iOS"
                                          }
                                      }
                                  } else {
                                      PushManager.shared.disable()
                                  }
                              }))
            if store.eiosAvailable {
                // Оценки приходят из ЭИОС, а он подключён не во всех вузах — как и в мини-аппе.
                SettingsDivider()
                SettingsToggleRow(title: "Оценки в Telegram/VK", subtitle: "Бот пришлёт сообщение, когда в ЭИОС появится новая оценка",
                                  systemImage: "text.bubble",
                                  isOn: Binding(get: { store.gradeNotifyEnabled }, set: { value in
                                      store.setGradeNotifyEnabled(value)
                                      ProfileSync.push("gradeNotify", value)
                                  }))
                SettingsDivider()
                SettingsToggleRow(title: "Пуш об оценках", subtitle: "Уведомление в приложении, когда в ЭИОС появится новая оценка",
                                  systemImage: "bell.badge",
                                  isOn: Binding(get: { store.gradePushEnabled }, set: { value in
                                      store.setGradePushEnabled(value)
                                      ProfileSync.push("gradePush", value)
                                  }))
            }
        }
    }

    /// Подпись показывает факт, а не намерение: сколько напоминаний реально стоит.
    private var groupNotesSubtitle: String {
        guard notes.isGroupEnabled else { return "Объявления старосты у пар: контрольная, перенос, что принести" }
        if notes.canShare { return "Вы староста: в окне заметки есть «Для всей группы»" }
        if notes.groupMember { return "Заметки старосты вашей группы видны у пар" }
        return "Видны подтверждённым студентам группы — подтвердитесь в «Посещаемости»"
    }

    private var reminderSubtitle: String {
        guard store.lessonRemindersEnabled else { return "Уведомление перед началом занятия" }
        return store.scheduledReminders > 0
            ? "Запланировано: \(store.scheduledReminders) \(TimoraPlural.pick(store.scheduledReminders, "напоминание", "напоминания", "напоминаний"))"
            : "Появятся, когда загрузится расписание"
    }

    // MARK: Mind

    private var mindSection: some View {
        SettingsGroup(title: "Mind · бета", footer: "Бета: Mind может отвечать с ошибками. Доступные модели и остаток запросов показаны в чате Mind. Подсказки ЭИОС используют тот же лимит.") {
            SettingsToggleRow(title: "Mind", subtitle: "Вкладка помощника с голосовым вводом, фото и файлами",
                              systemImage: "sparkles",
                              isOn: Binding(get: { store.mindEnabled }, set: { store.setMindEnabled($0) }))
            if store.mindEnabled {
                SettingsDivider()
                SettingsToggleRow(title: "Подсказки в тестах ЭИОС", subtitle: "Mind объясняет вопрос и ведёт к ответу, но правильный вариант не называет",
                                  systemImage: "graduationcap",
                                  isOn: Binding(get: { store.mindTutorEnabled }, set: { store.setMindTutorEnabled($0) }))
            }
        }
    }

    // MARK: Календарь и виджет

    private var integrationsSection: some View {
        SettingsGroup(title: "Календарь и виджет") {
            SettingsToggleRow(title: "Пары в Календаре", subtitle: "Добавлять занятия в Apple Календарь",
                              systemImage: "calendar.badge.plus",
                              isOn: Binding(get: { store.calendarSyncEnabled }, set: { newValue in
                                  store.setCalendarSyncEnabled(newValue)
                                  Task {
                                      if newValue {
                                          await store.timoraSyncCalendar(store.lessons, on: store.selectedDate)
                                      } else {
                                          do {
                                              try await CalendarSync.removeAll()
                                              store.toast = "События Timora убраны из Календаря"
                                          } catch {
                                              store.toast = "Не удалось удалить события Timora из Календаря"
                                          }
                                      }
                                  }
                              }))
            SettingsDivider()
            SettingsToggleRow(title: "Виджет", subtitle: "Пары на сегодня на экране «Домой»",
                              systemImage: "square.grid.2x2",
                              isOn: Binding(get: { store.widgetEnabled }, set: { newValue in
                                  store.setWidgetEnabled(newValue)
                                  if newValue { store.timoraPublishWidget(force: true) } else { WidgetStore.clear() }
                              }))
            if store.widgetEnabled {
                SettingsDivider()
                Menu {
                    ForEach(WidgetStore.tomorrowDelayOptions, id: \.title) { option in
                        Button {
                            widgetDelay = option.minutes
                            WidgetStore.tomorrowDelayMinutes = option.minutes
                            WidgetCenter.shared.reloadAllTimelines()
                        } label: {
                            Label(option.title, systemImage: widgetDelay == option.minutes ? "checkmark" : "")
                        }
                    }
                } label: {
                    SettingsRow(title: "Завтра в виджете", subtitle: "Когда после пар показывать расписание на завтра",
                                systemImage: "moon.stars", value: WidgetStore.tomorrowDelayTitle(widgetDelay), chevron: true)
                }
            }
        }
    }

    // MARK: Внешний вид

    private var appearanceSection: some View {
        SettingsGroup(title: "Оформление", footer: "«Системная» меняется вместе с \(TimoraDevice.instrumental): днём светлая, ночью тёмная, если так настроено.") {
            DesignVersionRow()
            SettingsDivider()
            SettingsToggleRow(title: "Анимации", subtitle: "Праздничные сцены, блики загрузки и избранное",
                              systemImage: "sparkles", isOn: $animationsOn)
            SettingsDivider()
            languageRow
            SettingsDivider()
            Menu {
                ForEach(AppearanceMode.allCases) { mode in
                    Button {
                        appearance = mode.rawValue
                    } label: {
                        Label(mode.title, systemImage: appearanceMode == mode ? "checkmark" : "")
                    }
                }
            } label: {
                SettingsRow(title: "Тема", subtitle: appearanceMode.subtitle,
                            systemImage: "circle.lefthalf.filled", value: appearanceMode.title, chevron: true)
            }
            .buttonStyle(.plain)
            SettingsDivider()
            Menu {
                ForEach(TabBarStyleMode.allCases) { mode in
                    Button {
                        store.setTabBarStyleMode(mode)
                    } label: {
                        Label(mode.title, systemImage: store.tabBarStyleMode == mode ? "checkmark" : "")
                    }
                }
            } label: {
                SettingsRow(title: "Нижняя панель", subtitle: store.tabBarStyleMode.subtitle,
                            systemImage: "sparkles.rectangle.stack", value: store.tabBarStyleMode.title, chevron: true)
            }
            .buttonStyle(.plain)
            SettingsDivider()
            SettingsToggleRow(title: "Праздничное оформление", subtitle: holidaySubtitle,
                              systemImage: "party.popper", isOn: $holidaysOn)
            if holidaysOn {
                SettingsDivider()
                Menu {
                    Button {
                        holidayMode = "auto"
                    } label: {
                        Label("Автоматически", systemImage: manualHoliday == nil ? "checkmark" : "")
                    }
                    Section("Вручную") {
                        ForEach(Holiday.all) { holiday in
                            Button {
                                holidayMode = "manual"
                                holidayPick = holiday.id
                            } label: {
                                Label("\(holiday.icon) \(holiday.title)",
                                      systemImage: manualHoliday == holiday ? "checkmark" : "")
                            }
                        }
                    }
                } label: {
                    SettingsRow(title: "Когда включать", subtitle: "За 7 дней до и 5 после. Новый год — с 25 ноября по 12 января",
                                systemImage: "calendar.badge.clock", value: manualHoliday == nil ? "Авто" : "Вручную",
                                chevron: true, isNested: true)
                }
                .buttonStyle(.plain)
            }
        }
    }

    /// Подпись под переключателем: что сейчас и когда включится само.
    private var holidaySubtitle: String {
        guard holidaysOn else { return "Выключено" }
        if let manualHoliday { return "Вручную: \(manualHoliday.title)" }
        if let active = holidayCalendar.active, let until = active.until {
            return "Сейчас: \(active.holiday.title) · до \(holidayCalendar.dateLabel(until))"
        }
        if let next = holidayCalendar.upcoming {
            return "Само включится \(holidayCalendar.dateLabel(next.from)): \(next.holiday.title)"
        }
        return "Само включается к праздникам"
    }

    /// Язык интерфейса: «как на телефоне» или один из наших. Общий с мини-аппами и ботами (ProfileSync).
    private var languageRow: some View {
        let chosen = Tr.savedChoice
        return Menu {
            Button {
                ProfileSync.chooseLanguage("")
            } label: {
                Label("Как на телефоне", systemImage: chosen.isEmpty ? "checkmark" : "")
            }
            ForEach(AppLanguage.allCases) { language in
                Button {
                    ProfileSync.chooseLanguage(language.rawValue)
                } label: {
                    // Название языка пишется на нём самом и не переводится.
                    SwiftUI.Label { Text(verbatim: language.title) } icon: { Image(systemName: chosen == language.rawValue ? "checkmark" : "") }
                }
            }
        } label: {
            SettingsRow(title: "Язык", subtitle: "Язык интерфейса", systemImage: "globe",
                        value: Tr.language.title, chevron: true)
        }
        .buttonStyle(.plain)
    }

    // MARK: Офлайн и память

    private var storageSection: some View {
        SettingsGroup(title: "Офлайн и память", footer: "Предзагрузка ускоряет листание недель и позволяет смотреть расписание без сети.") {
            Menu {
                ForEach(SchedulePreloadRange.allCases) { range in
                    Button {
                        Task { await store.setSchedulePreloadRange(range) }
                    } label: {
                        Label(range.title, systemImage: store.schedulePreloadRange == range ? "checkmark" : "")
                    }
                }
            } label: {
                SettingsRow(title: "Предзагрузка расписания", subtitle: store.schedulePreloadRange.subtitle,
                            systemImage: "square.and.arrow.down", value: store.schedulePreloadRange.title, chevron: true)
            }
            .buttonStyle(.plain)
            SettingsDivider()
            SettingsToggleRow(title: "Офлайн-кэш", subtitle: "Показывать сохранённое расписание без сети",
                              systemImage: "arrow.down.circle",
                              isOn: Binding(get: { store.offlineCacheEnabled }, set: { store.setOfflineCacheEnabled($0) }))
            SettingsDivider()
            Button { confirmsClearCache = true } label: {
                SettingsRow(title: "Очистить кэш", subtitle: "Расписание, оценки и временные файлы",
                            systemImage: "trash", tint: Timora.Color.critical)
            }
            .buttonStyle(.plain)
        }
    }

    private func clearCache() {
        ProtectedFileCache.removePrivateApplicationData()
        store.purgeInMemoryCaches()
        store.toast = "Кэш очищен"
        Task { await store.timoraLoadHome(force: true) }
    }

    // MARK: Аккаунт

    private var accountSection: some View {
        SettingsGroup(title: "Аккаунт", footer: "Выключено — пароль ЭИОС остаётся только в Keychain этого \(TimoraDevice.genitive), а в мини-аппах его придётся вводить вручную. Включено — сервер хранит пароль в зашифрованном виде.") {
            SettingsToggleRow(title: "Пароль ЭИОС на сервере", subtitle: "Оценки открываются в Telegram и ВК без ввода",
                              systemImage: "key",
                              isOn: Binding(get: { ProfileSyncSettings.storePasswordOnServer }, set: { newValue in
                                  ProfileSyncSettings.storePasswordOnServer = newValue
                                  if newValue {
                                      session.pushProfile(group: store.group, eiosLogin: store.credentials.login,
                                                          eiosPassword: store.credentials.password)
                                      store.toast = "Пароль синхронизирован (хранится зашифрованным)"
                                  } else {
                                      session.forgetRemotePassword()
                                      store.toast = "Пароль удалён с сервера"
                                  }
                              }))
        }
    }

    // MARK: Конфиденциальность

    private var privacySection: some View {
        SettingsGroup(title: "Приватность", footer: "ФИО, почта и логин ЭИОС хранятся на сервере зашифрованными, пароли и токены на \(TimoraDevice.prepositional) — в Keychain. Рекламу не подбирают по вашим данным, данные не продаются.") {
            AppLockToggleRow()
            SettingsDivider()
            Button { openURL(PrivacyLinks.policy) } label: {
                SettingsRow(title: "Политика конфиденциальности", subtitle: "Какие данные и зачем обрабатываются",
                            systemImage: "doc.text", external: true)
            }
            .buttonStyle(.plain)
            SettingsDivider()
            Button { openURL(PrivacyLinks.choices) } label: {
                SettingsRow(title: "Управление данными", subtitle: "Согласия, доступы, запрос копии данных",
                            systemImage: "hand.raised", external: true)
            }
            .buttonStyle(.plain)
            SettingsDivider()
            NavigationLink { DeleteAccountView() } label: {
                SettingsRow(title: "Удалить аккаунт", subtitle: "Стереть профиль и данные с сервера и \(TimoraDevice.genitive)",
                            systemImage: "person.crop.circle.badge.xmark", chevron: true, tint: Timora.Color.critical)
            }
            .buttonStyle(.plain)
        }
    }

    // MARK: Timora

    private var timoraSection: some View {
        SettingsGroup(title: "Timora", footer: "Реклама оплачивает серверы и обновление расписания — поэтому Timora бесплатна.") {
            SettingsToggleRow(title: "Показывать рекламу", subtitle: "Баннеры на главной, без всплывающих окон",
                              systemImage: "megaphone",
                              isOn: Binding(get: { !store.adsOff }, set: { enabled in
                                  // Как в мини-аппе: включение — сразу, отключение — после предупреждения.
                                  if enabled { Task { await store.setAdsEnabled(true) } } else { showsAdsSheet = true }
                              }))
                .disabled(store.adsSaving)
            SettingsDivider()
            Button { showsFeedback = true } label: {
                SettingsRow(title: "Сообщить о проблеме", subtitle: "Ошибка в расписании, приложении или идея",
                            systemImage: "exclamationmark.bubble", chevron: true)
            }
            .buttonStyle(.plain)
            SettingsDivider()
            Button {
                openURL(AppConfig.supportURL)
            } label: {
                SettingsRow(title: "Поддержка в Telegram", subtitle: "Ответим на вопрос лично",
                            systemImage: "paperplane", external: true)
            }
            .buttonStyle(.plain)
        }
    }

    /// «О Timora»: версия, политика конфиденциальности, команда. Состояние серверов — в блоке «Сервер» ниже.
    private var aboutSection: some View {
        SettingsGroup(title: "О Timora", footer: "Timora — бесплатное приложение для студентов: расписание, оценки и сессия в одном месте.") {
            SettingsRow(title: "Версия", systemImage: "info.circle", value: appVersion)
            SettingsDivider()
            Button { openURL(PrivacyLinks.policy) } label: {
                SettingsRow(title: "Политика конфиденциальности", subtitle: "Какие данные и зачем обрабатываются",
                            systemImage: "hand.raised", external: true)
            }
            .buttonStyle(.plain)
            SettingsDivider()
            Button { openURL(AppConfig.supportURL) } label: {
                SettingsRow(title: "Команда Timora", subtitle: "Студенческий проект · вопросы и идеи — в Telegram",
                            systemImage: "person.2", external: true)
            }
            .buttonStyle(.plain)
        }
    }

    private var aboutFooter: some View {
        VStack(spacing: 3.5) {
            Text("Timora \(appVersion)")
                .font(Timora.Font.captionStrong)
                .foregroundStyle(Timora.Color.inkSecondary)
            Text("Расписание, оценки и сессия в одном приложении")
                .font(Timora.Font.caption)
                .foregroundStyle(Timora.Color.inkTertiary)
        }
        .frame(maxWidth: .infinity)
        .multilineTextAlignment(.center)
        .padding(.top, Timora.Spacing.s)
        .accessibilityElement(children: .combine)
    }

    private var appVersion: String {
        let version = Bundle.main.object(forInfoDictionaryKey: "CFBundleShortVersionString") as? String ?? "1.0"
        let build = Bundle.main.object(forInfoDictionaryKey: "CFBundleVersion") as? String ?? ""
        return build.isEmpty ? version : "\(version) (\(build))"
    }
}

// MARK: - Блокировка

/// «Блокировка приложения»: Face ID, Touch ID или код телефона. Включение подтверждается разблокировкой.
private struct AppLockToggleRow: View {
    @State private var enabled = AppLock.shared.enabled
    @Environment(AppStore.self) private var store

    var body: some View {
        SettingsToggleRow(title: "Блокировка приложения",
                          subtitle: "\(AppLock.biometryTitle) при открытии и после минуты в фоне",
                          systemImage: "lock",
                          isOn: Binding(get: { enabled }, set: { value in
                              Task {
                                  if await AppLock.shared.setEnabled(value) {
                                      enabled = value
                                  } else {
                                      enabled = AppLock.shared.enabled
                                      if value { store.toast = AppLock.deviceSecure ? "Блокировка не включена" : "Сначала задайте код-пароль \(TimoraDevice.genitive)" }
                                  }
                              }
                          }))
    }
}

// MARK: - Сервер

/// Выбор сервера: автоматически (по умолчанию), Новосибирск или Нидерланды. Под карточкой — какой сервер работает
/// сейчас и как быстро ответил, чтобы автоматический выбор был понятен.
private struct ServerSettingsSection: View {
    @State private var preference = ServerPreference.current
    @State private var status = TimoraEndpoints.status
    @State private var checking = false

    var body: some View {
        SettingsGroup(title: "Сервер", footer: footer) {
            ForEach(Array(ServerPreference.allCases.enumerated()), id: \.element) { index, option in
                if index > 0 { SettingsDivider() }
                Button { choose(option) } label: {
                    SettingsRow(title: option.title, subtitle: option.subtitle, systemImage: option.systemImage,
                                value: preference == option ? "✓" : nil, valueTint: Timora.Color.ink)
                }
                .buttonStyle(.plain)
                .accessibilityAddTraits(preference == option ? .isSelected : [])
            }
        }
        .task { await refresh() }
    }

    private var footer: String {
        if checking { return "Проверяем серверы…" }
        return status.text + ". Расписание, оценки и аккаунт одинаковы на любом сервере."
    }

    private func choose(_ option: ServerPreference) {
        guard option != preference else { return }
        UISelectionFeedbackGenerator().selectionChanged()
        preference = option
        Task {
            checking = true
            await TimoraEndpoints.setPreference(option)
            status = TimoraEndpoints.status
            checking = false
        }
    }

    private func refresh() async {
        checking = true
        await TimoraEndpoints.pickFastest()
        status = TimoraEndpoints.status
        checking = false
    }
}

// MARK: - Строительные блоки настроек

/// Раздел: подпись, карточка со строками и пояснение под ней.
struct SettingsGroup<Content: View>: View {
    let title: String
    var footer: String?
    @ViewBuilder let content: () -> Content

    var body: some View {
        VStack(alignment: .leading, spacing: Timora.Spacing.s) {
            if !title.isEmpty {
                Text(title)
                    .font(Timora.Font.headline)
                    .foregroundStyle(Timora.Color.inkSecondary)
                    .padding(.leading, Timora.Spacing.xs)
                    .accessibilityAddTraits(.isHeader)
            }
            VStack(spacing: 0) { content() }
                .timoraCard(radius: Timora.Radius.large)
            if let footer {
                Text(footer)
                    .font(Timora.Font.caption)
                    .foregroundStyle(Timora.Color.inkTertiary)
                    .fixedSize(horizontal: false, vertical: true)
                    .padding(.horizontal, Timora.Spacing.xs)
            }
        }
    }
}

/// Тонкий разделитель между строками — от начала текста, как в iOS.
struct SettingsDivider: View {
    var body: some View {
        Rectangle()
            .fill(Timora.Color.border)
            .frame(height: 1)
            .padding(.leading, Timora.Spacing.l - 2 + Timora.Size.icon + Timora.Spacing.m)
    }
}

/// Значок строки в плашке — общий для всех строк настроек.
struct SettingsIcon: View {
    let systemImage: String
    var tint: Color = Timora.Color.ink

    var body: some View {
        Image(systemName: systemImage)
            .font(.system(size: 14.5, weight: .medium))
            .foregroundStyle(tint)
            .frame(width: Timora.Size.icon, height: Timora.Size.icon)
            .background(Timora.Color.surfaceMuted)
            .clipShape(RoundedRectangle(cornerRadius: Timora.Radius.small, style: .continuous))
    }
}

/// Строка-переход или действие: значок, название, подпись, значение справа.
struct SettingsRow: View {
    let title: String
    var subtitle = ""
    let systemImage: String
    var value: String?
    var valueTint: Color = Timora.Color.inkSecondary
    /// Состояние подключения (профиль): капсула вместо текстового значения.
    var status: ConnectionStatus? = nil
    var chevron = false
    var external = false
    var isNested = false
    var tint: Color = Timora.Color.ink
    /// Знак сервиса (ВКонтакте, Telegram, Google, Яндекс, Apple) вместо системного значка.
    var brand: BrandMark? = nil

    var body: some View {
        HStack(spacing: Timora.Spacing.m) {
            Group {
                if let brand {
                    BrandRowIcon(mark: brand)
                } else {
                    SettingsIcon(systemImage: systemImage, tint: tint)
                }
            }
            .opacity(isNested ? 0 : 1)
            VStack(alignment: .leading, spacing: 2) {
                Text(title)
                    .font(Timora.Font.headline)
                    .foregroundStyle(tint)
                    .multilineTextAlignment(.leading)
                if !subtitle.isEmpty {
                    Text(subtitle)
                        .font(Timora.Font.caption)
                        .foregroundStyle(Timora.Color.inkSecondary)
                        .multilineTextAlignment(.leading)
                        .fixedSize(horizontal: false, vertical: true)
                }
                // Длинные статусы («Временно недоступно») — под описанием, чтобы не сжимать текст.
                if let status, status.isLong {
                    ConnectionStatusPill(status: status).padding(.top, 3)
                }
            }
            Spacer(minLength: Timora.Spacing.s)
            if let status {
                if !status.isLong { ConnectionStatusPill(status: status) }
            } else if let value {
                Text(value)
                    .font(Timora.Font.calloutStrong)
                    .foregroundStyle(valueTint)
                    .lineLimit(1)
            }
            if chevron || external {
                Image(systemName: external ? "arrow.up.right" : "chevron.right")
                    .font(.system(size: 12, weight: .semibold))
                    .foregroundStyle(Timora.Color.inkTertiary)
            }
        }
        .padding(.horizontal, Timora.Spacing.l - 2)
        .padding(.vertical, Timora.Spacing.m)
        .frame(minHeight: Timora.Size.row)
        .contentShape(Rectangle())
        .accessibilityElement(children: .combine)
    }
}

/// Строка с переключателем. Вложенная (зависит от строки выше) — без значка, с отступом.
struct SettingsToggleRow: View {
    let title: String
    let subtitle: String
    let systemImage: String
    var isNested = false
    @Binding var isOn: Bool

    var body: some View {
        Toggle(isOn: $isOn) {
            HStack(spacing: Timora.Spacing.m) {
                SettingsIcon(systemImage: systemImage)
                    .opacity(isNested ? 0 : 1)
                VStack(alignment: .leading, spacing: 2) {
                    Text(title)
                        .font(Timora.Font.headline)
                        .foregroundStyle(Timora.Color.ink)
                    Text(subtitle)
                        .font(Timora.Font.caption)
                        .foregroundStyle(Timora.Color.inkSecondary)
                        .fixedSize(horizontal: false, vertical: true)
                }
            }
        }
        .tint(Timora.Color.toggleOn)
        .padding(.horizontal, Timora.Spacing.l - 2)
        .padding(.vertical, Timora.Spacing.m)
        .frame(minHeight: Timora.Size.row)
    }
}

/// «Сообщить о проблеме»: отдельный лист вместо поля прямо в списке настроек.
private struct FeedbackSheet: View {
    @Environment(AppStore.self) private var store
    @Environment(\.dismiss) private var dismiss
    @State private var text = ""
    @State private var sending = false
    @FocusState private var focused: Bool

    var body: some View {
        VStack(alignment: .leading, spacing: Timora.Spacing.m) {
            Text("Сообщить о проблеме")
                .font(Timora.Font.section)
                .foregroundStyle(Timora.Color.ink)
                .frame(maxWidth: .infinity)
                .padding(.top, Timora.Spacing.xl)
            Text("Опишите, что случилось: какая группа, какой день и что не так. Можно предложить идею.")
                .font(Timora.Font.callout)
                .foregroundStyle(Timora.Color.inkSecondary)
                .multilineTextAlignment(.center)
                .frame(maxWidth: .infinity)
            TextEditor(text: $text)
                .font(Timora.Font.body)
                .scrollContentBackground(.hidden)
                .focused($focused)
                .frame(minHeight: 107)
                .padding(Timora.Spacing.s)
                .timoraCard(radius: Timora.Radius.medium)
            TimoraPrimaryButton(title: "Отправить", icon: "paperplane", isLoading: sending,
                                isDisabled: text.trimmingCharacters(in: .whitespacesAndNewlines).count < 3) {
                sending = true
                Task {
                    await store.report(text)
                    sending = false
                    dismiss()
                }
            }
            Spacer(minLength: 0)
        }
        .timoraScreenPadding()
        .timoraScreenBackground()
        .onAppear { focused = true }
    }
}

/// Предупреждение перед отключением рекламы — те же слова, что в мини-аппе.
private struct AdsDisableSheet: View {
    let keep: () -> Void
    let disable: () -> Void

    var body: some View {
        VStack(spacing: 0) {
            Text("📣")
                .font(.system(size: 37))
                .padding(.top, Timora.Spacing.xxl)

            Text("Отключить рекламу?")
                .font(Timora.Font.title)
                .foregroundStyle(Timora.Color.ink)
                .padding(.top, Timora.Spacing.m)

            Text("Благодаря рекламе Timora работает бесплатно: она оплачивает серверы и обновление расписания — и помогает сервису развиваться. Мы показываем её аккуратно, без всплывающих окон.")
                .font(Timora.Font.body)
                .foregroundStyle(Timora.Color.inkSecondary)
                .multilineTextAlignment(.center)
                .fixedSize(horizontal: false, vertical: true)
                .padding(.top, Timora.Spacing.s)

            TimoraPrimaryButton(title: "Оставить рекламу", action: keep)
                .padding(.top, Timora.Spacing.xl)

            TimoraSecondaryButton(title: "Всё равно отключить", action: disable)
                .padding(.top, Timora.Spacing.s)

            Spacer(minLength: 0)
        }
        .timoraScreenPadding()
        .frame(maxWidth: .infinity)
        .presentationDetents([.height(430)])
    }
}
