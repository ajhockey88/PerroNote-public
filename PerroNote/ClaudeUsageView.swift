import Charts
import SwiftUI

/// The credit balance the person typed in, and when, so spending after that date can be taken off it.
/// Anthropic doesn't let apps read the balance with a regular API key.
enum CreditBalance {
    static let amountKey = "claude-credit-amount"
    static let dateKey = "claude-credit-date"
}

/// Settings > Claude usage: what is left of the credit balance, and what used the rest, worked out on the
/// phone from the token counts recorded with each meeting, at list prices.
struct ClaudeUsageView: View {
    @EnvironmentObject private var store: MeetingStore
    @AppStorage(CreditBalance.amountKey) private var balance = 0.0
    @AppStorage(CreditBalance.dateKey) private var balanceDate = 0.0
    @State private var editingBalance = false
    @State private var balanceText = ""

    private struct Slice: Identifiable {
        var name: String
        var amount: Double
        var color: Color
        var id: String { name }
    }

    private var allUsage: [TokenUsage] { store.usageLog.map(\.usage) }
    private var since: Date { Date(timeIntervalSince1970: balanceDate) }
    private var hasBalance: Bool { balance > 0 && balanceDate > 0 }
    private var sinceBalance: [TokenUsage] { hasBalance ? allUsage.filter { $0.date >= since } : allUsage }

    private func cost(_ usage: [TokenUsage]) -> Double { usage.reduce(0) { $0 + ($1.estimatedCost ?? 0) } }
    private var used: Double { cost(sinceBalance) }
    private var left: Double { max(balance - used, 0) }

    private var slices: [Slice] {
        func of(_ kind: TokenUsage.Kind) -> Double { cost(sinceBalance.filter { $0.kind == kind }) }
        var s = [
            Slice(name: "Notes", amount: of(.draft), color: .indigo),
            Slice(name: "Call reviews", amount: of(.review), color: .orange),
            Slice(name: "Questions", amount: of(.question), color: .green),
            Slice(name: "Redrafts", amount: of(.redraft), color: .red),
            Slice(name: "Finding names", amount: of(.names), color: .teal),
        ]
        if hasBalance { s.append(Slice(name: "Left", amount: left, color: Color(.systemGray5))) }
        return s
    }

    /// Average cost of a meeting's notes and reviews, over meetings that used Claude.
    private var perMeeting: Double? {
        let costs = Dictionary(grouping: store.usageLog, by: \.meetingID).values.compactMap { entries -> Double? in
            let c = cost(entries.map(\.usage))
            return c > 0 ? c : nil
        }
        return costs.isEmpty ? nil : costs.reduce(0, +) / Double(costs.count)
    }

    private var thisMonth: [TokenUsage] {
        let start = Calendar.current.dateInterval(of: .month, for: Date())?.start ?? Date()
        return allUsage.filter { $0.date >= start }
    }

