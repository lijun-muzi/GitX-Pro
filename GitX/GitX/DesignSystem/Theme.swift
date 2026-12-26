import SwiftUI

enum GitXTheme {
    // OfferLoop-inspired vibrant accent gradient pairs
    static let accentPairs: [(start: Color, end: Color, name: String)] = [
        (Color(hex: 0xF06A4E), Color(hex: 0xD94E3B), "珊瑚橙红"),
        (Color(hex: 0x4A8EF7), Color(hex: 0x2F66E8), "钴蓝"),
        (Color(hex: 0xF29F3D), Color(hex: 0xDC6B28), "琥珀橙"),
        (Color(hex: 0x39B87A), Color(hex: 0x1E8E62), "翡翠绿"),
        (Color(hex: 0x32B5AD), Color(hex: 0x1C8B94), "青碧"),
        (Color(hex: 0x8A63F2), Color(hex: 0x6242D4), "紫罗兰"),
        (Color(hex: 0xEC5B8E), Color(hex: 0xC83A6B), "玫粉"),
        (Color(hex: 0x5B6DF2), Color(hex: 0x3C49C9), "靛蓝")
    ]

    static func accentGradient(for index: Int) -> LinearGradient {
        let pair = accentPairs[abs(index) % accentPairs.count]
        return LinearGradient(
            colors: [pair.start, pair.end],
            startPoint: .topLeading,
            endPoint: .bottomTrailing
        )
    }

    static func accentColor(for index: Int) -> Color {
        accentPairs[abs(index) % accentPairs.count].start
    }

    static func graphLaneColor(_ index: Int) -> Color {
        let colors: [Color] = [
            Color(hex: 0x3B82F6),
            Color(hex: 0xEC5B8E),
            Color(hex: 0x10B981),
            Color(hex: 0xF59E0B),
            Color(hex: 0x8B5CF6),
            Color(hex: 0x06B6D4),
            Color(hex: 0xEF4444),
            Color(hex: 0x6366F1)
        ]
        return colors[abs(index) % colors.count]
    }

    // Heatmap intensity palette (warm emerald-teal inspired, crisp in both light & dark)
    static func heatmapColor(level: Int, scheme: ColorScheme) -> Color {
        if scheme == .dark {
            switch level {
            case ...0: return Color.white.opacity(0.07)
            case 1: return Color(hex: 0x1F5E48)
            case 2: return Color(hex: 0x268562)
            case 3: return Color(hex: 0x33B07F)
            default: return Color(hex: 0x4ED8A0)
            }
        } else {
            switch level {
            case ...0: return Color.black.opacity(0.055)
            case 1: return Color(hex: 0xBCEAD5)
            case 2: return Color(hex: 0x73D2A9)
            case 3: return Color(hex: 0x2EB17C)
            default: return Color(hex: 0x147A53)
            }
        }
    }

    // Semantic colors for file changes (IDEA-inspired clarity adapted to GitX light & dark glass theme)
    static func changeKindColor(_ kind: GitChangeKind, scheme: ColorScheme) -> Color {
        switch kind {
        case .modified: return scheme == .dark ? Color(hex: 0x60A5FA) : Color(hex: 0x2563EB)
        case .added: return scheme == .dark ? Color(hex: 0x34D399) : Color(hex: 0x059669)
        case .untracked: return scheme == .dark ? Color(hex: 0x34D399) : Color(hex: 0x10B981)
        case .deleted: return scheme == .dark ? Color(hex: 0x9CA3AF) : Color(hex: 0x6B7280)
        case .renamed, .copied: return scheme == .dark ? Color(hex: 0x2DD4BF) : Color(hex: 0x0D9488)
        case .unmerged: return Color(hex: 0xEF4444)
        }
    }

    static func changeFileNameColor(_ kind: GitChangeKind, scheme: ColorScheme, isProtected: Bool = false) -> Color {
        let base = changeKindColor(kind, scheme: scheme)
        return isProtected ? base.opacity(0.65) : base
    }

    static func cardSurface(scheme: ColorScheme) -> Color {
        scheme == .dark ? Color(hex: 0x161A24).opacity(0.94) : Color.white.opacity(0.90)
    }

    static func cardBorder(scheme: ColorScheme) -> Color {
        scheme == .dark ? Color.white.opacity(0.10) : Color.black.opacity(0.065)
    }

