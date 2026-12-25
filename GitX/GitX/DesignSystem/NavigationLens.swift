import SwiftUI

// SwiftUI renderer based on the motion and optics of GlassTabs / GlassLens
// by Bilal Abdullah Gürşen (MIT), as demonstrated by LeiBox.
// https://github.com/bilalgursen/liquid-glass
// https://leibox.pantoria.cn/docs/animations/liquid-glass-tabs
struct NavigationLens: Equatable {
    let frame: CGRect
    let strength: CGFloat
    let baseHeight: CGFloat

    static let slide = Animation.interpolatingSpring(LensMotion.travel)

    // Distance to the item's edge, not its centre. A long label must keep
    // its entire hit area even when the next item is much shorter.
    static func target<ID>(at point: CGPoint, in frames: [ID: CGRect]) -> ID? {
        guard !frames.isEmpty else { return nil }
        let track = frames.values.reduce(CGRect.null) { $0.union($1) }
        guard track.contains(point) else { return nil }
        func distance(_ rect: CGRect) -> CGFloat {
            max(0, rect.minX - point.x, point.x - rect.maxX)
        }
        return frames.min {
            (distance($0.value), $0.value.minX) < (distance($1.value), $1.value.minX)
        }?.key
    }

    static func expanded(_ rect: CGRect, lift: CGFloat, verticalGrowth: CGFloat = 0.35) -> CGRect {
        let t = min(1.15, max(0, lift))
        return rect.insetBy(dx: -rect.width * 0.06 * t, dy: -rect.height * verticalGrowth * t / 2)
    }

    // The outer 35% of the bevel eases from true size at the edge to
    // magnification in the centre. Bound the displacement for long titles.
    static func bandWidth(height: CGFloat, strength: CGFloat) -> CGFloat {
        height * (0.42 + 0.2775 * strength) * 0.35
    }

    static func magnification(depth: CGFloat, width: CGFloat, height: CGFloat, strength: CGFloat) -> CGFloat {
        guard height > 0, width > 0, strength > 0 else { return 1 }
        let t = min(1, max(0, depth / bandWidth(height: height, strength: strength)))
        let blend = t * t * (3 - 2 * t)
        return 1 + min(0.12, 9 / width) * strength * blend
    }
}

private enum LensKey: EnvironmentKey {
    static let defaultValue: NavigationLens? = nil
}

private extension EnvironmentValues {
    var navigationLens: NavigationLens? {
        get { self[LensKey.self] }
        set { self[LensKey.self] = newValue }
    }
}

extension View {
    func glassTrack(visible: Bool = true) -> some View {
        modifier(GlassTrack(visible: visible))
    }

    func navigationHighlight<Selection: Equatable>(
        _ selection: Selection, in space: Namespace.ID, frame: CGRect?, press: CGRect? = nil,
        scrubbing: Bool = false, travel: Spring = LensMotion.travel
    ) -> some View {
        modifier(SelectionMotion(selection: selection, space: space, frame: frame, press: press,
                                 scrubbing: scrubbing, travel: travel))
    }

    // Apply to pure SwiftUI artwork only. Buttons, drag sources and accessibility
    // remain live at their original coordinates through the entire transition.
    func refractableLabel(in frame: CGRect?, artworkID: some Hashable) -> some View {
        RefractableLabel(artwork: self, frame: frame, artworkID: artworkID)
    }
}

private struct GlassTrack: ViewModifier {
    let visible: Bool
    @Environment(\.colorScheme) private var scheme
    @Environment(\.colorSchemeContrast) private var contrast
    @Environment(\.navigationTransparency) private var amount

    func body(content: Content) -> some View {
        let palette = GlassPalette(scheme: scheme)
        content
            .padding(4)
            .background {
                if visible {
                    Capsule().fill(amount > 0 && contrast != .increased ? palette.segmentTrack : palette.control)
                }
            }
    }
}

// LeiBox GlassLens keeps the glass raised while travelling, even if a click
// was shorter than one frame. Keep separate springs for the travel and the
// press. The slider's velocity-dependent stretch only affects the artwork.
// https://leibox.pantoria.cn/docs/animations/liquid-glass-slider
struct LensMotion {
    static let travel = Spring(stiffness: 576, damping: 36)
    // Repository tabs are much farther apart than segments. Give the text
    // time to pass through the lens and damp the overshoot on long jumps.
    static let tabTravel = Spring(stiffness: 361, damping: 31)
    private static let press = Spring(stiffness: 484, damping: 26.4)
    private(set) var rect: CGRect
    private(set) var lift: CGFloat = 0
    private var velocity = CGRect.AnimatableData.zero
    private var liftVelocity: CGFloat = 0
    private var landedAt: CGRect?

    init(rect: CGRect) { self.rect = rect }

