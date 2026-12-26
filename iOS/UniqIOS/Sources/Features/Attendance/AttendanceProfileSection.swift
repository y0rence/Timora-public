import SwiftUI

/// Галочка подтверждения: синяя — студент, жёлтая — староста или заместитель.
struct VerifyBadge: View {
    let badge: AttendanceBadge
    var size: CGFloat = 16.5

    static let blue = Color(hex: 0x2F80ED)
    static let gold = Color(hex: 0xD4A017)
    static let red = Color(hex: 0xE5484D)

    var body: some View {
        if badge != .none {
            Image(systemName: "checkmark.seal.fill")
                .font(.system(size: size, weight: .semibold))
                .foregroundStyle(.white, badge == .gold ? Self.gold : badge == .teacher ? Self.red : Self.blue)
                .accessibilityLabel(badge == .gold ? "Староста, подтверждён" : badge == .teacher ? "Преподаватель, подтверждён" : "Студент, подтверждён")
        }
    }
}

/// Раздел «Посещаемость» в профиле (только СибГУТИ): переключатель, заявка, статус и входы
/// в «Мою посещаемость» и кабинет старосты. Те же правила и тексты, что в мини-аппе.
struct AttendanceProfileSection: View {
    var compact = false
    @EnvironmentObject private var attendance: AttendanceStore
    @Environment(AppStore.self) private var store
    @Environment(\.openURL) private var openURL
    @State private var showsConsent = false

    private var roles: RolesState { attendance.roles }

    var body: some View {
        SettingsGroup(title: compact ? "Посещаемость" : "", footer: roles.enabled || compact ? nil
                      : "ФИО и группу видит только староста вашей группы. Геолокация нужна лишь в момент отметки — координаты не сохраняются.") {
            SettingsToggleRow(
                title: "Отмечаться на парах",
                subtitle: !attendance.rolesLoaded ? "Проверяем доступ…" :
                    roles.enabled ? "Отметка появится на карточке пары" : "Включите, чтобы отмечаться на занятиях",
                systemImage: "person.crop.circle.badge.checkmark",
                isOn: Binding(
                    get: { roles.enabled },
                    set: { on in
                        if on, !roles.consent {
                            showsConsent = true
                        } else {
                            toggle(on, consent: false)
                        }
                    }
                )
            )
            .disabled(attendance.isSaving || !attendance.rolesLoaded || !roles.available || (roles.blocked && !roles.enabled))
            .accessibilityIdentifier("profile.attendance.toggle")

            if let error = attendance.rolesError {
                SettingsDivider()
                Button { Task { await attendance.loadRoles() } } label: {
                    SettingsRow(title: "Повторить проверку", subtitle: error, systemImage: "arrow.clockwise")
                }
                .buttonStyle(.plain)
            } else if compact && roles.available {
                SettingsDivider()
                ProfileLink(id: ProfileTopic.attendance.id) {
                    ProfileSectionPage(title: "Посещаемость") { AttendanceProfileSection() }
                } label: {
                    SettingsRow(title: "Статус и моя посещаемость", subtitle: statusSummary,
                                systemImage: "checklist", chevron: true)
                }
                .buttonStyle(.plain)
            } else if roles.enabled || roles.blocked {
                SettingsDivider()
                statusCard
            }
        }
        .sheet(isPresented: $showsConsent) {
            AttendanceConsentSheet(
                agree: {
                    showsConsent = false
                    toggle(true, consent: true)
                },
                cancel: { showsConsent = false }
            )
            .presentationDetents([.medium, .large])
        }
    }

    private var statusSummary: String {
        if roles.blocked { return "Отметки ограничены администратором" }
        if !roles.enabled { return "Выключено" }
        if roles.verified { return "\(roles.roleTitle) · \(roles.group)" }
        return roles.request.isEmpty ? "Подтвердите роль в группе" : "Заявка на рассмотрении"
    }

    private func toggle(_ on: Bool, consent: Bool) {
        Task {
            if let error = await attendance.setEnabled(on, consent: consent) {
                store.toast = error
            } else {
                store.toast = on ? "Посещаемость включена" : "Посещаемость выключена"
            }
        }
    }

