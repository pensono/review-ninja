import AppKit
import QuartzCore
import SwiftUI
import WebKit

extension PullTab {
    var title: String {
        switch self {
        case .overview: "Overview"
        case .agent: "Agent"
        case .changes: "Changes"
        case .comments: "Reviews"
        case .preview: "Preview"
        }
    }
}

/// Shared live state between the toolbar's liquid-morph tab bar and the horizontal page strip.
@MainActor
@Observable
final class PullTabTransition {
    /// Fractional tab index while swiping pages, scrubbing the tab bar, or settling on a spring.
    /// `nil` when resting cleanly on the selected tab.
    var interactiveIndex: CGFloat?
    /// Continuous liquid lift factor (`0` = resting snug pill, `1` = swollen glass droplet mid-transition).
    var lift: CGFloat = 0
    /// Signed velocity-driven deformation factor (`-1 ... 1`) for subtle liquid droplet stretch.
    var stretch: CGFloat = 0
    /// Reference to the toolbar tab bar's hosting view so horizontal scroll directly over the bar flips pages.
    @ObservationIgnored weak var tabBarView: NSView?
    @ObservationIgnored private var pulseTask: Task<Void, Never>?

    func reset() {
        pulseTask?.cancel()
        pulseTask = nil
        interactiveIndex = nil
        lift = 0
        stretch = 0
    }

    /// Smoothly swells the glass lens on launch, peaks mid-flight, and shrinks seamlessly as it lands.
    func pulseMorph(delta: CGFloat) {
        guard abs(delta) > 0.01 else { return }
        pulseTask?.cancel()
        let direction: CGFloat = delta > 0 ? 1 : -1
        let magnitude = min(1, 0.5 + abs(delta) * 0.25)
        withAnimation(.easeOut(duration: 0.14)) {
            lift = 1
            stretch = direction * magnitude
        }
        pulseTask = Task { @MainActor [weak self] in
            let peakMs = abs(delta) > 1.5 ? 145 : 115
            try? await Task.sleep(for: .milliseconds(peakMs))
            guard !Task.isCancelled, let self else { return }
            withAnimation(.easeInOut(duration: 0.24)) {
                self.stretch = 0
                self.lift = 0
            }
        }
    }
}

/// A Find My–style Liquid Glass tab bar whose active pill morphs fluidly across segments on tap,
/// pointer drag-scrubbing, keyboard shortcuts, and horizontal page swipes.
struct PullTabBar: View {
    let tabs: [PullTab]
    let selection: PullTab
    let disabled: Bool
    let transition: PullTabTransition
    let onSelect: (PullTab) -> Void

    var body: some View {
        LiquidTabBar(
            tabs: tabs,
            selection: selection,
            disabled: disabled,
            transition: transition,
            title: \.title,
            onSelect: onSelect
        )
    }
}

/// Generic Find My–style Liquid Glass toolbar tab bar shared by PR views and Triage tabs.
struct LiquidTabBar<Tab: Hashable>: View {
    let tabs: [Tab]
    let selection: Tab
    let disabled: Bool
    let transition: PullTabTransition
    let title: (Tab) -> String
    var tooltip: ((Tab) -> String)? = nil
    let onSelect: (Tab) -> Void

    @Environment(\.colorScheme) private var colorScheme
    @Environment(\.controlActiveState) private var activeState
    @State private var frames: [Tab: CGRect] = [:]
    @State private var hovered: Tab?
    @State private var animatedIndex: CGFloat = 0
    @State private var scrubState: ScrubState?

    private struct ScrubState {
        var startX: CGFloat
        var didDrag: Bool
        var lastX: CGFloat
        var lastTime: TimeInterval
    }

    private let trackHeight: CGFloat = 32
    private let trackPadding: CGFloat = 3

    private var activeIndex: Int {
        tabs.firstIndex(of: selection) ?? 0
    }

    /// Continuous fractional index rendered by the morphing pill.
    private var progress: CGFloat {
        let raw = transition.interactiveIndex ?? animatedIndex
        guard !tabs.isEmpty else { return 0 }
        return min(max(raw, -0.35), CGFloat(tabs.count - 1) + 0.35)
    }

