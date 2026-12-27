import Charts
import SwiftUI

/// Identity for the chart only. A new snapshot or repository starts without a pin.
struct WeeklyTrendSeries: Hashable {
    let points: [WeeklyTrendPoint]
    let through: Date
    private let repositoryID: UUID?
    private let generatedAt: Date

    init(stats: StatsSnapshot, repositoryID: UUID?) {
        points = stats.weeklyTrend
        self.repositoryID = repositoryID
        generatedAt = stats.generatedAt
        // Future slots in the current week are nil, even if we display the snapshot later.
        through = stats.weeks.last?.days.compactMap { $0?.date }.last ?? stats.generatedAt
    }

    func interval(at index: Int, calendar: Calendar = .current) -> Range<Date> {
        let start = points[index].weekStart
        let saturday = calendar.date(byAdding: .day, value: 6, to: start) ?? start
        return start..<max(start, min(saturday, through))
    }

    func readout(at index: Int, language: AppLanguage) -> (dates: String, commits: String) {
        let dates = interval(at: index).formatted(.interval.year().month(.abbreviated).day().locale(language.locale))
        let count = points[index].count
        let commits = language.t("\(count) 次提交", count == 1 ? "1 commit" : "\(count) commits")
        return (dates, commits)
    }

    func detail(at index: Int, language: AppLanguage) -> String {
        let value = readout(at: index, language: language)
        return "\(value.dates)  ·  \(value.commits)"
    }

    func hint(language: AppLanguage, keyboard: Bool = false) -> String {
        if points.allSatisfy({ $0.count == 0 }) {
            return language.t("近 12 周暂无提交", "No commits in the last 12 weeks")
        }
        if keyboard {
            return language.t("左右方向键选周，空格键固定或取消", "Use ← → to browse, Space to pin or unpin.")
        }
        return language.t("悬停查看每周提交，点击固定或取消", "Hover to inspect a week. Click to pin or unpin.")
    }

    func labelStride(width: CGFloat) -> Int {
        // Reserve space for the y-axis and give each M/d label a consistent gap.
        let capacity = max(1, Int((width - 42) / 36))
        return max(1, (points.count + capacity - 1) / capacity)
    }
}

struct WeeklyTrendSelection: Equatable {
    enum Highlight { case none, preview, pinned }

    var preview: Int?
    private(set) var pinned: Int?
    var active: Int? { preview ?? pinned }

    func highlight(at index: Int) -> Highlight {
        guard active == index else { return .none }
        return pinned == index ? .pinned : .preview
    }

    mutating func toggle(_ index: Int) {
        if preview != index { preview = nil }
        pinned = pinned == index ? nil : index
    }

    mutating func move(by step: Int, count: Int) {
        guard count > 0 else { return }
        let start = active ?? (step > 0 ? -1 : count)
        preview = min(max(0, start + step), count - 1)
    }

    // Categorical marks occupy equal slots across the plot, excluding both axes.
    static func index(at location: CGPoint, size: CGSize, count: Int) -> Int? {
        guard count > 0, CGRect(origin: .zero, size: size).contains(location) else { return nil }
        return min(count - 1, Int(location.x / size.width * CGFloat(count)))
    }
}

struct WeeklyTrendChart: View {
    let series: WeeklyTrendSeries

    @Environment(\.appLanguage) private var lang
    @Environment(\.colorScheme) private var scheme
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @State private var selection = WeeklyTrendSelection()
    @State private var pointerFocus = false
    @FocusState private var focused: Bool

    private var palette: GlassPalette { GlassPalette(scheme: scheme) }
    private var showsKeyboardFocus: Bool { focused && !pointerFocus }

    var body: some View {
        VStack(alignment: .leading, spacing: 0) {
            Label(lang.t("近 12 周提交趋势", "12-Week Commit Trend"), systemImage: "chart.bar.fill")
                .font(.system(size: 14, weight: .semibold))
            if series.points.isEmpty {
                Text(lang.t("暂无提交记录可展示", "No commits to display"))
                    .font(.system(size: 12.5))
                    .foregroundStyle(.secondary)
                    .frame(maxWidth: .infinity, minHeight: 260, maxHeight: .infinity)
            } else {
                readout
                GeometryReader { geometry in
                    chart(labelStride: series.labelStride(width: geometry.size.width))
                }
                // Leave room for the axis labels below a 210 pt minimum plot.
                .frame(minHeight: 232, idealHeight: 232, maxHeight: .infinity)
                .padding(.top, 4)
            }
        }
    }