    static func subtleFill(scheme: ColorScheme) -> Color {
        scheme == .dark ? Color.white.opacity(0.07) : Color.black.opacity(0.04)
    }
}

extension Color {
    init(hex: UInt32, opacity: Double = 1.0) {
        let r = Double((hex >> 16) & 0xFF) / 255.0
        let g = Double((hex >> 8) & 0xFF) / 255.0
        let b = Double(hex & 0xFF) / 255.0
        self.init(.sRGB, red: r, green: g, blue: b, opacity: opacity)
    }
}

struct AmbientCanvasBackground: View {
    @Environment(\.colorScheme) private var scheme

    var body: some View {
        GlassPalette(scheme: scheme).canvas.ignoresSafeArea()
    }
}

// MARK: - GlassCard Modifier & Container

private struct WorkspacePanelModifier: ViewModifier {
    let padding: CGFloat
    @Environment(\.colorScheme) private var scheme

    func body(content: Content) -> some View {
        let palette = GlassPalette(scheme: scheme)
        let outline = RoundedRectangle(cornerRadius: 10, style: .continuous)
        content
            .padding(padding)
            .background(palette.surface)
            .clipShape(outline)
            .overlay { outline.strokeBorder(palette.border, lineWidth: 1).allowsHitTesting(false) }
    }
}

private struct GlassCardModifier: ViewModifier {
    let padding: CGFloat
    @Environment(\.colorScheme) private var scheme

    func body(content: Content) -> some View {
        let palette = GlassPalette(scheme: scheme)
        let outline = RoundedRectangle(cornerRadius: 12, style: .continuous)
        content
            .padding(padding)
            .background(palette.surface, in: outline)
            .overlay { outline.strokeBorder(palette.border, lineWidth: 1).allowsHitTesting(false) }
    }
}

extension View {
    /// Split views crop outer shadows to rectangular pane bounds. Keep the surface,
    /// scrolling content and border inside the same continuous curve.
    func workspacePanel(padding: CGFloat = 0) -> some View {
        modifier(WorkspacePanelModifier(padding: padding))
    }

    func glassCard(padding: CGFloat = 16) -> some View {
        modifier(GlassCardModifier(padding: padding))
    }
}

// MARK: - GlassPillSegmentedControl

struct GlassPillSegmentedControl<Option: Hashable & Identifiable>: View {
    let options: [Option]
    @Binding var selection: Option
    let label: (Option) -> String
    var symbol: ((Option) -> String)? = nil
    var selectedTint: Color? = nil
    var fullWidth: Bool = false
    var compact: Bool = false

    @Environment(\.isEnabled) private var enabled
    @GestureState private var touch: DragGesture.Value?
    @State private var frames: [Option.ID: CGRect] = [:]

    @Namespace private var namespace

    var body: some View {
        HStack(spacing: compact ? 2 : 4) {
            ForEach(options) { option in
                GlassSegmentedOptionButton(
                    title: label(option),
                    labelFrame: frames[option.id],
                    symbol: symbol?(option),
                    selectedTint: selectedTint,
                    isSelected: selection == option,
                    fullWidth: fullWidth,
                    compact: compact
                ) {
                    choose(option)
                }
                .onGeometryChange(for: CGRect.self) { geometry in
                    geometry.frame(in: .named(namespace))
                } action: { rect in
                    frames[option.id] = rect
                }
                .onDisappear { frames[option.id] = nil }
            }
        }
        .navigationHighlight(selection, in: namespace, frame: frames[selection.id],
                             press: pressRect, scrubbing: isScrubbing, segmented: true)
        .contentShape(Rectangle())
        .simultaneousGesture(scrub, isEnabled: enabled)
        .glassTrack(visible: symbol == nil)
    }

    private func choose(_ option: Option) {
        guard enabled, option != selection else { return }
        selection = option
    }

    private var isScrubbing: Bool {
        guard let touch else { return false }
        return abs(touch.translation.width) >= 4
    }

    private var pressRect: CGRect? {
        guard let touch, let start = NavigationLens.target(at: touch.startLocation, in: frames),
              var rect = frames[start] else { return nil }
        if isScrubbing {
            let x = touch.location.x
            let trackEnd = frames.values.map(\.maxX).max() ?? rect.maxX
            rect.origin.x = min(max(0, x - rect.width / 2), max(0, trackEnd - rect.width))
        }
        return rect
    }