    var body: some View {
        barContent
            .opacity(disabled ? 0.45 : 1)
            .allowsHitTesting(!disabled)
            .onAppear {
                animatedIndex = CGFloat(activeIndex)
            }
            .onChange(of: selection) { old, new in
                let oldIdx = tabs.firstIndex(of: old) ?? 0
                let newIdx = tabs.firstIndex(of: new) ?? 0
                if transition.interactiveIndex == nil {
                    withAnimation(.spring(duration: 0.36, bounce: 0.2)) {
                        animatedIndex = CGFloat(newIdx)
                    }
                    transition.pulseMorph(delta: CGFloat(newIdx - oldIdx))
                } else {
                    animatedIndex = CGFloat(newIdx)
                }
            }
            .onChange(of: tabs) { _, newTabs in
                let valid = Set(newTabs)
                frames = frames.filter { valid.contains($0.key) }
                let idx = newTabs.firstIndex(of: selection) ?? 0
                animatedIndex = CGFloat(idx)
            }
    }

    @ViewBuilder
    private var barContent: some View {
        let pillRect = interpolatedRect(for: progress)
        let lift = min(max(transition.lift, 0), 1)
        let stretchMag = min(1, abs(transition.stretch))
        let hoveredToolTip = hovered.flatMap { tooltip?($0) }

        ZStack(alignment: .leading) {
            // Layer 2: Active pill that smoothly swells out of the resting capsule into a larger Liquid Glass
            // droplet mid-transition and shrinks seamlessly back on arrival — sitting behind the labels so text
            // stays razor-sharp with zero edge reflection.
            if let pillRect {
                morphingPill(rect: pillRect, lift: lift, stretchMag: stretchMag)
                    .zIndex(0)
            }

            // Layer 3: Crisp tab labels on top of the glass.
            HStack(spacing: 2) {
                ForEach(Array(tabs.enumerated()), id: \.element) { index, tab in
                    let proximity = max(0, 1 - abs(CGFloat(index) - progress))
                    let isHovered = hovered == tab
                    let label = title(tab)
                    Text(label)
                        .font(.system(size: 13, weight: .medium))
                        .lineLimit(1)
                        .fixedSize(horizontal: true, vertical: false)
                        .foregroundStyle(labelColor(proximity: proximity, hovered: isHovered))
                        .scaleEffect(1 + lift * proximity * 0.045)
                        .padding(.horizontal, 13)
                        .frame(height: trackHeight - trackPadding * 2)
                        .contentShape(Capsule())
                        .onGeometryChange(for: CGRect.self) { proxy in
                            proxy.frame(in: .named("LiquidTabBar"))
                        } action: { rect in
                            frames[tab] = rect
                        }
                        .accessibilityElement(children: .ignore)
                        .accessibilityLabel(tooltip?(tab) ?? label)
                        .accessibilityAddTraits(tab == selection ? [.isButton, .isSelected] : .isButton)
                        .accessibilityAction { onSelect(tab) }
                }
            }
            .padding(trackPadding)
            .zIndex(1)
        }
        .frame(height: trackHeight)
        .background { trackBackground }
        .overlay {
            TabBarInputOverlay(
                toolTip: hoveredToolTip,
                onAttach: { transition.tabBarView = $0 },
                onHoverX: { x in
                    hovered = x.map { tab(containingOrNearestTo: $0) }
                },
                onPressDown: { x in handlePressDown(at: x) },
                onDrag: { x in handleDrag(at: x) },
                onPressUp: { x in handlePressUp(at: x) }
            )
        }
        .coordinateSpace(name: "LiquidTabBar")
    }

    private func labelColor(proximity: CGFloat, hovered: Bool) -> Color {
        let activeAlpha: Double = activeState == .inactive ? 0.85 : 1.0
        let restAlpha: Double = activeState == .inactive ? 0.56 : (hovered ? 0.88 : 0.72)
        return Color.primary.opacity(restAlpha + Double(proximity) * (activeAlpha - restAlpha))
    }

