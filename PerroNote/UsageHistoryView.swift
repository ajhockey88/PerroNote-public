import Charts
import SwiftUI

/// Settings > Claude usage > History: every Claude request, filtered, grouped and charted.
/// Reads the usage log, so requests of deleted meetings still count.
struct UsageHistoryView: View {
    @EnvironmentObject private var store: MeetingStore

    enum Range: String, CaseIterable, Identifiable {
        case week = "Week", month = "Month", quarter = "3 months", all = "All"
        var id: String { rawValue }
    }
    /// The kind chips. Notes covers redrafts too.
    enum KindFilter: String, CaseIterable, Identifiable {
        case all = "All", notes = "Notes", reviews = "Call reviews", questions = "Questions", names = "Names"
        var id: String { rawValue }
        func matches(_ kind: TokenUsage.Kind) -> Bool {
            switch self {
            case .all: return true
            case .notes: return kind == .draft || kind == .redraft
            case .reviews: return kind == .review
            case .questions: return kind == .question
            case .names: return kind == .names
            }
        }
    }
    enum Grouping: String, CaseIterable, Identifiable {
        case request = "Request", meeting = "Meeting", day = "Day", model = "Model"
        var id: String { rawValue }
    }
    enum Sorting: String, CaseIterable, Identifiable {
        case newest = "Newest", cost = "Most cost"
        var id: String { rawValue }
    }
    enum Amounts: String, CaseIterable, Identifiable {
        case dollars = "Dollars", tokens = "Tokens"
        var id: String { rawValue }
    }

    @AppStorage("usage-history-range") private var range = Range.month
    @AppStorage("usage-history-group") private var grouping = Grouping.request
    @AppStorage("usage-history-sort") private var sorting = Sorting.newest
    @AppStorage("usage-history-amounts") private var amounts = Amounts.dollars
    @AppStorage("usage-history-hide-tiny") private var hideTiny = false
    @State private var kind = KindFilter.all
    @State private var model = ""
    @State private var tag = ""
    @State private var search = ""
    @State private var customDates = false
    @State private var from = Calendar.current.date(byAdding: .month, value: -1, to: Date()) ?? Date()
    @State private var to = Date()
    @State private var showingFilter = false
    @State private var showAllGroups = false
    @State private var share: ShareItems?

    private static let groupLimit = 10

    // MARK: Filtering

    private var dateSpan: (start: Date?, end: Date?) {
        let cal = Calendar.current
        if customDates {
            return (cal.startOfDay(for: from), cal.date(byAdding: .day, value: 1, to: cal.startOfDay(for: to)))
        }
        let today = cal.startOfDay(for: Date())
        switch range {
        case .week: return (cal.date(byAdding: .day, value: -6, to: today), nil)
        case .month: return (cal.date(byAdding: .day, value: -29, to: today), nil)
        case .quarter: return (cal.date(byAdding: .day, value: -89, to: today), nil)
        case .all: return (nil, nil)
        }
    }

    private var filtered: [UsageLogEntry] {
        let span = dateSpan
        let query = search.trimmingCharacters(in: .whitespaces)
        return store.usageLog.filter { e in
            if let s = span.start, e.usage.date < s { return false }
            if let end = span.end, e.usage.date >= end { return false }
            if !kind.matches(e.usage.kind) { return false }
            if !model.isEmpty, e.usage.model != model { return false }
            if !tag.isEmpty, !(e.tags ?? []).contains(where: { $0.caseInsensitiveCompare(tag) == .orderedSame }) { return false }
            if !query.isEmpty, !e.meetingTitle.localizedCaseInsensitiveContains(query) { return false }
            if hideTiny, cost(e) < 0.01 { return false }
            return true
        }
    }

    private var models: [String] {
        Array(Set(store.usageLog.map(\.usage.model)))
            .sorted { (ClaudeModelGuide.info(for: $0)?.rank ?? 99, $0) < (ClaudeModelGuide.info(for: $1)?.rank ?? 99, $1) }
    }

