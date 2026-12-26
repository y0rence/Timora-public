import SwiftUI

/// Староста вне СибГУТИ. Посещаемости там нет, но расписание меняется и у них, а сайт вуза обновляется позже.
/// Староста подаёт заявку, команда Timora подтверждает — после этого в «Расписании» появляется ✏️ (пары группы).
/// В СибГУТИ роль подаётся в разделе «Посещаемость», поэтому там карточка не показывается. Как в Android и мини-аппе.
struct StarostaApplyCard: View {
    @Environment(AppStore.self) private var store
    @EnvironmentObject private var attendance: AttendanceStore
    @EnvironmentObject private var session: TimoraSession
    @State private var open = false
    /// Короткое объяснение возможностей старосты перед формой заявки.
    @State private var intro = false
    @State private var lastName = ""
    @State private var firstName = ""
    @State private var middleName = ""
    @State private var student = false
    @State private var code = ""
    @State private var error: String?

    private var roles: RolesState { attendance.roles }
    private var mine: Bool { roles.institution == store.currentInstitution.id && roles.group == store.group }

    @State private var lessonsEditor: GroupLessonsContext?

    var body: some View {
        if store.currentInstitution.id != AcademicInstitution.sibsutisID, !store.group.isEmpty {
            VStack(alignment: .leading, spacing: Timora.Spacing.m) {
                header
                if mine && roles.isLeader {
                    // Подтверждённый староста: карточка — панель управления группой.
                    caption("Пары, которых ещё нет на сайте вуза, видит вся группа с подписью «добавил староста».")
                    HStack(spacing: Timora.Spacing.s + 1) {
                        actionTile("Добавить пару", icon: "plus.circle")
                        actionTile("Изменить расписание", icon: "calendar.badge.clock")
                    }
                } else if mine && roles.request == "starosta" {
                    caption("Команда Timora проверит заявку и подтвердит её. Когда это случится, здесь появятся инструменты управления группой.")
                } else if mine && roles.request == "student" {
                    caption("Заявка отправлена старосте. После подтверждения откроются общие учебники и карточки.")
                } else if mine && roles.verified {
                    caption("Участие в группе подтверждено. Общие учебники и карточки доступны.")
                } else if !open && !intro {
                    caption("Добавляйте пары, которых ещё нет на сайте вуза: их увидит вся группа, с подписью «добавил староста».")
                    TimoraPrimaryButton(title: "Стать старостой", icon: "graduationcap") {
                        withAnimation(.easeInOut(duration: 0.2)) { student = false; intro = true }
                    }
                    TimoraSecondaryButton(title: "Подтвердить участие в группе") {
                        student = true
                        prefillNames()
                        open = true
                    }
                } else if !open {
                    // Коротко о том, что получает староста, — до заявки.
                    VStack(alignment: .leading, spacing: Timora.Spacing.s) {
                        introPoint("plus.circle", "Добавляйте пары, которых ещё нет на сайте вуза")
                        introPoint("pencil", "Меняйте и убирайте свои пары, если расписание поменялось")
                        introPoint("person.3", "Вся группа видит ваши пары в расписании с подписью «добавил староста»")
                        introPoint("checkmark.shield", "Заявку проверяет команда Timora: нужны ФИО и группа")
                    }
                    TimoraPrimaryButton(title: "Продолжить", icon: "arrow.right") {
                        prefillNames()
                        withAnimation(.easeInOut(duration: 0.2)) { open = true }
                    }
                    TimoraSecondaryButton(title: "Не сейчас") { withAnimation(.easeInOut(duration: 0.2)) { intro = false } }
                } else {
                    TimoraTextField(label: "Фамилия", placeholder: "Иванов", text: $lastName, contentType: .familyName)
                    TimoraTextField(label: "Имя", placeholder: "Иван", text: $firstName, contentType: .givenName)
                    TimoraTextField(label: "Отчество", placeholder: "Иванович", text: $middleName, contentType: .middleName)
                    if student { TimoraTextField(label: "Код группы (необязательно)", placeholder: "Код от старосты", text: $code) }
                    Text(student ? "Староста увидит ваше ФИО и группу, чтобы подтвердить участие."
                                 : "Команда Timora увидит ваше ФИО и группу, чтобы проверить заявку старосты.")
                        .font(Timora.Font.caption)
                        .foregroundStyle(Timora.Color.inkTertiary)
                        .fixedSize(horizontal: false, vertical: true)
                    if let error {
                        Text(error).font(Timora.Font.caption).foregroundStyle(Timora.Color.critical)
                    }
                    TimoraPrimaryButton(title: "Отправить заявку", isLoading: attendance.isSaving,
                                        isDisabled: lastName.trimmingCharacters(in: .whitespaces).isEmpty
                                            || firstName.trimmingCharacters(in: .whitespaces).isEmpty) {
                        Task { await send() }
                    }
                    TimoraSecondaryButton(title: "Отмена") { withAnimation(.easeInOut(duration: 0.2)) { open = false } }
                }
            }
            .padding(Timora.Spacing.l)
            .frame(maxWidth: .infinity, alignment: .leading)
            .timoraCard(radius: Timora.Radius.large)
            .sheet(item: $lessonsEditor) { context in
                GroupLessonsSheet(context: context)
                    .presentationDetents([.large])
            }
        }
    }

