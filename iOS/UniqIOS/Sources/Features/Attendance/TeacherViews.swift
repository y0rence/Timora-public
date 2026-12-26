import SwiftUI

// MARK: - Профиль: «Преподаватель»

/// Раздел преподавателя в профиле (только СибГУТИ). Виден, когда в настройках включено «Я преподаватель», а у
/// подтверждённого преподавателя — всегда: в нём приглашения старост и журналы. Те же правила и тексты, что в мини-аппе.
struct TeacherProfileSection: View {
    @Environment(AppStore.self) private var store
    @EnvironmentObject private var session: TimoraSession
    @StateObject private var teacher = TeacherStore()
    @State private var login = ""
    @State private var password = ""
    @State private var fio = ""
    @State private var error: String?

    var body: some View {
        Group {
            if store.teacherModeEnabled || teacher.state.verified {
                SettingsGroup(title: "Преподаватель", footer: teacher.state.verified ? nil
                              : "Пароль проверяется только в ЭИОС и нигде не сохраняется.") {
                    VStack(alignment: .leading, spacing: Timora.Spacing.m) {
                        if teacher.state.verified { verifiedCard } else { loginCard }
                    }
                    .padding(Timora.Spacing.l)
                }
            }
        }
        .task {
            if fio.isEmpty { fio = [session.account?.lastName, session.account?.firstName].compactMap { $0 }.filter { !$0.isEmpty }.joined(separator: " ") }
            await teacher.load()
        }
    }

    private var loginCard: some View {
        VStack(alignment: .leading, spacing: Timora.Spacing.m) {
            header(icon: "graduationcap", title: "Вы преподаватель СибГУТИ?",
                   text: "Войдите в ЭИОС почтой @sibsutis.ru и укажите ФИО как в списке сотрудников. После проверки появится красная галочка, и староста сможет пригласить вас в свой предмет.")
            TimoraTextField(label: "Почта @sibsutis.ru", placeholder: "name@sibsutis.ru", text: $login,
                            keyboard: .emailAddress, contentType: .username)
            TimoraTextField(label: "Пароль ЭИОС", placeholder: "Пароль", text: $password, isSecure: true,
                            contentType: .password)
            TimoraTextField(label: "ФИО", placeholder: "Фамилия Имя Отчество", text: $fio, contentType: .name)
            if let error {
                Text(error)
                    .font(Timora.Font.caption)
                    .foregroundStyle(Timora.Color.critical)
                    .fixedSize(horizontal: false, vertical: true)
            }
            TimoraPrimaryButton(title: "Проверить и войти", icon: "checkmark.seal", isLoading: teacher.busy) {
                Task {
                    error = await teacher.verify(login: login, password: password, fio: fio)
                    if error == nil {
                        password = ""
                        UINotificationFeedbackGenerator().notificationOccurred(.success)
                        store.toast = "Проверено: вы преподаватель СибГУТИ"
                    }
                }
            }
        }
    }

    private var verifiedCard: some View {
        VStack(alignment: .leading, spacing: Timora.Spacing.m) {
            HStack(alignment: .top, spacing: Timora.Spacing.m) {
                VerifyBadge(badge: .teacher, size: 22)
                VStack(alignment: .leading, spacing: 2.5) {
                    Text("Преподаватель СибГУТИ")
                        .font(Timora.Font.headline)
                        .foregroundStyle(Timora.Color.ink)
                    Text("Почта @sibsutis.ru подтверждена входом в ЭИОС")
                        .font(Timora.Font.caption)
                        .foregroundStyle(Timora.Color.inkSecondary)
                }
            }
            if !teacher.state.invites.isEmpty {
                Text("Приглашения")
                    .font(Timora.Font.captionStrong)
                    .foregroundStyle(Timora.Color.inkSecondary)
                    .padding(.top, Timora.Spacing.xs)
                ForEach(teacher.state.invites) { invite in inviteRow(invite) }
            }
            ProfileLink(id: "teacher-journals") { TeacherJournalsView(teacher: teacher) } label: {
                HStack(spacing: Timora.Spacing.s) {
                    Image(systemName: "books.vertical").font(.system(size: 13, weight: .semibold))
                    Text("Журналы моих предметов").font(Timora.Font.headline)
                }
                .foregroundStyle(Timora.Color.ink)
                .frame(maxWidth: .infinity)
                .frame(height: 43)
                .background(Timora.Color.surfaceMuted)
                .clipShape(RoundedRectangle(cornerRadius: Timora.Radius.control, style: .continuous))
            }
            .buttonStyle(.plain)
        }
    }

