import SwiftUI

struct ContributionHeatmapView: View {
    let weeks: [HeatmapWeek]
    var compact: Bool = false
    var onSelectDay: ((DailyContribution) -> Void)? = nil

    @Environment(\.colorScheme) private var scheme
    @Environment(\.appLanguage) private var lang
    @Environment(\.isGlassUI) private var isGlassUI
    @State private var availableWidth: CGFloat = 0
    @State private var hoveredDay: DailyContribution?
    @State private var selectedDayId: String?

    private var palette: GlassPalette { GlassPalette(scheme: scheme) }
    private var weekdayWidth: CGFloat { isGlassUI ? 24 : 20 }
    private var cellSize: CGFloat {
        guard isGlassUI, availableWidth > 0, !weeks.isEmpty else { return compact ? 11 : 13.5 }
        // Keep the drawing and the pointer hit test on the same grid. Below
        // the minimum legible cell size the existing horizontal scroll takes over.
        let fitted = (availableWidth - weekdayWidth) / CGFloat(weeks.count) - spacing
        return min(compact ? 16 : 18, max(10, fitted))
    }

    private var spacing: CGFloat { isGlassUI ? (availableWidth < 760 ? 2 : 3) : (compact ? 3 : 3.5) }
    private var step: CGFloat { cellSize + spacing }
    private var cornerRadius: CGFloat { compact ? 2.5 : 3.2 }
    private var weekdayLabels: [String] {
        lang.isEnglish ? ["Sun", "", "Tue", "", "Thu", "", "Sat"] : ["日", "", "二", "", "四", "", "六"]
    }

    private var gridWidth: CGFloat {
        max(cellSize, CGFloat(weeks.count) * step - spacing)
    }