    // Buttons keep keyboard, accessibility and ordinary click handling. Only a
    // horizontal scrub commits a different item when the pointer is released.
    private var scrub: some Gesture {
        DragGesture(minimumDistance: 0, coordinateSpace: .named(namespace))
            .updating($touch) { value, state, _ in state = value }
            .onEnded { value in
                guard abs(value.translation.width) >= 4,
                      let id = NavigationLens.target(at: value.location, in: frames),
                      let target = options.first(where: { $0.id == id }) else { return }
                choose(target)
            }
    }
}

private struct GlassSegmentedOptionButton: View {
    private struct LabelID: Hashable {
        let content: String
        let color: Color
    }

    let title: String
    let labelFrame: CGRect?
    let symbol: String?
    let selectedTint: Color?
    let isSelected: Bool
    let fullWidth: Bool
    let compact: Bool
    let action: () -> Void

    @State private var isHovered = false
    @Environment(\.colorScheme) private var scheme

    var body: some View {
        Button(action: action) {
            artwork
                .foregroundStyle(labelColor)
                .refractableLabel(in: labelFrame, artworkID: LabelID(content: symbol ?? title, color: labelColor))
                .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .accessibilityLabel(title)
        .accessibilityAddTraits(isSelected ? .isSelected : [])
        .actionPointer()
        .onHover { isHovered = $0 }
    }

    @ViewBuilder private var artwork: some View {
        if let symbol {
            Image(systemName: symbol)
                .font(.system(size: 11.5, weight: .semibold))
                .frame(width: 26, height: 24)
                .help(title)
        } else {
            Text(title)
                .font(.system(size: compact ? 11.5 : 12.5, weight: .semibold))
                .lineLimit(1)
                .frame(maxWidth: fullWidth ? .infinity : nil)
                .padding(.horizontal, compact ? 8 : 12.5)
                .padding(.vertical, compact ? 3.5 : 6.5)
        }
    }

    private var labelColor: Color {
        if isSelected { return selectedTint ?? .primary }
        return isHovered ? .primary : GlassPalette(scheme: scheme).secondary
    }
}

// MARK: - Glass Buttons & Filter Toggle Pills

enum GlassButtonSize {
    case compact
    case regular
    case large

    var height: CGFloat {
        switch self {
        case .compact: return 26
        case .regular: return 32
        case .large: return 38
        }
    }

    var horizontalPadding: CGFloat {
        switch self {
        case .compact: return 11
        case .regular: return 15
        case .large: return 18
        }
    }

    var fontSize: CGFloat {
        switch self {
        case .compact: return 11.5
        case .regular: return 12.5
        case .large: return 13.5
        }
    }

    var iconSize: CGFloat {
        switch self {
        case .compact: return 10.5
        case .regular: return 11.5
        case .large: return 13
        }
    }
}

struct GlassPrimaryButtonStyle: ButtonStyle {
    var size: GlassButtonSize = .regular

    func makeBody(configuration: Configuration) -> some View {
        GlassPrimaryButtonBody(configuration: configuration, size: size)
    }
}

private struct GlassPrimaryButtonBody: View {
    let configuration: ButtonStyleConfiguration
    let size: GlassButtonSize

    @Environment(\.isEnabled) private var isEnabled
    @Environment(\.colorScheme) private var scheme
    @State private var isHovered = false

    var body: some View {
        configuration.label
            .font(.system(size: size.fontSize, weight: .semibold))
            .lineLimit(1)
            .foregroundStyle(isEnabled ? Color.white : Color.secondary)
            .padding(.horizontal, size.horizontalPadding)
            .frame(height: size.height)
            .background {
                Capsule(style: .continuous)
                    .fill(isEnabled ? GlassPalette.primaryButton : GitXTheme.subtleFill(scheme: scheme))
                    .brightness(configuration.isPressed ? -0.08 : isHovered ? 0.04 : 0)
            }
            .overlay {
                Capsule(style: .continuous)
                    .strokeBorder(isEnabled ? Color.white.opacity(0.24) : GitXTheme.cardBorder(scheme: scheme), lineWidth: 1)
            }
            .opacity(isEnabled ? 1.0 : 0.6)
            .scaleEffect(configuration.isPressed && isEnabled ? 0.98 : 1.0)
            .animation(.easeOut(duration: 0.14), value: configuration.isPressed)
            .animation(.easeOut(duration: 0.14), value: isHovered)
            .contentShape(Capsule())
            .actionPointer()
            .onHover { isHovered = $0 }
    }
}

struct GlassSecondaryButtonStyle: ButtonStyle {
    var tint: Color? = nil
    var size: GlassButtonSize = .regular