    @ViewBuilder
    private var trackBackground: some View {
        if #available(macOS 26, *) {
            Capsule()
                .fill(.clear)
                .glassEffect(.regular, in: .capsule)
        } else {
            Capsule()
                .fill(.regularMaterial)
                .overlay {
                    Capsule().strokeBorder(Color(nsColor: .separatorColor).opacity(0.85), lineWidth: 1)
                }
        }
    }

    @ViewBuilder
    private func morphingPill(rect: CGRect, lift: CGFloat, stretchMag: CGFloat) -> some View {
        // Smoothstep easing so growth and contraction ease gently into/out of the resting pill.
        let swell = lift * lift * (3 - 2 * lift)
        let extraWidth: CGFloat = swell * (14 + stretchMag * 10)
        let extraHeight: CGFloat = swell * (11 - stretchMag * 1.5)
        let pillWidth = rect.width + extraWidth
        let pillHeight = rect.height + extraHeight
        let pillOffsetX = rect.minX - extraWidth / 2

        let restFill: Color = colorScheme == .dark
            ? Color.white.opacity(0.19)
            : Color.white.opacity(0.90)
        let liftedFill: Color = colorScheme == .dark
            ? Color.white.opacity(0.14)
            : Color.white.opacity(0.65)
        let rimTop: Double = colorScheme == .dark ? (0.24 + Double(swell) * 0.28) : 0.95
        let rimBottom: Double = colorScheme == .dark
            ? (0.04 + Double(swell) * 0.11)
            : (0.20 + Double(swell) * 0.12)
        let shadowAlpha: Double = colorScheme == .dark
            ? Double(swell) * 0.36
            : (0.10 + Double(swell) * 0.08)

        ZStack {
            Capsule()
                .fill(restFill)
                .opacity(1 - Double(swell) * 0.55)
            if swell > 0.005 {
                if #available(macOS 26, *) {
                    Capsule()
                        .fill(liftedFill)
                        .glassEffect(.clear, in: .capsule)
                        .opacity(Double(swell))
                } else {
                    Capsule()
                        .fill(.ultraThinMaterial)
                        .opacity(Double(swell))
                }
            }
        }
        .overlay {
            Capsule().strokeBorder(
                LinearGradient(
                    colors: [Color.white.opacity(rimTop), Color.white.opacity(rimBottom)],
                    startPoint: .top, endPoint: .bottom),
                lineWidth: 0.75 + swell * 0.2)
        }
        .shadow(
            color: .black.opacity(shadowAlpha),
            radius: 2 + swell * 6,
            y: 0.5 + swell * 1.5)
        .frame(width: pillWidth, height: pillHeight)
        .offset(x: pillOffsetX)
        .allowsHitTesting(false)
    }

    private func interpolatedRect(for value: CGFloat) -> CGRect? {
        guard !tabs.isEmpty else { return nil }
        let ordered = tabs.compactMap { frames[$0] }
        guard ordered.count == tabs.count else { return frames[selection] }
        let maxIdx = ordered.count - 1
        if value <= 0 {
            let first = ordered[0]
            let overshoot = value * first.width * 0.25
            return CGRect(x: first.minX + overshoot, y: first.minY, width: first.width, height: first.height)
        }
        if value >= CGFloat(maxIdx) {
            let last = ordered[maxIdx]
            let overshoot = (value - CGFloat(maxIdx)) * last.width * 0.25
            return CGRect(x: last.minX + overshoot, y: last.minY, width: last.width, height: last.height)
        }
        let lower = Int(floor(value))
        let upper = min(maxIdx, lower + 1)
        let t = value - CGFloat(lower)
        let a = ordered[lower]
        let b = ordered[upper]
        return CGRect(
            x: a.minX + (b.minX - a.minX) * t,
            y: a.minY + (b.minY - a.minY) * t,
            width: a.width + (b.width - a.width) * t,
            height: a.height + (b.height - a.height) * t)
    }

    /// Maps a local X coordinate in the tab bar into a continuous fractional tab index (with rubber-band edges).
    private func fractionalIndex(at x: CGFloat) -> CGFloat {
        let ordered = tabs.compactMap { frames[$0] }
        guard ordered.count == tabs.count, !ordered.isEmpty else { return CGFloat(activeIndex) }
        if ordered.count == 1 { return 0 }
        let centers = ordered.map(\.midX)
        if x <= centers[0] {
            let span = max(1, centers[1] - centers[0])
            return rubberBand((x - centers[0]) / span)
        }
        if x >= centers[centers.count - 1] {
            let last = centers.count - 1
            let span = max(1, centers[last] - centers[last - 1])
            return CGFloat(last) + rubberBand((x - centers[last]) / span)
        }
        for i in 0..<(centers.count - 1) {
            if x >= centers[i] && x <= centers[i + 1] {
                let span = max(1, centers[i + 1] - centers[i])
                return CGFloat(i) + (x - centers[i]) / span
            }
        }
        return CGFloat(activeIndex)
    }

    private func tab(nearestTo x: CGFloat) -> Tab {
        var best = selection
        var bestDist = CGFloat.greatestFiniteMagnitude
        for tab in tabs {
            guard let rect = frames[tab] else { continue }
            let dist = abs(x - rect.midX)
            if dist < bestDist {
                bestDist = dist
                best = tab
            }
        }
        return best
    }

    private func tab(containingOrNearestTo x: CGFloat) -> Tab {
        for tab in tabs {
            if let rect = frames[tab], x >= rect.minX - 1 && x <= rect.maxX + 1 {
                return tab
            }
        }
        return tab(nearestTo: x)
    }

    private func handlePressDown(at x: CGFloat) {
        let now = ProcessInfo.processInfo.systemUptime
        scrubState = ScrubState(startX: x, didDrag: false, lastX: x, lastTime: now)
        withAnimation(.easeOut(duration: 0.16)) {
            transition.lift = 0.85
        }
    }

    private func handleDrag(at x: CGFloat) {
        let now = ProcessInfo.processInfo.systemUptime
        guard var state = scrubState else {
            handlePressDown(at: x)
            return
        }
        if abs(x - state.startX) > 4 { state.didDrag = true }
        let dt = max(0.004, now - state.lastTime)
        let vx = (x - state.lastX) / dt
        state.lastX = x
        state.lastTime = now
        scrubState = state

        if state.didDrag {
            let frac = fractionalIndex(at: x)
            transition.interactiveIndex = frac
            if transition.lift < 1 {
                withAnimation(.easeOut(duration: 0.14)) {
                    transition.lift = 1
                }
            }
            let normalizedV = max(-1, min(1, vx / 520))
            transition.stretch = transition.stretch * 0.55 + normalizedV * 0.45
        }
    }

    private func handlePressUp(at x: CGFloat) {
        let state = scrubState
        scrubState = nil
        let chosen = tab(nearestTo: x)
        let chosenIndex = tabs.firstIndex(of: chosen) ?? activeIndex

        if state?.didDrag == true {
            animatedIndex = CGFloat(chosenIndex)
            onSelect(chosen)
            withAnimation(.spring(duration: 0.30, bounce: 0.18)) {
                transition.interactiveIndex = CGFloat(chosenIndex)
                transition.stretch = 0
                transition.lift = 0
            }
            Task { @MainActor in
                try? await Task.sleep(for: .milliseconds(320))
                if scrubState == nil, transition.interactiveIndex == CGFloat(chosenIndex) {
                    transition.interactiveIndex = nil
                }
            }
        } else {
            if chosen != selection {
                onSelect(chosen)
            } else {
                withAnimation(.easeInOut(duration: 0.22)) {
                    transition.lift = 0
                    transition.stretch = 0
                }
            }
        }
    }
}

