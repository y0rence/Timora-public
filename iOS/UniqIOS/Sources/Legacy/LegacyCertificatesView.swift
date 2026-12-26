// Прежний дизайн (6.5, ветка ios-6.5-baseline): копия экрана для переключателя «Дизайн» в профиле.
// Сгенерирована из коммита feeb30d — не править вручную; новый дизайн живёт в одноимённых файлах без суффикса Legacy.
import SwiftUI

/// Заказ справок и история заявок из ЭИОС (sibsutis.ru/students/certificate).
/// Виды — ровно те, что принимает форма ЭИОС; количество — от 1 до 4 экземпляров.
struct CertificatesViewLegacy: View {
    @Environment(AppStore.self) private var store
    @State private var selected: CertificateType?
    @State private var amount = 1
    @State private var isSending = false
    @State private var created: CertificateRequest?
    @State private var celebrates = false

    static let maxAmount = 4

    var body: some View {
        VStack(spacing: 0) {
            ScrollView {
                VStack(alignment: .leading, spacing: 0) {
                    Text("Заявка уйдёт в ЭИОС от вашего имени — как на сайте вуза, только быстрее. Статус обновляется сам.")
                        .font(Timora.Font.callout)
                        .foregroundStyle(Timora.Color.inkSecondary)
                        .padding(.top, Timora.Spacing.s)

                    if !store.isEIOSConnected {
                        NavigationLink { EIOSConnectionView() } label: {
                            TimoraRow(
                                title: "Сначала подключите ЭИОС",
                                subtitle: "Без него заявку отправить нельзя",
                                systemImage: "person.badge.key",
                                showsChevron: true
                            )
                        }
                        .buttonStyle(.plain)
                        .padding(.top, Timora.Spacing.l)
                    }

                    TimoraSectionTitle(title: "Какая справка нужна")
                        .padding(.top, Timora.Spacing.xxl)
                        .padding(.bottom, Timora.Spacing.m)
                    typesSection

                    if selected != nil {
                        amountRow
                            .padding(.top, Timora.Spacing.l)
                            .transition(.move(edge: .top).combined(with: .opacity))
                    }

                    historySection
                        .padding(.top, Timora.Spacing.xxxl)
                }
                .timoraScreenPadding()
                .padding(.bottom, Timora.Spacing.xxl)
                .animation(.spring(response: 0.35, dampingFraction: 0.85), value: selected)
            }

            TimoraPrimaryButton(
                title: selected.map { "Заказать · \($0.title)" } ?? "Выберите справку",
                isLoading: isSending,
                isDisabled: selected == nil || !store.isEIOSConnected
            ) {
                submit()
            }
            .timoraScreenPadding()
            .padding(.vertical, Timora.Spacing.l)
            .background(Timora.Color.background)
        }
        .timoraScreenBackground()
        .navigationTitle("Справки")
        .navigationBarTitleDisplayMode(.inline)
        .navigationDestination(item: $created) { request in
            CertificateStatusView(requestID: request.id, fallback: request, justOrdered: true)
        }
        .overlay {
            if celebrates { OrderSentOverlayLegacy().transition(.opacity.combined(with: .scale(scale: 0.9))) }
        }
        .task { await store.timoraLoadCertificates() }
        .refreshable { await store.timoraLoadCertificates(force: true) }
    }

    // MARK: Виды справок

    private var typesSection: some View {
        VStack(spacing: Timora.Spacing.m) {
            ForEach(store.certificateTypes) { type in
                let isOn = selected?.id == type.id
                Button {
                    UISelectionFeedbackGenerator().selectionChanged()
                    selected = isOn ? nil : type
                    amount = 1
                } label: {
                    HStack(spacing: Timora.Spacing.m) {
                        Image(systemName: CertificateKindLegacy.icon(for: type.title))
                            .font(.system(size: 16, weight: .semibold))
                            .foregroundStyle(isOn ? Timora.Color.onInk : Timora.Color.ink)
                            .frame(width: 38, height: 38)
                            .background(isOn ? Timora.Color.ink : Timora.Color.surfaceMuted,
                                        in: RoundedRectangle(cornerRadius: Timora.Radius.small, style: .continuous))
                        VStack(alignment: .leading, spacing: 2.5) {
                            Text(type.title)
                                .font(Timora.Font.headline)
                                .foregroundStyle(Timora.Color.ink)
                                .multilineTextAlignment(.leading)
                            Text(CertificateKindLegacy.hint(for: type.title))
                                .font(Timora.Font.caption)
                                .foregroundStyle(Timora.Color.inkSecondary)
                                .multilineTextAlignment(.leading)
                        }
                        Spacer(minLength: Timora.Spacing.s)
                        Image(systemName: isOn ? "checkmark.circle.fill" : "circle")
                            .font(.system(size: 18))
                            .foregroundStyle(isOn ? Timora.Color.ink : Timora.Color.inkTertiary)
                            .contentTransition(.symbolEffect(.replace))
                    }
                    .padding(Timora.Spacing.l)
                    .frame(maxWidth: .infinity, alignment: .leading)
                    .timoraCard(radius: Timora.Radius.medium)
                    .overlay {
                        RoundedRectangle(cornerRadius: Timora.Radius.medium, style: .continuous)
                            .strokeBorder(isOn ? Timora.Color.ink : .clear, lineWidth: 1.5)
                    }
                    .scaleEffect(isOn ? 1.01 : 1)
                }
                .buttonStyle(.plain)
                .accessibilityAddTraits(isOn ? .isSelected : [])
            }
        }
    }

