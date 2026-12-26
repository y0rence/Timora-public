import SwiftUI

/// Аудитория пары на плане этажа. Если у пары две подгруппы в разных кабинетах, сверху переключатель
/// «Подгруппа 1 / Подгруппа 2»: план перелистывается на нужный корпус и этаж.
struct RoomPlanSheet: View {
    struct Choice: Identifiable {
        let id: Int
        let title: String
        let room: String
        let detail: String
    }

    let lesson: Lesson
    @EnvironmentObject private var router: TimoraRouter
    @Environment(\.dismiss) private var dismiss

    @State private var choiceIndex = 0
    @State private var floorOverride: Int?
    @State private var zoom: CGFloat = 1
    @State private var baseZoom: CGFloat = 1
    @State private var pan: CGSize = .zero
    @State private var basePan: CGSize = .zero
    @State private var canvasSize: CGSize = .zero

    private var choices: [Choice] {
        let parts = lesson.subgroupParts.filter { !$0.room.trimmingCharacters(in: .whitespaces).isEmpty }
        if parts.isEmpty {
            return [Choice(id: 0, title: lesson.name, room: lesson.roomText, detail: lesson.teacherText)]
        }
        return parts.enumerated().map { index, part in
            Choice(id: index,
                   title: part.subgroup.isEmpty ? "Подгруппа \(index + 1)" : part.subgroup,
                   room: part.room,
                   detail: part.teachers.joined(separator: ", "))
        }
    }

    private var choice: Choice { choices[min(choiceIndex, choices.count - 1)] }
    private var location: RoomLocation? { CampusPlans.locate(choice.room) }
    private var parsed: (room: String, building: Int?)? { CampusPlans.parse(room: choice.room) }

    private var displayedPlan: FloorPlan? {
        guard let location else { return nil }
        if let floorOverride, let other = CampusPlans.plan(building: location.plan.building, floor: floorOverride) {
            return other
        }
        return location.plan
    }

    var body: some View {
        VStack(spacing: Timora.Spacing.m) {
            header
            if choices.count > 1 { subgroupSwitch }
            if let plan = displayedPlan, let location {
                floorStrip(building: plan.building, target: location.plan.floor, shown: plan.floor)
                planCard(plan, highlight: plan.id == location.plan.id ? location.room : nil)
                footer(plan: plan, location: location)
            } else {
                unavailable
            }
        }
        .padding(.horizontal, Timora.Spacing.l)
        .padding(.top, Timora.Spacing.l)
        .padding(.bottom, Timora.Spacing.m)
        .background(Timora.Color.background.ignoresSafeArea())
        .presentationDragIndicator(.visible)
        .presentationDetents([.large])
        .onChange(of: choiceIndex) { _, _ in
            floorOverride = nil
            resetView(animated: true)
        }
    }

    // MARK: шапка и переключатели

    private var header: some View {
        HStack(alignment: .firstTextBaseline) {
            VStack(alignment: .leading, spacing: 2) {
                Text("Карта")
                    .font(Timora.Font.custom(26, .bold))
                    .foregroundStyle(Timora.Color.ink)
                Text(Tr.subject(lesson.name))
                    .font(Timora.Font.caption)
                    .foregroundStyle(Timora.Color.inkSecondary)
                    .lineLimit(1)
            }
            Spacer()
            Button { dismiss() } label: {
                Image(systemName: "xmark")
                    .font(.system(size: 14, weight: .bold))
                    .foregroundStyle(Timora.Color.ink)
                    .frame(width: 34, height: 34)
                    .background(Timora.Color.surfaceMuted, in: Circle())
            }
            .buttonStyle(.plain)
            .accessibilityLabel("Закрыть")
        }
    }

    private var subgroupSwitch: some View {
        HStack(spacing: 4) {
            ForEach(choices) { item in
                let selected = item.id == choiceIndex
                Button {
                    UIImpactFeedbackGenerator(style: .light).impactOccurred()
                    withAnimation(.spring(response: 0.32, dampingFraction: 0.85)) { choiceIndex = item.id }
                } label: {
                    VStack(spacing: 1) {
                        Text(item.title)
                            .font(Timora.Font.custom(13.5, .semibold))
                        Text("ауд. \(item.room)")
                            .font(Timora.Font.custom(11, .regular))
                            .opacity(0.75)
                    }
                    .foregroundStyle(selected ? Timora.Color.onInk : Timora.Color.ink)
                    .frame(maxWidth: .infinity)
                    .padding(.vertical, 8)
                    .background(selected ? Timora.Color.ink : Color.clear, in: RoundedRectangle(cornerRadius: 14, style: .continuous))
                    .contentShape(Rectangle())
                }
                .buttonStyle(.plain)
            }
        }
        .padding(4)
        .background(Timora.Color.surfaceMuted, in: RoundedRectangle(cornerRadius: 18, style: .continuous))
    }

