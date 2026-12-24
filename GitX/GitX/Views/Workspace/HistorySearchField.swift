import SwiftUI

struct HistorySearchField: View {
    @Binding var search: HistorySearch
    let loading: Bool
    @Environment(\.appLanguage) private var lang
    @State private var showingOptions = false

    // The description is already visible in the toolbar. Summarize the other filters.
    private var additionalFilters: [String] {
        let filter = search.normalized
        var labels: [String] = []
        if !filter.author.isEmpty { labels.append(lang.t("提交人", "Author") + " · " + filter.author) }
        if !filter.email.isEmpty { labels.append(lang.t("邮箱", "Email") + " · " + filter.email) }
        if !filter.hash.isEmpty { labels.append(lang.t("提交", "Commit") + " · " + filter.hash) }
        if !filter.ref.isEmpty { labels.append(lang.t("分支或标签", "Branch or tag") + " · " + filter.ref) }
        if let dates = filter.dates {
            let format = Date.FormatStyle.dateTime.year().month(.twoDigits).day(.twoDigits).locale(lang.locale)
            labels.append(dates.start.formatted(format) + " – " + dates.end.formatted(format))
        }
        return labels
    }

    var body: some View {
        let filters = additionalFilters
        let hint = filters.isEmpty ? lang.t("按字段和日期筛选", "Filter by field and date") : filters.joined(separator: "\n")
        WorkspaceSearchField(text: $search.message,
                             prompt: lang.t("搜索提交描述", "Search messages"),
                             hint: lang.t("仅搜索提交标题和正文", "Search the commit subject and body only"),
                             loading: loading) {
            Button {
                showingOptions.toggle()
            } label: {
                HStack(spacing: 4) {
                    Image(systemName: "line.3.horizontal.decrease.circle")
                    Text(lang.t("筛选", "Filter")).fontWeight(.medium)
                    if !filters.isEmpty {
                        Text("\(filters.count)")
                            .font(.system(size: 10, weight: .bold))
                            .foregroundStyle(.white)
                            .frame(width: 16, height: 16)
                            .background(Color.accentColor, in: Circle())
                    }
                    Image(systemName: "chevron.down").font(.system(size: 9, weight: .semibold))
                }
                .foregroundStyle(filters.isEmpty && !showingOptions ? Color.secondary : Color.accentColor)
                .fixedSize()
                .frame(height: 25)
                .contentShape(Rectangle())
            }
            .buttonStyle(SearchActionStyle(active: showingOptions))
            .help(hint)
            .accessibilityLabel(lang.t("筛选提交", "Filter commits"))
            .accessibilityValue(hint)
            .popover(isPresented: $showingOptions, arrowEdge: .bottom) {
                HistorySearchOptions(search: $search)
            }
            Divider().frame(height: 14)
        }
    }
}

struct HistorySearchOptions: View {
    @Binding var search: HistorySearch
    @Environment(\.appLanguage) private var lang
    @Environment(\.dismiss) private var dismiss

    var body: some View {
        VStack(alignment: .leading, spacing: 12) {
            HStack {
                Text(lang.t("筛选提交", "Filter commits")).font(.headline)
                Spacer()
                Button(lang.t("重置", "Reset")) { search = HistorySearch() }
                    .buttonStyle(.link)
                    .disabled(search.isEmpty)
            }
            Grid(alignment: .leading, horizontalSpacing: 12, verticalSpacing: 9) {
                field(lang.t("描述", "Description"), lang.t("提交标题或正文", "Subject or body"), $search.message)
                field(lang.t("提交人", "Author"), lang.t("作者姓名", "Author name"), $search.author)
                field(lang.t("邮箱", "Email"), lang.t("邮箱地址或域名", "Email address or domain"), $search.email)
                field(lang.t("提交", "Commit"), lang.t("完整或短哈希", "Full or short SHA"), $search.hash)
                field(lang.t("分支或标签", "Branch or tag"), lang.t("分支名或标签名", "Branch or tag name"), $search.ref)
            }
            Divider()
            HStack {
                Toggle(lang.t("日期范围", "Date range"), isOn: Binding(
                    get: { search.dates != nil },
                    set: { search.dates = $0 ? .recent(1) : nil }
                ))
                .toggleStyle(.checkbox)
                Spacer()
                ForEach([1, 7, 30], id: \.self) { days in
                    Button(days == 1 ? lang.t("今天", "Today") : lang.t("近 \(days) 天", "Last \(days) days")) {
                        search.dates = .recent(days)
                    }
                    .controlSize(.small)
                }
            }
            if let dates = search.dates {
                HStack {
                    DatePicker(lang.t("开始", "From"), selection: Binding(
                        get: { dates.start },
                        set: { search.dates = HistoryDateRange(from: $0, through: max($0, dates.end)) }
                    ), displayedComponents: .date)
                    Spacer()
                    DatePicker(lang.t("结束", "Through"), selection: Binding(
                        get: { dates.end },
                        set: { search.dates = HistoryDateRange(from: min($0, dates.start), through: $0) }
                    ), displayedComponents: .date)
                }
                .datePickerStyle(.compact)
            }
            HStack {
                Text(lang.t("同时满足所有已填条件，含起止两天。", "Match all filled fields. Dates are inclusive."))
                    .foregroundStyle(.secondary)
                    .font(.caption)
                Spacer()
                Button(lang.t("完成", "Done")) { dismiss() }
                    .keyboardShortcut(.defaultAction)
            }
        }
        .frame(width: lang.isEnglish ? 388 : 348)
        .padding(16)
    }

    private func field(_ label: String, _ prompt: String, _ value: Binding<String>) -> some View {
        GridRow {
            Text(label).foregroundStyle(.secondary).fixedSize()
            TextField(label, text: value, prompt: Text(prompt))
                .textFieldStyle(.roundedBorder)
                .accessibilityLabel(label)
        }
    }
}
