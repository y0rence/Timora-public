// Прежний дизайн (6.5, ветка ios-6.5-baseline): копия экрана для переключателя «Дизайн» в профиле.
// Сгенерирована из коммита feeb30d — не править вручную; новый дизайн живёт в одноимённых файлах без суффикса Legacy.
import SwiftUI

/// Староста вне СибГУТИ. Посещаемости там нет, но расписание меняется и у них, а сайт вуза обновляется позже.
/// Староста подаёт заявку, команда Timora подтверждает — после этого в «Расписании» появляется ✏️ (пары группы).
/// В СибГУТИ роль подаётся в разделе «Посещаемость», поэтому там карточка не показывается. Как в Android и мини-аппе.
struct StarostaApplyCardLegacy: View {
    @Environment(AppStore.self) private var store
    @EnvironmentObject private var attendance: AttendanceStore
    @EnvironmentObject private var session: TimoraSession
    @State private var open = false
    @State private var lastName = ""
    @State private var firstName = ""
    @State private var middleName = ""
    @State private var error: String?

    private var roles: RolesState { attendance.roles }
    private var mine: Bool { roles.institution == store.currentInstitution.id }

    var body: some View {
        if store.currentInstitution.id != AcademicInstitution.sibsutisID, !store.group.isEmpty {
            VStack(alignment: .leading, spacing: Timora.Spacing.m) {
                if mine && roles.isLeader {
                    title("Вы староста группы \(roles.group.isEmpty ? store.group : roles.group)")
                    caption("Нажмите ✏️ в «Расписании», чтобы добавить пару, которой ещё нет на сайте вуза")
                } else if mine && roles.request == "starosta" {
                    title("Заявка старосты отправлена")
                    caption("Команда Timora проверит её и подтвердит. Когда это случится, в «Расписании» появится ✏️.")
                } else if !open {
                    title("Вы староста группы \(store.group)?")
                    caption("Расписание меняется, а сайт вуза обновляется позже. Добавляйте пары сами — их увидит вся группа, с подписью «добавил староста».")
                    TimoraSecondaryButton(title: "Я староста", icon: "pencil") {
                        if lastName.isEmpty { lastName = roles.lastName.isEmpty ? (session.account?.lastName ?? "") : roles.lastName }
                        if firstName.isEmpty { firstName = roles.firstName.isEmpty ? (session.account?.firstName ?? "") : roles.firstName }
                        if middleName.isEmpty { middleName = roles.middleName }
                        withAnimation(.easeInOut(duration: 0.2)) { open = true }
                    }
                } else {
                    title("Заявка старосты · \(store.group)")
                    TimoraTextField(label: "Фамилия", placeholder: "Иванов", text: $lastName, contentType: .familyName)
                    TimoraTextField(label: "Имя", placeholder: "Иван", text: $firstName, contentType: .givenName)
                    TimoraTextField(label: "Отчество", placeholder: "Иванович", text: $middleName, contentType: .middleName)
                    Text("Нажимая «Отправить заявку», вы соглашаетесь на обработку ФИО и группы: их увидит только команда Timora, чтобы подтвердить, что вы староста.")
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
        }
    }

    private func send() async {
        error = await attendance.applyStarostaElsewhere(
            lastName: lastName.trimmingCharacters(in: .whitespaces), firstName: firstName.trimmingCharacters(in: .whitespaces),
            middleName: middleName.trimmingCharacters(in: .whitespaces), group: store.group, institution: store.currentInstitution.id)
        if error == nil {
            open = false
            store.toast = "Заявка отправлена"
        }
    }

    private func title(_ text: String) -> some View {
        Text(text).font(Timora.Font.headline).foregroundStyle(Timora.Color.ink)
    }

    private func caption(_ text: String) -> some View {
        Text(text).font(Timora.Font.caption).foregroundStyle(Timora.Color.inkSecondary).fixedSize(horizontal: false, vertical: true)
    }
}