    private var tags: [String] {
        var seen = Set<String>()
        return (store.allTags + store.usageLog.flatMap { $0.tags ?? [] })
            .filter { seen.insert($0.lowercased()).inserted }
            .sorted { $0.localizedCaseInsensitiveCompare($1) == .orderedAscending }
    }

    private var filtersActive: Bool {
        customDates || !model.isEmpty || !tag.isEmpty || !search.isEmpty || hideTiny
            || grouping != .request || sorting != .newest || amounts != .dollars
    }

    private func reset() {
        customDates = false
        model = ""
        tag = ""
        search = ""
        hideTiny = false
        grouping = .request
        sorting = .newest
        amounts = .dollars
    }

    // MARK: Amounts

    private func cost(_ e: UsageLogEntry) -> Double { e.usage.estimatedCost ?? 0 }
    private func cost(_ list: [UsageLogEntry]) -> Double { list.reduce(0) { $0 + cost($1) } }
    private func tokens(_ list: [UsageLogEntry]) -> Int { list.reduce(0) { $0 + $1.usage.total } }

    private func money(_ value: Double) -> String {
        let digits = value > 0 && value < 0.01 ? 3 : 2
        return value.formatted(.currency(code: "USD").precision(.fractionLength(digits)))
    }

    private func tokenText(_ n: Int) -> String {
        if n >= 1_000_000 { return String(format: "%.1f M", Double(n) / 1_000_000) }
        if n >= 10_000 { return "\(n / 1000) K" }
        if n >= 1000 { return String(format: "%.1f K", Double(n) / 1000) }
        return "\(n)"
    }

    /// The big figure on a row, and the small one under it.
    private func figures(_ list: [UsageLogEntry]) -> (main: String, sub: String) {
        amounts == .dollars
            ? (money(cost(list)), "\(tokenText(tokens(list))) tok")
            : ("\(tokenText(tokens(list))) tok", money(cost(list)))
    }

    // MARK: Kinds

    private static func name(_ kind: TokenUsage.Kind) -> String {
        switch kind {
        case .draft: return "Notes"
        case .redraft: return "Redraft"
        case .question: return "Question"
        case .review: return "Call review"
        case .names: return "Names"
        }
    }

    private static func legend(_ kind: TokenUsage.Kind) -> String {
        switch kind {
        case .draft: return "Notes"
        case .redraft: return "Redrafts"
        case .question: return "Questions"
        case .review: return "Reviews"
        case .names: return "Names"
        }
    }

    private static func color(_ kind: TokenUsage.Kind) -> Color {
        switch kind {
        case .draft: return .indigo
        case .redraft: return .red
        case .question: return .green
        case .review: return .orange
        case .names: return .teal
        }
    }

    private static func icon(_ kind: TokenUsage.Kind) -> String {
        switch kind {
        case .draft: return "sparkles"
        case .redraft: return "arrow.clockwise"
        case .question: return "questionmark"
        case .review: return "checkmark"
        case .names: return "person.fill"
        }
    }

    private static let chartKinds: [TokenUsage.Kind] = [.draft, .review, .question, .redraft, .names]

    // MARK: Chart

    private struct Bar: Identifiable {
        var date: Date
        var kind: String
        var value: Double
        var id: String { "\(date.timeIntervalSince1970)-\(kind)" }
    }

    private func bucketUnit(_ list: [UsageLogEntry]) -> Calendar.Component {
        let span = dateSpan
        let start = span.start ?? list.map(\.usage.date).min() ?? Date()
        let end = span.end ?? Date()
        let days = end.timeIntervalSince(start) / 86_400
        return days <= 14 ? .day : days <= 120 ? .weekOfYear : .month
    }

    private func bars(_ list: [UsageLogEntry], unit: Calendar.Component) -> [Bar] {
        let cal = Calendar.current
        var sums = [Date: [TokenUsage.Kind: Double]]()
        for e in list {
            let bucket = cal.dateInterval(of: unit, for: e.usage.date)?.start ?? e.usage.date
            let value = amounts == .dollars ? cost(e) : Double(e.usage.total)
            sums[bucket, default: [:]][e.usage.kind, default: 0] += value
        }
        return sums.flatMap { date, byKind in
            Self.chartKinds.compactMap { k in byKind[k].map { Bar(date: date, kind: Self.legend(k), value: $0) } }
        }
    }

