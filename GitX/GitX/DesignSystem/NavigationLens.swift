import SwiftUI

// SwiftUI renderer based on the motion and optics of GlassTabs / GlassLens
// by Bilal Abdullah Gürşen (MIT), as demonstrated by LeiBox.
// https://github.com/bilalgursen/liquid-glass
// https://leibox.pantoria.cn/docs/animations/liquid-glass-tabs
struct NavigationLens: Equatable {
    let frame: CGRect
    let strength: CGFloat

    // Convert angular frequency and damping ratio to stiffness and damping at unit mass.
    static let slide = Animation.interpolatingSpring(stiffness: 196, damping: 21)
    static let follow = Animation.interpolatingSpring(stiffness: 1600, damping: 79.92)
    static let holdTime: TimeInterval = 0.1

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

    static func expanded(_ rect: CGRect, lift: CGFloat) -> CGRect {
        let t = min(1.15, max(0, lift))
        return rect.insetBy(dx: -rect.width * 0.06 * t, dy: -rect.height * 0.175 * t)
    }

    // The middle magnifies by 12%. The outer 35% of the bevel pulls a
    // progressively deeper sample in from the rim, with no jump at the join.
    static func bandWidth(height: CGFloat, strength: CGFloat) -> CGFloat {
        height * (0.42 + 0.2775 * strength) * 0.35
    }

    static func sampleInset(depth: CGFloat, height: CGFloat, strength: CGFloat) -> CGFloat {
        guard height > 0 else { return 0 }
        let t = min(1, max(0, depth / bandWidth(height: height, strength: strength)))
        let edge = 1 - t * t * (3 - 2 * t)
        return height * (6 + 31 * strength) / 80 * 0.9 * strength * pow(edge, 1.6)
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
        _ selection: Selection, in space: Namespace.ID, frame: CGRect?, press: CGRect? = nil
    ) -> some View {
        modifier(SelectionMotion(selection: selection, space: space, frame: frame, press: press))
    }

    // Apply to pure SwiftUI artwork only. Buttons, drag sources and accessibility
    // remain live at their original coordinates through the entire transition.
    func refractableLabel(in frame: CGRect?) -> some View {
        modifier(RefractableLabel(frame: frame))
    }
}

private struct GlassTrack: ViewModifier {
    let visible: Bool
    @Environment(\.isGlassUI) private var glass
    @Environment(\.colorScheme) private var scheme
    @Environment(\.colorSchemeContrast) private var contrast
    @Environment(\.navigationTransparency) private var amount

    func body(content: Content) -> some View {
        let palette = GlassPalette(scheme: scheme)
        content
            .padding(glass ? 4 : 0)
            .background {
                if glass && visible {
                    Capsule().fill(amount > 0 && contrast != .increased ? palette.segmentTrack : palette.control)
                }
            }
    }
}

private struct SelectionMotion<Selection: Equatable>: ViewModifier {
    let selection: Selection
    let space: Namespace.ID
    let frame: CGRect?
    let press: CGRect?
    @Environment(\.navigationTransparency) private var amount
    @Environment(\.colorSchemeContrast) private var contrast
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    func body(content: Content) -> some View {
        let motion = !reduceMotion && amount > 0 && contrast != .increased
        let touch = motion ? press : nil
        let rect = touch ?? frame ?? .zero
        let current = selection
        let travel = motion && frame != nil
        content
            .coordinateSpace(name: space)
            .keyframeAnimator(initialValue: CGFloat.zero, trigger: motion ? current : nil) { view, phase in
                view.modifier(TravelingPill(rect: rect, lift: touch != nil ? 1 : (travel ? max(0, phase) : 0)))
                    .animation(travel ? NavigationLens.slide : nil, value: current)
                    .animation(motion ? (touch == nil ? NavigationLens.slide : NavigationLens.follow) : nil, value: touch)
            } keyframes: { _ in
                SpringKeyframe(1, duration: 0.22, spring: Spring(mass: 1, stiffness: 256, damping: 19.2))
                CubicKeyframe(1, duration: 0.10)
                SpringKeyframe(0, duration: 0.32, spring: Spring(mass: 1, stiffness: 256, damping: 19.2))
            }
    }
}

private struct TravelingPill: AnimatableModifier {
    var rect: CGRect
    var lift: CGFloat
    @Environment(\.colorScheme) private var scheme
    @Environment(\.colorSchemeContrast) private var contrast
    @Environment(\.navigationTransparency) private var amount

