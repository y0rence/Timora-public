import SwiftUI

// Реклама на главной — как в мини-аппах: верхняя полоска (1200×200, 6:1) над логотипом
// и листаемые карточки (1200×600, 2:1) под статистикой. На iPad — свои версии, ниже и длиннее
// (2400×240, 10:1 и 2400×800, 3:1), если администратор их добавил. Нет рекламы или студент её
// отключил — блоков нет вовсе и места они не занимают.

/// Верхняя рекламная полоска.
struct PromoTopBanner: View {
    let banner: PromoBanner
    let onShow: (PromoBanner, Bool) -> Void
    let onTap: (PromoBanner) -> Void

    @State private var failed = false
    @Environment(\.colorScheme) private var scheme
    @Environment(\.horizontalSizeClass) private var sizeClass

    var body: some View {
        if !failed {
            Button { onTap(banner) } label: {
                // У рекламы картинки для светлой и тёмной темы, на iPad — свои; сменили тему — сменилась и картинка.
                let pad = sizeClass == .regular && banner.hasPadImage
                let url = banner.imageURL(dark: scheme == .dark, pad: pad)
                PromoImage(url: url, aspect: PromoBanner.aspect(top: true, pad: pad), failed: $failed,
                           onShow: { onShow(banner, $0) })
                    .id(url)
                    .overlay(alignment: .bottomTrailing) {
                        PromoTag(compact: true).padding(4)
                    }
                    .clipShape(RoundedRectangle(cornerRadius: 12.5, style: .continuous))
                    .overlay {
                        RoundedRectangle(cornerRadius: 12.5, style: .continuous)
                            .strokeBorder(Timora.Color.border, lineWidth: 1)
                    }
            }
            .buttonStyle(PromoPressStyle())
            .accessibilityLabel("Реклама")
        }
    }
}

/// Слоты посреди главной: листаются пальцем и сами сменяются каждые rotateSeconds — всегда вперёд
/// по кругу (просьба владельца 29.09): 1 → 2 → 1 → 2…, лента никогда не едет назад. За последним слотом
/// стоит копия первого; доехали до неё — незаметно перескакиваем на настоящий первый. Под слотами точки.
struct PromoCarousel: View {
    let banners: [PromoBanner]
    var rotateSeconds = 10
    let onShow: (PromoBanner, Bool) -> Void
    let onTap: (PromoBanner) -> Void

    /// Позиция ленты: id слота, у копии первого — «id#loop».
    @State private var position: String?
    /// Последняя позиция, выбранная таймером: смена на другую — значит, листал студент.
    @State private var autoPosition: String?
    /// Пока студент листает сам, автосмена ждёт полный интервал.
    @State private var holdUntil = Date.distantPast
    /// Слоты, картинка которых не загрузилась: их не показываем, а не оставляем пустую рамку.
    @State private var failedIDs: Set<String> = []
    @State private var carouselVisible = false
    @Environment(\.colorScheme) private var scheme
    @Environment(\.horizontalSizeClass) private var sizeClass
    @Environment(\.timoraHolidayVisible) private var tabVisible
    @Environment(\.scenePhase) private var scenePhase
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    private var isVisible: Bool { carouselVisible && tabVisible && scenePhase == .active }

    /// iPad-версии — только если они есть у всех слотов: у ленты одни пропорции на все карточки.
    private var usesPad: Bool { sizeClass == .regular && !shown.isEmpty && shown.allSatisfy(\.hasPadImage) }
    private var aspect: CGFloat { PromoBanner.aspect(top: false, pad: usesPad) }

    private static let loopSuffix = "#loop"

    private var shown: [PromoBanner] { banners.filter { !failedIDs.contains($0.id) } }

    /// Лента: слоты и (если их больше одного) копия первого в конце.
    private var tape: [(key: String, banner: PromoBanner)] {
        let list = shown
        var items = list.map { (key: $0.id, banner: $0) }
        if list.count > 1, let first = list.first { items.append((key: first.id + Self.loopSuffix, banner: first)) }
        return items
    }

    var body: some View {
        if !shown.isEmpty { carousel }
    }