    private var rangeLabel: String {
        if customDates {
            return "\(from.formatted(.dateTime.month(.abbreviated).day())) to \(Calendar.current.isDateInToday(to) ? "today" : to.formatted(.dateTime.month(.abbreviated).day()))"
        }
        switch range {
        case .week: return "Last 7 days"
        case .month: return "Last 30 days"
        case .quarter: return "Last 3 months"
        case .all: return "All time"
        }
    }

    // MARK: Body

    var body: some View {
        let list = filtered
        Form {
            Section {
                Picker("Range", selection: $range) {
                    ForEach(Range.allCases) { Text($0.rawValue).tag($0) }
                }
                .pickerStyle(.segmented)
                .disabled(customDates)
                .opacity(customDates ? 0.4 : 1)
                .listRowBackground(Color.clear)
                .listRowInsets(EdgeInsets(top: 4, leading: 0, bottom: 4, trailing: 0))

                chips
                    .listRowBackground(Color.clear)
                    .listRowInsets(EdgeInsets(top: 0, leading: 0, bottom: 0, trailing: 0))
            }

            Section { summary(list) }

            listSection(list)

            Section {
                Button {
                    if let url = csv(list) { share = ShareItems(items: [url]) }
                } label: {
                    LabeledContent("Export as CSV…") { Image(systemName: "arrow.up.right") }
                }
                .disabled(list.isEmpty)
            } footer: {
                Text("Estimates from the tokens each request used, at list prices. Usage of deleted meetings is kept in history.")
            }
        }
        .navigationTitle("History")
        .navigationBarTitleDisplayMode(.inline)
        .toolbar {
            ToolbarItem(placement: .topBarTrailing) {
                Button { showingFilter = true } label: {
                    HStack(spacing: 4) {
                        Text("Filter")
                        if filtersActive { Circle().frame(width: 6, height: 6) }
                    }
                }
            }
        }
        .sheet(isPresented: $showingFilter) { filterSheet }
        .sheet(item: $share) { ShareSheet(items: $0.items).ignoresSafeArea() }
        .onChange(of: grouping) { _, _ in showAllGroups = false }
    }

    /// Kind chips, then a chip for each filter that is on, each with an x to clear it.
    private var chips: some View {
        ScrollView(.horizontal, showsIndicators: false) {
            HStack(spacing: 8) {
                ForEach(KindFilter.allCases) { k in
                    chip(k.rawValue, on: kind == k) { kind = k }
                }
                if customDates { clearChip(rangeLabel) { customDates = false } }
                if !model.isEmpty { clearChip(ClaudeModelGuide.shortName(model)) { model = "" } }
                if !tag.isEmpty { clearChip("Tag: \(tag)") { tag = "" } }
                if !search.isEmpty { clearChip("“\(search)”") { search = "" } }
                if grouping != .request { clearChip("Group: \(grouping.rawValue)") { grouping = .request } }
                if sorting != .newest { clearChip("Sort: \(sorting.rawValue)") { sorting = .newest } }
                if amounts != .dollars { clearChip("In tokens") { amounts = .dollars } }
                if hideTiny { clearChip("Hiding tiny") { hideTiny = false } }
            }
            .padding(.vertical, 2)
        }
    }

    private func chip(_ title: String, on: Bool, action: @escaping () -> Void) -> some View {
        Button(action: action) {
            Text(title)
                .font(.subheadline)
                .padding(.horizontal, 14).padding(.vertical, 7)
                .foregroundStyle(on ? Color.white : Color.primary)
                .background(on ? Color.accentColor : Color(.secondarySystemGroupedBackground), in: Capsule())
                .overlay(Capsule().stroke(Color(.separator), lineWidth: on ? 0 : 0.5))
        }
        .buttonStyle(.plain)
    }

