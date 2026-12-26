// Прежний дизайн (6.5, ветка ios-6.5-baseline): копия экрана для переключателя «Дизайн» в профиле.
// Сгенерирована из коммита feeb30d — не править вручную; новый дизайн живёт в одноимённых файлах без суффикса Legacy.
import SwiftUI

/// Карточка «окна» — свободного промежутка между парами.
///
/// Оформлена намеренно легче карточки пары (пунктир, без заливки): окно —
/// это отсутствие занятия, и оно не должно спорить по весу с реальными парами.
struct WindowCardLegacy: View {
    let window: ScheduleWindow

    var body: some View {
        HStack(spacing: Timora.Spacing.m) {
            Image(systemName: "cup.and.saucer")
                .font(.system(size: 13.5, weight: .medium))
                .foregroundStyle(Timora.Color.inkSecondary)
                .frame(width: Timora.Size.icon, height: Timora.Size.icon)
                .background(Timora.Color.surfaceMuted)
                .clipShape(RoundedRectangle(cornerRadius: Timora.Radius.small, style: .continuous))

            VStack(alignment: .leading, spacing: 2) {
                Text("Окно · \(window.durationTitle)")
                    .font(.system(size: 13.5, weight: .semibold))
                    .foregroundStyle(Timora.Color.ink)
                Text("\(window.start) — \(window.end)")
                    .font(.system(size: 12))
                    .foregroundStyle(Timora.Color.inkSecondary)
            }
            Spacer(minLength: 0)
        }
        .padding(.horizontal, Timora.Spacing.l)
        .padding(.vertical, Timora.Spacing.m)
        .background(
            RoundedRectangle(cornerRadius: Timora.Radius.medium, style: .continuous)
                .strokeBorder(style: StrokeStyle(lineWidth: 1, dash: [5, 4]))
                .foregroundStyle(Timora.Color.border)
        )
        .accessibilityElement(children: .combine)
        .accessibilityLabel("Окно \(window.durationTitle), с \(window.start) до \(window.end)")
    }
}
