import SwiftUI

/// Статус заявки: подана → принята в обработку → готова (выдана или отклонена). Этапы заполняются
/// по очереди, текущий — пульсирует. Потяните вниз — статус перечитается из ЭИОС.
struct CertificateStatusView: View {
    let requestID: String
    let fallback: CertificateRequest
    var justOrdered = false

    @Environment(AppStore.self) private var store
    @State private var revealed = -1

    /// Живая заявка из списка: после обновления статус меняется прямо на экране.
    private var request: CertificateRequest { store.certificates.first { $0.id == requestID } ?? fallback }
    private var stage: CertificateStage { request.stage }

    var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 0) {
                header
                    .padding(.top, Timora.Spacing.s)

                TimoraSectionTitle(title: "Где сейчас справка")
                    .padding(.top, Timora.Spacing.xxl)
                    .padding(.bottom, Timora.Spacing.m)

                VStack(spacing: 0) {
                    ForEach(Array(timeline.enumerated()), id: \.element) { index, step in
                        StageRow(
                            stage: step,
                            state: state(of: index),
                            isLast: index == timeline.count - 1,
                            lineFilled: revealed > index
                        )
                    }
                }
                .padding(Timora.Spacing.l)
                .frame(maxWidth: .infinity, alignment: .leading)
                .timoraCard(radius: Timora.Radius.card)

                if !request.status.isEmpty {
                    Text("Статус в ЭИОС: «\(request.status)»\(request.updated.isEmpty ? "" : " · обновлён \(request.updated)")")
                        .font(Timora.Font.caption)
                        .foregroundStyle(Timora.Color.inkTertiary)
                        .padding(.top, Timora.Spacing.l)
                }
                Text("Потяните вниз, чтобы проверить статус ещё раз.")
                    .font(Timora.Font.caption)
                    .foregroundStyle(Timora.Color.inkTertiary)
                    .padding(.top, Timora.Spacing.xs)
            }
            .timoraScreenPadding()
            .padding(.bottom, Timora.Spacing.xxl)
        }
        .refreshable { await store.timoraLoadCertificates(force: true) }
        .timoraScreenBackground()
        .navigationTitle("Справка")
        .navigationBarTitleDisplayMode(.inline)
        .task(id: stage) { await reveal() }
    }

    /// Отклонённая заявка — две точки: подана и отклонена; выданная — подана, в обработке, выдана.
    private var timeline: [CertificateStage] { CertificateStage.timeline(for: stage) }

    private var currentIndex: Int { timeline.firstIndex(of: stage) ?? 0 }

    private func state(of index: Int) -> StageRow.State {
        guard index <= revealed else { return .pending }
        return index == currentIndex ? .current : .done
    }

    /// Этапы загораются по очереди — видно, как заявка продвинулась.
    private func reveal() async {
        revealed = -1
        await Self.revealStages(
            currentIndex: currentIndex,
            firstDelay: justOrdered ? .milliseconds(250) : .milliseconds(120),
            celebrate: stage == .ready,
            setRevealed: { index in
                withAnimation(.spring(response: 0.45, dampingFraction: 0.75)) { revealed = index }
            },
            sleep: { try await Task.sleep(for: $0) },
            successHaptic: { UINotificationFeedbackGenerator().notificationOccurred(.success) }
        )
    }

    /// Последовательное «зажигание» этапов (IOS-094): отмена (экран исчез или статус сменился
    /// при потягивании вниз — `.task(id: stage)` перезапускает задачу) прекращает анимацию.
    /// Хаптик успеха подаётся, только если цикл дошёл до конца без отмены. Раньше `try?`
    /// скрывал отмену: этапы продолжали переключаться, и хаптик повторялся.
    @MainActor
    static func revealStages(
        currentIndex: Int,
        firstDelay: Duration,
        celebrate: Bool,
        setRevealed: (Int) -> Void,
        sleep: (Duration) async throws -> Void,
        successHaptic: () -> Void
    ) async {
        for index in 0...currentIndex {
            do { try await sleep(index == 0 ? firstDelay : .milliseconds(220)) }
            catch { return }
            guard !Task.isCancelled else { return }
            setRevealed(index)
        }
        if celebrate { successHaptic() }
    }

    private var header: some View {
        VStack(alignment: .leading, spacing: Timora.Spacing.s) {
            HStack(alignment: .top) {
                TimoraOverline(text: "Справка")
                Spacer()
                TimoraBadge(text: stage.shortTitle.uppercased(), style: stage.badgeStyle)
            }
            Text(request.text)
                .font(Timora.Font.cardTitle)
                .foregroundStyle(Timora.Color.ink)
                .fixedSize(horizontal: false, vertical: true)
            HStack(spacing: Timora.Spacing.l) {
                if !request.created.isEmpty { fact("calendar", "от \(request.created)") }
                if let copies = Int(request.amount), copies > 0 { fact("doc.on.doc", "\(copies) экз.") }
            }
            Text(stage.detail)
                .font(Timora.Font.callout)
                .foregroundStyle(stage == .rejected ? Timora.Color.critical : Timora.Color.inkSecondary)
                .padding(.top, Timora.Spacing.xs)
        }
        .padding(Timora.Spacing.xl)
        .frame(maxWidth: .infinity, alignment: .leading)
        .timoraCard(radius: Timora.Radius.hero, shadow: true)
    }

    private func fact(_ icon: String, _ text: String) -> some View {
        Label(text, systemImage: icon)
            .font(Timora.Font.caption)
            .foregroundStyle(Timora.Color.inkSecondary)
    }
}