    private func clearChip(_ title: String, action: @escaping () -> Void) -> some View {
        Button(action: action) {
            HStack(spacing: 4) {
                Text(title)
                Image(systemName: "xmark").font(.caption2.weight(.bold))
            }
            .font(.subheadline)
            .padding(.horizontal, 12).padding(.vertical, 7)
            .foregroundStyle(.white)
            .background(Color.accentColor.opacity(0.85), in: Capsule())
        }
        .buttonStyle(.plain)
    }

    @ViewBuilder
    private func summary(_ list: [UsageLogEntry]) -> some View {
        let unit = bucketUnit(list)
        VStack(alignment: .leading, spacing: 10) {
            HStack(alignment: .firstTextBaseline) {
                Text(figures(list).main).font(.largeTitle.weight(.heavy)).minimumScaleFactor(0.6).lineLimit(1)
                Spacer()
                Text(summaryLine(list))
                    .font(.footnote).foregroundStyle(.secondary)
                    .multilineTextAlignment(.trailing)
            }
            if list.isEmpty {
                Text("No requests match.").font(.subheadline).foregroundStyle(.secondary)
                    .frame(maxWidth: .infinity, minHeight: 80)
            } else {
                Chart(bars(list, unit: unit)) {
                    BarMark(x: .value("Date", $0.date, unit: unit), y: .value(amounts.rawValue, $0.value))
                        .foregroundStyle(by: .value("Kind", $0.kind))
                }
                .chartForegroundStyleScale(domain: Self.chartKinds.map(Self.legend), range: Self.chartKinds.map(Self.color))
                .chartYAxis(.hidden)
                .chartLegend(position: .bottom, alignment: .leading)
                .frame(height: 150)
                Text("by \(unit == .day ? "day" : unit == .weekOfYear ? "week" : "month")")
                    .font(.caption2).foregroundStyle(.secondary)
                    .frame(maxWidth: .infinity)
            }
        }
        .padding(.vertical, 6)
    }

    private func summaryLine(_ list: [UsageLogEntry]) -> String {
        var parts = [rangeLabel]
        if !model.isEmpty { parts.append(ClaudeModelGuide.shortName(model)) }
        switch grouping {
        case .meeting: parts.append(count(Set(list.map(\.meetingID)).count, "meeting"))
        case .day: parts.append(count(Set(list.map { Calendar.current.startOfDay(for: $0.usage.date) }).count, "day"))
        default: parts.append(count(list.count, "request"))
        }
        parts.append(amounts == .dollars ? "\(tokenText(tokens(list))) tokens" : money(cost(list)))
        return parts.joined(separator: " · ")
    }

    private func count(_ n: Int, _ word: String) -> String { "\(n) \(word)\(n == 1 ? "" : "s")" }

    // MARK: List

    private struct UsageGroup: Identifiable {
        var id: String
        var title: String
        var detail: String
        var entries: [UsageLogEntry]
        var latest: Date { entries.map(\.usage.date).max() ?? .distantPast }
    }

    private func groups(_ list: [UsageLogEntry]) -> [UsageGroup] {
        let cal = Calendar.current
        var result: [UsageGroup]
        switch grouping {
        case .request:
            result = []
        case .meeting:
            result = Dictionary(grouping: list, by: \.meetingID).map { id, entries in
                let newest = entries.max { $0.usage.date < $1.usage.date }!
                let deleted = store.meeting(id) == nil ? " · deleted" : ""
                return UsageGroup(id: id.uuidString, title: newest.meetingTitle,
                             detail: "\(kindsSummary(entries)) · \(newest.usage.date.formatted(.dateTime.month(.abbreviated).day()))\(deleted)",
                             entries: entries)
            }
        case .day:
            result = Dictionary(grouping: list) { cal.startOfDay(for: $0.usage.date) }.map { day, entries in
                UsageGroup(id: "\(day.timeIntervalSince1970)",
                      title: day.formatted(.dateTime.weekday(.wide).month(.abbreviated).day()),
                      detail: "\(count(entries.count, "request")) · \(count(Set(entries.map(\.meetingID)).count, "meeting"))",
                      entries: entries)
            }
        case .model:
            result = Dictionary(grouping: list, by: \.usage.model).map { m, entries in
                UsageGroup(id: m, title: ClaudeModelGuide.shortName(m),
                      detail: "\(count(entries.count, "request")) · \(kindsSummary(entries))", entries: entries)
            }
        }
        switch sorting {
        case .newest: result.sort { $0.latest > $1.latest }
        case .cost:
            result.sort {
                amounts == .dollars ? cost($0.entries) > cost($1.entries) : tokens($0.entries) > tokens($1.entries)
            }
        }
        return result
    }