    func makeBody(configuration: Configuration) -> some View {
        GlassSecondaryButtonBody(
            configuration: configuration,
            tint: tint,
            size: size
        )
    }
}

private struct GlassSecondaryButtonBody: View {
    let configuration: ButtonStyleConfiguration
    let tint: Color?
    let size: GlassButtonSize

    @Environment(\.isEnabled) private var isEnabled
    @Environment(\.colorScheme) private var scheme
    @State private var isHovered = false

    var body: some View {
        let fg: Color = {
            if !isEnabled { return .secondary }
            if let tint { return tint }
            return isHovered ? .primary : .primary.opacity(0.86)
        }()

        let fill: Color = {
            if let tint {
                return tint.opacity(isHovered ? (scheme == .dark ? 0.22 : 0.15) : (scheme == .dark ? 0.14 : 0.09))
            }
            return GlassPalette(scheme: scheme).control.opacity(isHovered ? 0.75 : 1)
        }()

        let border: Color = {
            if let tint {
                return tint.opacity(isHovered ? 0.45 : 0.28)
            }
            return isHovered ? Color.primary.opacity(scheme == .dark ? 0.20 : 0.12) : GitXTheme.cardBorder(scheme: scheme)
        }()

        configuration.label
            .font(.system(size: size.fontSize, weight: .semibold))
            .lineLimit(1)
            .foregroundStyle(fg)
            .padding(.horizontal, size.horizontalPadding)
            .frame(height: size.height)
            .background {
                Capsule(style: .continuous)
                    .fill(fill)
                    .shadow(
                        color: Color.black.opacity(scheme == .dark ? 0.22 : (isHovered ? 0.08 : 0.04)),
                        radius: isHovered ? 6 : 3,
                        x: 0,
                        y: isHovered ? 2 : 1
                    )
            }
            .overlay {
                Capsule(style: .continuous)
                    .strokeBorder(border, lineWidth: 1)
            }
            .opacity(isEnabled ? 1.0 : 0.5)
            .scaleEffect(configuration.isPressed && isEnabled ? 0.98 : 1.0)
            .animation(.easeOut(duration: 0.14), value: configuration.isPressed)
            .animation(.easeOut(duration: 0.14), value: isHovered)
            .contentShape(Capsule())
            .actionPointer()
            .onHover { isHovered = $0 }
    }
}

struct GlassDestructiveButtonStyle: ButtonStyle {
    var filled: Bool = false
    var size: GlassButtonSize = .regular

    func makeBody(configuration: Configuration) -> some View {
        GlassDestructiveButtonBody(
            configuration: configuration,
            filled: filled,
            size: size
        )
    }
}

private struct GlassDestructiveButtonBody: View {
    let configuration: ButtonStyleConfiguration
    let filled: Bool
    let size: GlassButtonSize

    @Environment(\.isEnabled) private var isEnabled
    @Environment(\.colorScheme) private var scheme
    @State private var isHovered = false

    private let danger = Color(hex: 0xEF4444)

    var body: some View {
        configuration.label
            .font(.system(size: size.fontSize, weight: .semibold))
            .lineLimit(1)
            .foregroundStyle(filled ? Color.white : danger)
            .padding(.horizontal, size.horizontalPadding)
            .frame(height: size.height)
            .background {
                Capsule(style: .continuous)
                    .fill(
                        filled
                            ? danger.opacity(isHovered ? 0.92 : 1.0)
                            : danger.opacity(isHovered ? (scheme == .dark ? 0.24 : 0.16) : (scheme == .dark ? 0.15 : 0.09))
                    )
            }
            .overlay {
                Capsule(style: .continuous)
                    .strokeBorder(filled ? Color.white.opacity(0.2) : danger.opacity(isHovered ? 0.5 : 0.28), lineWidth: 1)
            }
            .opacity(isEnabled ? 1.0 : 0.5)
            .scaleEffect(configuration.isPressed && isEnabled ? 0.98 : 1.0)
            .animation(.easeOut(duration: 0.14), value: configuration.isPressed)
            .animation(.easeOut(duration: 0.14), value: isHovered)
            .contentShape(Capsule())
            .actionPointer()
            .onHover { isHovered = $0 }
    }
}

struct GlassCircleIconButton: View {
    let symbol: String
    var size: CGFloat = 28
    var iconSize: CGFloat = 12
    var tint: Color? = nil
    var isDestructive: Bool = false
    var useCardSurface: Bool = false
    var help: String = ""
    let action: () -> Void

