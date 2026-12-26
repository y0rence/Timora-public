import SwiftUI

/// Заказ справок и история заявок из ЭИОС (sibsutis.ru/students/certificate).
/// Виды — ровно те, что принимает форма ЭИОС; количество — от 1 до 4 экземпляров.
struct CertificatesView: View {
    @Environment(AppStore.self) private var store
    @State private var selected: CertificateType?
    @State private var amount = 1
    @State private var isSending = false
    @State private var created: CertificateRequest?
    @State private var celebrates = false

    static let maxAmount = 4

    var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 0) {
                Text("Заявка отправляется в личный кабинет вуза от вашего имени.")
                    .font(Timora.Font.callout)
                    .foregroundStyle(Timora.Color.inkSecondary)
                    .padding(.top, Timora.Spacing.s)
                if store.currentInstitution.id == "ngmu", let portal = URL(string: "https://ngmu.ru/login") {
                    Link("Открыть личный кабинет НГМУ", destination: portal)
                        .font(Timora.Font.calloutStrong)
                        .padding(.top, Timora.Spacing.m)
                }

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
                    .padding(.top, Timora.Spacing.xl)
                    .padding(.bottom, Timora.Spacing.m)
                typesSection

                historySection
                    .padding(.top, Timora.Spacing.xxxl)
            }
            .timoraScreenPadding()
            .padding(.bottom, Timora.Spacing.xl)
            .animation(.spring(response: 0.35, dampingFraction: 0.85), value: selected)
        }
        // Нижняя панель закреплена и сдвигает прокрутку: последние справки не прячутся под кнопкой.
        .safeAreaInset(edge: .bottom, spacing: 0) { orderBar }
        .timoraScreenBackground()
        .navigationTitle("Справки")
        .navigationBarTitleDisplayMode(.inline)
        .navigationDestination(item: $created) { request in
            CertificateStatusView(requestID: request.id, fallback: request, justOrdered: true)
        }
        .overlay {
            if celebrates { OrderSentOverlay().transition(.opacity.combined(with: .scale(scale: 0.9))) }
        }
        .task { await store.timoraLoadCertificates() }
        .refreshable { await store.timoraLoadCertificates(force: true) }
    }

    // MARK: Нижняя панель заказа

    /// Что выбрано и что произойдёт после нажатия — до самой кнопки. Счётчик экземпляров — компактный, рядом с ней.
    private var orderBar: some View {
        VStack(alignment: .leading, spacing: Timora.Spacing.s + 1) {
            if let selected {
                HStack(spacing: Timora.Spacing.m) {
                    VStack(alignment: .leading, spacing: 1) {
                        Text(selected.title)
                            .font(Timora.Font.calloutStrong)
                            .foregroundStyle(Timora.Color.ink)
                            .lineLimit(1)
                        Text(orderSummary(selected))
                            .font(Timora.Font.caption)
                            .foregroundStyle(Timora.Color.inkSecondary)
                            .lineLimit(1)
                    }
                    Spacer(minLength: Timora.Spacing.s)
                    amountStepper
                }
                .transition(.move(edge: .bottom).combined(with: .opacity))
            }
            TimoraPrimaryButton(
                title: selected == nil ? "Выберите справку" : "Заказать справку",
                icon: selected == nil ? nil : "paperplane.fill",
                isLoading: isSending,
                isDisabled: selected == nil || !store.isEIOSConnected
            ) {
                submit()
            }
            if selected != nil {
                Text("Подтверждённая заявка появится в списке «Мои справки».")
                    .font(Timora.Font.custom(11))
                    .foregroundStyle(Timora.Color.inkTertiary)
                    .frame(maxWidth: .infinity, alignment: .center)
            }
        }
        .timoraScreenPadding()
        .padding(.top, Timora.Spacing.m)
        .padding(.bottom, Timora.Spacing.s)
        .background {
            Rectangle()
                .fill(.regularMaterial)
                .overlay(alignment: .top) { Rectangle().fill(Timora.Color.border).frame(height: 1) }
                .ignoresSafeArea(edges: .bottom)
        }
        .animation(.spring(response: 0.35, dampingFraction: 0.85), value: selected)
    }

    /// «2 экз. · бесплатно» — число экземпляров и стоимость, если она известна.
    private func orderSummary(_ type: CertificateType) -> String {
        var pieces = ["\(amount) \(TimoraPlural.pick(amount, "экземпляр", "экземпляра", "экземпляров"))"]
        if let price = type.price, !price.isEmpty { pieces.append("стоимость \(price)") }
        return pieces.joined(separator: " · ")
    }

    private var amountStepper: some View {
        HStack(spacing: 0) {
            stepButton("minus", enabled: amount > 1) { amount -= 1 }
            Text("\(amount)")
                .font(Timora.Font.custom(15, .bold))
                .monospacedDigit()
                .frame(minWidth: 24)
                .contentTransition(.numericText(value: Double(amount)))
            stepButton("plus", enabled: amount < Self.maxAmount) { amount += 1 }
        }
        .padding(2)
        .background(Timora.Color.surfaceMuted, in: Capsule())
        .accessibilityElement(children: .ignore)
        .accessibilityLabel("Экземпляров")
        .accessibilityValue("\(amount), не больше \(Self.maxAmount)")
        .accessibilityAdjustableAction { direction in
            switch direction {
            case .increment: amount = min(Self.maxAmount, amount + 1)
            case .decrement: amount = max(1, amount - 1)
            @unknown default: break
            }
        }
    }

    // MARK: Виды справок

    private var typesSection: some View {
        VStack(spacing: Timora.Spacing.s + 1) {
            ForEach(store.certificateTypes) { type in
                let isOn = selected?.id == type.id
                Button {
                    UISelectionFeedbackGenerator().selectionChanged()
                    selected = isOn ? nil : type
                    amount = 1
                } label: {
                    HStack(spacing: Timora.Spacing.m) {
                        Image(systemName: CertificateKind.icon(for: type.title))
                            .font(.system(size: 15, weight: .semibold))
                            .foregroundStyle(isOn ? Timora.Color.onInk : Timora.Color.ink)
                            .frame(width: 36, height: 36)
                            .background(isOn ? Timora.Color.ink : Timora.Color.surfaceMuted,
                                        in: RoundedRectangle(cornerRadius: Timora.Radius.small, style: .continuous))
                        VStack(alignment: .leading, spacing: 2) {
                            Text(type.title)
                                .font(Timora.Font.headline)
                                .foregroundStyle(Timora.Color.ink)
                                .multilineTextAlignment(.leading)
                            Text(CertificateKind.hint(for: type.title))
                                .font(Timora.Font.caption)
                                .foregroundStyle(Timora.Color.inkSecondary)
                                .multilineTextAlignment(.leading)
                        }
                        Spacer(minLength: Timora.Spacing.s)
                        if let price = type.price, !price.isEmpty {
                            TimoraBadge(text: price.uppercased(), style: .warning)
                        }
                        // Состояние выбора — не только рамка: заполненная галочка и подложка карточки.
                        Image(systemName: isOn ? "checkmark.circle.fill" : "circle")
                            .font(.system(size: 20))
                            .foregroundStyle(isOn ? Timora.Color.positive : Timora.Color.inkTertiary)
                            .contentTransition(.symbolEffect(.replace))
                    }
                    .padding(.horizontal, Timora.Spacing.l)
                    .padding(.vertical, Timora.Spacing.m)
                    .frame(maxWidth: .infinity, alignment: .leading)
                    // Выбранная карточка выделена целиком: заливка, толстая рамка и значок — не только галочка.
                    .background(isOn ? Timora.Color.ink.opacity(0.09) : Timora.Color.surface)
                    .clipShape(RoundedRectangle(cornerRadius: Timora.Radius.medium, style: .continuous))
                    .overlay {
                        RoundedRectangle(cornerRadius: Timora.Radius.medium, style: .continuous)
                            .strokeBorder(isOn ? Timora.Color.ink : Timora.Color.border, lineWidth: isOn ? 2 : 1)
                    }
                }
                .buttonStyle(.plain)
                .accessibilityAddTraits(isOn ? .isSelected : [])
            }
        }
    }

    private func stepButton(_ icon: String, enabled: Bool, action: @escaping () -> Void) -> some View {
        Button {
            UISelectionFeedbackGenerator().selectionChanged()
            withAnimation(.snappy) { action() }
        } label: {
            Image(systemName: icon)
                .font(.system(size: 12.5, weight: .bold))
                .foregroundStyle(enabled ? Timora.Color.ink : Timora.Color.inkTertiary)
                .frame(width: 32, height: 32)
                .background(enabled ? Timora.Color.surface : .clear, in: Circle())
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
                TimoraSkeletonList(count: 2, style: .certificate)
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
                        CertificateRow(request: request)
                    }
                    .buttonStyle(.plain)
                }
            }
        }
    }

    private func submit() {
        // Флаг ставим синхронно до Task: между нажатием кнопки и первым шагом заказа
        // повторное нажатие уже невозможно (IOS-093).
        guard let selected, !isSending else { return }
        isSending = true
        let type = selected
        Task {
            await Self.orderSequence(
                canStart: { !isSending },
                order: { await store.createCertificate(type: type.title, amount: amount) },
                setSending: { isSending = $0 },
                successHaptic: { UINotificationFeedbackGenerator().notificationOccurred(.success) },
                startCelebration: { withAnimation(.spring(response: 0.4, dampingFraction: 0.75)) { celebrates = true } },
                endCelebration: { withAnimation(.easeOut(duration: 0.25)) { celebrates = false } },
                resetSelection: { self.selected = nil; amount = 1 },
                showCreated: { created = $0 },
                sleep: { try? await Task.sleep(for: $0) }
            )
        }
    }

    /// Последовательность заказа от нажатия кнопки до перехода на экран заявки (IOS-093).
    /// `setSending(false)` выполняется самым последним: пока экран подтверждения не отработал
    /// (гаптика, оверлей «отправлено», пауза, переход к заявке), кнопка остаётся заблокированной
    /// и повторная заявка невозможна. Раньше флаг снимался сразу после ответа сети, и во время
    /// праздничной паузы можно было отправить вторую заявку.
    @MainActor
    static func orderSequence(
        canStart: () -> Bool,
        order: () async -> CertificateRequest?,
        setSending: (Bool) -> Void,
        successHaptic: () -> Void,
        startCelebration: () -> Void,
        endCelebration: () -> Void,
        resetSelection: () -> Void,
        showCreated: (CertificateRequest) -> Void,
        sleep: (Duration) async throws -> Void
    ) async {
        guard canStart() else { return }
        setSending(true)
        defer { setSending(false) }
        guard let request = await order() else { return }
        successHaptic()
        startCelebration()
        try? await sleep(.milliseconds(1100))
        endCelebration()
        resetSelection()
        showCreated(request)
    }
}

