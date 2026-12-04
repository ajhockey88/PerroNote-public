import Foundation

struct ActionItem: Codable, Identifiable, Hashable {
    var id = UUID()
    var task: String
    var owner: String?
    var due: String?
    var done = false {
        didSet { if done != oldValue { doneAt = done ? Date() : nil } }
    }
    /// When it was ticked, so finished items can be hidden after a while. Nil for items ticked before 1.7 (42).
    var doneAt: Date? = nil
    /// When you added it yourself on the action items page. Nil for items from meeting notes.
    var created: Date? = nil
    /// Your own details about the item, written on the website or in the app.
    var note: String? = nil
    /// Your own labels for the item, added on the website.
    var tags: [String]? = nil
}

/// One core discussion point with the details that were said about it.
struct DiscussionTopic: Codable, Identifiable, Hashable {
    var id = UUID()
    var title: String
    var points: [String]
    /// Sub-bullets for each point, same order as `points`. Missing or short means no sub-bullets.
    var subs: [[String]]? = nil

    func subPoints(at index: Int) -> [String] {
        guard let subs, subs.indices.contains(index) else { return [] }
        return subs[index]
    }

    /// Makes sure `subs` has one entry per point so it can be edited by position.
    mutating func padSubs() {
        var s = subs ?? []
        while s.count < points.count { s.append([]) }
        subs = s
    }

    mutating func removePoint(at index: Int) {
        guard points.indices.contains(index) else { return }
        points.remove(at: index)
        if subs?.indices.contains(index) == true { subs?.remove(at: index) }
    }
}

/// What one request to Claude used, as reported by Anthropic with the response.
/// One Claude request in the usage history, with the meeting it was for as it was when last seen.
struct UsageLogEntry: Codable, Identifiable, Hashable {
    var usage: TokenUsage
    var meetingID: UUID
    var meetingTitle: String
    var tags: [String]?
    var id: UUID { usage.id }
}

struct TokenUsage: Codable, Identifiable, Hashable {
    enum Kind: String, Codable { case draft, redraft, question, review, names }
    var id = UUID()
    var kind: Kind
    var model: String
    var date = Date()
    /// Input tokens not read from or written to the cache.
    var input: Int
    var output: Int
    var cacheRead = 0
    var cacheWrite = 0

    /// Every input token, cached or not.
    var allInput: Int { input + cacheRead + cacheWrite }
    var total: Int { allInput + output }

    /// Reads the `usage` object of an API response.
    init(kind: Kind, model: String, json: [String: Any]?) {
        self.kind = kind
        self.model = model
        func n(_ k: String) -> Int { (json?[k] as? Int) ?? Int((json?[k] as? Double) ?? 0) }
        input = n("input_tokens")
        output = n("output_tokens")
        cacheRead = n("cache_read_input_tokens")
        cacheWrite = n("cache_creation_input_tokens")
    }

    /// Dollars at the model's list price, or nil for a model whose price is not known here.
    var estimatedCost: Double? {
        guard let price = ClaudeModelGuide.info(for: model)?.price else { return nil }
        return cost(at: price)
    }

    /// Dollars if the same tokens went to a model with this price.
    func cost(at price: (input: Double, output: Double)) -> Double {
        let m = 1_000_000.0
        return (Double(input) * price.input + Double(cacheRead) * price.input * 0.1
                + Double(cacheWrite) * price.input * 1.25 + Double(output) * price.output) / m
    }
}

struct MeetingNotes: Codable, Hashable {
    var summary: String
    var attendees: [String]
    var discussion: [String]
    var decisions: [String]
    var actionItems: [ActionItem]
    var openQuestions: [String]
    var nextSteps: [String]
    /// Concerns, blockers, dependencies and things that might slip. Nil or empty when none came up.
    var risks: [String]? = nil
    /// Each deadline or date mentioned and what happens then, soonest first. Nil or empty when none came up.
    var keyDates: [String]? = nil

