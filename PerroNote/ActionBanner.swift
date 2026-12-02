import SwiftUI

/// What the action items banner on the meetings page counts. Set under Settings > Action items banner.
enum BannerSettings {
    static let showKey = "banner-show"
    static let peopleKey = "banner-people"
    static let dueKey = "banner-due"
    static let myNameKey = "my-name"
    /// Stands for you in the people list, matched against your name in Settings.
    static let me = "@me"

    enum Due: Int, CaseIterable, Identifiable {
        case all, thisWeek, today, overdue
        var id: Int { rawValue }
        var title: String {
            switch self {
            case .all: return "All action items"
            case .thisWeek: return "Due this week"
            case .today: return "Due today"
            case .overdue: return "Overdue"
            }
        }
    }

    /// The people chosen, stored as one line each. Empty means everyone.
    static func people(from raw: String) -> [String] {
        raw.split(separator: "\n").map(String.init).filter { !$0.isEmpty }
    }

    static func raw(from people: [String]) -> String { people.joined(separator: "\n") }

    /// True when this owner is you: your full name, your first name, or "me".
    static func isMe(_ owner: String, myName: String) -> Bool {
        let name = myName.trimmingCharacters(in: .whitespaces)
        if owner.caseInsensitiveCompare("me") == .orderedSame { return true }
        guard !name.isEmpty else { return false }
        if owner.caseInsensitiveCompare(name) == .orderedSame { return true }
        if let first = name.split(separator: " ").first, owner.caseInsensitiveCompare(String(first)) == .orderedSame { return true }
        return false
    }

    static func matches(_ item: ActionItem, people: [String], myName: String) -> Bool {
        guard !people.isEmpty else { return true }
        return actionOwners(item).contains { owner in
            isEveryoneOwner(owner) || people.contains { p in
                p == me ? isMe(owner, myName: myName) : owner.caseInsensitiveCompare(p) == .orderedSame
            }
        }
    }

    /// Whether an item belongs to a person picked on the Action items page. Picking yourself counts the
    /// same owners the banner does ("Me", your first name, your full name), so the two numbers agree.
    static func owns(_ item: ActionItem, person p: String,
                     myName: String = UserDefaults.standard.string(forKey: myNameKey) ?? "") -> Bool {
        let pickedMe = !myName.trimmingCharacters(in: .whitespaces).isEmpty
            && p.caseInsensitiveCompare(myName.trimmingCharacters(in: .whitespaces)) == .orderedSame
        return actionOwners(item).contains { owner in
            isEveryoneOwner(owner) || owner.caseInsensitiveCompare(p) == .orderedSame
                || (pickedMe && isMe(owner, myName: myName))
        }
    }

    /// The items the banner counts. Tapping the banner shows exactly these on the Action items page.
    /// Meetings archived without keeping their items are left out, as they are on that page.
    @MainActor static func items(in store: MeetingStore) -> [ActionItem] {
        let defaults = UserDefaults.standard
        let people = people(from: defaults.string(forKey: peopleKey) ?? "")
        let myName = defaults.string(forKey: myNameKey) ?? ""
        let due = Due(rawValue: defaults.integer(forKey: dueKey)) ?? .all
        let cutoff = ArchiveSettings.cutoff
        let keepOpen = ArchiveSettings.keepOpenItems
        let meetingItems = store.meetings.flatMap { m in
            keepOpen || !ArchiveSettings.isArchived(m, cutoff: cutoff) ? (m.notes?.actionItems ?? []) : []
        }
        return (meetingItems + store.looseItems).filter { item in
            !item.task.isEmpty && matches(item, people: people, myName: myName) && matches(item, due: due)
        }
    }

    /// A short name for what the banner counts, for the chip on the Action items page.
    static var scopeTitle: String {
        let defaults = UserDefaults.standard
        let people = people(from: defaults.string(forKey: peopleKey) ?? "")
        let due = Due(rawValue: defaults.integer(forKey: dueKey)) ?? .all
        var who: String
        switch people.count {
        case 0: who = "Everyone"
        case 1: who = people[0] == me ? "You" : people[0]
        default: who = people.contains(me) ? "You and \(people.count - 1) more" : "\(people.count) people"
        }
        switch due {
        case .all: break
        case .thisWeek: who += ", due this week"
        case .today: who += ", due today"
        case .overdue: who += ", overdue"
        }
        return "Banner: " + who
    }