/// Короткое подтверждение «Заявка отправлена» — рисующаяся галочка.
private struct OrderSentOverlay: View {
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

struct CertificateRow: View {
    let request: CertificateRequest

    var body: some View {
        VStack(alignment: .leading, spacing: Timora.Spacing.m) {
            HStack(alignment: .center, spacing: Timora.Spacing.m) {
                Image(systemName: CertificateKind.icon(for: request.text))
                    .font(.system(size: 15, weight: .semibold))
                    .foregroundStyle(Timora.Color.ink)
                    .frame(width: 34, height: 34)
                    .background(Timora.Color.surfaceMuted, in: RoundedRectangle(cornerRadius: Timora.Radius.small, style: .continuous))
                VStack(alignment: .leading, spacing: 2) {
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
                CertificateStatusPill(stage: request.stage)
            }
            CertificateProgressBar(stage: request.stage)
        }
        .padding(Timora.Spacing.l)
        .timoraCard(radius: Timora.Radius.medium)
        .accessibilityElement(children: .combine)
    }
}

/// Статус справки: один вид везде (список, экран заявки) — значок и название цветом этапа на мягкой подложке.
struct CertificateStatusPill: View {
    let stage: CertificateStage

    var body: some View {
        Label(stage.title, systemImage: stage.icon)
            .labelStyle(.titleAndIcon)
            .font(Timora.Font.custom(11.5, .semibold))
            .foregroundStyle(stage.tint)
            .padding(.horizontal, Timora.Spacing.m)
            .frame(height: 26)
            .background(stage.tint.opacity(0.13), in: Capsule())
            .lineLimit(1)
            .fixedSize()
    }
}

/// Три деления: подана → принята в обработку → готова (выданная — тоже все три). Заполняются с анимацией.
struct CertificateProgressBar: View {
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

/// Этап заявки. Приходит с сервера (там же, где и в мини-аппах), иначе — по тексту статуса.
enum CertificateStage: String, CaseIterable {
    case submitted, processing, ready, issued, rejected