    /// "Notes, 2 redrafts, 3 questions".
    private func kindsSummary(_ entries: [UsageLogEntry]) -> String {
        let order: [TokenUsage.Kind] = [.draft, .review, .redraft, .question, .names]
        let counts = Dictionary(grouping: entries, by: \.usage.kind).mapValues(\.count)
        return order.compactMap { k -> String? in
            guard let n = counts[k] else { return nil }
            switch k {
            case .draft: return n == 1 ? "Notes" : "Notes ×\(n)"
            case .review: return n == 1 ? "Call review" : "\(n) call reviews"
            case .redraft: return count(n, "redraft")
            case .question: return count(n, "question")
            case .names: return "Names"
            }
        }
        .joined(separator: ", ")
    }

    private var listHeader: String {
        let what = ["Request": "Requests", "Meeting": "Meetings", "Day": "Days", "Model": "Models"][grouping.rawValue] ?? ""
        return "\(what) · \(sorting == .newest ? "newest first" : "most \(amounts == .dollars ? "cost" : "tokens") first")"
    }

    @ViewBuilder
    private func listSection(_ list: [UsageLogEntry]) -> some View {
        if !list.isEmpty {
            Section(listHeader) {
                if grouping == .request {
                    let sorted = sorting == .newest
                        ? list.sorted { $0.usage.date > $1.usage.date }
                        : list.sorted { amounts == .dollars ? cost($0) > cost($1) : $0.usage.total > $1.usage.total }
                    let shown = showAllGroups ? sorted : Array(sorted.prefix(50))
                    ForEach(shown) { requestRow($0) }
                    if sorted.count > shown.count { moreRow(Array(sorted.dropFirst(shown.count)), noun: "request") }
                } else {
                    let all = groups(list)
                    let shown = showAllGroups ? all : Array(all.prefix(Self.groupLimit))
                    ForEach(shown) { groupRow($0) }
                    if all.count > shown.count {
                        moreRow(all.dropFirst(shown.count).flatMap(\.entries),
                                noun: grouping.rawValue.lowercased(), number: all.count - shown.count)
                    }
                }
            }
        }
    }

    private func requestRow(_ e: UsageLogEntry) -> some View {
        HStack(spacing: 12) {
            Image(systemName: Self.icon(e.usage.kind))
                .font(.subheadline.weight(.bold))
                .foregroundStyle(.white)
                .frame(width: 34, height: 34)
                .background(Self.color(e.usage.kind), in: RoundedRectangle(cornerRadius: 8))
            VStack(alignment: .leading, spacing: 2) {
                Text(e.meetingTitle).font(.body.weight(.semibold)).lineLimit(1)
                Text("\(Self.name(e.usage.kind)) · \(ClaudeModelGuide.shortName(e.usage.model)) · \(e.usage.date.formatted(.dateTime.month(.abbreviated).day().hour().minute()))")
                    .font(.caption).foregroundStyle(.secondary).lineLimit(1)
            }
            Spacer(minLength: 4)
            amountColumn([e])
        }
    }

    private func groupRow(_ g: UsageGroup) -> some View {
        HStack(spacing: 12) {
            VStack(alignment: .leading, spacing: 2) {
                Text(g.title).font(.body.weight(.semibold)).lineLimit(1)
                Text(g.detail).font(.caption).foregroundStyle(.secondary).lineLimit(2)
            }
            Spacer(minLength: 4)
            amountColumn(g.entries)
        }
    }