    private var amountRow: some View {
        HStack {
            VStack(alignment: .leading, spacing: 2) {
                Text("Экземпляров").font(Timora.Font.headline).foregroundStyle(Timora.Color.ink)
                Text("до \(Self.maxAmount) за одну заявку").font(Timora.Font.caption).foregroundStyle(Timora.Color.inkSecondary)
            }
            Spacer()
            HStack(spacing: Timora.Spacing.m) {
                stepButton("minus", enabled: amount > 1) { amount -= 1 }
                Text("\(amount)")
                    .font(Timora.Font.cardTitle)
                    .monospacedDigit()
                    .frame(minWidth: 22)
                    .contentTransition(.numericText(value: Double(amount)))
                stepButton("plus", enabled: amount < Self.maxAmount) { amount += 1 }
            }
        }
        .padding(Timora.Spacing.l)
        .timoraCard(radius: Timora.Radius.medium)
        .accessibilityElement(children: .combine)
        .accessibilityValue("\(amount)")
        .accessibilityAdjustableAction { direction in
            switch direction {
            case .increment: amount = min(Self.maxAmount, amount + 1)
            case .decrement: amount = max(1, amount - 1)
            @unknown default: break
            }
        }
    }

    private func stepButton(_ icon: String, enabled: Bool, action: @escaping () -> Void) -> some View {
        Button {
            UISelectionFeedbackGenerator().selectionChanged()
            withAnimation(.snappy) { action() }
        } label: {
            Image(systemName: icon)
                .font(.system(size: 14, weight: .bold))
                .foregroundStyle(enabled ? Timora.Color.ink : Timora.Color.inkTertiary)
                .frame(width: 34, height: 34)
                .background(Timora.Color.surfaceMuted, in: Circle())
        }
        .buttonStyle(.plain)
        .disabled(!enabled)
    }

    // MARK: История

    @ViewBuilder
    private var historySection: some View {
        TimoraSectionTitle(title: "Мои справки", trailing: store.certificates.isEmpty ? nil : "\(store.certificates.count)")
            .padding(.bottom, Timora.Spacing.m)
        if let error = store.certificatesError {
            Text(store.certificates.isEmpty ? error : "Не обновилось: \(error). Показываем прошлый список.")
                .font(Timora.Font.caption)
                .foregroundStyle(Timora.Color.warning)
                .padding(.bottom, Timora.Spacing.m)
        }
        if store.certificates.isEmpty {
            if store.certificatesState == .loading {
                TimoraSkeletonList(count: 2)
            } else if store.isEIOSConnected, store.certificatesError == nil {
                TimoraEmptyState(icon: "doc.text", title: "Заявок пока нет",
                                 message: "Справки, заказанные здесь или на сайте вуза, появятся в этом списке.")
            }
        } else {
            VStack(spacing: Timora.Spacing.m) {
                ForEach(store.certificates) { request in
                    NavigationLink {
                        CertificateStatusView(requestID: request.id, fallback: request)
                    } label: {
                        CertificateRowLegacy(request: request)
                    }
                    .buttonStyle(.plain)
                }
            }
        }
    }

    private func submit() {
        guard let selected, !isSending else { return }
        isSending = true
        Task {
            let request = await store.createCertificate(type: selected.title, amount: amount)
            isSending = false
            guard let request else { return }
            UINotificationFeedbackGenerator().notificationOccurred(.success)
            withAnimation(.spring(response: 0.4, dampingFraction: 0.75)) { celebrates = true }
            try? await Task.sleep(for: .milliseconds(1100))
            withAnimation(.easeOut(duration: 0.25)) { celebrates = false }
            self.selected = nil
            amount = 1
            created = request
        }
    }
}

/// Короткое подтверждение «Заявка отправлена» — рисующаяся галочка.
private struct OrderSentOverlayLegacy: View {
    @State private var drawn = false

