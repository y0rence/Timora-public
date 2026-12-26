import SwiftUI
import UIKit

enum Holiday: String, Identifiable, CaseIterable {
    case newyear, easter, halloween

    static let all = allCases
    var id: String { rawValue }

    var title: String {
        switch self {
        case .newyear: "Новый год"
        case .easter: "Пасха"
        case .halloween: "Хэллоуин"
        }
    }

    var icon: String {
        switch self {
        case .newyear: "🎄"
        case .easter: "🥚"
        case .halloween: "🎃"
        }
    }

    /// Orthodox Easter is computed in the Julian calendar, then converted to Gregorian.
    static func orthodoxEaster(_ year: Int) -> DateComponents {
        let d = (19 * (year % 19) + 15) % 30
        let e = (2 * (year % 4) + 4 * (year % 7) - d + 34) % 7
        let count = d + e + 114
        let calendar = Calendar(identifier: .gregorian)
        let julian = calendar.date(from: DateComponents(year: year, month: count / 31, day: count % 31 + 1))!
        let offset = year / 100 - year / 400 - 2
        let gregorian = calendar.date(byAdding: .day, value: offset, to: julian)!
        return calendar.dateComponents([.year, .month, .day], from: gregorian)
    }

    /// The New Year window is indexed by the year of January 1.
    func window(in year: Int, calendar: Calendar) -> ClosedRange<Date> {
        switch self {
        case .newyear:
            let start = calendar.date(from: DateComponents(year: year - 1, month: 11, day: 25))!
            let end = calendar.date(from: DateComponents(year: year, month: 1, day: 12))!
            return start...end
        case .easter, .halloween:
            let components = self == .easter ? Self.orthodoxEaster(year) : DateComponents(year: year, month: 10, day: 31)
            let date = calendar.date(from: components)!
            return calendar.date(byAdding: .day, value: -7, to: date)!...calendar.date(byAdding: .day, value: 5, to: date)!
        }
    }
}

enum HolidayCalendar {
    static let enabledKey = "timora.holiday.on"
    static let modeKey = "timora.holiday.mode"
    static let pickKey = "timora.holiday.pick"
    static let enabledByDefault = true

    struct Active: Equatable {
        let holiday: Holiday
        let until: Date?
    }

    struct Snapshot: Equatable {
        struct Upcoming: Equatable {
            let holiday: Holiday
            let from: Date
        }

        let active: Active?
        let upcoming: Upcoming?
        let nextTransition: Date?
        let timeZone: TimeZone

        func selected(on: Bool, mode: String, pick: String) -> Holiday? {
            guard on else { return nil }
            if mode == "manual", let holiday = Holiday(rawValue: pick) { return holiday }
            return active?.holiday
        }

        func dateLabel(_ date: Date) -> String {
            let formatter = DateFormatter()
            formatter.locale = Tr.locale
            formatter.calendar = Calendar(identifier: .gregorian)
            formatter.timeZone = timeZone
            formatter.setLocalizedDateFormatFromTemplate("dMMMM")
            return formatter.string(from: date)
        }
    }

    /// Use the device's civil date, independently of the university schedule time zone.
    static func snapshot(at now: Date = .timoraNow, timeZone: TimeZone = NSTimeZone.system) -> Snapshot {
        var calendar = Calendar(identifier: .gregorian)
        calendar.timeZone = timeZone
        let day = calendar.startOfDay(for: now)
        let year = calendar.component(.year, from: day)

        var active: Active?
        var upcoming: Snapshot.Upcoming?
        for holiday in Holiday.all {
            for year in year...(year + 2) {
                let dates = holiday.window(in: year, calendar: calendar)
                if dates.contains(day) {
                    active = Active(holiday: holiday, until: dates.upperBound)
                } else if dates.lowerBound > day && (upcoming.map { dates.lowerBound < $0.from } ?? true) {
                    upcoming = Snapshot.Upcoming(holiday: holiday, from: dates.lowerBound)
                }
            }
        }

        let end = active?.until.flatMap { calendar.date(byAdding: .day, value: 1, to: $0) }
        return Snapshot(active: active, upcoming: upcoming, nextTransition: end ?? upcoming?.from, timeZone: timeZone)
    }

    static func automatic(at now: Date = .timoraNow) -> Active? { snapshot(at: now).active }

    static func selected(on: Bool, mode: String, pick: String, at now: Date = .timoraNow) -> Holiday? {
        snapshot(at: now).selected(on: on, mode: mode, pick: pick)
    }
}

