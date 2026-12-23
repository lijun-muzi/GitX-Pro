import SwiftUI

private extension HistorySearch.Field {
    func title(_ lang: AppLanguage) -> String {
        switch self {
        case .description: return lang.t("描述与分支", "Description & Refs")
        case .commit: return lang.t("提交", "Commit")
        case .author: return lang.t("作者", "Author")
        case .time: return lang.t("时间", "Date")
        }
    }

    func prompt(_ lang: AppLanguage) -> String {
        switch self {
        case .description: return lang.t("提交说明、分支或标签", "Message, branch or tag")
        case .commit: return lang.t("完整或短提交哈希", "Full or short SHA")
        case .author: return lang.t("作者姓名或邮箱", "Name or email")
        case .time: return lang.t("日期或时间，如 2026-12-23", "Date or time, e.g. 2026-12-23")
        }
    }
}

struct HistorySearchField: View {
    @Binding var search: HistorySearch
    let loading: Bool
    @Environment(\.appLanguage) private var lang
    @State private var showingOptions = false

    private var title: String {
        if search.fields.isEmpty { return lang.t("全部", "All") }
        if search.fields.count == 1, let field = search.fields.first { return field.title(lang) }
        return lang.t("\(search.fields.count) 项", "\(search.fields.count) fields")
    }

    private var prompt: String {
        if search.fields.isEmpty {
            return lang.t("搜索描述、分支、提交、作者或时间", "Search messages, refs, SHA, author or date")
        }
        if search.fields.count == 1, let field = search.fields.first { return field.prompt(lang) }
        return HistorySearch.Field.allCases.filter(search.fields.contains)
            .map { $0.title(lang) }.joined(separator: lang.t("、", ", "))
    }

    var body: some View {
        HStack(spacing: 6) {
            if let dates = search.dates {
                dateBadge(dates)
            }
            WorkspaceSearchField(text: $search.text, prompt: prompt, hint: prompt, loading: loading) {
                Button {
                    showingOptions.toggle()
                } label: {
                    HStack(spacing: 4) {
                        Image(systemName: "magnifyingglass")
                        Text(title).fontWeight(.medium).lineLimit(1)
                        Image(systemName: "chevron.down").font(.system(size: 9, weight: .semibold))
                    }
                    .foregroundStyle(search.fields.isEmpty ? Color.secondary : Color.accentColor)
                    .frame(height: 25)
                    .contentShape(Rectangle())
                }
                .buttonStyle(.plain)
                .help(lang.t("选择搜索范围和日期", "Choose search fields and dates"))
                .accessibilityLabel(lang.t("搜索范围，\(title)", "Search scope, \(title)"))
                .popover(isPresented: $showingOptions, arrowEdge: .bottom) {
                    HistorySearchOptions(search: $search)
                }
                Divider().frame(height: 14)
            }
            .frame(minWidth: 150)
        }
    }

    private func dateBadge(_ dates: HistoryDateRange) -> some View {
        let first = dates.start.formatted(.dateTime.year().month(.twoDigits).day(.twoDigits).locale(lang.locale))
        let last = dates.end.formatted(.dateTime.year().month(.twoDigits).day(.twoDigits).locale(lang.locale))
        let label = dates.start == dates.end ? first : "\(first) – \(last)"
        return HStack(spacing: 4) {
            Button {
                showingOptions = true
            } label: {
                ViewThatFits(in: .horizontal) {
                    Text(label).fixedSize()
                    Image(systemName: "calendar")
                }
            }
            .help(label)
            .accessibilityLabel(label)
            Button { search.dates = nil } label: {
                Image(systemName: "xmark.circle.fill")
            }
            .help(lang.t("清除日期范围", "Clear date range"))
            .accessibilityLabel(lang.t("清除日期范围", "Clear date range"))
        }
        .buttonStyle(.plain)
        .font(.system(size: 11, weight: .medium))
        .foregroundStyle(Color.accentColor)
        .padding(.horizontal, 7)
        .frame(height: 26)
        .background(Color.accentColor.opacity(0.1), in: RoundedRectangle(cornerRadius: 7))
    }
}

struct HistorySearchOptions: View {
    @Binding var search: HistorySearch
    @Environment(\.appLanguage) private var lang
    @Environment(\.dismiss) private var dismiss

    var body: some View {
        VStack(alignment: .leading, spacing: 10) {
            HStack {
                Text(lang.t("搜索范围", "Search fields")).font(.headline)
                Spacer()
                Button(lang.t("重置", "Reset")) {
                    search = HistorySearch(text: search.text)
                }
                .buttonStyle(.link)
                .disabled(search.fields.isEmpty && search.dates == nil)
            }
            VStack(spacing: 2) {
                option(lang.t("全部", "All"), selected: search.fields.isEmpty) { search.selectAll() }
                ForEach(HistorySearch.Field.allCases, id: \.self) { field in
                    option(field.title(lang), selected: search.fields.contains(field)) { search.toggle(field) }
                }
            }
            Text(lang.t("可多选，关键词匹配任一所选字段。", "Match the keyword in any selected field."))
                .font(.caption)
                .foregroundStyle(.secondary)
            Divider()
            Toggle(lang.t("日期范围", "Date range"), isOn: Binding(
                get: { search.dates != nil },
                set: { search.dates = $0 ? .recent(1) : nil }
            ))
            .toggleStyle(.checkbox)
            .fontWeight(.medium)
            HStack {
                ForEach([1, 7, 30], id: \.self) { days in
                    Button(days == 1 ? lang.t("今天", "Today") : lang.t("近 \(days) 天", "Last \(days) days")) {
                        search.dates = .recent(days)
                    }
                }
            }
            .controlSize(.small)
            if let dates = search.dates {
                datePicker(lang.t("开始", "From"), date: dates.start) { value in
                    search.dates = HistoryDateRange(from: value, through: max(value, dates.end))
                }
                datePicker(lang.t("结束", "Through"), date: dates.end) { value in
                    search.dates = HistoryDateRange(from: min(value, dates.start), through: value)
                }
            }
            HStack {
                Text(lang.t("按作者时间，含起止两天", "Author date, inclusive"))
                    .foregroundStyle(.secondary)
                    .font(.caption)
                Spacer()
                Button(lang.t("完成", "Done")) { dismiss() }
                    .keyboardShortcut(.defaultAction)
            }
        }
        .frame(width: 254)
        .padding(14)
    }

    private func option(_ title: String, selected: Bool, action: @escaping () -> Void) -> some View {
        Button(action: action) {
            HStack(spacing: 8) {
                Image(systemName: "checkmark")
                    .font(.system(size: 11, weight: .bold))
                    .foregroundStyle(Color.accentColor)
                    .opacity(selected ? 1 : 0)
                Text(title)
                Spacer()
            }
            .padding(.horizontal, 7)
            .frame(height: 26)
            .background(Color.accentColor.opacity(selected ? 0.1 : 0), in: RoundedRectangle(cornerRadius: 6))
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .accessibilityAddTraits(selected ? .isSelected : [])
    }

    private func datePicker(_ title: String, date: Date, change: @escaping (Date) -> Void) -> some View {
        HStack {
            Text(title)
            Spacer()
            DatePicker(title, selection: Binding(get: { date }, set: change), displayedComponents: .date)
                .datePickerStyle(.compact)
                .labelsHidden()
        }
    }
}