    var body: some View {
        VStack(spacing: Timora.Spacing.l) {
            ZStack {
                Circle()
                    .fill(Timora.Color.positive)
                    .frame(width: 84, height: 84)
                    .scaleEffect(drawn ? 1 : 0.6)
                Path { path in
                    path.move(to: CGPoint(x: 26, y: 44))
                    path.addLine(to: CGPoint(x: 38, y: 56))
                    path.addLine(to: CGPoint(x: 60, y: 31))
                }
                .trim(from: 0, to: drawn ? 1 : 0)
                .stroke(.white, style: StrokeStyle(lineWidth: 6, lineCap: .round, lineJoin: .round))
                .frame(width: 84, height: 84)
            }
            Text("Заявка отправлена в ЭИОС")
                .font(Timora.Font.cardTitle)
                .foregroundStyle(Timora.Color.ink)
        }
        .padding(Timora.Spacing.xxl)
        .background(.regularMaterial, in: RoundedRectangle(cornerRadius: Timora.Radius.hero, style: .continuous))
        .onAppear { withAnimation(.spring(response: 0.45, dampingFraction: 0.7).delay(0.05)) { drawn = true } }
        .accessibilityLabel("Заявка отправлена в ЭИОС")
    }
}

struct CertificateRowLegacy: View {
    let request: CertificateRequest

    var body: some View {
        VStack(alignment: .leading, spacing: Timora.Spacing.m) {
            HStack(alignment: .top, spacing: Timora.Spacing.m) {
                Image(systemName: CertificateKindLegacy.icon(for: request.text))
                    .font(.system(size: 15, weight: .semibold))
                    .foregroundStyle(Timora.Color.ink)
                    .frame(width: 34, height: 34)
                    .background(Timora.Color.surfaceMuted, in: RoundedRectangle(cornerRadius: Timora.Radius.small, style: .continuous))
                VStack(alignment: .leading, spacing: 2.5) {
                    Text(request.text)
                        .font(Timora.Font.calloutStrong)
                        .foregroundStyle(Timora.Color.ink)
                        .lineLimit(2)
                        .multilineTextAlignment(.leading)
                    Text(request.subtitle)
                        .font(Timora.Font.caption)
                        .foregroundStyle(Timora.Color.inkSecondary)
                }
                Spacer(minLength: Timora.Spacing.s)
            }
            // Статус словами (подана → принята в обработку → готова) и шкала под ним.
            HStack(spacing: Timora.Spacing.s) {
                Image(systemName: request.stage.icon)
                    .font(.system(size: 10.5, weight: .bold))
                    .foregroundStyle(request.stage.tint)
                Text(request.stage.title)
                    .font(Timora.Font.captionStrong)
                    .foregroundStyle(request.stage.tint)
            }
            CertificateProgressBarLegacy(stage: request.stage)
        }
        .padding(Timora.Spacing.l)
        .timoraCard(radius: Timora.Radius.medium)
        .accessibilityElement(children: .combine)
    }
}

/// Три деления: подана → принята в обработку → готова (выданная — тоже все три). Заполняются с анимацией.
struct CertificateProgressBarLegacy: View {
    let stage: CertificateStage
    @State private var shown = false

    var body: some View {
        HStack(spacing: 4) {
            ForEach(0..<CertificateStage.steps.count, id: \.self) { index in
                Capsule()
                    .fill(Timora.Color.surfaceMuted)
                    .overlay(alignment: .leading) {
                        GeometryReader { proxy in
                            Capsule()
                                .fill(stage.tint)
                                .frame(width: shown && index <= stage.step ? proxy.size.width : 0)
                        }
                    }
                    .frame(height: 5)
                    .animation(.spring(response: 0.5, dampingFraction: 0.85).delay(Double(index) * 0.12), value: shown)
            }
        }
        .onAppear { shown = true }
        .accessibilityHidden(true)
    }
}



/// Иконки и подсказки к видам справок ЭИОС.
enum CertificateKindLegacy {
    static func icon(for title: String) -> String {
        let text = title.lowercased()
        if text.contains("требован") { return "building.columns" }
        if text.contains("сесси") { return "chart.bar.doc.horizontal" }
        if text.contains("пенсион") { return "banknote" }
        if text.contains("соцзащит") { return "heart.text.square" }
        if text.contains("приказ") { return "list.bullet.rectangle" }
        return "doc.text"
    }

    static func hint(for title: String) -> String {
        let text = title.lowercased()
        if text.contains("требован") { return "Что вы студент — для работы, общежития, военкомата" }
        if text.contains("сесси") { return "Оценки за сессию" }
        if text.contains("пенсион") { return "Для пенсии по потере кормильца" }
        if text.contains("соцзащит") { return "Для пособий и льгот" }
        if text.contains("приказ") { return "Зачисление, переводы, отчисление" }
        return "Электронная заявка в ЭИОС"
    }
}