    private func floorStrip(building: Int, target: Int, shown: Int) -> some View {
        HStack(spacing: Timora.Spacing.s) {
            Text("Корпус \(building)")
                .font(Timora.Font.captionStrong)
                .foregroundStyle(Timora.Color.inkSecondary)
            Spacer(minLength: 0)
            ForEach(CampusPlans.floors(of: building)) { plan in
                let selected = plan.floor == shown
                Button {
                    withAnimation(.spring(response: 0.3, dampingFraction: 0.85)) { floorOverride = plan.floor }
                    resetView(animated: true)
                } label: {
                    ZStack(alignment: .topTrailing) {
                        Text("\(plan.floor)")
                            .font(Timora.Font.custom(14, .bold))
                            .foregroundStyle(selected ? Timora.Color.onInk : Timora.Color.ink)
                            .frame(width: 34, height: 34)
                            .background(selected ? Timora.Color.ink : Timora.Color.surface, in: Circle())
                            .overlay(Circle().stroke(Timora.Color.border, lineWidth: selected ? 0 : 1))
                        if plan.floor == target {
                            Circle().fill(Timora.Color.positive).frame(width: 9, height: 9)
                                .overlay(Circle().stroke(Timora.Color.background, lineWidth: 1.5))
                        }
                    }
                }
                .buttonStyle(.plain)
                .accessibilityLabel("Этаж \(plan.floor)")
            }
        }
    }

    // MARK: план

    private func planCard(_ plan: FloorPlan, highlight: PlanRoom?) -> some View {
        GeometryReader { proxy in
            ZStack(alignment: .bottomTrailing) {
                Canvas { context, size in
                    draw(plan: plan, highlight: highlight, in: &context, size: size)
                }
                .drawingGroup()
                if let highlight {
                    // Пульсация — отдельный лёгкий слой: план при этом не перерисовывается каждый кадр.
                    TimelineView(.animation(minimumInterval: 1 / 24)) { timeline in
                        Canvas { context, size in
                            drawPulse(room: highlight, plan: plan, in: &context, size: size,
                                      time: timeline.date.timeIntervalSinceReferenceDate)
                        }
                    }
                    .allowsHitTesting(false)
                }
                Color.clear
                    .contentShape(Rectangle())
                    .gesture(planGesture)
                    .onTapGesture(count: 2) { toggleZoom(plan: plan, room: highlight) }

                zoomControls(plan: plan, highlight: highlight)
            }
            .onAppear { canvasSize = proxy.size; focus(plan: plan, room: highlight, animated: false) }
            .onChange(of: proxy.size) { _, size in canvasSize = size }
            .onChange(of: plan.id) { _, _ in focus(plan: plan, room: highlight, animated: true) }
        }
        .frame(maxHeight: .infinity)
        .background(Timora.Color.surface, in: RoundedRectangle(cornerRadius: 26, style: .continuous))
        .overlay(RoundedRectangle(cornerRadius: 26, style: .continuous).stroke(Timora.Color.border, lineWidth: 1))
        .clipShape(RoundedRectangle(cornerRadius: 26, style: .continuous))
    }

    private var planGesture: some Gesture {
        SimultaneousGesture(
            DragGesture(minimumDistance: 2)
                .onChanged { value in
                    pan = clamped(CGSize(width: basePan.width + value.translation.width,
                                         height: basePan.height + value.translation.height))
                }
                .onEnded { value in
                    // Лёгкая инерция: отпустили на ходу — план доезжает.
                    let carried = clamped(CGSize(width: pan.width + value.velocity.width * 0.12,
                                                 height: pan.height + value.velocity.height * 0.12))
                    withAnimation(.easeOut(duration: 0.35)) { pan = carried }
                    basePan = carried
                },
            MagnifyGesture()
                .onChanged { value in zoom = min(6, max(0.8, baseZoom * value.magnification)) }
                .onEnded { _ in baseZoom = zoom }
        )
    }

