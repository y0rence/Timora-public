import SwiftUI

/// Документы при входе: правила пользования, политика конфиденциальности и согласие на обработку персональных данных.
/// Показывается один раз на АККАУНТ — сервер хранит принятые документы, поэтому при повторном входе в знакомый аккаунт
/// и на других устройствах этот экран не появляется. На одном телефоне документы одной версии принимают один раз
/// независимо от способа входа: согласие гостя переносится на первый аккаунт (CONSENT-01), а после согласия в аккаунте
/// гостя не спрашивают (CONSENT-02) — см. `TimoraSession`.
/// Тексты и версия — те же, что в Android (`ConsentScreen`).
struct ConsentView: View {
    @EnvironmentObject private var session: TimoraSession
    @Environment(\.openURL) private var openURL
    @State private var terms = false
    @State private var privacy = false
    @State private var personal = false

    private var all: Bool { terms && privacy && personal }

    var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: Timora.Spacing.l) {
                TimoraBrandMark(size: 48)
                    .padding(.top, Timora.Spacing.xl)
                TimoraScreenTitle(title: "Прежде чем начать",
                                  subtitle: session.isGuest
                                    ? "Чтобы пользоваться Timora, примите документы. Гостю не нужны ни имя, ни почта."
                                    : "Чтобы пользоваться аккаунтом Timora, примите документы. Это нужно один раз: на других устройствах и при повторном входе в этот аккаунт спрашивать не будем.")

                // Одно нажатие отмечает все три пункта (и снимает их): документы ниже читаются по ссылкам.
                Button {
                    UISelectionFeedbackGenerator().selectionChanged()
                    withAnimation(.easeInOut(duration: 0.15)) {
                        let next = !all
                        terms = next; privacy = next; personal = next
                    }
                } label: {
                    HStack(spacing: Timora.Spacing.m) {
                        Image(systemName: all ? "checkmark.circle.fill" : "circle")
                            .font(.system(size: 24))
                            .foregroundStyle(all ? Timora.Color.onInk : Timora.Color.inkTertiary)
                        Text("Отметить все")
                            .font(Timora.Font.headline)
                            .foregroundStyle(all ? Timora.Color.onInk : Timora.Color.ink)
                        Spacer(minLength: 0)
                    }
                    .padding(.horizontal, Timora.Spacing.l)
                    .frame(maxWidth: .infinity, minHeight: 54, alignment: .leading)
                    .background(all ? Timora.Color.ink : Timora.Color.surface,
                                in: RoundedRectangle(cornerRadius: Timora.Radius.large, style: .continuous))
                    .overlay(RoundedRectangle(cornerRadius: Timora.Radius.large, style: .continuous)
                        .stroke(Timora.Color.border, lineWidth: all ? 0 : 1))
                    .contentShape(Rectangle())
                }
                .buttonStyle(.plain)
                .accessibilityAddTraits(all ? .isSelected : [])

                ConsentRow(isOn: $terms, title: "Принимаю правила пользования сервисом",
                           text: "Что даёт Timora и как им пользоваться",
                           linkTitle: "Читать правила") { openURL(ConsentPolicy.terms) }
                ConsentRow(isOn: $privacy, title: "Ознакомлен с политикой конфиденциальности",
                           text: "Какие данные обрабатываются, зачем, как хранятся и защищены",
                           linkTitle: "Читать политику") { openURL(ConsentPolicy.privacy) }
                ConsentRow(isOn: $personal, title: "Даю согласие на обработку персональных данных",
                           text: session.isGuest
                            ? "Вуз, группа и данные устройства — для расписания и напоминаний. Основной сервер находится в Нидерландах (подробнее в политике)."
                            : "ФИО, почта, логин ЭИОС, данные входа через выбранный сервис, группа и устройство — для расписания, оценок, справок и посещаемости. Основной сервер находится в Нидерландах (подробнее в политике).",
                           linkTitle: "Условия обработки") { openURL(ConsentPolicy.privacy) }

                if let error = session.errorMessage {
                    Text(error)
                        .font(Timora.Font.caption)
                        .foregroundStyle(Timora.Color.critical)
                        .fixedSize(horizontal: false, vertical: true)
                }

                TimoraPrimaryButton(title: "Принять и продолжить", isLoading: session.consentBusy, isDisabled: !all) {
                    UIImpactFeedbackGenerator(style: .medium).impactOccurred()
                    Task { await session.acceptConsent() }
                }
                Button(session.isGuest ? "Не принимаю — выйти" : "Не принимаю — выйти из аккаунта") { session.declineConsent() }
                    .font(Timora.Font.callout)
                    .foregroundStyle(Timora.Color.inkSecondary)
                    .frame(maxWidth: .infinity)
                    .buttonStyle(.plain)
                    .disabled(session.consentBusy)

                Text(session.isGuest
                     ? "Согласие можно отозвать в любой момент: Профиль → Выйти."
                     : "Согласие можно отозвать в любой момент: Профиль → Настройки → Удалить аккаунт. Расписание, окна и карта доступны и без аккаунта.")
                    .font(Timora.Font.caption)
                    .foregroundStyle(Timora.Color.inkTertiary)
                    .multilineTextAlignment(.center)
                    .frame(maxWidth: .infinity)
                    .padding(.bottom, Timora.Spacing.xxl)
            }
            .timoraScreenPadding(.form)
        }
        .timoraScreenBackground()
    }
}

private struct ConsentRow: View {
    @Binding var isOn: Bool
    let title: String
    let text: String
    let linkTitle: String
    let openLink: () -> Void

    var body: some View {
        HStack(alignment: .top, spacing: Timora.Spacing.m) {
            Button {
                UISelectionFeedbackGenerator().selectionChanged()
                withAnimation(.easeInOut(duration: 0.15)) { isOn.toggle() }
            } label: {
                Image(systemName: isOn ? "checkmark.circle.fill" : "circle")
                    .font(.system(size: 22, weight: .regular))
                    .foregroundStyle(isOn ? Timora.Color.ink : Timora.Color.inkTertiary)
                    .frame(width: 28, height: 28)
            }
            .buttonStyle(.plain)
            .accessibilityLabel(title)
            .accessibilityAddTraits(isOn ? .isSelected : [])

            VStack(alignment: .leading, spacing: 4) {
                Text(title)
                    .font(Timora.Font.headline)
                    .foregroundStyle(Timora.Color.ink)
                    .fixedSize(horizontal: false, vertical: true)
                Text(text)
                    .font(Timora.Font.caption)
                    .foregroundStyle(Timora.Color.inkSecondary)
                    .fixedSize(horizontal: false, vertical: true)
                Button(linkTitle, action: openLink)
                    .font(Timora.Font.captionStrong)
                    .foregroundStyle(Timora.Color.ink)
                    .buttonStyle(.plain)
                    .padding(.top, 2)
            }
            .contentShape(Rectangle())
            .onTapGesture {
                UISelectionFeedbackGenerator().selectionChanged()
                withAnimation(.easeInOut(duration: 0.15)) { isOn.toggle() }
            }
            Spacer(minLength: 0)
        }
        .padding(Timora.Spacing.l)
        .frame(maxWidth: .infinity, alignment: .leading)
        .timoraCard(radius: Timora.Radius.large)
    }
}