private struct HolidayCalendarKey: EnvironmentKey {
    static let defaultValue = HolidayCalendar.snapshot()
}

private struct CurrentHolidayKey: EnvironmentKey {
    static let defaultValue: Holiday? = nil
}

struct HolidayCalendarMonitor: ViewModifier {
    @AppStorage(HolidayCalendar.enabledKey) private var enabled = HolidayCalendar.enabledByDefault
    @AppStorage(HolidayCalendar.modeKey) private var mode = "auto"
    @AppStorage(HolidayCalendar.pickKey) private var pick = "newyear"
    @Environment(\.scenePhase) private var phase
    @State private var snapshot = HolidayCalendar.snapshot()
    @State private var revision = 0

    private struct Refresh: Equatable {
        let phase: ScenePhase
        let revision: Int
    }

    func body(content: Content) -> some View {
        content
            .environment(\.timoraHolidayCalendar, snapshot)
            .environment(\.timoraCurrentHoliday, snapshot.selected(on: enabled, mode: mode, pick: pick))
            .task(id: Refresh(phase: phase, revision: revision)) {
                guard phase == .active else { return }
                while !Task.isCancelled {
                    let now = Date.timoraNow
                    snapshot = HolidayCalendar.snapshot(at: now)
                    guard let next = snapshot.nextTransition else { return }
                    do {
                        try await Task.sleep(for: .seconds(max(0.1, next.timeIntervalSince(now))))
                    } catch {
                        return
                    }
                }
            }
            .onReceive(NotificationCenter.default.publisher(for: UIApplication.significantTimeChangeNotification)) { _ in
                revision += 1
            }
            .onReceive(NotificationCenter.default.publisher(for: .NSSystemTimeZoneDidChange)) { _ in
                revision += 1
            }
    }
}

private struct HolidayTabKey: EnvironmentKey {
    static let defaultValue: TimoraTab? = nil
}

private struct HolidayVisibleKey: EnvironmentKey {
    static let defaultValue = true
}

extension EnvironmentValues {
    var timoraHolidayCalendar: HolidayCalendar.Snapshot {
        get { self[HolidayCalendarKey.self] }
        set { self[HolidayCalendarKey.self] = newValue }
    }

    var timoraCurrentHoliday: Holiday? {
        get { self[CurrentHolidayKey.self] }
        set { self[CurrentHolidayKey.self] = newValue }
    }

    var timoraHolidayTab: TimoraTab? {
        get { self[HolidayTabKey.self] }
        set { self[HolidayTabKey.self] = newValue }
    }

    var timoraHolidayVisible: Bool {
        get { self[HolidayVisibleKey.self] }
        set { self[HolidayVisibleKey.self] = newValue }
    }
}

private struct HolidayAnimation<Content: View>: View {
    var duration: TimeInterval? = nil
    var enabled = true
    var still: TimeInterval = 0
    var framesPerSecond = 24.0
    @ViewBuilder var content: (TimeInterval) -> Content
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @Environment(\.timoraHolidayVisible) private var visible
    @Environment(\.scenePhase) private var phase
    @State private var started: Date?
    @State private var elapsed: TimeInterval = 0
    @State private var complete = false

    var body: some View {
        let ticking = enabled && visible && phase == .active && !reduceMotion && !complete
        let fps = ProcessInfo.processInfo.isLowPowerModeEnabled ? min(24, framesPerSecond) : framesPerSecond
        TimelineView(.animation(minimumInterval: 1 / fps, paused: !ticking)) { context in
            let time = elapsed + (started.map { max(0, context.date.timeIntervalSince($0)) } ?? 0)
            let end = duration ?? .infinity
            content(reduceMotion || !enabled ? still : complete ? end : min(end, time))
                .onChange(of: time >= end) { _, ended in if ended { complete = true } }
        }
        .onChange(of: ticking, initial: true) { _, active in
            if active {
                started = Date()
            } else if let started {
                elapsed += max(0, Date().timeIntervalSince(started))
                self.started = nil
            }
        }
        .onChange(of: visible) { _, shown in
            if shown {
                elapsed = 0
                started = enabled && phase == .active && !reduceMotion ? Date() : nil
                complete = false
            }
        }
    }
}

private func holidayImage(_ name: String, _ width: CGFloat, _ height: CGFloat) -> some View {
    Group {
        if let image = UIImage(named: "holiday_\(name)") {
            Image(uiImage: image).resizable().scaledToFit()
        }
    }
    .frame(width: width, height: height)
}