    /// The risks as a plain list, for editing; empty lists are stored as nil so the section stays hidden.
    var riskList: [String] {
        get { risks ?? [] }
        set { risks = newValue.isEmpty ? nil : newValue }
    }

    var keyDateList: [String] {
        get { keyDates ?? [] }
        set { keyDates = newValue.isEmpty ? nil : newValue }
    }
    /// Discussion grouped by topic. Older meetings only have `discussion`.
    var topics: [DiscussionTopic]? = nil
    /// Where in the audio each note came from, in seconds. Used only inside the app, never exported.
    /// Keys: "p:<topic id>:<point number>", "d:<decision number>", "a:<action item id>".
    var times: [String: Double]? = nil

    /// True for a voice label like "Speaker 3", which is not a person's name.
    static func isSpeakerLabel(_ name: String) -> Bool {
        name.trimmingCharacters(in: .whitespaces).range(of: #"^Speaker \d+$"#, options: [.regularExpression, .caseInsensitive]) != nil
    }

    /// Attendees without voice labels and without repeats (ignoring case), in their first order.
    mutating func cleanAttendees() {
        var seen = Set<String>()
        attendees = attendees.map(AliasBook.canonical)
        attendees = attendees.filter { !Self.isSpeakerLabel($0) && seen.insert($0.lowercased()).inserted }
        for i in actionItems.indices { if let o = actionItems[i].owner { actionItems[i].owner = AliasBook.canonical(o) } }
        consolidateAttendees()
    }

    /// "Anthony" and "Anthony Perrone" are one person: a first name on its own folds into the one full name that starts with it.
    /// When several full names share it, it folds into yours (from Settings) if that is one of them, otherwise it is left alone.
    mutating func consolidateAttendees() {
        let me = (UserDefaults.standard.string(forKey: BannerSettings.myNameKey) ?? "").trimmingCharacters(in: .whitespaces)
        func first(_ n: String) -> String { n.split(separator: " ").first.map { String($0).lowercased() } ?? "" }
        func isFull(_ n: String) -> Bool { n.split(separator: " ").count > 1 }
        var merged: [String: String] = [:]
        for short in attendees where !isFull(short) {
            let candidates = attendees.filter { isFull($0) && first($0) == short.lowercased() }
            let target: String?
            if candidates.count == 1 { target = candidates[0] }
            else if let mine = candidates.first(where: { $0.caseInsensitiveCompare(me) == .orderedSame }) { target = mine }
            else { target = nil }
            if let target { merged[short] = target }
        }
        guard !merged.isEmpty else { return }
        attendees.removeAll { merged[$0] != nil }
        for i in actionItems.indices {
            guard let owner = actionItems[i].owner, let full = merged[owner] else { continue }
            actionItems[i].owner = full
        }
    }

    /// Cleans the attendees, then makes sure every voice is accounted for: by its name, by the name the
    /// conversation gave it, or, when there are more voices than names, as "Speaker N" so you know to
    /// say who it is in Who's who.
    mutating func fillAttendees(voices: [DetectedVoice]?) {
        cleanAttendees()
        guard let voices, voices.count > 1 else { return }
        func has(_ name: String) -> Bool { attendees.contains { $0.caseInsensitiveCompare(name) == .orderedSame } }
        var unnamed: [DetectedVoice] = []
        for voice in voices {
            // The same name the transcript shows: confirmed, or a saved voice's match, or what the conversation said.
            if let raw = voice.name ?? voice.suggestedName ?? voice.mentionedName {
                let name = AliasBook.canonical(raw)
                if !has(name) { attendees.append(name) }
            } else {
                unnamed.append(voice)
            }
        }
        consolidateAttendees()
        let missing = voices.count - attendees.count
        guard missing > 0 else { return }
        attendees += unnamed.prefix(missing).map(\.label)
    }

    /// Puts new names in place of old ones everywhere in the notes, for example "Speaker 2" to "Priya".
    mutating func replaceNames(_ renames: [String: String]) {
        guard !renames.isEmpty else { return }
        func r(_ s: String) -> String { MeetingStore.replacingNames(renames, in: s) }
        summary = r(summary)
        attendees = attendees.map(r)
        discussion = discussion.map(r)
        decisions = decisions.map(r)
        openQuestions = openQuestions.map(r)
        nextSteps = nextSteps.map(r)
        risks = risks?.map(r)
        keyDates = keyDates?.map(r)
        for i in actionItems.indices {
            actionItems[i].task = r(actionItems[i].task)
            actionItems[i].owner = actionItems[i].owner.map(r)
        }
        topics = topics?.map { t in
            var t = t
            t.title = r(t.title)
            t.points = t.points.map(r)
            t.subs = t.subs?.map { $0.map(r) }
            return t
        }
    }

    /// Call after removing item number `removed` under a key prefix so later items keep the right time.
    mutating func dropTime(prefix: String, removed: Int) {
        guard let old = times else { return }
        var new: [String: Double] = [:]
        for (key, value) in old {
            guard key.hasPrefix(prefix), let n = Int(key.dropFirst(prefix.count)) else { new[key] = value; continue }
            if n < removed { new[key] = value } else if n > removed { new[prefix + String(n - 1)] = value }
        }
        times = new
    }
}

enum MeetingStatus: String, Codable {
    case recorded, transcribing, diarizing, generating, done, failed
}

/// One stretch of the transcript spoken by one voice.
struct TranscriptLine: Codable, Identifiable, Hashable {
    var id = UUID()
    /// The detected voice's id inside this meeting ("1", "2", ...). Nil when voices were not separated.
    var speaker: String?
    var start: Double
    var end: Double
    var text: String
}

/// A voice found in one meeting, before or after you say who it is.
struct DetectedVoice: Codable, Identifiable, Hashable {
    var id: String
    var personID: UUID?
    var name: String?
    var talkTime: Double
    /// A clean few seconds of this voice to play back.
    var snippetStart: Double
    var snippetEnd: Double
    /// The voice print, kept on the phone.
    var embedding: [Float]
    var suggestedPersonID: UUID?
    var suggestedName: String?
    /// The name the conversation itself points to (someone said "thanks, Amy"), found while drafting the notes.
    var mentionedName: String?