    var body: some View {
        Form {
            Section {
                HStack(spacing: 16) {
                    ZStack {
                        Chart(slices.filter { $0.amount > 0 }) {
                            SectorMark(angle: .value("Dollars", $0.amount), innerRadius: .ratio(0.68), angularInset: 1)
                                .foregroundStyle($0.color)
                        }
                        .chartLegend(.hidden)
                        if slices.allSatisfy({ $0.amount == 0 }) {
                            Circle().stroke(Color(.systemGray5), lineWidth: 22).padding(11)
                        }
                        VStack(spacing: 2) {
                            Text(money(hasBalance ? left : used)).font(.title3.weight(.heavy)).minimumScaleFactor(0.6)
                            Text(hasBalance ? "left of \(money(balance))" : "used so far")
                                .font(.caption2).foregroundStyle(.secondary)
                        }
                    }
                    .frame(width: 150, height: 150)

                    VStack(alignment: .leading, spacing: 6) {
                        ForEach(slices) { s in
                            HStack {
                                Circle().fill(s.color).frame(width: 9, height: 9)
                                Text(s.name).font(.subheadline)
                                Spacer()
                                Text(money(s.amount)).font(.subheadline.weight(.semibold))
                            }
                        }
                    }
                }
                .padding(.vertical, 6)

                HStack(spacing: 8) {
                    stat(money(used), hasBalance ? "Used since \(since.formatted(.dateTime.month(.abbreviated).day()))" : "Used, all time")
                    stat(perMeeting.map(money) ?? "–", "Per meeting, avg")
                    if hasBalance, let per = perMeeting, per > 0 {
                        stat("~\(Int(left / per))", "Meetings left")
                    }
                }
                .listRowSeparator(.hidden)
            } header: {
                Text(hasBalance ? "Credit balance" : "Spending")
            }

            Section("This month") {
                LabeledContent("Requests", value: "\(thisMonth.count)")
                LabeledContent("Tokens", value: tokensSummary)
                if let top = mostUsedModel { LabeledContent("Mostly used", value: ClaudeModelGuide.shortName(top)) }
                NavigationLink { UsageHistoryView() } label: {
                    Label("History", systemImage: "clock.arrow.circlepath")
                }
            }

            Section {
                Button {
                    balanceText = balance > 0 ? String(format: "%.2f", balance) : ""
                    editingBalance = true
                } label: {
                    LabeledContent {
                        Text(hasBalance ? "\(money(balance)) on \(since.formatted(.dateTime.month(.abbreviated).day()))" : "Not set")
                    } label: {
                        Text(hasBalance ? "Update balance…" : "Enter balance…").foregroundStyle(Color.accentColor)
                    }
                }
                Link(destination: URL(string: "https://console.anthropic.com/settings/billing")!) {
                    LabeledContent("Open Anthropic billing") { Image(systemName: "arrow.up.right") }
                }
            } footer: {
                Text("Worked out on the phone from what each request used, at list prices, so it is an estimate. Anthropic doesn't share your balance with apps: enter it from console.anthropic.com when you add credit. Usage of deleted meetings still counts.")
            }
        }
        .navigationTitle("Claude usage")
        .alert("Credit balance", isPresented: $editingBalance) {
            TextField("25.00", text: $balanceText).keyboardType(.decimalPad)
            Button("Save") {
                let value = Double(balanceText.replacingOccurrences(of: "$", with: "")
                    .replacingOccurrences(of: ",", with: ".")) ?? 0
                balance = value
                balanceDate = value > 0 ? Date().timeIntervalSince1970 : 0
            }
            Button("Cancel", role: .cancel) {}
        } message: {
            Text("Your current balance in dollars, as shown at console.anthropic.com. Spending from now on is taken off it.")
        }
    }

    private var tokensSummary: String {
        let total = thisMonth.reduce(0) { $0 + $1.total }
        let input = thisMonth.reduce(0) { $0 + $1.allInput }
        let cached = thisMonth.reduce(0) { $0 + $1.cacheRead }
        let count = total >= 1_000_000 ? String(format: "%.1f M", Double(total) / 1_000_000)
            : total >= 1000 ? "\(total / 1000) K" : "\(total)"
        guard input > 0, cached > 0 else { return count }
        return "\(count) (\(cached * 100 / input)% cached)"
    }

    private var mostUsedModel: String? {
        let counts = Dictionary(grouping: thisMonth, by: \.model).mapValues(\.count)
        return counts.max { $0.value < $1.value }?.key
    }

    private func stat(_ value: String, _ label: String) -> some View {
        VStack(alignment: .leading, spacing: 2) {
            Text(value).font(.headline)
            Text(label).font(.caption).foregroundStyle(.secondary).lineLimit(2)
        }
        .frame(maxWidth: .infinity, alignment: .leading)
        .padding(10)
        .background(Color(.systemGray6), in: RoundedRectangle(cornerRadius: 12))
    }

    private func money(_ value: Double) -> String {
        value.formatted(.currency(code: "USD").precision(.fractionLength(2)))
    }
}