    static func matches(_ item: ActionItem, due: Due, now: Date = Date()) -> Bool {
        guard due != .all else { return true }
        guard let date = item.dueDate else { return false }
        let cal = Calendar.current
        let today = cal.startOfDay(for: now)
        switch due {
        case .all: return true
        case .overdue: return date < today
        case .today: return date < cal.date(byAdding: .day, value: 1, to: today)!
        case .thisWeek:
            let end = cal.dateInterval(of: .weekOfYear, for: today)?.end ?? today
            return date < end
        }
    }
}

/// Reads the full date the app writes next to date phrases ("Fri, Oct 17, 2026") out of a line of text.
func writtenDate(in text: String) -> Date? {
    guard let range = text.range(of: #"[A-Z][a-z]{2}, [A-Z][a-z]{2} \d{1,2}, \d{4}"#, options: .regularExpression) else {
        return nil
    }
    let f = DateFormatter()
    f.locale = Locale(identifier: "en_US_POSIX")
    f.dateFormat = "EEE, MMM d, yyyy"
    return f.date(from: String(text[range]))
}

extension Array where Element == String {
    /// Lines with a written date first, soonest first; lines without one keep their order after them.
    func sortedByDate() -> [String] {
        let dated = enumerated().map { (i: $0.offset, line: $0.element, date: writtenDate(in: $0.element)) }
        return dated.sorted { a, b in
            switch (a.date, b.date) {
            case let (x?, y?): return x == y ? a.i < b.i : x < y
            case (.some, nil): return true
            case (nil, .some): return false
            default: return a.i < b.i
            }
        }.map(\.line)
    }
}

extension ActionItem {
    /// The day it's due, read from the full date the app writes into due dates ("Fri, Oct 17, 2026").
    var dueDate: Date? {
        guard let due, let date = writtenDate(in: due) else { return nil }
        // "week of Mon, Oct 13" counts as due by the end of that week.
        if due.lowercased().contains("week of") {
            return Calendar.current.date(byAdding: .day, value: 4, to: date)
        }
        return date
    }
}

/// The card at the top of the meetings page: how many action items are open, who owes them, and progress.
struct ActionBanner: View {
    @EnvironmentObject private var store: MeetingStore
    @AppStorage(BannerSettings.peopleKey) private var peopleRaw = ""
    @AppStorage(BannerSettings.dueKey) private var dueRaw = BannerSettings.Due.all.rawValue
    @AppStorage(BannerSettings.myNameKey) private var myName = ""
    var open: () -> Void

    private var due: BannerSettings.Due { BannerSettings.Due(rawValue: dueRaw) ?? .all }

    private var items: [ActionItem] { BannerSettings.items(in: store) }

    /// Whether there is anything to show at all.
    static func hasItems(_ store: MeetingStore) -> Bool {
        !store.looseItems.isEmpty || store.meetings.contains { !($0.notes?.actionItems ?? []).isEmpty }
    }

    var body: some View {
        let all = items
        let openItems = all.filter { !$0.done }
        let done = all.count - openItems.count
        let progress = all.isEmpty ? 1 : Double(done) / Double(all.count)
        var seen = Set<String>()
        let owners = openItems.flatMap(actionOwners).filter { seen.insert($0.lowercased()).inserted }

        Button(action: open) {
            HStack(spacing: 12) {
                ZStack {
                    Circle().stroke(Color.white.opacity(0.25), lineWidth: 5)
                    Circle().trim(from: 0, to: progress)
                        .stroke(Color.white, style: StrokeStyle(lineWidth: 5, lineCap: .round))
                        .rotationEffect(.degrees(-90))
                    Text("\(openItems.count)")
                        .font(.headline.weight(.heavy))
                        .monospacedDigit()
                        .minimumScaleFactor(0.6)
                }
                .frame(width: 44, height: 44)

                VStack(alignment: .leading, spacing: 2) {
                    Text(openItems.isEmpty ? "All caught up"
                         : "\(openItems.count) action item\(openItems.count == 1 ? "" : "s") open")
                        .font(.headline)
                        .lineLimit(1)
                        .minimumScaleFactor(0.8)
                    Text(subtitle(done: done, total: all.count))
                        .font(.caption)
                        .opacity(0.9)
                        .lineLimit(1)
                }
                Spacer(minLength: 4)
                HStack(spacing: -7) {
                    ForEach(owners.prefix(3), id: \.self) { name in
                        Text(initials(name))
                            .font(.system(size: 8, weight: .bold))
                            .frame(width: 22, height: 22)
                            .background(color(name), in: Circle())
                            .overlay(Circle().stroke(Color.white, lineWidth: 1.5))
                    }
                }
                Image(systemName: "chevron.right").font(.subheadline.weight(.semibold)).opacity(0.9)
            }
            .foregroundStyle(.white)
            .padding(.horizontal, 14)
            .padding(.vertical, 12)
            .background(
                LinearGradient(colors: [Color(red: 0.24, green: 0.35, blue: 1.0), Color(red: 0.48, green: 0.36, blue: 1.0)],
                               startPoint: .topLeading, endPoint: .bottomTrailing),
                in: RoundedRectangle(cornerRadius: 16, style: .continuous))
            .shadow(color: Color(red: 0.24, green: 0.35, blue: 1.0).opacity(0.3), radius: 8, y: 4)
        }
        .buttonStyle(.plain)
        .accessibilityLabel("\(openItems.count) action items open. Opens the action items.")
    }