    // MARK: Статус

    @ViewBuilder
    private var statusCard: some View {
        VStack(alignment: .leading, spacing: Timora.Spacing.m) {
            if roles.blocked {
                header(icon: "hand.raised.slash", title: "Отметки отключены",
                       text: "Администратор запретил отмечаться. Вопросы — в поддержку.")
                supportButton
            } else if roles.verified {
                HStack(alignment: .top, spacing: Timora.Spacing.m) {
                    VerifyBadge(badge: roles.badge, size: 22)
                    VStack(alignment: .leading, spacing: 2.5) {
                        Text(roles.badge == .gold ? "\(roles.roleTitle) группы \(roles.group)" : "Студент группы \(roles.group)")
                            .font(Timora.Font.headline)
                            .foregroundStyle(Timora.Color.ink)
                        Text("\(roles.fullName) · подтверждено")
                            .font(Timora.Font.caption)
                            .foregroundStyle(Timora.Color.inkSecondary)
                    }
                }
                if roles.isLeader {
                    ProfileLink(id: "cabinet") { StarostaCabinetView() } label: {
                        actionLabel("Кабинет старосты", icon: "list.clipboard", primary: true)
                    }
                    .buttonStyle(.plain)
                }
                ProfileLink(id: "my-attendance") { MyAttendanceView() } label: {
                    actionLabel("Моя посещаемость", icon: "chart.bar")
                }
                .buttonStyle(.plain)
                if roles.request == "starosta" {
                    Text("Заявка на роль старосты ждёт администратора. Напишите в поддержку:")
                        .font(Timora.Font.caption)
                        .foregroundStyle(Timora.Color.inkSecondary)
                    copyBlock
                    supportButton
                } else if roles.role == "student" {
                    ProfileLink(id: "apply-starosta") { AttendanceApplyView(startAs: "starosta") } label: {
                        actionLabel("Я староста группы", icon: "star")
                    }
                    .buttonStyle(.plain)
                }
            } else if roles.request == "starosta" {
                header(icon: "hourglass", title: "Заявка на роль старосты",
                       text: "\(roles.fullName) · \(roles.group). Чтобы администратор подтвердил роль, напишите в поддержку:")
                copyBlock
                supportButton
            } else if roles.request == "student" {
                header(icon: "hourglass", title: "Заявка в группу \(roles.group)",
                       text: "\(roles.fullName). " + (roles.approvers > 0
                            ? "Заявку подтвердит староста вашей группы — ему уже пришло сообщение. Быстрее — попросите у него код группы и введите его в «Изменить данные»."
                            : "В вашей группе пока нет старосты в Timora. Заявку подтвердит староста, когда подключится, или администратор."))
            } else {
                header(icon: "person.text.rectangle", title: "Кто вы в группе?",
                       text: "Введите код группы от старосты — и вы подтверждены сразу. Без кода заявку подтвердит староста.")
            }

            if !roles.verified, !roles.note.isEmpty {
                Text(roles.note)
                    .font(Timora.Font.caption)
                    .foregroundStyle(Timora.Color.warning)
            }

            ProfileLink(id: "apply") { AttendanceApplyView(startAs: roles.request == "starosta" ? "starosta" : "student") } label: {
                actionLabel(roles.verified || !roles.request.isEmpty ? "Изменить данные" : "Отправить заявку",
                            icon: "square.and.pencil", primary: !roles.verified && roles.request.isEmpty)
            }
            .buttonStyle(.plain)
        }
        .padding(Timora.Spacing.l)
        .frame(maxWidth: .infinity, alignment: .leading)
    }

    private func header(icon: String, title: String, text: String) -> some View {
        HStack(alignment: .top, spacing: Timora.Spacing.m) {
            Image(systemName: icon)
                .font(.system(size: 17, weight: .semibold))
                .foregroundStyle(Timora.Color.ink)
                .frame(width: 25)
            VStack(alignment: .leading, spacing: 2.5) {
                Text(title)
                    .font(Timora.Font.headline)
                    .foregroundStyle(Timora.Color.ink)
                Text(text)
                    .font(Timora.Font.caption)
                    .foregroundStyle(Timora.Color.inkSecondary)
                    .fixedSize(horizontal: false, vertical: true)
            }
        }
    }