    var animatableData: AnimatablePair<CGRect.AnimatableData, CGFloat> {
        get { .init(rect.animatableData, lift) }
        set { rect.animatableData = newValue.first; lift = newValue.second }
    }

    func body(content: Content) -> some View {
        let palette = GlassPalette(scheme: scheme)
        let glass = amount > 0 && contrast != .increased
        let t = glass && !rect.isEmpty ? min(1, max(0, lift)) : 0
        let bounds = NavigationLens.expanded(rect, lift: glass ? lift : 0)
        content
            .environment(\.navigationLens, t > 0.001 ? NavigationLens(frame: bounds, strength: t) : nil)
            .background(alignment: .topLeading) {
                if !bounds.isEmpty {
                    Capsule()
                        .fill((glass ? palette.restingPill : palette.selectedSegment).opacity(1 - t * 0.81))
                        .overlay {
                            if t > 0 {
                                GlassEdge(shape: Capsule(), lift: t).opacity(t * 0.72)
                            } else if contrast == .increased {
                                Capsule().strokeBorder(Color.primary.opacity(0.5))
                            }
                        }
                        .shadow(color: .black.opacity(0.28 * t), radius: bounds.height * 0.25, y: bounds.height * 0.16)
                        .frame(width: bounds.width, height: bounds.height)
                        .offset(x: bounds.minX, y: bounds.minY)
                        .allowsHitTesting(false)
                        .accessibilityHidden(true)
                }
            }
    }
}

private struct RefractableLabel: ViewModifier {
    let frame: CGRect?
    @Environment(\.navigationLens) private var lens

    func body(content: Content) -> some View {
        let covered = frame.map { lens?.frame.intersects($0) == true } ?? false
        content
            .opacity(covered ? 0 : 1)
            .overlay {
                if covered, let lens, let frame {
                    let local = lens.frame.offsetBy(dx: -frame.minX, dy: -frame.minY)
                    Canvas { context, size in
                        guard let artwork = context.resolveSymbol(id: 0) else { return }
                        draw(artwork, in: &context, size: size, rect: local, strength: lens.strength)
                    } symbols: {
                        content.tag(0)
                    }
                    .allowsHitTesting(false)
                    .accessibilityHidden(true)
                }
            }
            .animation(nil, value: covered)
    }

    // Reuse a single resolved symbol. Sample concentric bands only where the
    // lens crosses artwork. Hard clip adjacent bands to avoid hairline gaps.
    private func draw(_ artwork: GraphicsContext.ResolvedSymbol, in context: inout GraphicsContext,
                      size: CGSize, rect: CGRect, strength: CGFloat) {
        let bounds = CGRect(origin: .zero, size: size)
        guard rect.intersects(bounds) else {
            context.draw(artwork, in: bounds)
            return
        }
        var outside = context
        outside.clip(to: Capsule().path(in: rect), style: FillStyle(antialiased: false), options: .inverse)
        outside.draw(artwork, in: bounds)

        let height = rect.height / (1 + 0.35 * strength)
        let band = NavigationLens.bandWidth(height: height, strength: strength)
        let steps = max(1, Int(ceil(band * 2)))
        for i in 0...steps {
            let depth = CGFloat(i) * band / CGFloat(steps)
            let inner = depth + band / CGFloat(steps)
            let box = rect.insetBy(dx: depth, dy: depth)
            guard box.intersects(bounds) else { break }
            var clip = Capsule().path(in: box)
            if i < steps {
                clip.addPath(Capsule().path(in: rect.insetBy(dx: inner, dy: inner)))
            }
            var layer = context
            layer.clip(to: clip, style: FillStyle(eoFill: true, antialiased: false))
            let pull = NavigationLens.sampleInset(depth: (depth + inner) / 2, height: height, strength: strength)
            let zoom = 1 + 0.12 * strength
            // The strongest bend crosses the outside edge of the letter.
            // Diffuse that reflection, leaving the centre perfectly sharp.
            let rim = strength * (1 - depth / band)
            if rim > 0.01 {
                layer.addFilter(.blur(radius: rim * 1.2))
                layer.opacity = 1 - rim * 0.5
            }
            layer.translateBy(x: rect.midX, y: rect.midY)
            layer.scaleBy(x: zoom * box.width / max(1, box.width - pull * 2), y: zoom)
            layer.translateBy(x: -rect.midX, y: -rect.midY)
            layer.draw(artwork, in: bounds)
        }
    }
}