struct HolidayHeaderOverlay: View {
    let tab: TimoraTab

    var body: some View {
        GeometryReader { proxy in
            if proxy.size.width >= 56 {
                HolidaySeasonHeader(tab: tab, compact: tab == .schedule && proxy.size.width < 170)
                    .fixedSize()
                    .scaleEffect(tab == .schedule && proxy.size.width < 94 ? 0.72 : 1, anchor: .trailing)
                    .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .trailing)
            }
        }
        .accessibilityHidden(true)
        .allowsHitTesting(false)
    }
}

private struct HolidaySeasonHeader: View {
    let tab: TimoraTab
    var compact = false
    @Environment(\.timoraCurrentHoliday) private var holiday
    @Environment(\.timoraContentWidth) private var width
    @Environment(\.dynamicTypeSize) private var typeSize

    private var wide: Bool { TimoraLayout.isTwoColumn(contentWidth: width) && !compact }

    var body: some View {
        if !typeSize.isAccessibilitySize {
            Group {
                switch (tab, holiday) {
                case (.home, .easter):
                    HStack(spacing: -3) {
                        holidayImage("egg_blue", 22, 29).rotationEffect(.degrees(-17))
                        holidayImage("egg_red", 24, 32).rotationEffect(.degrees(5))
                        holidayImage("egg_gold", 22, 29).rotationEffect(.degrees(15))
                        if wide {
                            holidayImage("egg_blue", 24, 34).rotationEffect(.degrees(-9))
                            holidayImage("egg_red", 22, 29).rotationEffect(.degrees(17))
                        }
                    }
                case (.schedule, .newyear):
                    HStack(alignment: .bottom, spacing: -5) {
                        holidayImage("elf_green", wide ? 30 : 18, wide ? 43 : 29)
                        holidayImage("deer", wide ? 50 : 29, wide ? 45 : 33)
                        holidayImage("gift_wagon", wide ? 48 : 31, wide ? 36 : 26)
                        holidayImage("elf_red", wide ? 30 : 17, wide ? 42 : 25)
                        if wide { holidayImage("snowflake", 20, 20).offset(y: -19) }
                    }
                case (.schedule, .halloween):
                    mummy
                case (.study, .newyear):
                    HStack(alignment: .bottom, spacing: 2) {
                        if wide { holidayImage("snowflake", 25, 25).offset(y: -13) }
                        holidayImage("snowman", wide ? 58 : 42, wide ? 62 : 47)
                        if wide { holidayImage("gift_wagon", 43, 29) }
                    }
                case (.study, .halloween):
                    HStack(alignment: .bottom, spacing: 1) {
                        if wide { holidayImage("pumpkin", 31, 27) }
                        HolidaySkeletonDance()
                            .frame(width: wide ? 74 : 57, height: wide ? 66 : 53)
                        if wide { holidayImage("pumpkin", 24, 22) }
                    }
                default:
                    EmptyView()
                }
            }
            .accessibilityHidden(true)
            .allowsHitTesting(false)
        }
    }

    private var mummy: some View {
        HolidayAnimation(duration: 2.1, still: 2.1) { time in
            let progress = time / 2.1
            let rise = 1 - pow(1 - min(1, progress * 1.5), 3)
            let step = max(0, (progress - 0.55) / 0.45)
            ZStack(alignment: .bottom) {
                holidayImage("sarcophagus", wide ? 46 : 34, wide ? 52 : 40)
                    .offset(x: wide ? -21 : -16)
                holidayImage("mummy", wide ? 39 : 29, wide ? 50 : 37)
                    .offset(x: -15 + step * 27, y: (1 - rise) * 18 - 5 * (rise - step))
                    .opacity(rise)
                holidayImage("pumpkin", wide ? 26 : 19, wide ? 23 : 17).offset(x: 32)
                holidayImage("pumpkin", wide ? 22 : 15, wide ? 19 : 13).offset(x: -35)
                if wide { holidayImage("pumpkin", 24, 23).offset(x: 50) }
            }
            .frame(width: wide ? 132 : 94, height: wide ? 55 : 44)
            .clipped()
        }
    }
}

struct HolidayBaubles: View {
    @Environment(\.timoraContentWidth) private var width