    private func inviteRow(_ invite: TeacherInvite) -> some View {
        VStack(alignment: .leading, spacing: Timora.Spacing.s) {
            Text(invite.discipline)
                .font(Timora.Font.calloutStrong)
                .foregroundStyle(Timora.Color.ink)
            Text("Группа \(invite.group) · староста пригласил вас преподавателем")
                .font(Timora.Font.caption)
                .foregroundStyle(Timora.Color.inkSecondary)
            HStack(spacing: Timora.Spacing.s) {
                smallButton("Принять", primary: true) { answer(invite, accept: true) }
                smallButton("Отклонить") { answer(invite, accept: false) }
            }
        }
        .padding(Timora.Spacing.m)
        .frame(maxWidth: .infinity, alignment: .leading)
        .background(Timora.Color.surfaceMuted.opacity(0.6))
        .clipShape(RoundedRectangle(cornerRadius: Timora.Radius.medium, style: .continuous))
    }

    private func answer(_ invite: TeacherInvite, accept: Bool) {
        Task {
            if let message = await teacher.answer(invite, accept: accept) {
                store.toast = message
            } else {
                store.toast = accept ? "Приглашение принято" : "Приглашение отклонено"
            }
        }
    }

    private func smallButton(_ title: String, primary: Bool = false, action: @escaping () -> Void) -> some View {
        Button(action: action) {
            Text(title)
                .font(Timora.Font.captionStrong)
                .foregroundStyle(primary ? Timora.Color.onInk : Timora.Color.ink)
                .padding(.horizontal, Timora.Spacing.l)
                .frame(height: 32)
                .background(primary ? Timora.Color.ink : Timora.Color.surface)
                .clipShape(Capsule())
                .overlay { if !primary { Capsule().strokeBorder(Timora.Color.border, lineWidth: 1) } }
        }
        .buttonStyle(.plain)
        .disabled(teacher.busy)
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
}

// MARK: - Журналы преподавателя

/// Предметы, которые открыли преподавателю старосты, по группам. Нажатие — журнал предмета (тот же, что у старосты).
struct TeacherJournalsView: View {
    @ObservedObject var teacher: TeacherStore