    @Environment(\.colorScheme) private var scheme
    @State private var isHovered = false

    private var activeTint: Color {
        if isDestructive { return Color(hex: 0xEF4444) }
        if let tint { return tint }
        return .primary
    }

    var body: some View {
        Button(action: action) {
            Image(systemName: symbol)
                .font(.system(size: iconSize, weight: .semibold))
                .foregroundStyle(isHovered || isDestructive || tint != nil ? activeTint.opacity(isHovered ? 1.0 : 0.85) : Color.secondary)
                .frame(width: size, height: size)
                .background(backgroundColor, in: Circle())
                .contentShape(Circle())
        }
        .buttonStyle(.plain)
        .help(help)
        .actionPointer()
        .onHover { isHovered = $0 }
    }

    private var backgroundColor: Color {
        guard isHovered else { return .clear }
        if isDestructive {
            return Color(hex: 0xEF4444).opacity(scheme == .dark ? 0.22 : 0.14)
        }
        if useCardSurface { return scheme == .dark ? Color(hex: 0x1F2433) : Color.white }
        return scheme == .dark ? Color.white.opacity(0.13) : Color.black.opacity(0.08)
    }
}

struct GlassFilterTogglePill: View {
    let title: String
    let icon: String
    @Binding var isOn: Bool
    var compact: Bool = false

    @Environment(\.colorScheme) private var scheme
    @State private var isHovered = false

    var body: some View {
        let tint = GlassPalette(scheme: scheme).accent
        Button {
            withAnimation(.spring(response: 0.24, dampingFraction: 0.85)) {
                isOn.toggle()
            }
        } label: {
            HStack(spacing: compact ? 4 : 5.5) {
                Image(systemName: icon)
                    .font(.system(size: compact ? 10 : 11, weight: .semibold))
                Text(title)
                    .font(.system(size: compact ? 11 : 12, weight: isOn ? .semibold : .medium))
                    .lineLimit(1)
            }
            .foregroundStyle(isOn ? (scheme == .dark ? Color(hex: 0x93C5FD) : tint) : (isHovered ? Color.primary : Color.secondary))
            .padding(.horizontal, compact ? 8.5 : 11.5)
            .frame(height: compact ? 27 : 32)
            .background {
                Capsule(style: .continuous)
                    .fill(
                        isOn
                            ? tint.opacity(scheme == .dark ? 0.24 : 0.13)
                            : (isHovered ? GitXTheme.cardSurface(scheme: scheme) : GitXTheme.subtleFill(scheme: scheme))
                    )
            }
            .contentShape(Capsule())
        }
        .buttonStyle(.plain)
        .actionPointer()
        .onHover { isHovered = $0 }
    }
}

// MARK: - Glass Form Inputs, Dividers & Sheet Containers

struct GlassHairlineDivider: View {
    @Environment(\.colorScheme) private var scheme

    var body: some View {
        Rectangle()
            .fill(GitXTheme.cardBorder(scheme: scheme))
            .frame(height: 1)
    }
}

struct GlassInputSurfaceModifier: ViewModifier {
    var minHeight: CGFloat = 34
    var cornerRadius: CGFloat = 10
    @Environment(\.colorScheme) private var scheme