    var body: some View {
        let wide = TimoraLayout.isTwoColumn(contentWidth: width)
        HStack(alignment: .top, spacing: 3) {
            holidayImage("wreath", wide ? 127 : 100, wide ? 34 : 27)
            if wide {
                holidayImage("bauble_gold", 19, 24).offset(y: 5)
                holidayImage("bauble_blue", 19, 23)
            }
        }
        .padding(.trailing, 11)
        .offset(y: -11)
        .allowsHitTesting(false)
        .accessibilityHidden(true)
    }
}

struct HolidayBackdrop: View {
    @Environment(\.timoraHolidayTab) private var tab
    @Environment(\.timoraContentWidth) private var width
    @Environment(\.colorScheme) private var colors
    @Environment(\.timoraCurrentHoliday) private var holiday

    var body: some View {
        if tab == .schedule, holiday == .newyear {
            let wide = TimoraLayout.isTwoColumn(contentWidth: width)
            HolidayAnimation { time in
                Canvas { context, size in
                    for index in 0..<(wide ? 30 : 16) {
                        let seed = Double(index)
                        let y = (seed * 47 + time * (10 + seed.truncatingRemainder(dividingBy: 7))).truncatingRemainder(dividingBy: size.height)
                        let x = ((seed * 61).truncatingRemainder(dividingBy: max(1, size.width - 12))) + sin(time * 0.48 + seed) * 6
                        let radius = 1.2 + seed.truncatingRemainder(dividingBy: 3) * 0.7
                        let opacity = sin(.pi * y / size.height) * (colors == .dark ? 0.45 : 0.36)
                        let snow = colors == .dark ? Color(hex: 0xD2EFFF) : Color(hex: 0x5C97C6)
                        if index.isMultiple(of: 4) {
                            var flake = Path()
                            let arm = radius + 2.5
                            for axis in 0..<3 {
                                let angle = Double(axis) * .pi / 3
                                let dx = cos(angle) * arm
                                let dy = sin(angle) * arm
                                flake.move(to: CGPoint(x: x - dx, y: y - dy))
                                flake.addLine(to: CGPoint(x: x + dx, y: y + dy))
                            }
                            context.stroke(flake, with: .color(snow.opacity(opacity)), style: StrokeStyle(lineWidth: 0.9, lineCap: .round))
                        } else {
                            let dot = Path(ellipseIn: CGRect(x: x, y: y, width: radius, height: radius))
                            context.fill(dot, with: .color(snow.opacity(opacity)))
                        }
                    }
                }
                .frame(height: wide ? 290 : 225)
            }
            .frame(maxHeight: .infinity, alignment: .top)
            .allowsHitTesting(false)
            .accessibilityHidden(true)
        }
    }
}

struct HolidayLessonMarker: View {
    let fraction: Double
    let holiday: Holiday
    var finished = false
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    var body: some View {
        GeometryReader { proxy in
            let point = proxy.size.width * fraction
            let y = proxy.size.height / 2 - 3
            ZStack {
                if holiday == .newyear {
                    HolidaySleigh(moving: !finished && fraction > 0)
                        .position(x: point, y: y)
                } else {
                    HolidayAnimation(enabled: !finished, framesPerSecond: 45) { time in
                        ForEach(0..<3) { index in
                            let i = Double(index)
                            let flap = sin(time * 13 + i * 1.8)
                            let spacing = min(1, max(0.38, (point + 13) / 34))
                            holidayImage("bat", 11 - i, 9)
                                .scaleEffect(x: 1, y: 0.75 + flap * 0.23)
                                .rotationEffect(.degrees(sin(time * 3.6 + i) * 13))
                                .position(x: point - (16 + i * 7) * spacing,
                                          y: y - 4 - i * 3 + sin(time * 5 + i) * 2.3)
                        }
                        VampireWalk(time: time, moving: !finished && !reduceMotion)
                            .frame(width: 31, height: 32)
                            .position(x: point, y: y - 1)
                    }
                }
            }
            .animation(reduceMotion ? nil : .linear(duration: 1), value: fraction)
        }
        .accessibilityHidden(true)
        .allowsHitTesting(false)
    }
}

private struct HolidaySleigh: View {
    let moving: Bool

