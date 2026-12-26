import SwiftUI

/// Карточка «окна» — свободного промежутка между парами.
///
/// Заметнее прежнего пунктира: тёплая подложка, крупная длительность и подсказка, сколько времени есть.
/// Но по-прежнему тише пары — у неё нет цветного маркера и тени.
struct WindowCard: View {
    let window: ScheduleWindow

    var body: some View {
        HStack(spacing: Timora.Spacing.m) {
            Image(systemName: "cup.and.saucer.fill")
                .font(.system(size: 14, weight: .semibold))
                .foregroundStyle(Timora.Color.windowTint)
                .frame(width: Timora.Size.icon - 4, height: Timora.Size.icon - 4)
                .background(Timora.Color.windowTint.opacity(0.16))
                .clipShape(Circle())

            VStack(alignment: .leading, spacing: 1) {
                Text("Окно · \(window.durationTitle)")
                    .font(Timora.Font.custom(14, .bold))
                    .foregroundStyle(Timora.Color.ink)
                Text("\(window.start) — \(window.end)")
                    .font(Timora.Font.caption)
                    .monospacedDigit()
                    .foregroundStyle(Timora.Color.inkSecondary)
            }
            Spacer(minLength: 0)
        }
        .padding(.horizontal, Timora.Spacing.l)
        .padding(.vertical, Timora.Spacing.s + 1)
        .background(
            RoundedRectangle(cornerRadius: Timora.Radius.medium, style: .continuous)
                .fill(Timora.Color.windowTint.opacity(0.09))
        )
        .overlay(
            RoundedRectangle(cornerRadius: Timora.Radius.medium, style: .continuous)
                .strokeBorder(style: StrokeStyle(lineWidth: 1, dash: [5, 4]))
                .foregroundStyle(Timora.Color.windowTint.opacity(0.45))
        )
        .accessibilityElement(children: .combine)
        .accessibilityLabel("Окно \(window.durationTitle), с \(window.start) до \(window.end)")
    }
}