private struct StageRow: View {
    enum State { case done, current, pending }

    let stage: CertificateStage
    let state: State
    let isLast: Bool
    let lineFilled: Bool

    @SwiftUI.State private var pulse = false

    private var tint: Color { stage == .rejected ? Timora.Color.critical : state == .pending ? Timora.Color.border : stage.tintForTimeline }

    var body: some View {
        HStack(alignment: .top, spacing: Timora.Spacing.l) {
            VStack(spacing: 0) {
                ZStack {
                    if state == .current, stage != .issued {
                        Circle()
                            .stroke(tint.opacity(0.35), lineWidth: 3)
                            .frame(width: 34, height: 34)
                            .scaleEffect(pulse ? 1.25 : 0.9)
                            .opacity(pulse ? 0 : 1)
                    }
                    Circle()
                        .fill(state == .pending ? Timora.Color.surfaceMuted : tint)
                        .frame(width: 30, height: 30)
                    Image(systemName: stage.icon)
                        .font(.system(size: 13, weight: .bold))
                        .foregroundStyle(state == .pending ? Timora.Color.inkTertiary : .white)
                        .symbolEffect(.bounce, value: state == .current)
                }
                .frame(width: 36, height: 36)
                if !isLast {
                    ZStack(alignment: .top) {
                        Capsule().fill(Timora.Color.border)
                        Capsule().fill(tint.opacity(0.6)).frame(height: lineFilled ? 30 : 0)
                    }
                    .frame(width: 2.5, height: 30)
                }
            }

            VStack(alignment: .leading, spacing: 2.5) {
                Text(stage.title)
                    .font(state == .current ? Timora.Font.headline : Timora.Font.callout)
                    .foregroundStyle(state == .pending ? Timora.Color.inkTertiary : Timora.Color.ink)
                if state == .current {
                    Text("Сейчас здесь")
                        .font(Timora.Font.captionStrong)
                        .foregroundStyle(tint)
                        .transition(.opacity.combined(with: .move(edge: .leading)))
                }
            }
            .padding(.top, 7)

            Spacer(minLength: 0)
        }
        .onChange(of: state) { _, value in startPulse(value) }
        .onAppear { startPulse(state) }
        .accessibilityElement(children: .combine)
        .accessibilityValue(state == .current ? "текущий этап" : state == .done ? "пройден" : "впереди")
    }

    private func startPulse(_ value: State) {
        guard value == .current else { pulse = false; return }
        withAnimation(.easeOut(duration: 1.4).repeatForever(autoreverses: false)) { pulse = true }
    }
}

private extension CertificateStage {
    /// На шкале пройденные этапы — цветом итога: зелёным, если справка готова.
    var tintForTimeline: Color { self == .processing ? Timora.Color.warning : self == .submitted ? Timora.Color.ink : tint }
}