    /// Не даём унести план за экран: хотя бы четверть его всегда на виду.
    private func clamped(_ offset: CGSize) -> CGSize {
        guard let plan = displayedPlan, canvasSize.width > 0 else { return offset }
        let scale = fitScale(plan: plan, size: canvasSize) * zoom
        let limitX = (plan.size.width * scale + canvasSize.width) / 2 - canvasSize.width * 0.25
        let limitY = (plan.size.height * scale + canvasSize.height) / 2 - canvasSize.height * 0.25
        return CGSize(width: min(limitX, max(-limitX, offset.width)), height: min(limitY, max(-limitY, offset.height)))
    }

    private func zoomControls(plan: FloorPlan, highlight: PlanRoom?) -> some View {
        VStack(spacing: 8) {
            if highlight != nil {
                roundButton("scope") { focus(plan: plan, room: highlight, animated: true) }
            }
            roundButton("plus") { setZoom(zoom * 1.4) }
            roundButton("minus") { setZoom(zoom / 1.4) }
        }
        .padding(12)
    }

    private func roundButton(_ icon: String, action: @escaping () -> Void) -> some View {
        Button(action: action) {
            Image(systemName: icon)
                .font(.system(size: 14, weight: .bold))
                .foregroundStyle(Timora.Color.ink)
                .frame(width: 36, height: 36)
                .background(.ultraThinMaterial, in: Circle())
                .overlay(Circle().stroke(Timora.Color.border, lineWidth: 1))
        }
        .buttonStyle(.plain)
    }

    private func setZoom(_ value: CGFloat) {
        withAnimation(.easeOut(duration: 0.2)) {
            zoom = min(6, max(0.8, value))
            baseZoom = zoom
        }
    }

    private func resetView(animated: Bool) {
        let apply = { zoom = 1; baseZoom = 1; pan = .zero; basePan = .zero }
        if animated { withAnimation(.spring(response: 0.4, dampingFraction: 0.85), apply) } else { apply() }
        if let plan = displayedPlan, let room = location?.plan.id == plan.id ? location?.room : nil {
            DispatchQueue.main.async { focus(plan: plan, room: room, animated: animated) }
        }
    }

    /// Центрирует аудиторию и приближает так, чтобы рядом были видны соседние кабинеты.
    private func focus(plan: FloorPlan, room: PlanRoom?, animated: Bool, minimumZoom: CGFloat = 1.15) {
        guard let room, canvasSize.width > 0 else {
            if animated { withAnimation(.spring(response: 0.4, dampingFraction: 0.85)) { zoom = 1; baseZoom = 1; pan = .zero; basePan = .zero } }
            else { zoom = 1; baseZoom = 1; pan = .zero; basePan = .zero }
            return
        }
        let fit = fitScale(plan: plan, size: canvasSize)
        let target = min(2.6, max(minimumZoom, 260 / max(room.rect.width, room.rect.height) / fit))
        let offset = CGSize(width: -(room.rect.midX - plan.size.width / 2) * fit * target,
                            height: -(room.rect.midY - plan.size.height / 2) * fit * target)
        let apply = { zoom = target; baseZoom = target; pan = offset; basePan = offset }
        if animated { withAnimation(.spring(response: 0.5, dampingFraction: 0.86), apply) } else { apply() }
    }

    private func fitScale(plan: FloorPlan, size: CGSize) -> CGFloat {
        min(size.width / plan.size.width, size.height / plan.size.height) * 0.94
    }

    // MARK: отрисовка

    private func transform(plan: FloorPlan, size: CGSize) -> (origin: CGPoint, scale: CGFloat) {
        let scale = fitScale(plan: plan, size: size) * zoom
        let origin = CGPoint(x: (size.width - plan.size.width * scale) / 2 + pan.width,
                             y: (size.height - plan.size.height * scale) / 2 + pan.height)
        return (origin, scale)
    }

