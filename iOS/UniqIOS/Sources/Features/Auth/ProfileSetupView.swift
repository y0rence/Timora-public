import SwiftUI

/// Шаг после входа: имя и фамилия. Дальше — выбор учебной группы.
struct ProfileSetupView: View {
    @EnvironmentObject private var session: TimoraSession
    @State private var firstName = ""
    @State private var lastName = ""

    var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 0) {
                TimoraBrandMark(size: 37.5)
                    .padding(.top, Timora.Spacing.xxl)

                TimoraScreenTitle(
                    title: "Как вас зовут?",
                    subtitle: "Имя видно только вам — оно нужно для приветствия и профиля"
                )
                .padding(.top, Timora.Spacing.xxl)

                VStack(spacing: Timora.Spacing.l) {
                    TimoraTextField(
                        label: "Имя",
                        placeholder: "Иван",
                        text: $firstName,
                        icon: "person",
                        contentType: .givenName,
                        submitLabel: .next
                    )
                    TimoraTextField(
                        label: "Фамилия",
                        placeholder: "Иванов",
                        text: $lastName,
                        icon: "person.text.rectangle",
                        contentType: .familyName,
                        submitLabel: .go,
                        onSubmit: save
                    )
                }
                .padding(.top, Timora.Spacing.xxl)

                if let error = session.errorMessage {
                    Text(error)
                        .font(Timora.Font.caption)
                        .foregroundStyle(Timora.Color.critical)
                        .padding(.top, Timora.Spacing.m)
                }

                TimoraPrimaryButton(
                    title: "Продолжить",
                    isDisabled: firstName.trimmingCharacters(in: .whitespaces).count < 2,
                    action: save
                )
                .padding(.top, Timora.Spacing.xxl)

                if !session.providerSubtitle.isEmpty {
                    Text("Вход подтверждён: \(session.providerSubtitle)")
                        .font(Timora.Font.caption)
                        .foregroundStyle(Timora.Color.inkTertiary)
                        .frame(maxWidth: .infinity, alignment: .center)
                        .padding(.top, Timora.Spacing.xl)
                }
            }
            .timoraScreenPadding(.form, margin: Timora.Spacing.screenWide)
            .padding(.bottom, Timora.Spacing.xxl)
        }
        .scrollDismissesKeyboard(.interactively)
        .timoraScreenBackground(Timora.Color.elevatedBackground)
        .onAppear {
            firstName = session.account?.firstName ?? ""
            lastName = session.account?.lastName ?? ""
        }
    }

    private func save() {
        _ = session.saveProfile(firstName: firstName, lastName: lastName)
    }
}