    var label: String { name ?? "Speaker \(id)" }
    /// The confirmed name, or else the best guess (a saved voice, or what the conversation said),
    /// so the transcript shows names before you go through Who's who.
    var shownLabel: String { name ?? suggestedName ?? mentionedName ?? "Speaker \(id)" }
}

struct Meeting: Codable, Identifiable, Hashable {
    var id = UUID()
    var title: String
    var date: Date
    var duration: TimeInterval
    var audioFile: String
    var transcript: String?
    var notes: MeetingNotes?
    var status: MeetingStatus = .recorded
    var errorMessage: String?
    var titleEdited = false
    var lines: [TranscriptLine]?
    /// The transcript in short timed pieces, kept so notes can point back to the audio.
    var timeline: [TranscriptLine]?
    var voices: [DetectedVoice]?
    /// Who was there, as typed or picked by you.
    var attendeeNames: [String]?
    var speakersConfirmed: Bool?
    /// Why voices could not be told apart, when that failed.
    var voiceNote: String?
    /// True once you have typed changes into the notes, so a redraft would replace them.
    var notesEdited: Bool?
    /// Claude usage for this meeting, one entry per request. Older meetings have none.
    var usage: [TokenUsage]?
    /// Labels such as a project or client. A meeting can be in several, like folders that overlap.
    var tags: [String]?
    /// The notes template picked by hand: a template's name, "" for standard notes, nil to pick by the template rules.
    var noteTemplate: String?
    /// The help desk call review, when this call was reviewed. Kept on the phone only.
    var callReview: CallReview?
    /// The name of the audio file this meeting was imported from, without its extension.
    var sourceName: String?
    /// Words changed after transcription, newest last.
    var wordFixes: [WordFix]?
    /// True when archived by hand, false when brought back by hand, nil to follow the age rule in Settings.
    var archived: Bool?