/// Hosts pull request tabs in a horizontally swipeable page strip coupled 1:1 with `PullTabTransition`.
struct PullTabPager<Page: View>: View {
    let tabs: [PullTab]
    let selection: PullTab
    let enabled: Bool
    let transition: PullTabTransition
    let onSelect: (PullTab) -> Void
    @ViewBuilder let page: (PullTab) -> Page

    var body: some View {
        LiquidTabPager(
            tabs: tabs,
            selection: selection,
            enabled: enabled,
            transition: transition,
            onSelect: onSelect,
            page: page
        )
    }
}

/// Hosts generic tabs in a horizontally swipeable page strip coupled 1:1 with `PullTabTransition`.
struct LiquidTabPager<Tab: Hashable, Page: View>: View {
    let tabs: [Tab]
    let selection: Tab
    let enabled: Bool
    let transition: PullTabTransition
    let onSelect: (Tab) -> Void
    @ViewBuilder let page: (Tab) -> Page

    private var activeIndex: Int {
        tabs.firstIndex(of: selection) ?? 0
    }

    var body: some View {
        GeometryReader { geometry in
            let width = max(1, geometry.size.width)
            let displayProgress = transition.interactiveIndex ?? CGFloat(activeIndex)
            let isSliding = transition.interactiveIndex != nil

            ZStack(alignment: .leading) {
                ForEach(Array(tabs.enumerated()), id: \.element) { index, tab in
                    let delta = CGFloat(index) - displayProgress
                    let visible = tab == selection || abs(delta) < 1.001
                    if visible {
                        page(tab)
                            .frame(width: width, height: geometry.size.height)
                            .overlay(alignment: .leading) {
                                if isSliding && index > 0 {
                                    Rectangle()
                                        .fill(Color(nsColor: .separatorColor).opacity(0.65))
                                        .frame(width: 1)
                                }
                            }
                            .offset(x: delta * width)
                    }
                }
            }
            .frame(width: width, height: geometry.size.height, alignment: .leading)
            .clipped()
            .background {
                HorizontalPageScrollMonitor(
                    tabCount: tabs.count,
                    currentIndex: activeIndex,
                    enabled: enabled,
                    transition: transition,
                    onSelectIndex: { idx in
                        guard tabs.indices.contains(idx) else { return }
                        onSelect(tabs[idx])
                    })
            }
        }
    }
}