    private func draw(plan: FloorPlan, highlight: PlanRoom?, in context: inout GraphicsContext, size: CGSize) {
        let (origin, scale) = transform(plan: plan, size: size)
        context.translateBy(x: origin.x, y: origin.y)
        context.scaleBy(x: scale, y: scale)

        let line = Timora.Color.border
        let roomFill = Timora.Color.background
        let softFill = Timora.Color.surfaceMuted
        let corridorFill = Timora.Color.surfaceMuted.opacity(0.55)

        for polygon in plan.corridors {
            var path = Path()
            path.move(to: polygon[0])
            for point in polygon.dropFirst() { path.addLine(to: point) }
            path.closeSubpath()
            context.fill(path, with: .color(corridorFill))
        }

        for room in plan.rooms {
            let isTarget = highlight?.id == room.id
            let rect = room.rect.insetBy(dx: 0.9, dy: 0.9)
            let shape = Path(roundedRect: rect, cornerRadius: min(5, min(rect.width, rect.height) / 4))
            if isTarget {
                context.fill(shape, with: .color(Timora.Color.ink))
            } else {
                context.fill(shape, with: .color(room.kind == .classroom ? roomFill : softFill))
                context.stroke(shape, with: .color(line), lineWidth: 0.8)
            }
            if room.isStairs {
                drawStairs(in: rect, context: &context)
            } else {
                drawLabel(room, target: isTarget, in: &context)
            }
        }

        if let room = highlight {
            let outline = Path(roundedRect: room.rect.insetBy(dx: -2.5, dy: -2.5), cornerRadius: 7)
            context.stroke(outline, with: .color(Timora.Color.ink.opacity(0.9)), lineWidth: 1.6)
        }
    }

    /// Эмблема лестницы (по образцу владельца): человек бежит вверх по ступеням, всё контуром и в цвете чернил.
    private func drawStairs(in rect: CGRect, context: inout GraphicsContext) {
        // Эмблема нарисована в координатах 512×512; берём рабочую область 70…440 × 60…465.
        let source = CGRect(x: 70, y: 60, width: 370, height: 405)
        let side = min(rect.width, rect.height) * 0.86
        let k = min(side / source.width, side / source.height)
        let originX = rect.midX - source.width * k / 2
        let originY = rect.midY - source.height * k / 2
        func point(_ x: CGFloat, _ y: CGFloat) -> CGPoint {
            CGPoint(x: originX + (x - source.minX) * k, y: originY + (y - source.minY) * k)
        }
        let ink = Timora.Color.ink
        let stroke = max(0.7, 18 * k)

        // ступени
        var steps = Path()
        steps.move(to: point(80, 455))
        for (x, y) in [(80, 390), (195, 390), (195, 317), (315, 317), (315, 245), (432, 245)] {
            steps.addLine(to: point(CGFloat(x), CGFloat(y)))
        }
        context.stroke(steps, with: .color(ink),
                       style: StrokeStyle(lineWidth: stroke, lineCap: .round, lineJoin: .round))

        // человек: конечности — контур (толстая линия чернил с «просветом» внутри), голова — кольцо
        let limbs: [[(CGFloat, CGFloat)]] = [
            [(232, 140), (240, 210)],                 // корпус
            [(232, 165), (292, 140)],                 // рука вперёд
            [(228, 170), (165, 190)],                 // рука назад
            [(238, 205), (195, 235), (145, 272)],     // нога назад
            [(246, 205), (268, 250), (278, 278)],     // нога вперёд
        ]
        let hole = Timora.Color.background
        for limb in limbs {
            var path = Path()
            path.move(to: point(limb[0].0, limb[0].1))
            for item in limb.dropFirst() { path.addLine(to: point(item.0, item.1)) }
            context.stroke(path, with: .color(ink),
                           style: StrokeStyle(lineWidth: stroke * 2.5, lineCap: .round, lineJoin: .round))
        }
        for limb in limbs {
            var path = Path()
            path.move(to: point(limb[0].0, limb[0].1))
            for item in limb.dropFirst() { path.addLine(to: point(item.0, item.1)) }
            context.stroke(path, with: .color(hole),
                           style: StrokeStyle(lineWidth: stroke * 0.95, lineCap: .round, lineJoin: .round))
        }
        let head = Path(ellipseIn: CGRect(x: point(233, 100).x - 38 * k, y: point(233, 100).y - 38 * k,
                                          width: 76 * k, height: 76 * k))
        context.fill(head, with: .color(hole))
        context.stroke(head, with: .color(ink), lineWidth: stroke)
    }