    /// Whether this person was in the meeting: listed, named for a voice, or named by the notes.
    func includes(_ person: String) -> Bool {
        let names = (attendeeNames ?? []) + (notes?.attendees ?? []) + (voices ?? []).compactMap(\.name)
        return names.contains { $0.caseInsensitiveCompare(person) == .orderedSame }
    }

    var isBusy: Bool { status == .transcribing || status == .diarizing || status == .generating }

    var hasVoices: Bool { (voices?.count ?? 0) > 1 }
    /// The transcript as shown and exported: turns by voice, or else the timed pieces joined into paragraphs.
    var shownLines: [TranscriptLine] {
        hasVoices ? (lines ?? []) : TranscriptBuilder.paragraphs(timeline ?? [])
    }
    var voicesNeedIdentifying: Bool { hasVoices && !(speakersConfirmed ?? false) }

    func label(for speaker: String?) -> String {
        guard let speaker else { return "" }
        return voices?.first { $0.id == speaker }?.shownLabel ?? "Speaker \(speaker)"
    }

    /// The transcript for the AI with the second each piece starts at, like "[125] Priya: ...".
    var timedTranscript: String {
        let source = hasVoices ? lines : timeline
        guard let source, !source.isEmpty else { return labeledTranscript }
        return source.filter { !$0.text.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty }.map { line in
            let who = (hasVoices && line.speaker != nil) ? "\(label(for: line.speaker)): " : ""
            return "[\(Int(line.start))] \(who)\(line.text)"
        }.joined(separator: "\n")
    }

    /// The transcript with a speaker name in front of each turn, for the AI and for search.
    var labeledTranscript: String {
        guard let lines, !lines.isEmpty, hasVoices else { return transcript ?? "" }
        return lines.map { $0.speaker == nil ? $0.text : "\(label(for: $0.speaker)): \($0.text)" }
            .joined(separator: "\n")
    }
}

extension MeetingNotes {
    func markdown(title: String, date: Date) -> String {
        var out = "# \(title)\n\n_\(date.formatted(date: .long, time: .shortened))_\n\n"
        out += "## Summary\n\(summary)\n\n"
        func list(_ heading: String, _ items: [String]) {
            guard !items.isEmpty else { return }
            out += "## \(heading)\n" + items.map { "- \($0)" }.joined(separator: "\n") + "\n\n"
        }
        list("Attendees", attendees)
        if let topics, !topics.isEmpty {
            out += "## Discussion\n"
            for t in topics {
                out += "### \(t.title)\n"
                for (i, p) in t.points.enumerated() {
                    out += "- \(p)\n"
                    for s in t.subPoints(at: i) { out += "  - \(s)\n" }
                }
                out += "\n"
            }
        } else { list("Discussion", discussion) }
        list("Decisions", decisions)
        list("Risks and Blockers", riskList)
        if !actionItems.isEmpty {
            out += "## Action Items\n"
            for item in actionItems {
                var line = "- [\(item.done ? "x" : " ")] \(item.task)"
                if let owner = item.owner, !owner.isEmpty { line += " (@\(owner))" }
                if let due = item.due, !due.isEmpty { line += " - due \(due)" }
                out += line + "\n"
            }
            out += "\n"
        }
        list("Key Dates", keyDateList)
        list("Open Questions", openQuestions)
        list("Next Steps", nextSteps)
        return out.trimmingCharacters(in: .whitespacesAndNewlines) + "\n"
    }
}

extension Meeting {
    /// Everything searchable about a meeting, lower-level text joined for a simple contains match.
    var searchableText: String {
        var parts = [title, labeledTranscript] + (attendeeNames ?? []) + (tags ?? [])
        if let n = notes {
            parts += [n.summary]
            parts += n.attendees
            parts += n.discussion
            for t in n.topics ?? [] {
                parts.append(t.title)
                parts += t.points
                for s in t.subs ?? [] { parts += s }
            }
            parts += n.decisions
            parts += n.openQuestions
            parts += n.nextSteps
            parts += n.riskList
            parts += n.keyDateList
            for item in n.actionItems { parts += [item.task, item.owner ?? "", item.due ?? ""] }
        }
        return parts.joined(separator: "\n")
    }