    var body: some View {
        HolidayAnimation(enabled: moving, framesPerSecond: 45) { time in
            let phase = time * 2.45
            ZStack {
                if time > 0 {
                    Canvas { context, size in
                        for index in 0..<5 {
                            let i = Double(index)
                            let age = (time * 1.24 + i / 5).truncatingRemainder(dividingBy: 1)
                            let radius = 0.45 + age * 0.72
                            let x = size.width / 2 - 15 - age * 15
                            let y = size.height / 2 + 6 - age * (3 + i * 0.55)
                            let snow = Path(ellipseIn: CGRect(x: x, y: y, width: 2 * radius, height: 2 * radius))
                            context.fill(snow, with: .color(Color(hex: 0xE3F5FF).opacity((1 - age) * 0.64)))
                        }
                    }
                }
                holidayImage("santa_sleigh", 46, 26)
                    .rotationEffect(.degrees(sin(phase) * 3.6), anchor: .bottom)
                    .offset(y: -0.9 * sin(phase + 0.4) - 0.42 * sin(phase * 2))
            }
            .frame(width: 64, height: 28)
        }
    }
}

struct HolidayGradeFrame: View {
    @Environment(\.timoraCurrentHoliday) private var holiday
    var radius = Timora.Radius.hero

    var body: some View {
        if let holiday, holiday != .easter {
            GeometryReader { proxy in
                if holiday == .newyear {
                    HolidayAnimation(duration: 2.3, still: 2.3) { time in
                        frost(in: proxy.size, time: time)
                    }
                } else {
                    HolidayAnimation { time in
                        cobweb(in: proxy.size, time: time)
                    }
                }
            }
            .clipShape(RoundedRectangle(cornerRadius: radius))
            .allowsHitTesting(false)
            .accessibilityHidden(true)
        }
    }

    private func frost(in size: CGSize, time: Double) -> some View {
        let wide = size.width >= 410
        let top = frostGrowth(at: time)
        let side = frostGrowth(at: time - 0.23)
        let bottom = frostGrowth(at: time - 0.48)
        return ZStack {
            edgeImage("frost_top", min(size.width * 0.30, wide ? 128 : 96), wide ? 16 : 13)
                .scaleEffect(x: 0.4 + top * 0.6, y: 0.2 + top * 0.8, anchor: .topTrailing)
                .opacity(top * 0.71)
                .offset(y: -3)
                .padding(.trailing, size.width * 0.155)
                .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topTrailing)
            edgeImage("frost_side", wide ? 12 : 9, size.height * 0.28)
                .scaleEffect(x: 0.28 + side * 0.52, y: 1, anchor: .leading)
                .opacity(side * 0.52)
                .offset(x: -3, y: -size.height * 0.105)
                .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .leading)
            edgeImage("frost_bottom", min(size.width * 0.36, wide ? 148 : 110), wide ? 19 : 15)
                .scaleEffect(x: 0.35 + bottom * 0.65, y: 0.23 + bottom * 0.77, anchor: .bottomTrailing)
                .opacity(bottom * 0.62)
                .offset(y: 3)
                .padding(.trailing, 15)
                .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .bottomTrailing)
        }
    }

    private func frostGrowth(at time: Double) -> Double {
        let remaining = 1 - min(1, max(0, time / 1.82))
        return 1 - remaining * remaining * remaining
    }

    private func cobweb(in size: CGSize, time: Double) -> some View {
        let wide = size.width >= 410
        let tension = sin(time * 1.8)
        return ZStack {
            edgeImage("web_upper", wide ? 145 : 112, wide ? 58 : 43)
                .scaleEffect(x: 1 + tension * 0.012, y: 1 + tension * 0.073, anchor: .topLeading)
                .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
            edgeImage("web_lower", wide ? 151 : 122, wide ? 63 : 49)
                .scaleEffect(x: 1 - tension * 0.021, y: 1 - tension * 0.051, anchor: .bottomTrailing)
                .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .bottomTrailing)
            if wide {
                edgeImage("web_upper", 66, 28)
                    .scaleEffect(x: -1, y: 1 + tension * 0.06)
                    .opacity(0.53)
                    .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topTrailing)
            }
        }
        .opacity(0.91)
    }

    @ViewBuilder
    private func edgeImage(_ name: String, _ width: CGFloat, _ height: CGFloat) -> some View {
        if let image = UIImage(named: "holiday_\(name)") {
            Image(uiImage: image).resizable().frame(width: width, height: height)
        }
    }
}

enum SkeletonDance: CaseIterable {
    case sideSteps, heelTaps

    var tempo: Double { self == .sideSteps ? 3.2 : 4.8 }
}

struct SkeletonEntrance {
    static let duration: TimeInterval = 2.45
    let opening: Double
    let emergence: Double
    let clearance: Double
    let energy: Double
    let danceTime: Double