    private var readout: some View {
        HStack(spacing: 5) {
            if let index = selection.active {
                if selection.highlight(at: index) == .pinned {
                    Image(systemName: "pin.fill")
                        .foregroundStyle(palette.accent)
                        .accessibilityLabel(lang.t("已固定", "Pinned"))
                }
                let value = series.readout(at: index, language: lang)
                let commits = Text(value.commits).fontWeight(.semibold).foregroundStyle(palette.accent)
                Text("\(value.dates)  ·  \(commits)")
                    .monospacedDigit()
            } else {
                if showsKeyboardFocus {
                    Image(systemName: "keyboard")
                        .foregroundStyle(palette.accent)
                        .accessibilityHidden(true)
                }
                Text(series.hint(language: lang, keyboard: showsKeyboardFocus))
            }
        }
        .foregroundStyle(palette.secondary)
        .font(.system(size: 11.5, weight: .medium))
        .lineLimit(1)
        .minimumScaleFactor(0.8)
        .frame(maxWidth: .infinity, minHeight: 24, alignment: .leading)
    }

    private func chart(labelStride: Int) -> some View {
        Chart(series.points.indices, id: \.self) { index in
            let point = series.points[index]
            let week = PlottableValue.value(lang.t("周", "Week"), point.label)
            let highlight = selection.highlight(at: index)
            let tint = highlight == .pinned ? 0.10 : 0.06
            RectangleMark(x: week, width: .ratio(1))
                .foregroundStyle(palette.accent.opacity(highlight == .none ? 0 : tint))
                .cornerRadius(4)
            BarMark(x: week, y: .value(lang.t("提交数", "Commits"), point.count))
                .foregroundStyle(palette.accent.mix(with: scheme == .dark ? .white : .black, by: highlight == .none ? 0 : 0.16))
                .cornerRadius(3)
        }
        .chartXAxis {
            AxisMarks { value in
                AxisTick()
                if value.index.isMultiple(of: labelStride) {
                    AxisValueLabel(collisionResolution: .disabled, orientation: .horizontal)
                }
            }
        }
        .chartYScale(domain: .automatic(includesZero: true, dataType: Int.self) { values in
            if values.allSatisfy({ $0 == 0 }) { values = [0, 1] }
        })
        .chartYAxis { AxisMarks(position: .leading, values: .automatic(minimumStride: 1.0)) }
        .chartOverlay { proxy in
            GeometryReader { geometry in
                if let anchor = proxy.plotFrame {
                    let plot = geometry[anchor]
                    hitArea(size: plot.size)
                        .position(x: plot.midX, y: plot.midY)
                    if showsKeyboardFocus, let index = selection.active,
                       let x = proxy.position(forX: series.points[index].label) {
                        Capsule()
                            .fill(palette.accent)
                            .frame(width: min(14, plot.width / CGFloat(series.points.count) * 0.6), height: 2)
                            .position(x: plot.minX + x, y: plot.minY + 3)
                            .allowsHitTesting(false)
                            .accessibilityHidden(true)
                    }
                }
            }
        }
        .animation(reduceMotion ? nil : .easeOut(duration: 0.12), value: selection)
        .focusable()
        .focused($focused)
        .focusEffectDisabled()
        .onChange(of: focused) {
            if !focused {
                selection.preview = nil
                pointerFocus = false
            }
        }
        .onKeyPress(keys: [.leftArrow, .rightArrow, .space, .return, .escape]) { key in
            pointerFocus = false
            switch key.key {
            case .leftArrow, .rightArrow:
                selection.move(by: key.key == .leftArrow ? -1 : 1, count: series.points.count)
            case .space, .return:
                guard let index = selection.active else { return .ignored }
                selection.toggle(index)
            case .escape:
                selection = WeeklyTrendSelection()
            default: return .ignored
            }
            return .handled
        }
        .accessibilityRepresentation {
            ForEach(series.points.indices, id: \.self) { index in
                Button(series.detail(at: index, language: lang)) {
                    selection.preview = nil
                    selection.toggle(index)
                }
                .accessibilityAddTraits(index == selection.pinned ? .isSelected : [])
                .accessibilityHint(lang.t("固定或取消固定本周", "Pin or unpin this week"))
            }
        }
    }

    private func hitArea(size: CGSize) -> some View {
        Color.clear
            .frame(width: size.width, height: size.height)
            .contentShape(Rectangle())
            .actionPointer()
            .onContinuousHover { phase in
                switch phase {
                case .active(let point):
                    let index = WeeklyTrendSelection.index(at: point, size: size, count: series.points.count)
                    if showsKeyboardFocus { pointerFocus = true }
                    if selection.preview != index { selection.preview = index }
                case .ended:
                    selection.preview = nil
                }
            }
            .onTapGesture { point in
                if let index = WeeklyTrendSelection.index(at: point, size: size, count: series.points.count) {
                    pointerFocus = true
                    focused = true
                    selection.toggle(index)
                }
            }
    }
}