    func matches(_ query: String) -> Bool {
        let q = query.trimmingCharacters(in: .whitespacesAndNewlines)
        if q.isEmpty { return true }
        let hay = searchableText
        return q.split(separator: " ").allSatisfy { hay.localizedCaseInsensitiveContains($0) }
    }
}

/// Names, acronyms and product words you set in Settings, so speech recognition and the notes spell them right.
/// Parakeet listens for them with a small extra model on the phone; Apple's recognizer and Claude get them as hints.
enum Vocabulary {
    /// Before 1.7 (41): one text field, one term per line or comma. Read once into `wordsKey`.
    static let key = "custom-vocabulary"
    static let wordsKey = "vocabulary-words"
    static let useNamesKey = "vocabulary-use-names"
    static let useTagsKey = "vocabulary-use-tags"
    /// Claude fixes single misheard words in the same request that finds names.
    static let claudeFixesKey = "vocabulary-claude-fixes"

    struct Word: Codable, Identifiable, Hashable {
        var id = UUID()
        var text: String
        /// Ways speech recognition tends to write it ("in tune" for Intune).
        var aliases: [String] = []
        /// True for names picked up from people and tags rather than typed in the list. Not saved.
        var auto: Bool? = nil
    }

    static var words: [Word] {
        get {
            let defaults = UserDefaults.standard
            if let data = defaults.data(forKey: wordsKey),
               let decoded = try? JSONDecoder().decode([Word].self, from: data) { return decoded }
            let raw = defaults.string(forKey: key) ?? ""
            var seen = Set<String>()
            return raw.split { $0 == "\n" || $0 == "," }
                .map { $0.trimmingCharacters(in: .whitespaces) }
                .filter { !$0.isEmpty && seen.insert($0.lowercased()).inserted }
                .map { Word(text: $0) }
        }
        set {
            if let data = try? JSONEncoder().encode(newValue) { UserDefaults.standard.set(data, forKey: wordsKey) }
        }
    }

    /// The words you typed, for hints to Apple's recognizer and to Claude.
    static var terms: [String] { words.map(\.text) }

    /// Off unless turned on: from 1.7 (43), after automatic names were swapped in for ordinary words.
    static var usesNames: Bool { UserDefaults.standard.bool(forKey: useNamesKey43) }
    static var usesTags: Bool { UserDefaults.standard.bool(forKey: useTagsKey43) }
    /// New keys, so the switches start off again for everyone who had the earlier defaults (on).
    static let useNamesKey43 = "vocabulary-use-names-2"
    static let useTagsKey43 = "vocabulary-use-tags-2"
    static var claudeFixes: Bool { UserDefaults.standard.bool(forKey: claudeFixesKey) }