    private func moreRow(_ rest: [UsageLogEntry], noun: String, number: Int? = nil) -> some View {
        Button { showAllGroups = true } label: {
            HStack {
                VStack(alignment: .leading, spacing: 2) {
                    Text(count(number ?? rest.count, "more \(noun)")).font(.body.weight(.semibold))
                    Text("Tap to show all").font(.caption).foregroundStyle(.secondary)
                }
                Spacer()
                Text(figures(rest).main).font(.subheadline.weight(.semibold))
            }
        }
        .foregroundStyle(.primary)
    }

    private func amountColumn(_ entries: [UsageLogEntry]) -> some View {
        let f = figures(entries)
        return VStack(alignment: .trailing, spacing: 2) {
            Text(f.main).font(.subheadline.weight(.semibold))
            Text(f.sub).font(.caption2).foregroundStyle(.secondary)
        }
    }

    // MARK: Filter sheet

    private var filterSheet: some View {
        NavigationStack {
            Form {
                Section("Dates") {
                    Toggle("Pick dates", isOn: $customDates)
                    if customDates {
                        DatePicker("From", selection: $from, in: ...to, displayedComponents: .date)
                        DatePicker("To", selection: $to, in: from..., displayedComponents: .date)
                    } else {
                        LabeledContent("Range", value: rangeLabel)
                    }
                }
                Section("Model") {
                    Picker("Model", selection: $model) {
                        Text("All models").tag("")
                        ForEach(models, id: \.self) { Text(ClaudeModelGuide.shortName($0)).tag($0) }
                    }
                    .pickerStyle(.inline)
                    .labelsHidden()
                }
                Section("Meeting") {
                    Picker("Tag", selection: $tag) {
                        Text("Any").tag("")
                        ForEach(tags, id: \.self) { Text($0).tag($0) }
                    }
                    HStack {
                        TextField("Search titles", text: $search)
                        Image(systemName: "magnifyingglass").foregroundStyle(.secondary)
                    }
                }
                Section {
                    Picker("Group by", selection: $grouping) {
                        ForEach(Grouping.allCases) { Text($0.rawValue).tag($0) }
                    }
                    Picker("Sort by", selection: $sorting) {
                        ForEach(Sorting.allCases) { Text($0.rawValue).tag($0) }
                    }
                    Picker("Amounts in", selection: $amounts) {
                        ForEach(Amounts.allCases) { Text($0.rawValue).tag($0) }
                    }
                    Toggle("Hide tiny requests", isOn: $hideTiny)
                } header: {
                    Text("Show")
                } footer: {
                    Text("Tiny requests cost under a cent, like finding names with Haiku.")
                }
            }
            .navigationTitle("Filter and show")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .topBarLeading) { Button("Reset", action: reset).disabled(!filtersActive) }
                ToolbarItem(placement: .confirmationAction) { Button("Done") { showingFilter = false } }
            }
        }
        .presentationDetents([.large])
    }

    // MARK: CSV

    private func csv(_ list: [UsageLogEntry]) -> URL? {
        func field(_ s: String) -> String {
            s.contains(where: { $0 == "," || $0 == "\"" || $0 == "\n" }) ? "\"\(s.replacingOccurrences(of: "\"", with: "\"\""))\"" : s
        }
        let iso = ISO8601DateFormatter()
        iso.formatOptions = [.withFullDate, .withTime, .withColonSeparatorInTime, .withDashSeparatorInDate]
        iso.timeZone = .current
        var lines = ["Date,Meeting,Tags,Kind,Model,Input tokens,Output tokens,Cache read tokens,Cache write tokens,Estimated cost (USD)"]
        for e in list.sorted(by: { $0.usage.date > $1.usage.date }) {
            let u = e.usage
            lines.append([
                iso.string(from: u.date), field(e.meetingTitle), field((e.tags ?? []).joined(separator: "; ")),
                Self.name(u.kind), u.model, "\(u.input)", "\(u.output)", "\(u.cacheRead)", "\(u.cacheWrite)",
                u.estimatedCost.map { String(format: "%.4f", $0) } ?? "",
            ].joined(separator: ","))
        }
        let url = FileManager.default.temporaryDirectory.appendingPathComponent("Claude usage.csv")
        do {
            try lines.joined(separator: "\n").write(to: url, atomically: true, encoding: .utf8)
            return url
        } catch {
            return nil
        }
    }
}