    private var gridHeight: CGFloat {
        7 * step - spacing
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 8) {
            ScrollView(.horizontal, showsIndicators: false) {
                VStack(alignment: .leading, spacing: 4) {
                    monthHeaders

                    // Single-Canvas 53x7 grid (1 view + 1 hover tracker instead of 371)
                    HStack(alignment: .top, spacing: spacing) {
                        VStack(spacing: spacing) {
                            ForEach(0..<7, id: \.self) { dayIdx in
                                Text(weekdayLabels[dayIdx])
                                    .font(.system(size: isGlassUI ? 10 : 9, weight: .medium))
                                    .foregroundStyle(secondaryLabel)
                                    .frame(width: weekdayWidth - 2, height: cellSize, alignment: .trailing)
                            }
                        }
                        .padding(.trailing, 2)

                        Canvas { context, _ in
                            let hoveredId = hoveredDay?.id
                            let selectedId = selectedDayId
                            let size = CGSize(width: cellSize, height: cellSize)
                            let strokeColor = scheme == .dark ? Color.white.opacity(0.75) : Color.black.opacity(0.65)

                            for (weekIdx, week) in weeks.enumerated() {
                                let x = CGFloat(weekIdx) * step
                                for dayIdx in 0..<7 {
                                    guard let day = week.days[safe: dayIdx] ?? nil else { continue }
                                    let y = CGFloat(dayIdx) * step
                                    let rect = CGRect(origin: CGPoint(x: x, y: y), size: size)
                                    let path = Path(roundedRect: rect, cornerRadius: cornerRadius, style: .continuous)
                                    context.fill(path, with: .color(GitXTheme.heatmapColor(level: day.intensityLevel, scheme: scheme)))
                                    if day.id == hoveredId || day.id == selectedId {
                                        context.stroke(path, with: .color(strokeColor), lineWidth: 1.2)
                                    }
                                }
                            }
                        }
                        .frame(width: gridWidth, height: gridHeight)
                        .contentShape(Rectangle())
                        .actionPointer()
                        .onContinuousHover { phase in
                            switch phase {
                            case let .active(location):
                                let hit = day(at: location)
                                if hoveredDay?.id != hit?.id {
                                    hoveredDay = hit
                                }
                            case .ended:
                                hoveredDay = nil
                            }
                        }
                        .onTapGesture(coordinateSpace: .local) { location in
                            if let hit = day(at: location) {
                                selectedDayId = hit.id
                                onSelectDay?(hit)
                            }
                        }
                    }
                }
                .padding(.vertical, 2)
            }
            .onGeometryChange(for: CGFloat.self) { proxy in
                proxy.size.width.rounded(.down)
            } action: { width in
                availableWidth = width
            }

            // Footer: Live hover detail + intensity legend
            let stackLegend = isGlassUI && availableWidth > 0 && availableWidth < 520
            let footer = stackLegend ? AnyLayout(VStackLayout(alignment: .leading, spacing: 6))
                                     : AnyLayout(HStackLayout(spacing: 12))
            footer {
                if let hoveredDay {
                    HStack(spacing: 6) {
                        Text(DateDisplay.fullDateString(from: hoveredDay.date, language: lang))
                            .font(.system(size: 11, weight: .semibold))
                        Text(lang.t("· \(hoveredDay.count) 次提交", "· \(hoveredDay.count) commits"))
                            .font(.system(size: 11, weight: .bold))
                            .foregroundStyle(hoveredDay.count > 0 ? (isGlassUI ? palette.accent : Color(hex: 0x1E8E62)) : .secondary)
                        if !hoveredDay.repoBreakdown.isEmpty {
                            let summary = hoveredDay.repoBreakdown
                                .sorted { $0.value > $1.value }
                                .prefix(3)
                                .map { "\($0.key) \($0.value)" }
                                .joined(separator: " / ")
                            Text("(\(summary))")
                                .font(.system(size: 10.5))
                                .foregroundStyle(.secondary)
                                .lineLimit(1)
                        }
                    }
                } else {
                    Text(compact ? lang.t("悬停格子查看当日各仓库提交分布", "Hover cells to inspect repo commit breakdown") : lang.t("悬停查看详情，点击任意日期可查看当日仓库明细", "Hover for details, click any day for repo breakdown"))
                        .font(.system(size: 10.5))
                        .foregroundStyle(secondaryLabel)
                }

                if !stackLegend { Spacer() }

                HStack(spacing: 4) {
                    Text(lang.t("少", "Less"))
                        .font(.system(size: 9.5))
                        .foregroundStyle(secondaryLabel)
                    ForEach(0...4, id: \.self) { level in
                        RoundedRectangle(cornerRadius: 2.5, style: .continuous)
                            .fill(GitXTheme.heatmapColor(level: level, scheme: scheme))
                            .frame(width: 10, height: 10)
                    }
                    Text(lang.t("多", "More"))
                        .font(.system(size: 9.5))
                        .foregroundStyle(secondaryLabel)
                }
            }
        }
    }

    private var secondaryLabel: AnyShapeStyle {
        isGlassUI ? AnyShapeStyle(palette.secondary) : AnyShapeStyle(HierarchicalShapeStyle.tertiary)
    }

    @ViewBuilder private var monthHeaders: some View {
        if isGlassUI {
            // Position labels independently of their text width so even long
            // month names cannot shift the following columns away from the grid.
            ZStack(alignment: .leading) {
                Color.clear.frame(width: gridWidth, height: 15)
                ForEach(Array(weeks.enumerated()), id: \.element.id) { index, week in
                    if week.monthLabel != nil && (index > 0 || !weeks.dropFirst().prefix(2).contains { $0.monthLabel != nil }) {
                        Text(DateDisplay.monthLabel(from: week.startDate, language: lang))
                            .font(.system(size: 10, weight: .medium))
                            .foregroundStyle(palette.secondary)
                            .fixedSize()
                            .offset(x: min(CGFloat(index) * step, max(0, gridWidth - 27)))
                    }
                }
            }
            .padding(.leading, weekdayWidth + spacing)
        } else {
            // Month headers
            HStack(spacing: spacing) {
                Spacer().frame(width: 20)
                ForEach(weeks) { week in
                    ZStack(alignment: .leading) {
                        Color.clear.frame(width: cellSize, height: 14)
                        if week.monthLabel != nil {
                            Text(DateDisplay.monthLabel(from: week.startDate, language: lang))
                                .font(.system(size: 9.5, weight: .medium))
                                .foregroundStyle(.secondary)
                                .fixedSize()
                        }
                    }
                }
            }
        }
    }

    private func day(at location: CGPoint) -> DailyContribution? {
        guard location.x >= 0, location.y >= 0 else { return nil }
        let weekIdx = Int(location.x / step)
        let dayIdx = Int(location.y / step)
        guard weekIdx >= 0, weekIdx < weeks.count, dayIdx >= 0, dayIdx < 7 else { return nil }
        let localX = location.x - CGFloat(weekIdx) * step
        let localY = location.y - CGFloat(dayIdx) * step
        guard localX <= cellSize, localY <= cellSize else { return nil }
        return weeks[weekIdx].days[safe: dayIdx] ?? nil
    }
}

private extension Array {
    subscript(safe index: Int) -> Element? {
        indices.contains(index) ? self[index] : nil
    }
}