    /// Adds a word, or a spelling it is heard as to a word already in the list.
    static func add(_ text: String, heardAs: String? = nil) {
        let text = text.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !text.isEmpty else { return }
        let alias = heardAs?.trimmingCharacters(in: .whitespacesAndNewlines)
        var list = words
        if let i = list.firstIndex(where: { $0.text.caseInsensitiveCompare(text) == .orderedSame }) {
            if let alias, !alias.isEmpty, alias.caseInsensitiveCompare(text) != .orderedSame,
               !list[i].aliases.contains(where: { $0.caseInsensitiveCompare(alias) == .orderedSame }) {
                list[i].aliases.append(alias)
            }
        } else {
            var word = Word(text: text)
            if let alias, !alias.isEmpty, alias.caseInsensitiveCompare(text) != .orderedSame { word.aliases = [alias] }
            list.append(word)
        }
        words = list
    }
}

/// A word in a transcript changed after transcription, by Claude or by hand, so it can be shown and undone.
struct WordFix: Codable, Identifiable, Hashable {
    var id = UUID()
    var heard: String
    var fixed: String
    var byClaude: Bool
}

/// Whole-word, case-insensitive find and replace for transcript text.
enum WordReplace {
    static func pattern(_ phrase: String) -> NSRegularExpression? {
        let escaped = NSRegularExpression.escapedPattern(for: phrase.trimmingCharacters(in: .whitespaces))
            .replacingOccurrences(of: " ", with: "\\s+")
        guard !escaped.isEmpty else { return nil }
        return try? NSRegularExpression(pattern: "(?<![\\p{L}\\p{N}])" + escaped + "(?![\\p{L}\\p{N}])",
                                        options: [.caseInsensitive])
    }

    static func replace(_ phrase: String, with replacement: String, in text: String) -> (text: String, count: Int) {
        guard let re = pattern(phrase) else { return (text, 0) }
        let range = NSRange(text.startIndex..., in: text)
        let count = re.numberOfMatches(in: text, range: range)
        guard count > 0 else { return (text, 0) }
        let template = NSRegularExpression.escapedTemplate(for: replacement)
        return (re.stringByReplacingMatches(in: text, range: range, withTemplate: template), count)
    }

    static func ranges(of phrase: String, in text: String) -> [Range<String.Index>] {
        guard let re = pattern(phrase) else { return [] }
        return re.matches(in: text, range: NSRange(text.startIndex..., in: text)).compactMap { Range($0.range, in: text) }
    }
}

/// The people in one action item's owner field. An owner like "Priya and Sam" counts for both.
/// Owners like "Everyone" or "Team" mean the item is for all of you, so they show up under any one person.
func isEveryoneOwner(_ owner: String) -> Bool {
    ["everyone", "everybody", "all", "team", "the team", "whole team", "all hands"].contains(owner.lowercased())
}

func actionOwners(_ item: ActionItem) -> [String] {
    guard let owner = item.owner else { return [] }
    return owner
        .replacingOccurrences(of: " and ", with: ",")
        .replacingOccurrences(of: "&", with: ",")
        .split(separator: ",")
        .map { $0.trimmingCharacters(in: .whitespacesAndNewlines) }
        .filter { !$0.isEmpty }
}

enum DateFilter: Equatable {
    case all, today, yesterday, thisWeek, lastWeek, thisMonth
    case day(Date)
    case week(Date)

    var title: String {
        switch self {
        case .all: return "All dates"
        case .today: return "Today"
        case .yesterday: return "Yesterday"
        case .thisWeek: return "This week"
        case .lastWeek: return "Last week"
        case .thisMonth: return "This month"
        case .day(let d): return d.formatted(.dateTime.month(.abbreviated).day().year())
        case .week(let d):
            let start = Calendar.current.dateInterval(of: .weekOfYear, for: d)?.start ?? d
            return "Week of " + start.formatted(.dateTime.month(.abbreviated).day())
        }
    }