    private var copyBlock: some View {
        Button {
            UIPasteboard.general.string = roles.supportText
            store.toast = "Текст скопирован"
        } label: {
            HStack {
                Text(roles.supportText)
                    .font(Timora.Font.calloutStrong)
                    .foregroundStyle(Timora.Color.ink)
                    .multilineTextAlignment(.leading)
                Spacer(minLength: Timora.Spacing.s)
                Image(systemName: "doc.on.doc")
                    .foregroundStyle(Timora.Color.inkSecondary)
            }
            .padding(Timora.Spacing.m)
            .background(Timora.Color.surfaceMuted)
            .clipShape(RoundedRectangle(cornerRadius: Timora.Radius.small, style: .continuous))
        }
        .buttonStyle(.plain)
        .accessibilityHint("Скопировать текст для поддержки")
    }

    private var supportButton: some View {
        Button {
            openURL(AppConfig.supportURL)
        } label: {
            actionLabel("Написать в поддержку", icon: "paperplane")
        }
        .buttonStyle(.plain)
    }

    private func actionLabel(_ title: String, icon: String, primary: Bool = false) -> some View {
        HStack(spacing: Timora.Spacing.s) {
            Image(systemName: icon).font(.system(size: 13, weight: .semibold))
            Text(title).font(Timora.Font.headline)
        }
        .foregroundStyle(primary ? Timora.Color.onInk : Timora.Color.ink)
        .frame(maxWidth: .infinity)
        .frame(height: 43)
        .background(primary ? Timora.Color.ink : Timora.Color.surfaceMuted)
        .clipShape(RoundedRectangle(cornerRadius: Timora.Radius.control, style: .continuous))
    }
}

/// Согласие перед первым включением — те же слова, что в мини-аппе.
struct AttendanceConsentSheet: View {
    let agree: () -> Void
    let cancel: () -> Void

    var body: some View {
        VStack(spacing: 0) {
            Image(systemName: "person.crop.circle.badge.checkmark")
                .font(.system(size: 37))
                .foregroundStyle(Timora.Color.ink)
                .padding(.top, Timora.Spacing.xxl)
            Text("Включить посещаемость?")
                .font(Timora.Font.section)
                .foregroundStyle(Timora.Color.ink)
                .padding(.top, Timora.Spacing.m)
            Text("Timora сохранит ваши ФИО и группу. Их увидит староста вашей группы — чтобы подтвердить, что вы учитесь вместе, и вести журнал. Геолокация, если староста её включит, нужна только в момент отметки: сохраняется лишь расстояние до корпуса, сами координаты — нет. Выключить можно в любой момент, а данные удаляются вместе с аккаунтом.")
                .font(Timora.Font.callout)
                .foregroundStyle(Timora.Color.inkSecondary)
                .multilineTextAlignment(.center)
                .fixedSize(horizontal: false, vertical: true)
                .padding(.top, Timora.Spacing.m)
            Spacer(minLength: Timora.Spacing.l)
            TimoraPrimaryButton(title: "Согласен, включить", action: agree)
            TimoraSecondaryButton(title: "Не сейчас", action: cancel)
                .padding(.top, Timora.Spacing.m)
        }
        .timoraScreenPadding()
        .padding(.bottom, Timora.Spacing.l)
        .timoraScreenBackground()
    }
}

/// Заявка: роль, ФИО и группа. Студента подтверждает староста, старосту — администратор.
struct AttendanceApplyView: View {
    let startAs: String

    @EnvironmentObject private var attendance: AttendanceStore
    @Environment(AppStore.self) private var store
    @EnvironmentObject private var session: TimoraSession
    @Environment(\.dismiss) private var dismiss

    @State private var role = "student"
    @State private var lastName = ""
    @State private var firstName = ""
    @State private var middleName = ""
    @State private var group = ""
    @State private var code = ""
    @State private var filled = false

    private var cleanCode: String { code.filter(\.isNumber) }