    init(time: TimeInterval) {
        opening = holidayEase((time - 0.13) / 0.52)
        emergence = holidayEase((time - 0.52) / 1.22)
        clearance = holidayEase((time - 1.48) / 0.86)
        danceTime = max(0, time - Self.duration)
        energy = holidayEase(danceTime / 0.55)
    }
}

private func holidayEase(_ fraction: Double) -> Double {
    let x = min(1, max(0, fraction))
    return x * x * (3 - 2 * x)
}

/// The two original routines share an articulated rig and each use a different rhythm.
struct SkeletonDancePose {
    struct Limb {
        let root: CGPoint
        let hinge: CGPoint
        let end: CGPoint
        let tip: CGPoint
    }

    let phase: Double
    let sway: Double
    let hips: CGPoint
    let shoulders: CGPoint
    let head: CGPoint
    let dance: SkeletonDance
    let energy: Double

    init(time: TimeInterval, dance: SkeletonDance = .sideSteps, energy: Double = 1) {
        self.dance = dance
        self.energy = energy
        phase = time * dance.tempo
        sway = sin(phase) * energy
        let heelTaps = dance == .heelTaps
        let bounce = heelTaps ? sin(phase * 2) * 1.6 : -abs(sway) * 3
        hips = CGPoint(x: 56 + sway * (heelTaps ? 3.4 : 7), y: 56 + bounce * (heelTaps ? energy : 1))
        shoulders = CGPoint(x: hips.x - sway * (heelTaps ? 2.2 : 8),
                            y: hips.y - 25 - abs(cos(phase)) * 2 * energy)
        head = CGPoint(x: shoulders.x + cos(phase * 2) * 1.8 * energy, y: shoulders.y - 15)
    }

    func arm(side: Double) -> Limb {
        let heelTaps = dance == .heelTaps
        let beat = (1 + sin(phase - side * 1.35)) / 2 * energy
        let swing = heelTaps ? (0.5 + 0.5 * cos(phase * 2)) * energy : beat
        let shoulder = CGPoint(x: shoulders.x + side * 10, y: shoulders.y + side * sway * 1.6)
        let elbow = point(from: shoulder, length: 16, angle: side * (21 + beat * (heelTaps ? 24 : 67)))
        let wrist = point(from: elbow, length: 14, angle: side * (36 + swing * (heelTaps ? 134 : 103)))
        let hand = point(from: wrist, length: 5, angle: side * (48 + swing * 103))
        return Limb(root: shoulder, hinge: elbow, end: wrist, tip: hand)
    }

    func leg(side: Double) -> Limb {
        let lift = max(0, sway * side)
        let heelTaps = dance == .heelTaps
        let bend = sin(lift * .pi) * (heelTaps ? 58 : 30)
        let hip = CGPoint(x: hips.x + side * 5.5, y: hips.y + 3)
        let knee = point(from: hip, length: 18, angle: side * (8 + (heelTaps ? 25 : 43) * lift))
        let ankle = point(from: knee, length: 17, angle: side * (3 + (heelTaps ? 17 : 55) * lift - bend))
        let toe = point(from: ankle, length: 7, angle: side * (76 + (heelTaps ? 36 : 16) * lift))
        return Limb(root: hip, hinge: knee, end: ankle, tip: toe)
    }

    private func point(from origin: CGPoint, length: Double, angle: Double) -> CGPoint {
        let radians = angle * .pi / 180
        return CGPoint(x: origin.x + sin(radians) * length, y: origin.y + cos(radians) * length)
    }
}

private struct HolidaySkeletonDance: View {
    private let head = UIImage(named: "holiday_skeleton_head")
    private let ribs = UIImage(named: "holiday_skeleton_ribs")
    private let hips = UIImage(named: "holiday_skeleton_hips")
    private let coffin = UIImage(named: "holiday_coffin_open")
    private let lid = UIImage(named: "holiday_coffin_lid")
    @Environment(\.timoraHolidayVisible) private var visible
    @State private var dance = SkeletonDance.allCases.randomElement() ?? .sideSteps

    var body: some View {
        HolidayAnimation(still: SkeletonEntrance.duration, framesPerSecond: 45) { time in
            Canvas { context, size in
                let scale = min(size.width / 112, size.height / 104)
                var stage = context
                stage.translateBy(x: (size.width - 112 * scale) / 2, y: (size.height - 104 * scale) / 2)
                stage.scaleBy(x: scale, y: scale)
                drawScene(at: time, in: stage)
            }
        }
        .onChange(of: visible) { _, shown in
            if shown { dance = SkeletonDance.allCases.randomElement() ?? .sideSteps }
        }
    }