private func rubberBand(_ overshoot: CGFloat) -> CGFloat {
    let sign: CGFloat = overshoot < 0 ? -1 : 1
    let absVal = abs(overshoot)
    return sign * (absVal / (1 + absVal * 3.5)) * 0.32
}

/// AppKit overlay for the toolbar tab bar that opts out of window dragging (`mouseDownCanMoveWindow = false`),
/// accepts first-mouse clicks, tracks hover, and delivers smooth tap + press-drag scrub coordinates.
private struct TabBarInputOverlay: NSViewRepresentable {
    let toolTip: String?
    let onAttach: (NSView) -> Void
    let onHoverX: (CGFloat?) -> Void
    let onPressDown: (CGFloat) -> Void
    let onDrag: (CGFloat) -> Void
    let onPressUp: (CGFloat) -> Void

    func makeNSView(context: Context) -> TabBarInputNSView {
        let view = TabBarInputNSView()
        update(view)
        onAttach(view)
        return view
    }

    func updateNSView(_ nsView: TabBarInputNSView, context: Context) {
        update(nsView)
        onAttach(nsView)
    }

    private func update(_ view: TabBarInputNSView) {
        if view.toolTip != toolTip { view.toolTip = toolTip }
        view.onHoverX = onHoverX
        view.onPressDown = onPressDown
        view.onDrag = onDrag
        view.onPressUp = onPressUp
    }
}

@MainActor
private final class TabBarInputNSView: NSControl {
    var onHoverX: ((CGFloat?) -> Void)?
    var onPressDown: ((CGFloat) -> Void)?
    var onDrag: ((CGFloat) -> Void)?
    var onPressUp: ((CGFloat) -> Void)?

    private var trackingArea: NSTrackingArea?
    private var trackingMouse = false

    override var intrinsicContentSize: NSSize {
        NSSize(width: NSView.noIntrinsicMetric, height: NSView.noIntrinsicMetric)
    }

    override var mouseDownCanMoveWindow: Bool { false }
    override func acceptsFirstMouse(for event: NSEvent?) -> Bool { true }

    override func hitTest(_ point: NSPoint) -> NSView? {
        guard !isHidden, alphaValue > 0 else { return nil }
        let local = convert(point, from: superview)
        return bounds.contains(local) ? self : nil
    }

    override func updateTrackingAreas() {
        super.updateTrackingAreas()
        if let trackingArea { removeTrackingArea(trackingArea) }
        let area = NSTrackingArea(
            rect: bounds,
            options: [.activeAlways, .inVisibleRect, .mouseEnteredAndExited, .mouseMoved],
            owner: self,
            userInfo: nil)
        addTrackingArea(area)
        trackingArea = area
    }

    override func mouseMoved(with event: NSEvent) {
        onHoverX?(convert(event.locationInWindow, from: nil).x)
    }

    override func mouseExited(with event: NSEvent) {
        onHoverX?(nil)
    }

    override func mouseDown(with event: NSEvent) {
        trackingMouse = true
        onPressDown?(convert(event.locationInWindow, from: nil).x)
    }

    override func mouseDragged(with event: NSEvent) {
        guard trackingMouse else { return }
        onDrag?(convert(event.locationInWindow, from: nil).x)
    }

    override func mouseUp(with event: NSEvent) {
        guard trackingMouse else { return }
        trackingMouse = false
        onPressUp?(convert(event.locationInWindow, from: nil).x)
    }
}

/// Monitors two-finger trackpad horizontal swipes and horizontal scroll-wheel input over the page viewport
/// (and over the toolbar tab bar) to smoothly glide between pull request tabs with 120Hz spring settle physics.
private struct HorizontalPageScrollMonitor: NSViewRepresentable {
    let tabCount: Int
    let currentIndex: Int
    let enabled: Bool
    let transition: PullTabTransition
    let onSelectIndex: (Int) -> Void

    func makeNSView(context: Context) -> PagerMonitorView {
        let view = PagerMonitorView()
        view.configure(
            tabCount: tabCount,
            currentIndex: currentIndex,
            enabled: enabled,
            transition: transition,
            onSelectIndex: onSelectIndex)
        return view
    }