    func body(content: Content) -> some View {
        content
            .padding(.horizontal, 12)
            .padding(.vertical, 7)
            .frame(minHeight: minHeight)
            .background(
                GitXTheme.subtleFill(scheme: scheme),
                in: RoundedRectangle(cornerRadius: cornerRadius, style: .continuous)
            )
            .overlay {
                RoundedRectangle(cornerRadius: cornerRadius, style: .continuous)
                    .strokeBorder(GitXTheme.cardBorder(scheme: scheme), lineWidth: 1)
            }
    }
}

extension View {
    func glassInputField(minHeight: CGFloat = 34, cornerRadius: CGFloat = 10) -> some View {
        modifier(GlassInputSurfaceModifier(minHeight: minHeight, cornerRadius: cornerRadius))
    }
}

struct GlassFieldRow<Content: View>: View {
    let label: String
    var labelWidth: CGFloat? = nil
    @ViewBuilder let content: Content

    var body: some View {
        if let labelWidth {
            HStack(spacing: 12) {
                Text(label)
                    .font(.system(size: 12.5, weight: .medium))
                    .foregroundStyle(.secondary)
                    .frame(width: labelWidth, alignment: .leading)
                content
            }
        } else {
            VStack(alignment: .leading, spacing: 6) {
                Text(label)
                    .font(.system(size: 12, weight: .semibold))
                    .foregroundStyle(.secondary)
                content
            }
        }
    }
}

struct GlassSheetContainer<Header: View, Content: View, Footer: View>: View {
    @ViewBuilder let header: Header
    @ViewBuilder let content: Content
    @ViewBuilder let footer: Footer

    var body: some View {
        ZStack {
            AmbientCanvasBackground()

            VStack(spacing: 0) {
                header
                    .padding(.horizontal, 20)
                    .padding(.top, 18)
                    .padding(.bottom, 14)

                GlassHairlineDivider()

                content
                    .padding(20)
                    .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)

                GlassHairlineDivider()

                footer
                    .padding(.horizontal, 20)
                    .padding(.vertical, 14)
            }
        }
    }
}

struct GlassSheetBadgeIcon: View {
    let symbol: String
    var size: CGFloat = 40
    var cornerRadius: CGFloat = 11

    var body: some View {
        ZStack {
            RoundedRectangle(cornerRadius: cornerRadius, style: .continuous)
                .fill(GlassPalette.primaryButton)
            RoundedRectangle(cornerRadius: cornerRadius, style: .continuous)
                .strokeBorder(Color.white.opacity(0.28), lineWidth: 1)
            Image(systemName: symbol)
                .font(.system(size: size * 0.44, weight: .bold))
                .foregroundStyle(.white)
        }
        .frame(width: size, height: size)
    }
}

// MARK: - FloatingGlassDock

struct FloatingGlassDock: View {
    @Binding var selection: NavigationDestination
    var onAddRepo: () -> Void
    @Namespace private var dockNamespace
    @Environment(\.colorScheme) private var scheme
    @Environment(\.appLanguage) private var lang

    private enum DockTab: String, CaseIterable, Identifiable {
        case dashboard = "全局总览"
        case stats = "数据统计"
        var id: String { rawValue }
        func title(in lang: AppLanguage) -> String {
            switch self {
            case .dashboard: return lang.t("全局总览", "Overview")
            case .stats: return lang.t("数据统计", "Stats")
            }
        }
        var icon: String {
            switch self {
            case .dashboard: return "square.grid.2x2"
            case .stats: return "chart.bar.xaxis"
            }
        }
    }

    var body: some View {
        controls.glassControlGroup()
    }