    func contains(_ date: Date) -> Bool {
        let cal = Calendar.current
        switch self {
        case .all: return true
        case .today: return cal.isDateInToday(date)
        case .yesterday: return cal.isDateInYesterday(date)
        case .thisWeek: return cal.isDate(date, equalTo: Date(), toGranularity: .weekOfYear)
        case .lastWeek:
            guard let last = cal.date(byAdding: .weekOfYear, value: -1, to: Date()) else { return false }
            return cal.isDate(date, equalTo: last, toGranularity: .weekOfYear)
        case .thisMonth: return cal.isDate(date, equalTo: Date(), toGranularity: .month)
        case .day(let d): return cal.isDate(date, inSameDayAs: d)
        case .week(let d): return cal.isDate(date, equalTo: d, toGranularity: .weekOfYear)
        }
    }
}

extension Date {
    /// The nearest quarter hour (:00, :15, :30, :45). Every time zone's offset is a whole number
    /// of quarter hours, so rounding the absolute time lands on the same marks on the clock.
    func roundedToQuarterHour() -> Date {
        let step: TimeInterval = 15 * 60
        return Date(timeIntervalSinceReferenceDate: (timeIntervalSinceReferenceDate / step).rounded() * step)
    }
}

/// The heavy part of a meeting, kept in its own file (Documents/Meetings/<id>.json) and loaded only when needed:
/// the transcript in its three forms and the voice prints. The list and action items never need it.
struct MeetingContent: Codable, Equatable {
    var transcript: String?
    var lines: [TranscriptLine]?
    var timeline: [TranscriptLine]?
    /// Voice prints by voice id.
    var embeddings: [String: [Float]]?
}

extension Meeting {
    var content: MeetingContent {
        let prints = voices.map { Dictionary($0.map { ($0.id, $0.embedding) }, uniquingKeysWith: { a, _ in a }) }
        return MeetingContent(transcript: transcript, lines: lines, timeline: timeline, embeddings: prints)
    }

    /// The meeting without its heavy part, as kept in meetings.json.
    var stripped: Meeting {
        var m = self
        m.transcript = nil
        m.lines = nil
        m.timeline = nil
        if var v = m.voices {
            for i in v.indices { v[i].embedding = [] }
            m.voices = v
        }
        return m
    }

    mutating func apply(_ c: MeetingContent) {
        transcript = c.transcript
        lines = c.lines
        timeline = c.timeline
        if var v = voices, let prints = c.embeddings {
            for i in v.indices { if let e = prints[v[i].id] { v[i].embedding = e } }
            voices = v
        }
    }
}

/// When meetings move to the Archive, and when finished action items stop showing.
enum ArchiveSettings {
    static let monthsKey = "archive-after-months"
    static let keepOpenKey = "archive-keep-open-items"
    static let hideDoneKey = "hide-done-after-days"

    /// 0 means never.
    static var months: Int { UserDefaults.standard.object(forKey: monthsKey) as? Int ?? 3 }
    static var keepOpenItems: Bool { UserDefaults.standard.object(forKey: keepOpenKey) as? Bool ?? true }
    /// 0 means never.
    static var hideDoneDays: Int { UserDefaults.standard.object(forKey: hideDoneKey) as? Int ?? 14 }

    static var cutoff: Date? {
        months > 0 ? Calendar.current.date(byAdding: .month, value: -months, to: Calendar.current.startOfDay(for: Date())) : nil
    }

    static var doneCutoff: Date? {
        hideDoneDays > 0 ? Calendar.current.date(byAdding: .day, value: -hideDoneDays, to: Date()) : nil
    }

    static func isArchived(_ m: Meeting, cutoff: Date? = ArchiveSettings.cutoff) -> Bool {
        if m.isBusy { return false }
        if let a = m.archived { return a }
        guard let cutoff else { return false }
        return m.date < cutoff
    }

    /// A finished item from long enough ago to leave the All view. Items ticked before this setting existed
    /// count from their meeting's date, or when you added them.
    static func hidesDone(_ item: ActionItem, meetingDate: Date?, cutoff: Date? = ArchiveSettings.doneCutoff) -> Bool {
        guard item.done, let cutoff else { return false }
        guard let when = item.doneAt ?? meetingDate ?? item.created else { return false }
        return when < cutoff
    }
}
