import SwiftUI
import WidgetKit

/// «Мои справки»: название каждой заявки и её статус — подана → принята в обработку → готова.
/// Снимок пишет приложение (AppStore.publishCertificatesWidget), когда загружает или заказывает справки.
struct CertificatesEntry: TimelineEntry {
    let date: Date
    let snapshot: WidgetCertificates?
}

struct CertificatesProvider: TimelineProvider {
    func placeholder(in context: Context) -> CertificatesEntry {
        CertificatesEntry(date: Date(), snapshot: WidgetCertificates(items: [
            WidgetCertificate(id: "1", title: "Справка по месту требования", stage: "processing", created: ""),
            WidgetCertificate(id: "2", title: "Справка о сессии", stage: "ready", created: ""),
        ], connected: true, updatedAt: Date()))
    }

    func getSnapshot(in context: Context, completion: @escaping (CertificatesEntry) -> Void) {
        Tr.start()
        let snapshot = WidgetStore.loadCertificates()
        completion(context.isPreview && snapshot == nil
                   ? placeholder(in: context) : CertificatesEntry(date: Date(), snapshot: snapshot))
    }

    /// Статус меняется в ЭИОС, а не по часам: приложение перезагружает виджет, когда узнаёт новый.
    func getTimeline(in context: Context, completion: @escaping (Timeline<CertificatesEntry>) -> Void) {
        Tr.start()
        let entry = CertificatesEntry(date: Date(), snapshot: WidgetStore.loadCertificates())
        completion(Timeline(entries: [entry], policy: .after(Date().addingTimeInterval(6 * 3600))))
    }
}

struct CertificatesWidget: Widget {
    var body: some WidgetConfiguration {
        StaticConfiguration(kind: WidgetStore.certificatesKind, provider: CertificatesProvider()) { entry in
            CertificatesWidgetView(entry: entry)
                .containerBackground(.fill.tertiary, for: .widget)
                .widgetURL(URL(string: "timora://certificates"))
        }
        .configurationDisplayName("Мои справки")
        .description("Заказанные справки и их статус: подана, принята в обработку, готова.")
        .supportedFamilies(TimoraWidgetSize.includingExtraLarge([.systemSmall, .systemMedium, .systemLarge]))
    }
}

struct CertificatesWidgetView: View {
    @Environment(\.widgetFamily) private var family
    let entry: CertificatesEntry

    private var items: [WidgetCertificate] { entry.snapshot?.items ?? [] }
    private var extraWide: Bool { family == .systemExtraLarge }
    private var extraPortrait: Bool { TimoraWidgetSize.isPortrait(family) }
    private var limit: Int { extraWide || extraPortrait ? 8 : family == .systemLarge ? 6 : family == .systemMedium ? 3 : 1 }

    var body: some View {
        VStack(alignment: .leading, spacing: family == .systemSmall ? 4 : 7) {
            HStack(spacing: 5) {
                Image(systemName: "doc.text").font(.caption2).bold()
                Text(family == .systemSmall ? "СПРАВКИ" : "МОИ СПРАВКИ").font(.caption2).bold()
                Spacer(minLength: 0)
                if family != .systemSmall, !items.isEmpty {
                    let ready = items.filter { $0.stage == "ready" }.count
                    if ready > 0 {
                        Label("Готово: \(ready)", systemImage: "checkmark.circle")
                            .font(.caption2.weight(.semibold)).foregroundStyle(.primary)
                    } else {
                        Text("\(items.count)").font(.caption2).foregroundStyle(.secondary)
                    }
                }
            }
            .foregroundStyle(.secondary)

            if entry.snapshot?.connected != true && items.isEmpty {
                Spacer(minLength: 0)
                Text("Подключите ЭИОС в Timora, чтобы видеть справки").font(.caption).foregroundStyle(.secondary)
                Spacer(minLength: 0)
            } else if items.isEmpty {
                Spacer(minLength: 0)
                Text("Заказанных справок нет").font(.subheadline).bold()
                Text("Заказать — в профиле Timora").font(.caption2).foregroundStyle(.secondary)
                Spacer(minLength: 0)
            } else if family == .systemSmall {
                small(items[0])
            } else {
                if extraWide {
                    HStack(alignment: .top, spacing: 16) {
                        certificateColumn(items.prefix(4))
                        if items.count > 4 {
                            Divider()
                            certificateColumn(items.dropFirst(4).prefix(4))
                        }
                    }
                } else {
                    ForEach(items.prefix(limit)) { row($0) }
                }
                let rest = items.count - limit
                if rest > 0 {
                    Text("и ещё \(rest)").font(.caption2).foregroundStyle(.tertiary)
                }
                Spacer(minLength: 0)
            }
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
    }

    private func certificateColumn(_ entries: ArraySlice<WidgetCertificate>) -> some View {
        VStack(alignment: .leading, spacing: 7) {
            ForEach(entries) { row($0) }
        }
        .frame(maxWidth: .infinity, alignment: .topLeading)
    }

    private func small(_ item: WidgetCertificate) -> some View {
        VStack(alignment: .leading, spacing: 5) {
            Text(item.title).font(.subheadline).bold().lineLimit(3).minimumScaleFactor(0.85)
            Spacer(minLength: 0)
            status(item).font(.caption).bold()
            steps(item)
            if items.count > 1 {
                Text("и ещё \(items.count - 1)").font(.caption2).foregroundStyle(.tertiary)
            }
        }
    }

    private func row(_ item: WidgetCertificate) -> some View {
        VStack(alignment: .leading, spacing: 3) {
            HStack(alignment: .firstTextBaseline, spacing: 6) {
                Text(item.title).font(.footnote).bold().lineLimit(1)
                Spacer(minLength: 4)
                status(item).font(.caption2).bold().lineLimit(1)
            }
            if family == .systemLarge || extraWide || extraPortrait { steps(item) }
        }
    }

    private func status(_ item: WidgetCertificate) -> some View {
        HStack(spacing: 4) {
            Image(systemName: item.stage == "ready" || item.stage == "issued" ? "checkmark.circle.fill" :
                    item.stage == "rejected" ? "exclamationmark.circle" : "clock")
                .foregroundStyle(color(item)).accessibilityHidden(true)
            Text(item.stageTitle).foregroundStyle(.primary)
        }
    }

    /// Три деления, как в приложении: подана → принята в обработку → готова.
    private func steps(_ item: WidgetCertificate) -> some View {
        HStack(spacing: 3) {
            ForEach(0..<3, id: \.self) { index in
                Capsule()
                    .fill(index <= item.step ? color(item) : Color.secondary.opacity(0.25))
                    .frame(height: 4)
            }
        }
    }

    private func color(_ item: WidgetCertificate) -> Color {
        switch item.stage {
        case "processing": return .orange
        case "ready", "issued": return .green
        case "rejected": return .red
        default: return .primary
        }
    }
}