    func updateNSView(_ nsView: PagerMonitorView, context: Context) {
        nsView.configure(
            tabCount: tabCount,
            currentIndex: currentIndex,
            enabled: enabled,
            transition: transition,
            onSelectIndex: onSelectIndex)
    }
}

@MainActor
private final class PagerMonitorView: NSView {
    private var tabCount = 0
    private var currentIndex = 0
    private var enabled = false
    private var transition: PullTabTransition?
    private var onSelectIndex: ((Int) -> Void)?

    private var eventMonitor: Any?
    private var displayLink: CADisplayLink?

    private enum AxisLock { case undecided, vertical, horizontal }

    // Live trackpad gesture state.
    private var axisLock: AxisLock = .undecided
    private var startIndex: CGFloat = 0
    private var accumulatedX: CGFloat = 0
    private var pendingDX: CGFloat = 0
    private var pendingDY: CGFloat = 0
    private var velocityPagesPerSec: CGFloat = 0
    private var lastEventTime: TimeInterval = 0
    private var swallowMomentum = false

    // Discrete horizontal scroll wheel state (e.g. MX Master thumb wheel / Shift+wheel).
    private var discreteAccumX: CGFloat = 0
    private var lastDiscreteTime: TimeInterval = 0
    private var discreteCooldownUntil: TimeInterval = 0

    // 120Hz velocity-continuous spring settle state.
    private var springPos: CGFloat = 0
    private var springVel: CGFloat = 0
    private var springTarget: CGFloat = 0
    private var springLastTime: CFTimeInterval = 0

    func configure(
        tabCount: Int,
        currentIndex: Int,
        enabled: Bool,
        transition: PullTabTransition,
        onSelectIndex: @escaping (Int) -> Void
    ) {
        self.tabCount = tabCount
        self.currentIndex = currentIndex
        self.enabled = enabled
        self.transition = transition
        self.onSelectIndex = onSelectIndex
    }

    override func viewDidMoveToWindow() {
        super.viewDidMoveToWindow()
        if window != nil {
            installMonitor()
        } else {
            tearDown()
        }
    }

    deinit {
        if let eventMonitor { NSEvent.removeMonitor(eventMonitor) }
        displayLink?.invalidate()
    }

    private func installMonitor() {
        guard eventMonitor == nil else { return }
        eventMonitor = NSEvent.addLocalMonitorForEvents(matching: .scrollWheel) { [weak self] event in
            guard let self else { return event }
            return MainActor.assumeIsolated { self.consumeScrollWheel(event) } ? nil : event
        }
    }

    private func tearDown() {
        if let eventMonitor {
            NSEvent.removeMonitor(eventMonitor)
            self.eventMonitor = nil
        }
        stopSpring()
    }

    /// Returns `true` when the pager claims the scroll event and it should not reach underlying views.
    private func consumeScrollWheel(_ event: NSEvent) -> Bool {
        guard enabled, tabCount > 1, let window, event.window === window, window.attachedSheet == nil else {
            return false
        }
        // Only respond when the pointer is over the page viewport or over the toolbar's tab bar.
        let location = event.locationInWindow
        let localPoint = convert(location, from: nil)
        let inViewport = bounds.contains(localPoint)
        let inTabBar: Bool = {
            guard let bar = transition?.tabBarView, bar.window === window else { return false }
            return bar.convert(bar.bounds, to: nil).insetBy(dx: -8, dy: -6).contains(location)
        }()
        guard inViewport || inTabBar else { return false }

        // Swallow leftover momentum frames from a swipe we already claimed so the newly shown page stays put.
        if !event.momentumPhase.isEmpty {
            if swallowMomentum {
                if event.momentumPhase.contains(.ended) || event.momentumPhase.contains(.cancelled) {
                    swallowMomentum = false
                }
                return true
            }
            return false
        }

        // Discrete horizontal wheel (non-trackpad mouse or Shift+wheel).
        if event.phase.isEmpty {
            return consumeDiscreteWheel(event, inTabBar: inTabBar)
        }

        return consumeTrackpadGesture(event, inTabBar: inTabBar)
    }