    var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: Timora.Spacing.l) {
                TimoraScreenTitle(title: "Журналы", subtitle: "Предметы, которые открыл вам староста")
                content
            }
            .timoraScreenPadding()
            .padding(.bottom, Timora.Spacing.xxl)
        }
        .timoraScreenBackground()
        .navigationBarTitleDisplayMode(.inline)
        .task { await teacher.loadJournals() }
        .refreshable { await teacher.loadJournals() }
    }

    @ViewBuilder
    private var content: some View {
        if let error = teacher.journalsError, teacher.journals == nil {
            TimoraErrorState(message: error) { Task { await teacher.loadJournals() } }
        } else if let journals = teacher.journals {
            if journals.groups.isEmpty {
                TimoraEmptyState(icon: "books.vertical", title: "Пока нет предметов",
                                 message: "Когда староста пригласит вас и вы примете приглашение, журнал появится здесь.")
            } else {
                ForEach(journals.groups) { group in
                    VStack(alignment: .leading, spacing: Timora.Spacing.s) {
                        TimoraSectionTitle(title: "Группа \(group.group)")
                        if group.unavailable {
                            Text("Расписание группы сейчас недоступно — предметы появятся позже.")
                                .font(Timora.Font.caption)
                                .foregroundStyle(Timora.Color.inkSecondary)
                        }
                        ForEach(group.subjects) { subject in
                            NavigationLink { TeacherJournalSubjectView(group: group.group, subject: subject) } label: {
                                subjectRow(subject)
                            }
                            .buttonStyle(.plain)
                        }
                    }
                }
            }
        } else {
            TimoraSkeletonList(count: 3)
        }
    }

    private func subjectRow(_ subject: AttSubject) -> some View {
        HStack(spacing: Timora.Spacing.m) {
            VStack(alignment: .leading, spacing: 2.5) {
                Text(Tr.subject(subject.discipline))
                    .font(Timora.Font.calloutStrong)
                    .foregroundStyle(Timora.Color.ink)
                    .multilineTextAlignment(.leading)
                Text([subject.label, "прошло \(subject.held) из \(subject.total)"].filter { !$0.isEmpty }.joined(separator: " · "))
                    .font(Timora.Font.caption)
                    .foregroundStyle(Timora.Color.inkSecondary)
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
}

/// Журнал предмета для преподавателя: тот же экран, что у старосты, но запросы идут с группой — сервер проверяет,
/// что этот предмет преподавателю открыт. Вид отметки предмета меняет только староста.
private struct TeacherJournalSubjectView: View {
    let group: String
    let subject: AttSubject
    @StateObject private var cabinet = CabinetStore()
    @State private var shared: SharedFile?
    @Environment(AppStore.self) private var store

    var body: some View {
        JournalView(subject: subject, share: { shared = SharedFile(url: $0) })
            .environmentObject(cabinet)
            .onAppear { cabinet.teacherGroup = group }
            .onChange(of: cabinet.toast) { _, message in
                guard let message, !message.isEmpty else { return }
                store.toast = message
                cabinet.toast = nil
            }
            .sheet(item: $shared) { file in ShareSheet(items: [file.url]) }
    }
}

// MARK: - Кабинет старосты: «Преподаватели»

/// Староста приглашает преподавателя в предмет (почта @sibsutis.ru), видит ответы и может снять доступ.
struct CabinetTeachersTab: View {
    @EnvironmentObject private var cabinet: CabinetStore
    @State private var discipline = ""
    @State private var fio = ""
    @State private var email = ""
    @State private var error: String?
    @State private var revoking: TeacherAccess?

    private var disciplines: [String] {
        var seen = Set<String>()
        return (cabinet.overview?.subjects ?? []).map(\.discipline).filter { seen.insert($0).inserted }
    }

    var body: some View {
        VStack(alignment: .leading, spacing: Timora.Spacing.m) {
            if cabinet.isStarosta { inviteForm } else {
                Text("Приглашать преподавателей может староста группы.")
                    .font(Timora.Font.caption)
                    .foregroundStyle(Timora.Color.inkSecondary)
            }
            if let failure = cabinet.teacherOverviewError, cabinet.teacherOverview == nil {
                TimoraErrorState(message: failure) { Task { await cabinet.loadTeacherOverview() } }
            } else if let overview = cabinet.teacherOverview {
                TimoraSectionTitle(title: "Приглашения").padding(.top, Timora.Spacing.s)
                if overview.invites.isEmpty {
                    hint("Приглашений пока нет.")
                } else {
                    ForEach(overview.invites) { invite in
                        row(title: invite.fio, subtitle: "\(invite.discipline) · \(invite.email)") {
                            Text(invite.statusTitle)
                                .font(Timora.Font.captionStrong)
                                .foregroundStyle(Timora.Color.inkSecondary)
                        }
                    }
                }
                TimoraSectionTitle(title: "Журнал открыт").padding(.top, Timora.Spacing.s)
                if overview.access.isEmpty {
                    hint("Пока никому не открыт журнал.")
                } else {
                    ForEach(overview.access) { access in
                        row(title: access.fio.isEmpty ? access.email : access.fio, subtitle: "\(access.discipline) · \(access.email)") {
                            if cabinet.isStarosta {
                                Button("Снять") { revoking = access }
                                    .font(Timora.Font.captionStrong)
                                    .foregroundStyle(Timora.Color.critical)
                                    .buttonStyle(.plain)
                            }
                        }
                    }
                }
            } else {
                TimoraSkeletonList(count: 2)
            }
        }
        .task { await cabinet.loadTeacherOverview() }
        .confirmationDialog("Снять доступ к журналу?", isPresented: Binding(get: { revoking != nil }, set: { if !$0 { revoking = nil } }),
                            titleVisibility: .visible, presenting: revoking) { access in
            Button("Снять доступ", role: .destructive) { Task { await cabinet.revokeTeacher(access) } }
        } message: { access in
            Text("\(access.fio.isEmpty ? access.email : access.fio) больше не увидит журнал «\(access.discipline)» и получит уведомление.")
        }
    }

    private var inviteForm: some View {
        VStack(alignment: .leading, spacing: Timora.Spacing.m) {
            TimoraSectionTitle(title: "Добавить преподавателя")
            if disciplines.isEmpty {
                hint("Предметы появятся, когда в расписании группы будут пары.")
            } else {
                Menu {
                    ForEach(disciplines, id: \.self) { name in
                        Button(name) { discipline = name }
                    }
                } label: {
                    HStack {
                        Text(discipline.isEmpty ? "Выберите предмет" : discipline)
                            .font(Timora.Font.custom(14.5))
                            .foregroundStyle(discipline.isEmpty ? Timora.Color.inkTertiary : Timora.Color.ink)
                            .lineLimit(1)
                        Spacer()
                        Image(systemName: "chevron.up.chevron.down")
                            .font(.system(size: 12, weight: .semibold))
                            .foregroundStyle(Timora.Color.inkTertiary)
                    }
                    .padding(.horizontal, Timora.Spacing.xl)
                    .frame(height: Timora.Size.field)
                    .timoraCard(radius: Timora.Radius.medium, shadow: true)
                }
                TimoraTextField(label: "ФИО, как в списке сотрудников", placeholder: "Фамилия Имя Отчество", text: $fio)
                TimoraTextField(label: "Почта @sibsutis.ru", placeholder: "name@sibsutis.ru", text: $email,
                                keyboard: .emailAddress)
                hint("Преподаватель войдёт в ЭИОС этой почтой. Приглашение появится у него в профиле и в боте.")
                if let error {
                    Text(error)
                        .font(Timora.Font.caption)
                        .foregroundStyle(Timora.Color.critical)
                }
                TimoraPrimaryButton(title: "Пригласить", icon: "person.badge.plus", isLoading: cabinet.busy) {
                    Task {
                        error = await cabinet.inviteTeacher(discipline: discipline, fio: fio, email: email)
                        if error == nil { fio = ""; email = "" }
                    }
                }
            }
        }
        .onAppear { if discipline.isEmpty { discipline = disciplines.first ?? "" } }
    }

    private func hint(_ text: String) -> some View {
        Text(text)
            .font(Timora.Font.caption)
            .foregroundStyle(Timora.Color.inkSecondary)
            .fixedSize(horizontal: false, vertical: true)
    }

    private func row<Trailing: View>(title: String, subtitle: String, @ViewBuilder trailing: () -> Trailing) -> some View {
        HStack(spacing: Timora.Spacing.m) {
            VStack(alignment: .leading, spacing: 2.5) {
                Text(title)
                    .font(Timora.Font.calloutStrong)
                    .foregroundStyle(Timora.Color.ink)
                Text(subtitle)
                    .font(Timora.Font.caption)
                    .foregroundStyle(Timora.Color.inkSecondary)
                    .lineLimit(2)
            }
            Spacer(minLength: Timora.Spacing.s)
            trailing()
        }
        .padding(.horizontal, Timora.Spacing.l)
        .padding(.vertical, Timora.Spacing.m)
        .timoraCard(radius: Timora.Radius.medium)
    }
}