    private func drawPulse(room: PlanRoom, plan: FloorPlan, in context: inout GraphicsContext, size: CGSize, time: TimeInterval) {
        let (origin, scale) = transform(plan: plan, size: size)
        context.translateBy(x: origin.x, y: origin.y)
        context.scaleBy(x: scale, y: scale)
        let phase = time.truncatingRemainder(dividingBy: 2.0) / 2.0
        let grow = 4 + 18 * phase
        let ring = Path(roundedRect: room.rect.insetBy(dx: -grow, dy: -grow), cornerRadius: 7 + grow)
        context.stroke(ring, with: .color(Timora.Color.ink.opacity(0.35 * (1 - phase))), lineWidth: 2)
    }

    private func drawLabel(_ room: PlanRoom, target: Bool, in context: inout GraphicsContext) {
        guard !room.label.isEmpty else { return }
        let chars = CGFloat(max(1, room.label.count))
        let font = max(4, min(room.rect.height * 0.4, room.rect.width / (chars * 0.62), 17))
        let color: Color = target ? Timora.Color.onInk
            : (room.kind == .classroom ? Timora.Color.ink : Timora.Color.inkTertiary)
        let label = Text(room.label)
            .font(.system(size: font, weight: target ? .bold : .semibold, design: .rounded))
            .foregroundColor(color)
        context.draw(label, at: CGPoint(x: room.rect.midX, y: room.rect.midY), anchor: .center)
    }

    /// Двойное касание: приблизить к аудитории (или к центру), повторно — вернуть весь этаж.
    private func toggleZoom(plan: FloorPlan, room: PlanRoom?) {
        if zoom > 1.3 {
            withAnimation(.spring(response: 0.4, dampingFraction: 0.86)) { zoom = 1; baseZoom = 1; pan = .zero; basePan = .zero }
        } else {
            focus(plan: plan, room: room, animated: true, minimumZoom: 2.0)
        }
    }

    // MARK: подпись под планом

    private func footer(plan: FloorPlan, location: RoomLocation) -> some View {
        HStack(spacing: Timora.Spacing.m) {
            Image(systemName: "mappin.and.ellipse")
                .font(.system(size: 15, weight: .semibold))
                .foregroundStyle(Timora.Color.ink)
                .frame(width: 36, height: 36)
                .background(Timora.Color.surfaceMuted, in: Circle())
            VStack(alignment: .leading, spacing: 2) {
                Text("Аудитория \(parsed?.room ?? choice.room) · корпус \(location.plan.building) · этаж \(location.plan.floor)")
                    .font(Timora.Font.custom(14, .semibold))
                    .foregroundStyle(Timora.Color.ink)
                if location.room == nil {
                    Text("Точное место на плане не размечено, показан этаж")
                        .font(Timora.Font.caption)
                        .foregroundStyle(Timora.Color.inkSecondary)
                } else if !choice.detail.isEmpty {
                    Text(Tr.person(choice.detail))
                        .font(Timora.Font.caption)
                        .foregroundStyle(Timora.Color.inkSecondary)
                        .lineLimit(1)
                }
            }
            Spacer(minLength: 0)
        }
        .padding(Timora.Spacing.m)
        .frame(maxWidth: .infinity, alignment: .leading)
        .background(Timora.Color.surface, in: RoundedRectangle(cornerRadius: 20, style: .continuous))
        .overlay(RoundedRectangle(cornerRadius: 20, style: .continuous).stroke(Timora.Color.border, lineWidth: 1))
    }

    private var unavailable: some View {
        VStack(spacing: Timora.Spacing.m) {
            Spacer()
            Image(systemName: "map")
                .font(.system(size: 34))
                .foregroundStyle(Timora.Color.inkTertiary)
            Text("Плана для этой аудитории пока нет")
                .font(Timora.Font.custom(16, .semibold))
                .foregroundStyle(Timora.Color.ink)
            Text("Планы этажей есть для корпусов 1, 3 и 5 СибГУТИ. Корпус на городской карте можно открыть отдельно.")
                .font(Timora.Font.caption)
                .foregroundStyle(Timora.Color.inkSecondary)
                .multilineTextAlignment(.center)
            Button {
                dismiss()
                router.showsMap = true
            } label: {
                Label("Открыть карту города", systemImage: "map")
                    .font(Timora.Font.captionStrong)
                    .foregroundStyle(Timora.Color.onInk)
                    .padding(.horizontal, Timora.Spacing.l)
                    .frame(height: 40)
                    .background(Timora.Color.ink, in: Capsule())
            }
            .buttonStyle(.plain)
            Spacer()
        }
        .frame(maxWidth: .infinity)
    }
}