    private func consumeTrackpadGesture(_ event: NSEvent, inTabBar: Bool) -> Bool {
        let phase = event.phase
        let dx = event.scrollingDeltaX
        let dy = event.scrollingDeltaY

        if phase.contains(.mayBegin) || phase.contains(.began) {
            swallowMomentum = false
            axisLock = .undecided
            pendingDX = 0
            pendingDY = 0
            accumulatedX = 0
            velocityPagesPerSec = 0
            lastEventTime = event.timestamp
            // Interruptible: if a spring settle is still running, catch it right in flight.
            if displayLink != nil {
                startIndex = springPos
                stopSpring()
            } else {
                startIndex = CGFloat(currentIndex)
            }
            return false
        }

        if phase.contains(.changed) {
            if axisLock == .vertical { return false }

            if axisLock == .undecided {
                pendingDX += dx
                pendingDY += dy
                guard hypot(pendingDX, pendingDY) >= 2.5 else { return false }
                if abs(pendingDY) >= abs(pendingDX) * 0.85 {
                    axisLock = .vertical
                    return false
                }
                let scrollDelta = -pendingDX
                if !inTabBar, childWantsHorizontalScroll(at: event.locationInWindow, scrollDelta: scrollDelta) {
                    axisLock = .vertical
                    return false
                }
                axisLock = .horizontal
                accumulatedX = pendingDX
                lastEventTime = event.timestamp
                updateInteractiveProgress(dt: 0.016, stepDX: pendingDX, inTabBar: inTabBar)
                return true
            }

            let dt = max(0.004, min(0.05, event.timestamp - lastEventTime))
            lastEventTime = event.timestamp
            accumulatedX += dx
            updateInteractiveProgress(dt: dt, stepDX: dx, inTabBar: inTabBar)
            return true
        }

        if phase.contains(.ended) || phase.contains(.cancelled) {
            defer { axisLock = .undecided }
            guard axisLock == .horizontal else { return false }
            swallowMomentum = true

            let cancelled = phase.contains(.cancelled)
            let maxIdx = tabCount - 1
            let base = Int(startIndex.rounded())
            let currentProgress = transition?.interactiveIndex ?? CGFloat(currentIndex)
            let deltaFromBase = currentProgress - CGFloat(base)

            let targetIndex: Int
            if cancelled {
                targetIndex = min(max(base, 0), maxIdx)
            } else if deltaFromBase > 0.22 || velocityPagesPerSec > 0.7 {
                targetIndex = min(maxIdx, base + 1)
            } else if deltaFromBase < -0.22 || velocityPagesPerSec < -0.7 {
                targetIndex = max(0, base - 1)
            } else {
                targetIndex = min(max(base, 0), maxIdx)
            }

            if targetIndex != currentIndex {
                onSelectIndex?(targetIndex)
            }
            startSpring(from: currentProgress, velocity: velocityPagesPerSec, to: CGFloat(targetIndex))
            return true
        }

        return false
    }

    private func updateInteractiveProgress(dt: TimeInterval, stepDX: CGFloat, inTabBar: Bool) {
        let span = inTabBar ? max(160, bounds.width * 0.35) : max(360, bounds.width * 0.82)
        let rawDelta = -accumulatedX / span
        // Limit a single swipe to ±1 page (plus gentle rubber-band) so one flick never skips multiple tabs.
        let clampedDelta = max(-1.12, min(1.12, rawDelta))
        let rawProgress = startIndex + clampedDelta
        let maxIdx = CGFloat(tabCount - 1)

        let damped: CGFloat
        if rawProgress < 0 {
            damped = rubberBand(rawProgress)
        } else if rawProgress > maxIdx {
            damped = maxIdx + rubberBand(rawProgress - maxIdx)
        } else {
            damped = rawProgress
        }

        let instantVel = (-stepDX / span) / CGFloat(dt)
        velocityPagesPerSec = velocityPagesPerSec * 0.55 + instantVel * 0.45

        // Ramp lift smoothly up as the user pulls away from rest (and back down if they pull back).
        let distFromStart = abs(damped - startIndex)
        let distFromRest = abs(damped - damped.rounded())
        let targetLift = min(1, max(distFromStart / 0.16, distFromRest / 0.18) + min(0.5, abs(velocityPagesPerSec) * 0.16))
        let currentLift = transition?.lift ?? 0
        let alpha = min(1, CGFloat(dt) * 18)

        transition?.interactiveIndex = damped
        transition?.lift = currentLift + (targetLift - currentLift) * alpha
        transition?.stretch = max(-1, min(1, velocityPagesPerSec / 3.2))
    }