    // CGRect animates its origin and size separately. Track the centre so a
    // change in label width alone can't pull the reflection sideways.
    var direction: CGFloat {
        let speed = velocity.first.first + velocity.second.first / 2
        return min(1, max(-1, speed / 1000))
    }

    // A quick click crosses the first glyphs before the lift spring peaks.
    // Bring the optics forward while travelling without changing the spring.
    var opticalStrength: CGFloat {
        let t = min(1, max(0, lift))
        return t + abs(direction) * t * (1 - t)
    }

    var bounds: CGRect {
        let stretch = abs(direction) * 0.04
        // Leave vertical room for the crest in a 40 pt scrolling tab strip.
        // The small negative part of the spring compresses on landing.
        let box = NavigationLens.expanded(rect, lift: lift, verticalGrowth: 0.22)
        let compression = min(0.12, max(0, -lift))
        return box.insetBy(dx: rect.width * (0.06 * compression - 0.5 * stretch),
                           dy: rect.height * (0.11 * compression + 0.225 * stretch))
    }

    // Preserve velocity on retarget. Never use the animation clock to
    // change the selection or to decide whether a click was successful.
    mutating func step(to target: CGRect, held: Bool, scrubbing: Bool, dt: TimeInterval,
                       travel: Spring = Self.travel) -> Bool {
        let start = rect.midX - target.midX
        if landedAt != target { landedAt = nil }
        if scrubbing {
            rect = target
            velocity = .zero
        } else {
            travel.update(value: &rect.animatableData, velocity: &velocity,
                          target: target.animatableData, deltaTime: dt)
        }
        // Once the centre arrives, recoil must not cause a second lift.
        let remaining = rect.midX - target.midX
        if abs(remaining) <= target.width * 0.06 || start * remaining < 0 { landedAt = target }
        let goal: CGFloat = held || landedAt == nil ? 1 : 0
        Self.press.update(value: &lift, velocity: &liftVelocity, target: goal, deltaTime: dt)
        let delta = rect.animatableData - target.animatableData
        if delta.magnitudeSquared < 0.01 && velocity.magnitudeSquared < 4 &&
            abs(lift - goal) < 0.005 && abs(liftVelocity) < 0.1 {
            rect = target
            velocity = .zero
            lift = goal
            liftVelocity = 0
            return false
        }
        return true
    }
}

private struct SelectionMotion<Selection: Equatable>: ViewModifier {
    let selection: Selection
    let space: Namespace.ID
    let frame: CGRect?
    let press: CGRect?
    let scrubbing: Bool
    let travel: Spring
    @Environment(\.navigationTransparency) private var amount
    @Environment(\.colorSchemeContrast) private var contrast
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @State private var lens = LensMotion(rect: .zero)
    @State private var lastFrame: TimeInterval?

    private struct Target: Equatable {
        let selection: Selection
        let frame: CGRect?
        let press: CGRect?
        let scrubbing: Bool
        let enabled: Bool
    }

    func body(content: Content) -> some View {
        let enabled = !reduceMotion && amount > 0 && contrast != .increased
        let target = Target(selection: selection, frame: frame, press: press, scrubbing: scrubbing, enabled: enabled)
        let moving = enabled && frame != nil && (lastFrame != nil || press != nil)
        let bounds = moving ? lens.bounds : frame ?? .zero
        let strength = moving ? lens.opticalStrength : 0
        content
            .coordinateSpace(name: space)
            .environment(\.navigationLens, strength > 0.045
                ? NavigationLens(frame: bounds, strength: strength, baseHeight: lens.rect.height) : nil)
            .background(alignment: .topLeading) {
                if !bounds.isEmpty {
                    LensPill(strength: strength, direction: moving ? lens.direction : 0)
                        .frame(width: bounds.width, height: bounds.height)
                        .offset(x: bounds.minX, y: bounds.minY)
                        .allowsHitTesting(false)
                        .accessibilityHidden(true)
                }
            }
            .background {
                // Only the moving control needs a display clock. Resting and
                // held lenses, including controls in inactive panes, are idle.
                if let lastFrame {
                    TimelineView(.animation) { tick in
                        Color.clear.onChange(of: tick.date) {
                            let now = CACurrentMediaTime()
                            advance(target, at: now, dt: now - lastFrame)
                        }
                    }
                    .allowsHitTesting(false)
                }
            }
            .onChange(of: target, initial: true) { old, next in
                guard next.enabled, old.enabled, let from = old.frame, let to = next.frame,
                      old.selection != next.selection || old.press != next.press || next.scrubbing || lastFrame != nil else {
                    lastFrame = nil
                    lens = LensMotion(rect: next.frame ?? .zero)
                    return
                }
                if lastFrame == nil && old.press == nil { lens = LensMotion(rect: from) }
                // Badge or title widths can change while switching. Keep the
                // current velocity and let the next tick use the new bounds.
                if lastFrame != nil && old.press == next.press && old.selection == next.selection { return }
                if from == to && old.press == nil && next.press == nil { return }
                let now = CACurrentMediaTime()
                advance(next, at: now, dt: lastFrame.map { now - $0 } ?? 1.0 / 60)
            }
    }