    private var controls: some View {
        HStack(spacing: 6) {
            HStack(spacing: 4) {
                ForEach(DockTab.allCases) { tab in
                    let isActive = (tab == .dashboard && selection == .dashboard)
                        || (tab == .stats && selection == .globalStats)
                    Button {
                        withAnimation(.spring(response: 0.3, dampingFraction: 0.8)) {
                            selection = tab == .dashboard ? .dashboard : .globalStats
                        }
                    } label: {
                        HStack(spacing: 6) {
                            Image(systemName: tab.icon)
                                .font(.system(size: 12.5, weight: .semibold))
                            Text(tab.title(in: lang))
                                .font(.system(size: 12.5, weight: isActive ? .semibold : .medium))
                        }
                        .foregroundStyle(isActive ? (scheme == .dark ? Color(hex: 0x93C5FD) : Color(hex: 0x1D4ED8)) : Color.primary.opacity(0.78))
                        .padding(.horizontal, 14)
                        .padding(.vertical, 8)
                        .background {
                            if isActive {
                                Capsule(style: .continuous)
                                    .fill(scheme == .dark ? Color(hex: 0x2563EB).opacity(0.28) : Color(hex: 0xE8F1FF))
                                    .overlay {
                                        Capsule(style: .continuous)
                                            .strokeBorder(Color(hex: 0x4A8EF7).opacity(scheme == .dark ? 0.48 : 0.28), lineWidth: 1)
                                    }
                                    .matchedGeometryEffect(id: "dock-active", in: dockNamespace)
                            }
                        }
                        .contentShape(Capsule())
                    }
                    .buttonStyle(.plain)
                }
            }
            .padding(5)
            .navigationGlass(in: Capsule(), role: .floating)

            Button(action: onAddRepo) {
                Image(systemName: "plus")
                    .font(.system(size: 14, weight: .bold))
                    .foregroundStyle(scheme == .dark ? Color(hex: 0x34D399) : Color(hex: 0x1E8E62))
                    .frame(width: 40, height: 40)
                    .navigationGlass(in: Circle(), role: .floating)
            }
            .buttonStyle(.plain)
            .help(lang.t("添加本地仓库", "Add Local Repository"))
        }
    }
}

// MARK: - KPI Tile

struct HeroKPITile: View {
    @Environment(\.colorScheme) private var scheme
    let title: String
    let value: String
    let subtitle: String?

    init(title: String, value: String, subtitle: String? = nil) {
        self.title = title
        self.value = value
        self.subtitle = subtitle
    }

    var body: some View {
        let palette = GlassPalette(scheme: scheme)
        VStack(alignment: .leading, spacing: 4) {
            Text(title)
                .font(.system(size: 11.5, weight: .medium))
                .foregroundStyle(palette.secondary)
            HStack(alignment: .firstTextBaseline, spacing: 6) {
                Text(value)
                    .font(.system(size: 24, weight: .bold, design: .rounded))
                    .foregroundStyle(Color.primary)
                    .monospacedDigit()
                    .contentTransition(.numericText())
                if let subtitle {
                    Text(subtitle)
                        .font(.system(size: 11, weight: .medium))
                        .foregroundStyle(palette.secondary)
                }
            }
        }
        .frame(maxWidth: .infinity, alignment: .leading)
        .padding(.horizontal, 14)
        .padding(.vertical, 11)
        .background {
            RoundedRectangle(cornerRadius: 14, style: .continuous)
                .fill(palette.grouped)
        }
    }
}

// MARK: - RepoAvatarBadge

struct RepoAvatarBadge: View {
    var size: CGFloat = 34
    var cornerRadius: CGFloat = 10
    var showShadow: Bool = true
    var imagePath: String? = nil

    var body: some View {
        if let customImage = RepoIconCache.shared.image(for: imagePath) {
            Image(nsImage: customImage)
                .resizable()
                .interpolation(.high)
                .scaledToFill()
                .frame(width: size, height: size)
                .clipShape(RoundedRectangle(cornerRadius: cornerRadius, style: .continuous))
                .overlay {
                    RoundedRectangle(cornerRadius: cornerRadius, style: .continuous)
                        .strokeBorder(Color.primary.opacity(0.08), lineWidth: 1)
                }
                .shadow(
                    color: showShadow ? Color.black.opacity(0.16) : .clear,
                    radius: showShadow ? 4 : 0,
                    x: 0,
                    y: showShadow ? 2 : 0
                )
        } else {
            Image(systemName: "folder")
                .font(.system(size: min(23, size * 0.75), weight: .medium))
                .symbolRenderingMode(.monochrome)
                .frame(width: size, height: size)
        }
    }
}

// MARK: - StatusBadgePill

struct StatusBadgePill: View {
    let text: String
    var icon: String? = nil
    var tint: Color = .secondary
    var filled: Bool = false

    var body: some View {
        HStack(spacing: 3.5) {
            if let icon {
                Image(systemName: icon)
                    .font(.system(size: 9.5, weight: .semibold))
            }
            Text(text)
                .font(.system(size: 10.5, weight: .semibold))
                .lineLimit(1)
        }
        .foregroundStyle(filled ? Color.white : tint)
        .padding(.horizontal, 7)
        .padding(.vertical, 3)
        .background {
            Capsule(style: .continuous)
                .fill(filled ? tint : tint.opacity(0.13))
        }
    }
}