    var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: Timora.Spacing.l) {
                TimoraScreenTitle(title: "Заявка", subtitle: role == "student"
                    ? "С кодом группы от старосты вы подтверждены сразу. Без кода заявку подтвердит староста."
                    : "Старосту подтверждает администратор после сообщения в поддержку.")

                Picker("Роль", selection: $role) {
                    Text("Студент").tag("student")
                    Text("Староста").tag("starosta")
                }
                .pickerStyle(.segmented)

                TimoraTextField(label: "Фамилия", placeholder: "Иванов", text: $lastName, contentType: .familyName)
                TimoraTextField(label: "Имя", placeholder: "Иван", text: $firstName, contentType: .givenName)
                TimoraTextField(label: "Отчество (если есть)", placeholder: "Иванович", text: $middleName, contentType: .middleName)
                TimoraTextField(label: "Группа", placeholder: !cleanCode.isEmpty && role == "student"
                                ? "Подставится по коду" : "Например, ИП-514", text: $group)
                    .textInputAutocapitalization(.characters)

                if role == "student" {
                    VStack(alignment: .leading, spacing: Timora.Spacing.xs) {
                        TimoraTextField(label: "Код группы от старосты", placeholder: "6 цифр — если есть", text: $code,
                                        keyboard: .numberPad, contentType: .oneTimeCode)
                            .onChange(of: code) { _, value in
                                let digits = String(value.filter(\.isNumber).prefix(6))
                                if digits != value { code = digits }
                            }
                        Text(cleanCode.isEmpty ? "Нет кода — заявку подтвердит староста. С кодом — сразу."
                             : "С кодом вы подтверждены сразу — ждать старосту не нужно.")
                            .font(Timora.Font.caption)
                            .foregroundStyle(Timora.Color.inkSecondary)
                    }
                }

                if attendance.roles.verified {
                    Text("Новые ФИО или группа снимут текущую галочку — их заново подтвердит староста.")
                        .font(Timora.Font.caption)
                        .foregroundStyle(Timora.Color.inkSecondary)
                }

                TimoraPrimaryButton(
                    title: role == "starosta" ? "Отправить заявку старосты" : cleanCode.isEmpty ? "Отправить заявку" : "Вступить в группу",
                    isLoading: attendance.isSaving,
                    action: send
                )
            }
            .timoraScreenPadding()
            .padding(.vertical, Timora.Spacing.l)
        }
        .timoraScreenBackground()
        .navigationBarTitleDisplayMode(.inline)
        .onAppear(perform: fill)
    }

    private func fill() {
        guard !filled else { return }
        filled = true
        let roles = attendance.roles
        role = startAs
        lastName = roles.lastName.isEmpty ? (session.account?.lastName ?? "") : roles.lastName
        firstName = roles.firstName.isEmpty ? (session.account?.firstName ?? "") : roles.firstName
        middleName = roles.middleName
        group = roles.group.isEmpty ? store.group : roles.group
    }

    private func send() {
        let last = lastName.trimmingCharacters(in: .whitespaces)
        let first = firstName.trimmingCharacters(in: .whitespaces)
        let wanted = group.trimmingCharacters(in: .whitespaces)
        let joinCode = role == "student" ? cleanCode : ""
        guard !last.isEmpty, !first.isEmpty else { store.toast = "Укажите фамилию и имя"; return }
        guard joinCode.isEmpty || joinCode.count == 6 else { store.toast = "Код группы — 6 цифр"; return }
        guard !wanted.isEmpty || !joinCode.isEmpty else { store.toast = "Укажите группу"; return }
        Task {
            switch await attendance.applyForRole(role, lastName: last, firstName: first,
                                                 middleName: middleName.trimmingCharacters(in: .whitespaces),
                                                 group: wanted, code: joinCode) {
            case .failure(let error):
                store.toast = error.message
            case .success(let outcome):
                UINotificationFeedbackGenerator().notificationOccurred(.success)
                store.toast = outcome.joined ? "Готово! Вы подтверждены в группе \(attendance.roles.group)"
                    : !outcome.codeNote.isEmpty ? outcome.codeNote
                    : role == "starosta" ? "Заявка отправлена — напишите в поддержку" : "Заявка отправлена старосте"
                dismiss()
            }
        }
    }
}