    private var carousel: some View {
        ScrollView(.horizontal) {
            LazyHStack(spacing: 0) {
                ForEach(tape, id: \.key) { item in
                    let url = item.banner.imageURL(dark: scheme == .dark, pad: usesPad)
                    Button { onTap(item.banner) } label: {
                        PromoImage(url: url, aspect: aspect, failed: Binding(
                            get: { failedIDs.contains(item.banner.id) },
                            set: { if $0 { failedIDs.insert(item.banner.id) } }
                        ), track: isVisible, onShow: { onShow(item.banner, $0) })
                        .id(url)
                    }
                    .buttonStyle(PromoPressStyle())
                    .accessibilityLabel("Реклама \(index(of: item.banner) + 1) из \(shown.count)")
                    .accessibilityHidden(item.key.hasSuffix(Self.loopSuffix))
                    .containerRelativeFrame(.horizontal)
                    .id(item.key)
                }
            }
            .scrollTargetLayout()
        }
        .scrollTargetBehavior(.paging)
        .scrollPosition(id: $position)
        .scrollIndicators(.hidden)
        .aspectRatio(aspect, contentMode: .fit)
        .overlay(alignment: .topTrailing) {
            PromoTag(compact: false).padding(7.5)
        }
        .overlay(alignment: .bottom) {
            if shown.count > 1 { dots.padding(.bottom, 7.5) }
        }
        .clipShape(RoundedRectangle(cornerRadius: Timora.Radius.large, style: .continuous))
        .overlay {
            RoundedRectangle(cornerRadius: Timora.Radius.large, style: .continuous)
                .strokeBorder(Timora.Color.border, lineWidth: 1)
        }
        // Тень от фигуры, а не от листаемых картинок — дёшево при прокрутке.
        .background {
            RoundedRectangle(cornerRadius: Timora.Radius.large, style: .continuous)
                .fill(Timora.Color.surfaceMuted)
                .shadow(color: Timora.Shadow.card.color, radius: Timora.Shadow.card.radius, y: Timora.Shadow.card.y)
        }
        .modifier(PromoViewport(visible: $carouselVisible))
        .onAppear {
            if position == nil || current == nil { position = shown.first?.id }
        }
        .onChange(of: position) { _, value in
            if value != autoPosition { holdUntil = Date().addingTimeInterval(interval) }
        }
        .task(id: position) {
            guard let value = position, value.hasSuffix(Self.loopSuffix) else { return }
            // После прокрутки на копию первого возвращаемся на оригинал без анимации.
            do { try await Task.sleep(for: .milliseconds(500)) } catch { return }
            guard !Task.isCancelled, position == value else { return }
            var transaction = Transaction()
            transaction.disablesAnimations = true
            withTransaction(transaction) {
                autoPosition = shown.first?.id
                position = shown.first?.id
            }
        }
        .onChange(of: shown) { _, list in
            if current == nil { position = list.first?.id }
        }
        // Задача живёт, пока карточка на экране: ушли с главной — смена останавливается.
        .task(id: RotationKey(ids: shown.map(\.id), seconds: rotateSeconds, visible: isVisible)) {
            guard isVisible, shown.count > 1 else { return }
            while !Task.isCancelled {
                try? await Task.sleep(for: .seconds(interval))
                guard !Task.isCancelled, Date() >= holdUntil else { continue }
                advance()
            }
        }
    }

    private var interval: TimeInterval { TimeInterval(max(2, rotateSeconds)) }

    /// Слот на экране (копия первого — это первый).
    private var current: PromoBanner? {
        guard let position else { return nil }
        let id = position.hasSuffix(Self.loopSuffix) ? String(position.dropLast(Self.loopSuffix.count)) : position
        return shown.first { $0.id == id }
    }

    /// Следующая позиция ленты — всегда правее текущей.
    private func advance() {
        let keys = tape.map(\.key)
        guard keys.count > 1 else { return }
        let index = keys.firstIndex { $0 == position } ?? 0
        guard index + 1 < keys.count else { return }     // стоим на копии — перескок уже в пути
        let next = keys[index + 1]
        autoPosition = next
        withAnimation(reduceMotion ? nil : .easeInOut(duration: 0.45)) { position = next }
    }