    private func consumeDiscreteWheel(_ event: NSEvent, inTabBar: Bool) -> Bool {
        let rawDX = event.scrollingDeltaX
        let rawDY = event.scrollingDeltaY
        guard abs(rawDX) > abs(rawDY) * 1.2, abs(rawDX) > 0.1 else { return false }

        let dx = event.hasPreciseScrollingDeltas ? rawDX : rawDX * 14
        let scrollDelta = -dx
        if !inTabBar, childWantsHorizontalScroll(at: event.locationInWindow, scrollDelta: scrollDelta) {
            return false
        }

        let now = event.timestamp
        if now < discreteCooldownUntil { return true }
        if now - lastDiscreteTime > 0.25 { discreteAccumX = 0 }
        lastDiscreteTime = now
        discreteAccumX += dx

        let threshold: CGFloat = 24
        guard abs(discreteAccumX) >= threshold else { return true }
        let step = discreteAccumX < 0 ? 1 : -1
        discreteAccumX = 0

        let current = currentIndex
        let next = min(max(current + step, 0), tabCount - 1)
        guard next != current else { return true }

        discreteCooldownUntil = now + 0.34
        onSelectIndex?(next)
        startSpring(from: CGFloat(current), velocity: CGFloat(step) * 3.8, to: CGFloat(next))
        return true
    }

    /// Checks whether a horizontally scrollable child under the cursor (wide diff, code snippet,
    /// preview chip bar, or a `WKWebView` with back/forward history) should handle this scroll instead.
    private func childWantsHorizontalScroll(at windowPoint: NSPoint, scrollDelta: CGFloat) -> Bool {
        guard let hit = window?.contentView?.hitTest(windowPoint) else { return false }
        var node: NSView? = hit
        while let view = node {
            if view === self { break }
            if let diffScroll = view as? DiffScrollView {
                return diffScroll.canScrollHorizontally?(scrollDelta) ?? false
            }
            if let webView = view as? WKWebView {
                // Let WKWebView perform back/forward gestures when history exists in that direction,
                // and avoid stealing leftward swipes on the last tab (Preview) where wide pages may scroll.
                if scrollDelta < 0, webView.canGoBack { return true }
                if scrollDelta > 0, webView.canGoForward { return true }
                if scrollDelta > 0, currentIndex >= tabCount - 1 { return true }
                return false
            }
            if let scrollView = view as? NSScrollView, let doc = scrollView.documentView {
                let visible = scrollView.contentView.bounds
                let docWidth = doc.bounds.width
                if docWidth > visible.width + 1.5 {
                    if scrollDelta > 0, visible.maxX < docWidth - 1.5 { return true }
                    if scrollDelta < 0, visible.minX > 1.5 { return true }
                }
            }
            node = view.superview
        }
        return false
    }

    private func startSpring(from position: CGFloat, velocity: CGFloat, to target: CGFloat) {
        stopSpring()
        springPos = position
        springVel = max(-9, min(9, velocity))
        springTarget = target
        springLastTime = CACurrentMediaTime()
        transition?.interactiveIndex = position

        let link = displayLink(target: self, selector: #selector(stepSpring(_:)))
        link.preferredFrameRateRange = CAFrameRateRange(minimum: 80, maximum: 120, preferred: 120)
        link.add(to: .main, forMode: .common)
        displayLink = link
    }

    private func stopSpring() {
        displayLink?.invalidate()
        displayLink = nil
    }

    @objc private func stepSpring(_ link: CADisplayLink) {
        let now = CACurrentMediaTime()
        let dt = CGFloat(min(1.0 / 30.0, max(1.0 / 240.0, now - springLastTime)))
        springLastTime = now

        // Crisp, subtly bouncy liquid spring (stiffness 300, damping 27).
        let stiffness: CGFloat = 300
        let damping: CGFloat = 27
        let displacement = springPos - springTarget
        let acceleration = -stiffness * displacement - damping * springVel
        springVel += acceleration * dt
        springPos += springVel * dt

        transition?.interactiveIndex = springPos
        transition?.stretch = max(-1, min(1, springVel / 4.0))

        // Grow on launch and shrink seamlessly back into the resting pill as the spring arrives.
        let remaining = abs(displacement)
        let speed = abs(springVel)
        let targetLift = min(1, remaining / 0.30 + speed * 0.11)
        let currentLift = transition?.lift ?? 0
        let rate: CGFloat = targetLift > currentLift ? 22 : 14
        let nextLift = currentLift + (targetLift - currentLift) * min(1, dt * rate)
        transition?.lift = (nextLift < 0.004 && targetLift < 0.004) ? 0 : nextLift

        if remaining < 0.0018 && speed < 0.025 && nextLift < 0.008 {
            stopSpring()
            transition?.interactiveIndex = nil
            transition?.stretch = 0
            transition?.lift = 0
        }
    }
}