    private func advance(_ target: Target, at now: TimeInterval, dt: TimeInterval) {
        guard let goal = target.press ?? target.frame else { return }
        let running = lens.step(to: goal, held: target.press != nil, scrubbing: target.scrubbing,
                                dt: min(1.0 / 45, max(0, dt)), travel: travel)
        lastFrame = running ? now : nil
    }
}

private struct LensPill: View {
    let strength: CGFloat
    let direction: CGFloat
    @Environment(\.colorScheme) private var scheme
    @Environment(\.colorSchemeContrast) private var contrast
    @Environment(\.navigationTransparency) private var amount

    var body: some View {
        let palette = GlassPalette(scheme: scheme)
        let glass = amount > 0 && contrast != .increased
        Capsule()
            .fill(glass ? palette.restingPill.opacity(1 - amount * 0.22 - strength * 0.65) : palette.selectedSegment)
            .overlay {
                if glass {
                    if strength > 0.01 {
                        // A reflection rolls across the same surface as it moves.
                        // No second stroke or shadow at the transition to clear glass.
                        Capsule().fill(RadialGradient(
                            colors: [.white.opacity(strength * (scheme == .dark ? 0.14 : 0.33)), .clear],
                            center: UnitPoint(x: 0.5 + 0.42 * direction, y: -0.16),
                            startRadius: 0, endRadius: 44
                        ))
                        // A cool highlight and its warm reflection meet on the
                        // curved ends. The straight sides stay neutral.
                        Capsule().strokeBorder(
                            LinearGradient(colors: [.clear, .clear, Color(red: 0.34, green: 0.65, blue: 1),
                                                    .white, Color(red: 1, green: 0.60, blue: 0.27), .clear, .clear],
                                           startPoint: .top, endPoint: .bottom),
                            lineWidth: 1.15
                        )
                        .opacity(strength * (scheme == .dark ? 0.78 : 0.60))
                    }
                    GlassEdge(shape: Capsule(), lift: strength).opacity(0.46 + 0.18 * strength)
                } else if contrast == .increased {
                    Capsule().strokeBorder(Color.primary.opacity(0.5))
                }
            }
            .shadow(color: .black.opacity(glass ? 0.07 + 0.09 * strength : 0),
                    radius: 1.8 + 4 * strength, y: 0.7 + 2 * strength)
    }
}

private struct RefractableLabel<Artwork: View, ArtworkID: Hashable>: View {
    let artwork: Artwork
    let frame: CGRect?
    let artworkID: ArtworkID
    @Environment(\.navigationLens) private var lens
    @Environment(\.displayScale) private var scale
    @Environment(\.colorScheme) private var scheme

    var body: some View {
        let covered = frame.map { lens?.frame.intersects($0) == true } ?? false
        artwork
            .opacity(covered ? 0 : 1)
            .overlay {
                if covered, let lens, let frame {
                    let local = lens.frame.offsetBy(dx: -frame.minX, dy: -frame.minY)
                    GeometryReader { proxy in
                        LensArtwork(artwork: artwork, size: proxy.size, scale: scale, scheme: scheme,
                                    lens: NavigationLens(frame: local, strength: lens.strength, baseHeight: lens.baseHeight))
                            .id(artworkID)
                    }
                    .allowsHitTesting(false)
                    .accessibilityHidden(true)
                }
            }
            .animation(nil, value: covered)
    }
}

// A short-lived, label-sized source. Reuse it during travel and discard it
// on exit. The AppKit drag overlay and the actual button are never rasterized.
private struct LensArtwork<Artwork: View>: View {
    let artwork: Artwork
    let size: CGSize
    let scale: CGFloat
    let scheme: ColorScheme
    let lens: NavigationLens
    @State private var source: LensBitmap?

    private struct SourceKey: Equatable {
        let size: CGSize
        let scale: CGFloat
        let scheme: ColorScheme
    }

    var body: some View {
        Group {
            if let image = source?.refracted(by: lens) {
                Image(decorative: image, scale: scale)
                    .resizable()
            } else {
                artwork
            }
        }
        .frame(width: size.width, height: size.height)
        .onChange(of: SourceKey(size: size, scale: scale, scheme: scheme), initial: true) {
            source = LensBitmap(artwork, size: size, scale: scale, scheme: scheme)
        }
    }
}