    private struct RotationKey: Equatable {
        let ids: [String]
        let seconds: Int
        let visible: Bool
    }

    private func index(of banner: PromoBanner) -> Int {
        shown.firstIndex(of: banner) ?? 0
    }

    private var dots: some View {
        HStack(spacing: 4) {
            ForEach(shown) { banner in
                let on = banner.id == current?.id
                Capsule()
                    .fill(Color.white.opacity(on ? 1 : 0.55))
                    .frame(width: on ? 14 : 5, height: 5)
            }
        }
        .animation(.easeInOut(duration: 0.2), value: current?.id)
        .allowsHitTesting(false)
    }
}

/// Картинка баннера: из памяти — сразу, с диска или из сети — спокойная подложка и плавное появление.
private struct PromoImage: View {
    let url: URL?
    let aspect: CGFloat
    @Binding var failed: Bool
    @State private var image: UIImage?
    @State private var inViewport = false
    @Environment(\.scenePhase) private var scenePhase
    @Environment(\.timoraHolidayVisible) private var tabVisible
    let track: Bool
    let onShow: (Bool) -> Void

    /// Паузы перед повторами: сеть в дороге рвётся, а один сбой не повод прятать рекламу.
    private static let retryDelays: [Double] = [3, 10, 30]

    init(url: URL?, aspect: CGFloat, failed: Binding<Bool>, track: Bool = true, onShow: @escaping (Bool) -> Void) {
        self.url = url
        self.aspect = aspect
        self.track = track
        self.onShow = onShow
        _failed = failed
        // Только память: init вызывается при каждой перерисовке, диск здесь читать нельзя.
        _image = State(initialValue: url.flatMap { PromoImageCache.shared.memoryImage($0) })
    }

    var body: some View {
        let eligible = image != nil && track && inViewport && tabVisible && scenePhase == .active
        Timora.Color.surfaceMuted
            .aspectRatio(aspect, contentMode: .fit)
            .overlay {
                if let image {
                    Image(uiImage: image).resizable().scaledToFill().transition(.opacity)
                }
            }
            .clipped()
            .contentShape(Rectangle())
            .modifier(PromoViewport(visible: $inViewport))
            .task(id: eligible) {
                guard eligible else { return }
                do { try await Task.sleep(for: .seconds(1)) } catch { return }
                guard !Task.isCancelled else { return }
                if #available(iOS 18, *) { onShow(true) } else { onShow(false) }
            }
            .task(id: url) {
                guard image == nil, let url else { return }
                for delay in [0] + Self.retryDelays {
                    if delay > 0 { try? await Task.sleep(for: .seconds(delay)) }
                    guard !Task.isCancelled else { return }
                    if let loaded = await PromoImageCache.shared.image(for: url) {
                        guard !Task.isCancelled else { return }
                        withAnimation(.easeOut(duration: 0.3)) { image = loaded }
                        return
                    }
                }
                // Так и не загрузилась — прячем место под неё, а не пустую рамку.
                if !Task.isCancelled { failed = true }
            }
    }
}

private struct PromoViewport: ViewModifier {
    @Binding var visible: Bool

    @ViewBuilder func body(content: Content) -> some View {
        if #available(iOS 18, *) {
            content.onScrollVisibilityChange(threshold: 0.5) { visible = $0 }
        } else {
            content.onAppear { visible = true }.onDisappear { visible = false }
        }
    }
}

/// Метка «Реклама» поверх баннера.
private struct PromoTag: View {
    let compact: Bool

    var body: some View {
        Text("Реклама")
            .font(.system(size: compact ? 8.5 : 9.5, weight: .semibold))
            .foregroundStyle(.white)
            .padding(.horizontal, compact ? 6.5 : 7.5)
            .padding(.vertical, compact ? 1 : 2)
            .background(.black.opacity(0.4), in: Capsule())
            .allowsHitTesting(false)
    }
}

private struct PromoPressStyle: ButtonStyle {
    func makeBody(configuration: Configuration) -> some View {
        configuration.label
            .opacity(configuration.isPressed ? 0.92 : 1)
    }
}