// MARK: - Toast Overlay

struct ToastOverlay: View {
    let toast: ToastItem

    var body: some View {
        HStack(spacing: 8) {
            Image(systemName: toast.isError ? "exclamationmark.triangle.fill" : "checkmark.circle.fill")
                .font(.system(size: 13, weight: .semibold))
                .foregroundStyle(toast.isError ? Color(hex: 0xEF4444) : Color(hex: 0x10B981))
            Text(toast.message)
                .font(.system(size: 12.5, weight: .medium))
                .foregroundStyle(.primary)
                .lineLimit(2)
        }
        .padding(.horizontal, 16)
        .padding(.vertical, 10)
        .background(.ultraThinMaterial, in: Capsule(style: .continuous))
        .overlay {
            Capsule(style: .continuous)
                .strokeBorder(Color.primary.opacity(0.1), lineWidth: 1)
        }
        .shadow(color: Color.black.opacity(0.14), radius: 14, x: 0, y: 6)
    }
}

// MARK: - Relative Time Formatter

enum DateDisplay {
    private static let historyTimestamp: DateFormatter = {
        let formatter = DateFormatter()
        formatter.locale = Locale(identifier: "en_US_POSIX")
        formatter.timeZone = .autoupdatingCurrent
        formatter.dateFormat = "yyyy-MM-dd HH:mm:ss"
        return formatter
    }()

    static func historyString(from date: Date) -> String {
        historyTimestamp.string(from: date)
    }

    private static let relativeZh: RelativeDateTimeFormatter = {
        let fmt = RelativeDateTimeFormatter()
        fmt.locale = Locale(identifier: "zh_CN")
        fmt.unitsStyle = .short
        return fmt
    }()

    private static let relativeEn: RelativeDateTimeFormatter = {
        let fmt = RelativeDateTimeFormatter()
        fmt.locale = Locale(identifier: "en_US")
        fmt.unitsStyle = .short
        return fmt
    }()

    private static let fullDateZh: DateFormatter = {
        let fmt = DateFormatter()
        fmt.locale = Locale(identifier: "zh_CN")
        fmt.dateFormat = "yyyy年M月d日 EEEE"
        return fmt
    }()

    private static let fullDateEn: DateFormatter = {
        let fmt = DateFormatter()
        fmt.locale = Locale(identifier: "en_US")
        fmt.dateFormat = "EEEE, MMM d, yyyy"
        return fmt
    }()

    private static let compactDateTimeZh: DateFormatter = {
        let fmt = DateFormatter()
        fmt.locale = Locale(identifier: "zh_CN")
        fmt.dateFormat = "yyyy-MM-dd HH:mm"
        return fmt
    }()

    private static let compactDateTimeEn: DateFormatter = {
        let fmt = DateFormatter()
        fmt.locale = Locale(identifier: "en_US")
        fmt.dateFormat = "yyyy-MM-dd HH:mm"
        return fmt
    }()

    private static let monthZh: DateFormatter = {
        let fmt = DateFormatter()
        fmt.locale = Locale(identifier: "zh_CN")
        fmt.dateFormat = "M月"
        return fmt
    }()

    private static let monthEn: DateFormatter = {
        let fmt = DateFormatter()
        fmt.locale = Locale(identifier: "en_US")
        fmt.dateFormat = "MMM"
        return fmt
    }()

    static func relativeString(from date: Date?, language: AppLanguage = L10n.current) -> String {
        guard let date else { return "—" }
        let formatter = language.isEnglish ? relativeEn : relativeZh
        return formatter.localizedString(for: date, relativeTo: Date())
    }

    static func fullDateString(from date: Date, language: AppLanguage = L10n.current) -> String {
        let formatter = language.isEnglish ? fullDateEn : fullDateZh
        return formatter.string(from: date)
    }

    static func compactDateTimeString(from date: Date, language: AppLanguage = L10n.current) -> String {
        let formatter = language.isEnglish ? compactDateTimeEn : compactDateTimeZh
        return formatter.string(from: date)
    }

    static func monthLabel(from date: Date, language: AppLanguage = L10n.current) -> String {
        let formatter = language.isEnglish ? monthEn : monthZh
        return formatter.string(from: date)
    }
}