    private func drawScene(at time: TimeInterval, in stage: GraphicsContext) {
        let entrance = SkeletonEntrance(time: time)
        let leaving = entrance.clearance
        var box = stage
        box.opacity = 1 - leaving
        let coffinX = 45 - leaving * 10
        if leaving < 1 {
            drawPiece(coffin, at: CGPoint(x: coffinX, y: 57 + leaving * 7),
                      width: 36, height: 83, rotation: -leaving * 8, in: box)
        }

        if entrance.opening > 0 {
            var character = stage
            character.opacity = min(1, entrance.opening * 1.6)
            let emerge = entrance.emergence
            let crouch = 0.70 + 0.30 * emerge
            character.translateBy(x: 56 - 11.5 * (1 - emerge) + 6 * emerge * (1 - leaving),
                                  y: 100 - 3 * sin(.pi * emerge))
            character.scaleBy(x: crouch, y: crouch)
            character.translateBy(x: -56, y: -100)
            let climb = sin(emerge * .pi) * 0.26
            draw(SkeletonDancePose(time: entrance.danceTime, dance: dance, energy: max(climb, entrance.energy)),
                 in: character)
        }

        if leaving < 1 {
            let open = entrance.opening
            drawPiece(lid, at: CGPoint(x: coffinX - open * 26, y: 57 + open * 9 + leaving * 7),
                      width: 36 * (1 - open * 0.45), height: 83,
                      rotation: -open * 25, in: box)
        }
    }

    private func draw(_ pose: SkeletonDancePose, in context: GraphicsContext) {
        for side in [-1.0, 1.0] {
            let leg = pose.leg(side: side)
            drawBone(from: leg.root, to: leg.hinge, width: 3.8, in: context)
            drawBone(from: leg.hinge, to: leg.end, width: 2.8, in: context)
            drawBone(from: leg.end, to: leg.tip, width: 4.2, in: context)
            drawJoint(leg.hinge, radius: 1.8, in: context)

            let arm = pose.arm(side: side)
            drawBone(from: arm.root, to: arm.hinge, width: 3.3, in: context)
            drawBone(from: arm.hinge, to: arm.end, width: 2.6, in: context)
            drawBone(from: arm.end, to: arm.tip, width: 3.5, in: context)
            drawJoint(arm.hinge, radius: 1.55, in: context)
            for index in -1...1 {
                let finger = CGPoint(x: arm.tip.x + side * 2.9, y: arm.tip.y + Double(index) * 2.1)
                drawBone(from: arm.tip, to: finger, width: 1.05, in: context)
            }
        }
        let ribsCenter = CGPoint(x: (pose.shoulders.x + pose.hips.x) / 2, y: pose.shoulders.y + 11)
        drawPiece(ribs, at: ribsCenter, width: 21, height: 27, rotation: pose.sway * 10, in: context)
        drawPiece(hips, at: pose.hips, width: 17, height: 12, rotation: pose.sway * -9, in: context)
        drawPiece(head, at: pose.head, width: 19, height: 23, rotation: pose.sway * -14, in: context)
    }

    private func drawBone(from start: CGPoint, to end: CGPoint, width: CGFloat, in context: GraphicsContext) {
        let path = Path { line in
            line.move(to: start)
            line.addLine(to: end)
        }
        context.stroke(path, with: .color(Color(hex: 0x997044)), style: StrokeStyle(lineWidth: width + 1.3, lineCap: .round))
        context.stroke(path, with: .color(Color(hex: 0xEBCD96)), style: StrokeStyle(lineWidth: width, lineCap: .round))
        if width >= 2.6 {
            let gleam = path.offsetBy(dx: -0.55, dy: -0.35)
            context.stroke(gleam, with: .color(Color(hex: 0xF9E9BC)), style: StrokeStyle(lineWidth: 0.9, lineCap: .round))
        }
    }

    private func drawJoint(_ point: CGPoint, radius: CGFloat, in context: GraphicsContext) {
        let joint = Path(ellipseIn: CGRect(x: point.x - radius, y: point.y - radius, width: radius * 2, height: radius * 2))
        context.fill(joint, with: .color(Color(hex: 0xF0D2A0)))
    }