    /// Три этапа, которые видит студент (просьба владельца 29.09): подана → принята в обработку → готова.
    static let steps: [CertificateStage] = [.submitted, .processing, .ready]

    /// Этапы на экране справки: выданная проходит те же три шага, отклонённая — два.
    static func timeline(for stage: CertificateStage) -> [CertificateStage] {
        switch stage {
        case .rejected: return [.submitted, .rejected]
        case .issued: return [.submitted, .processing, .issued]
        default: return steps
        }
    }

    /// Номер деления на шкале; выданная — последнее, отклонённая — первое, но красное.
    var step: Int { self == .issued ? Self.steps.count - 1 : Self.steps.firstIndex(of: self) ?? 0 }

    var title: String {
        switch self {
        case .submitted: return "Подана"
        case .processing: return "Принята в обработку"
        case .ready: return "Готова"
        case .issued: return "Выдана"
        case .rejected: return "Отклонена"
        }
    }

    var detail: String {
        switch self {
        case .submitted: return "Заявка ушла в ЭИОС — скоро её примут в обработку"
        case .processing: return "Справку оформляют и подписывают"
        case .ready: return "Справка готова — можно забирать, возьмите студенческий"
        case .issued: return "Справку уже забрали"
        case .rejected: return "Причину уточните в дирекции института или закажите заново"
        }
    }