    /// Значок группы, «Управление группой» и состояние: группа / заявка на проверке / вы староста.
    private var header: some View {
        HStack(spacing: Timora.Spacing.m) {
            Image(systemName: "person.3.fill")
                .font(.system(size: 15, weight: .semibold))
                .foregroundStyle(Timora.Color.ink)
                .frame(width: 36, height: 36)
                .background(Timora.Color.surfaceMuted, in: RoundedRectangle(cornerRadius: Timora.Radius.small, style: .continuous))
            VStack(alignment: .leading, spacing: 2) {
                title(mine && roles.isLeader ? "Управление группой" : (mine && roles.request == "starosta" ? "Заявка старосты" : "Стать старостой"))
                Text(headerSubtitle)
                    .font(Timora.Font.caption)
                    .foregroundStyle(Timora.Color.inkSecondary)
            }
            Spacer(minLength: Timora.Spacing.s)
            if mine && roles.isLeader {
                ConnectionStatusPill(status: .connected("Староста"))
            } else if mine && roles.request == "starosta" {
                ConnectionStatusPill(status: .pending("На проверке"))
            }
        }
    }

    private func introPoint(_ icon: String, _ text: String) -> some View {
        HStack(alignment: .top, spacing: Timora.Spacing.m) {
            Image(systemName: icon)
                .font(.system(size: 13, weight: .semibold))
                .foregroundStyle(Timora.Color.ink)
                .frame(width: 22)
            Text(text)
                .font(Timora.Font.caption)
                .foregroundStyle(Timora.Color.inkSecondary)
                .fixedSize(horizontal: false, vertical: true)
        }
    }

    private var headerSubtitle: String {
        if mine && roles.isLeader { return "Группа \(roles.group.isEmpty ? store.group : roles.group)" }
        if open { return "Заявка старосты · \(store.group)" }
        return "Группа \(store.group)"
    }

    private func actionTile(_ text: String, icon: String) -> some View {
        Button {
            UIImpactFeedbackGenerator(style: .light).impactOccurred()
            lessonsEditor = GroupLessonsContext()
        } label: {
            VStack(spacing: 6) {
                Image(systemName: icon).font(.system(size: 18, weight: .semibold))
                Text(text)
                    .font(Timora.Font.captionStrong)
                    .multilineTextAlignment(.center)
                    .fixedSize(horizontal: false, vertical: true)
            }
            .foregroundStyle(Timora.Color.ink)
            .frame(maxWidth: .infinity, minHeight: 66)
            .background(Timora.Color.surfaceMuted, in: RoundedRectangle(cornerRadius: Timora.Radius.medium, style: .continuous))
        }
        .buttonStyle(.plain)
    }

    private func send() async {
        error = await attendance.applyStarostaElsewhere(
            lastName: lastName.trimmingCharacters(in: .whitespaces), firstName: firstName.trimmingCharacters(in: .whitespaces),
            middleName: middleName.trimmingCharacters(in: .whitespaces), group: store.group, institution: store.currentInstitution.id,
            role: student ? "student" : "starosta", code: String(code.filter(\.isNumber).prefix(6)))
        if error == nil {
            open = false
            intro = false
            store.toast = "Заявка отправлена"
        }
    }

    private func prefillNames() {
        if lastName.isEmpty { lastName = roles.lastName.isEmpty ? (session.account?.lastName ?? "") : roles.lastName }
        if firstName.isEmpty { firstName = roles.firstName.isEmpty ? (session.account?.firstName ?? "") : roles.firstName }
        if middleName.isEmpty { middleName = roles.middleName }
    }

    private func title(_ text: String) -> some View {
        Text(text).font(Timora.Font.headline).foregroundStyle(Timora.Color.ink)
    }

    private func caption(_ text: String) -> some View {
        Text(text).font(Timora.Font.caption).foregroundStyle(Timora.Color.inkSecondary).fixedSize(horizontal: false, vertical: true)
    }
}