    private func drawPiece(_ image: UIImage?, at point: CGPoint, width: CGFloat, height: CGFloat,
                           rotation: Double, in context: GraphicsContext) {
        guard let image else { return }
        var part = context
        part.translateBy(x: point.x, y: point.y)
        part.rotate(by: .degrees(rotation))
        part.draw(Image(uiImage: image), in: CGRect(x: -width / 2, y: -height / 2, width: width, height: height))
    }
}

struct VampireStride {
    let ankle: CGPoint
    let knee: CGPoint
    let shoeAngle: Double

    init(time: TimeInterval, rear: Bool, moving: Bool) {
        let phase = (time * 1.36 + (rear ? 0.5 : 0)).truncatingRemainder(dividingBy: 1)
        let swing = min(1, max(0, (phase - 0.58) / 0.42))
        let step = phase < 0.58 ? 1 - phase / 0.58 : holidayEase(swing)
        let lift = sin(.pi * swing)
        ankle = CGPoint(x: moving ? 23 + 23 * step : rear ? 31 : 38,
                        y: moving ? 92 - lift * 11 : 92)
        let hip = CGPoint(x: 35, y: 63 + (moving ? cos(time * 1.36 * .pi * 4) * 1.15 : 0))
        let dx = ankle.x - hip.x
        let dy = ankle.y - hip.y
        let distance = max(1, hypot(dx, dy))
        let bend = sqrt(max(0, 16 * 16 - distance * distance / 4))
        knee = CGPoint(x: (hip.x + ankle.x) / 2 + dy / distance * bend,
                       y: (hip.y + ankle.y) / 2 - dx / distance * bend)
        shoeAngle = moving ? lift * (18 - 37 * swing) : 0
    }
}

private struct VampireWalk: View {
    let time: TimeInterval
    let moving: Bool
    private let torso = UIImage(named: "holiday_vampire_torso")
    private let cape = UIImage(named: "holiday_vampire_cape")
    private let trouser = UIImage(named: "holiday_vampire_trouser")
    private let shoe = UIImage(named: "holiday_vampire_shoe")

    var body: some View {
        Canvas { context, size in
            let scale = size.height / 102
            var stage = context
            stage.translateBy(x: (size.width - 70 * scale) / 2, y: 0)
            stage.scaleBy(x: scale, y: scale)

            let cycle = time * 1.36 * 2 * .pi
            let bob = moving ? cos(cycle * 2) * 1.15 : 0
            let hip = CGPoint(x: 35, y: 63 + bob)
            var cloak = stage
            cloak.translateBy(x: 34, y: 31 + bob)
            cloak.rotate(by: .degrees(moving ? sin(cycle - 1.2) * 7 : 0))
            cloak.scaleBy(x: moving ? 1 + sin(cycle) * 0.075 : 1, y: 1)
            sprite(cape, rect: CGRect(x: -32, y: -2, width: 36, height: 48), in: cloak)

            for rear in [true, false] {
                let gait = VampireStride(time: time, rear: rear, moving: moving)
                var leg = stage
                leg.opacity = rear ? 0.73 : 1
                segment(from: hip, to: gait.knee, width: rear ? 7.5 : 9, in: leg)
                segment(from: gait.knee, to: gait.ankle, width: rear ? 6.7 : 8, in: leg)

                var foot = leg
                foot.translateBy(x: gait.ankle.x, y: gait.ankle.y)
                foot.rotate(by: .degrees(gait.shoeAngle))
                sprite(shoe, rect: CGRect(x: -4, y: -2, width: 17, height: 8), in: foot)
            }
            var body = stage
            body.translateBy(x: 35, y: 64 + bob)
            body.rotate(by: .degrees(moving ? 3 + sin(cycle) * 2.6 : 3))
            sprite(torso, rect: CGRect(x: -16, y: -57, width: 35, height: 59), in: body)
        }
    }

    private func segment(from start: CGPoint, to end: CGPoint, width: CGFloat, in stage: GraphicsContext) {
        let dx = end.x - start.x
        let dy = end.y - start.y
        var piece = stage
        piece.translateBy(x: start.x, y: start.y)
        piece.rotate(by: .radians(atan2(-dx, dy)))
        sprite(trouser, rect: CGRect(x: -width / 2, y: -1, width: width, height: hypot(dx, dy) + 3), in: piece)
    }

    private func sprite(_ image: UIImage?, rect: CGRect, in stage: GraphicsContext) {
        if let image { stage.draw(Image(uiImage: image), in: rect) }
    }
}