    var shortTitle: String { title }

    var icon: String {
        switch self {
        case .submitted: return "paperplane.fill"
        case .processing: return "gearshape.2.fill"
        case .ready: return "checkmark.seal.fill"
        case .issued: return "hand.thumbsup.fill"
        case .rejected: return "xmark"
        }
    }

    var tint: Color {
        switch self {
        case .rejected: return Timora.Color.critical
        case .ready, .issued: return Timora.Color.positive
        case .processing: return Timora.Color.warning
        case .submitted: return Timora.Color.ink
        }
    }

    var badgeStyle: TimoraBadge.Style {
        switch self {
        case .submitted: return .neutral
        case .processing: return .warning
        case .ready, .issued: return .positive
        case .rejected: return .critical
        }
    }
}

extension CertificateRequest {
    var stage: CertificateStage {
        if let known = CertificateStage(rawValue: stageCode) { return known }
        let value = status.lowercased().replacingOccurrences(of: "ё", with: "е")
        if ["отклон", "отказ", "отмен"].contains(where: value.contains) { return .rejected }
        if ["выдан", "получен", "вручен"].contains(where: value.contains) { return .issued }
        if (value.contains("готов") && !value.contains("подготов")) || value.contains("подписан") { return .ready }
        if ["обработ", "работе", "рассмотр", "подготов", "подпис"].contains(where: value.contains) { return .processing }
        return .submitted
    }

    var subtitle: String {
        var parts: [String] = []
        if !created.isEmpty { parts.append("от \(created)") }
        if let copies = Int(amount), copies > 1 { parts.append("\(copies) экз.") }
        return parts.isEmpty ? status : parts.joined(separator: " · ")
    }
}

/// Иконки и подсказки к видам справок ЭИОС.
enum CertificateKind {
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