    private func subtitle(done: Int, total: Int) -> String {
        let scope: String
        switch due {
        case .all: scope = ""
        case .thisWeek: scope = " \u{00B7} due this week"
        case .today: scope = " \u{00B7} due today"
        case .overdue: scope = " \u{00B7} overdue"
        }
        if total == 0 { return "Nothing here" + scope }
        return "\(done) of \(total) done" + scope
    }

    private func initials(_ name: String) -> String {
        name.split(separator: " ").prefix(2).compactMap { $0.first.map(String.init) }.joined().uppercased()
    }

    private func color(_ name: String) -> Color {
        let palette: [Color] = [.indigo, .orange, .blue, .teal, .pink, .purple, .green]
        return palette[abs(name.hashValue) % palette.count]
    }
}

/// Settings > Action items banner > People: everyone, you, or any mix of names.
struct BannerPeopleView: View {
    @EnvironmentObject private var store: MeetingStore
    @EnvironmentObject private var peopleStore: PeopleStore
    @AppStorage(BannerSettings.peopleKey) private var peopleRaw = ""
    @AppStorage(BannerSettings.myNameKey) private var myName = ""

    private var chosen: [String] { BannerSettings.people(from: peopleRaw) }

    private var names: [String] {
        var seen = Set<String>()
        var out: [String] = []
        func add(_ name: String) {
            let clean = name.trimmingCharacters(in: .whitespacesAndNewlines)
            guard !clean.isEmpty, !MeetingNotes.isSpeakerLabel(clean), !BannerSettings.isMe(clean, myName: myName),
                  seen.insert(clean.lowercased()).inserted else { return }
            out.append(clean)
        }
        peopleStore.people.forEach { add($0.name) }
        store.allActionItems.flatMap(actionOwners).forEach(add)
        return out.sorted { $0.localizedCaseInsensitiveCompare($1) == .orderedAscending }
    }

    private func toggle(_ value: String) {
        var c = chosen
        if let i = c.firstIndex(of: value) { c.remove(at: i) } else { c.append(value) }
        peopleRaw = BannerSettings.raw(from: c)
    }

    var body: some View {
        Form {
            Section {
                row(Text("Everyone").bold(), on: chosen.isEmpty) { peopleRaw = "" }
                row(Text(myName.isEmpty ? "Me" : "Me (\(myName))"), on: chosen.contains(BannerSettings.me)) {
                    toggle(BannerSettings.me)
                }
            } footer: {
                if myName.isEmpty {
                    Text("Add your name under Action items banner in Settings so the app knows which items are yours.")
                }
            }
            if !names.isEmpty {
                Section("People") {
                    ForEach(names, id: \.self) { name in
                        row(Text(name), on: chosen.contains(name)) { toggle(name) }
                    }
                }
            }
        }
        .navigationTitle("Whose items")
        .navigationBarTitleDisplayMode(.inline)
    }

    private func row(_ label: Text, on: Bool, action: @escaping () -> Void) -> some View {
        Button(action: action) {
            HStack {
                label.foregroundStyle(.primary)
                Spacer()
                if on { Image(systemName: "checkmark").foregroundStyle(Color.accentColor) }
            }
        }
    }
}
