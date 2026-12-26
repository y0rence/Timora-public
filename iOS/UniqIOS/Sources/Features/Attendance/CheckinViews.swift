import SwiftUI

/// Отметка на паре в карточке «Идёт сейчас / Следующая пара». Показывается, если староста ведёт
/// предмет, студент подтверждён и есть в списке группы. Окно — от 10 минут до начала до 20 после;
/// время сверяем по Новосибирску (сервер проверяет ещё раз).
struct LessonCheckinView: View {
    let lesson: Lesson
    /// На тёмной карточке «Идёт сейчас» (главная): светлая кнопка и светлые подписи.
    var onDark = false

    @EnvironmentObject private var attendance: AttendanceStore

    var body: some View {
        if let entry = attendance.entry(for: lesson) {
            // Раз в минуту: кнопка появится сама, когда откроется окно.
            TimelineView(.everyMinute) { _ in
                content(entry)
            }
        }
    }

    @ViewBuilder
    private func content(_ entry: MyClass) -> some View {
        let now = NSKDate.stamp()
        if entry.status == "present" {
            note("Вы отмечены на этой паре", icon: "checkmark.circle.fill", tint: onDark ? Timora.Color.onInkPositive : Timora.Color.positive)
        } else if let status = MarkStatus(rawValue: entry.status) {
            note("Староста отметил: \(status.word)", icon: "info.circle", tint: quiet)
        } else if entry.checkinMode == .starosta {
            note("На этой паре посещаемость отмечает староста", icon: "list.clipboard", tint: quiet)
        } else if now < entry.opens {
            note("Отметиться можно с \(AttText.time(entry.opens))", icon: "clock", tint: quiet)
        } else if now > entry.closes {
            note("Отметка закрыта — если вы были, скажите старосте", icon: "clock.badge.xmark", tint: quiet)
        } else {
            VStack(alignment: .leading, spacing: Timora.Spacing.s) {
                let icon = entry.checkinMode.needsLocation ? "location.fill" : (entry.checkinMode == .code ? "number" : "hand.raised.fill")
                if onDark {
                    Button {
                        UIImpactFeedbackGenerator(style: .medium).impactOccurred()
                        Task { await attendance.checkin(entry) }
                    } label: {
                        HStack(spacing: Timora.Spacing.s) {
                            if attendance.checkingIn == entry.id {
                                ProgressView().tint(Timora.Color.ink)
                            } else {
                                Image(systemName: icon).font(.system(size: 14, weight: .bold))
                            }
                            Text(title(entry)).font(Timora.Font.custom(15, .bold))
                        }
                        .foregroundStyle(Timora.Color.ink)
                        .frame(maxWidth: .infinity)
                        .frame(height: 46)
                        .background(Timora.Color.onInk, in: RoundedRectangle(cornerRadius: Timora.Radius.control, style: .continuous))
                    }
                    .buttonStyle(.plain)
                    .disabled(attendance.checkingIn == entry.id)
                } else {
                    TimoraPrimaryButton(
                        title: title(entry),
                        icon: icon,
                        isLoading: attendance.checkingIn == entry.id
                    ) {
                        UIImpactFeedbackGenerator(style: .medium).impactOccurred()
                        Task { await attendance.checkin(entry) }
                    }
                }
                if let error = attendance.checkinErrors[entry.id] {
                    Text(error)
                        .font(Timora.Font.caption)
                        .foregroundStyle(onDark ? Timora.Color.onInk : Timora.Color.critical)
                        .fixedSize(horizontal: false, vertical: true)
                    if attendance.settingsHint == entry.id {
                        Button("Открыть настройки") {
                            if let url = URL(string: UIApplication.openSettingsURLString) { UIApplication.shared.open(url) }
                        }
                        .font(Timora.Font.captionStrong)
                        .foregroundStyle(onDark ? Timora.Color.onInk : Timora.Color.ink)
                    }
                } else if entry.checkinMode.needsLocation {
                    Text("Нужно быть у \(entry.place.isEmpty ? "корпуса" : entry.place), не дальше \(entry.radius ?? 75) м. Сохраним только расстояние, не координаты.")
                        .font(Timora.Font.caption)
                        .foregroundStyle(quiet)
                        .fixedSize(horizontal: false, vertical: true)
                }
            }
        }
    }

    /// Тихий цвет подписей: на светлой карточке — вторичный текст, на тёмной — приглушённый светлый.
    private var quiet: Color { onDark ? Timora.Color.onInk.opacity(0.75) : Timora.Color.inkSecondary }

    private func title(_ entry: MyClass) -> String {
        if attendance.checkingIn == entry.id, entry.checkinMode.needsLocation { return "Определяем, где вы…" }
        switch entry.checkinMode {
        case .code: return "Ввести код старосты"
        case .geoCode: return "Отметиться с кодом"
        default: return "Отметиться"
        }
    }

    private func note(_ text: String, icon: String, tint: Color) -> some View {
        Label(text, systemImage: icon)
            .font(Timora.Font.calloutStrong)
            .foregroundStyle(tint)
    }
}

/// Лист «Код с экрана старосты»: четыре цифры отправляются сами.
struct CheckinCodeSheet: View {
    let entry: MyClass

    @EnvironmentObject private var attendance: AttendanceStore
    @State private var code = ""
    @FocusState private var focused: Bool

    var body: some View {
        VStack(spacing: 0) {
            Image(systemName: "number.square")
                .font(.system(size: 35))
                .foregroundStyle(Timora.Color.ink)
                .padding(.top, Timora.Spacing.xxl)
            Text("Код с экрана старосты")
                .font(Timora.Font.section)
                .foregroundStyle(Timora.Color.ink)
                .padding(.top, Timora.Spacing.m)
            Text(attendance.codeError ?? "\(entry.name) · \(entry.start). Четыре цифры с экрана старосты, код меняется каждые 30 секунд.")
                .font(Timora.Font.callout)
                .foregroundStyle(attendance.codeError == nil ? Timora.Color.inkSecondary : Timora.Color.critical)
                .multilineTextAlignment(.center)
                .fixedSize(horizontal: false, vertical: true)
                .padding(.top, Timora.Spacing.s)

            TextField("••••", text: $code)
                .keyboardType(.numberPad)
                .textContentType(.oneTimeCode)
                .font(Timora.Font.custom(31.5, .bold))
                .multilineTextAlignment(.center)
                .tracking(12)
                .frame(height: 64)
                .timoraCard(radius: Timora.Radius.medium)
                .focused($focused)
                .padding(.top, Timora.Spacing.l)
                .onChange(of: code) { _, value in
                    let digits = String(value.filter(\.isNumber).prefix(4))
                    if digits != value { code = digits }
                    if digits.count == 4 { submit(digits) }
                }

            TimoraPrimaryButton(title: "Отметиться", isLoading: attendance.checkingIn == entry.id,
                                isDisabled: code.count != 4) { submit(code) }
                .padding(.top, Timora.Spacing.l)
            TimoraSecondaryButton(title: "Отмена") { attendance.codeTarget = nil }
                .padding(.top, Timora.Spacing.m)
            Spacer(minLength: 0)
        }
        .timoraScreenPadding()
        .timoraScreenBackground()
        .onAppear { focused = true }
    }

    private func submit(_ value: String) {
        guard value.count == 4 else { return }
        Task { _ = await attendance.submitCode(value) }
    }
}
