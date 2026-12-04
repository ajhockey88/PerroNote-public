import Foundation
import UIKit

@MainActor
final class MeetingStore: ObservableObject {
    @Published private(set) var meetings: [Meeting] = [] {
        didSet { itemMeetings = nil }
    }
    /// Which meeting each action item is in, by item id. Built when first needed after the meetings change,
    /// so looking up an item's meeting doesn't search every meeting (that made long lists slow to scroll).
    private var itemMeetings: [UUID: Int]?

    private func meetingIndex(forItem id: UUID) -> Int? {
        if itemMeetings == nil {
            var index: [UUID: Int] = [:]
            for (i, m) in meetings.enumerated() {
                for item in m.notes?.actionItems ?? [] { index[item.id] = i }
            }
            itemMeetings = index
        }
        return itemMeetings?[id]
    }
    /// Action items you added yourself, not tied to any meeting.
    @Published private(set) var looseItems: [ActionItem] = []
    /// Today's focus: the action items you pinned for the day, in order. Shared with the website as focus.json.
    @Published var focus = TodayFocus.load()
    /// Every Claude request ever made, kept apart from the meetings so deleting a meeting doesn't hide what it cost.
    @Published private(set) var usageLog: [UsageLogEntry] = []

    private static var documents: URL {
        FileManager.default.urls(for: .documentDirectory, in: .userDomainMask)[0]
    }
    private static var indexURL: URL { documents.appendingPathComponent("meetings.json") }
    private static var looseURL: URL { documents.appendingPathComponent("action-items.json") }
    private static var usageURL: URL { documents.appendingPathComponent("usage-log.json") }
    /// One file per meeting with its transcript and voice prints (from 1.7 (42)).
    private nonisolated static var contentFolder: URL {
        FileManager.default.urls(for: .documentDirectory, in: .userDomainMask)[0]
            .appendingPathComponent("Meetings", isDirectory: true)
    }
    private nonisolated static func contentURL(_ id: UUID) -> URL {
        contentFolder.appendingPathComponent("\(id.uuidString).json")
    }
    private static let storageVersionKey = "meetings-storage-version"

    /// Meetings whose transcript and voice prints are in memory. Archived meetings load theirs when opened.
    private var loaded: Set<UUID> = []
    /// What was last written to each meeting's content file, so a save only writes the ones that changed.
    private var savedContent: [UUID: MeetingContent] = [:]
    /// Disk writes happen here, off the main thread, in order.
    private let disk = DispatchQueue(label: "perronote.meetings.disk", qos: .utility)

    nonisolated static func audioURL(for fileName: String) -> URL {
        FileManager.default.urls(for: .documentDirectory, in: .userDomainMask)[0]
            .appendingPathComponent("Audio").appendingPathComponent(fileName)
    }

    init() {
        load()
        loadLoose()
        loadUsageLog()
        applyWidgetTicks(saving: false)
        // A run that was interrupted (app killed mid-processing) can be retried from the detail screen.
        for i in meetings.indices where meetings[i].isBusy {
            meetings[i].status = .failed
            meetings[i].errorMessage = "Processing was interrupted."
        }
        save()
    }

    func meeting(_ id: UUID) -> Meeting? { meetings.first { $0.id == id } }

    func add(fileName: String, duration: TimeInterval, date: Date = Date()) -> UUID {
        let title = "Meeting " + date.formatted(date: .abbreviated, time: .shortened)
        let meeting = Meeting(title: title, date: date, duration: duration, audioFile: fileName)
        loaded.insert(meeting.id)
        meetings.insert(meeting, at: 0)
        save()
        return meeting.id
    }

    /// Changes a meeting. Disk writes happen at once unless `immediate` is false (used while typing).
    func update(_ id: UUID, immediate: Bool = true, _ change: (inout Meeting) -> Void) {
        guard let i = meetings.firstIndex(where: { $0.id == id }) else { return }
        change(&meetings[i])
        if immediate { save() } else { scheduleSave() }
    }

    func addUsage(_ id: UUID, _ entry: TokenUsage) {
        update(id) { $0.usage = ($0.usage ?? []) + [entry] }
    }

    /// Applies a typed change to the notes. These are the words that get emailed and put in the Word file.
    /// Takes a name off the saved attendee list too, so it isn't offered again in Who's who or shown on the meeting row.
    func removeAttendeeName(_ id: UUID, _ name: String) {
        update(id, immediate: false) { m in
            m.attendeeNames = m.attendeeNames?.filter { $0.caseInsensitiveCompare(name) != .orderedSame }
        }
    }

    func updateNotes(_ id: UUID, edited: Bool = true, _ change: (inout MeetingNotes) -> Void) {
        update(id, immediate: false) { m in
            guard var notes = m.notes else { return }
            change(&notes)
            m.notes = notes
            if edited { m.notesEdited = true }
        }
    }

    /// Writes any pending changes to disk now (for example when the app goes to the background).
    func flush() {
        saveTask?.cancel()
        saveTask = nil
        save()
    }

    /// Every action item: from all meetings' notes, then the ones you added yourself.
    var allActionItems: [ActionItem] {
        meetings.flatMap { $0.notes?.actionItems ?? [] } + looseItems
    }

    // MARK: Editing any action item, and Today's focus

    /// Changes one action item wherever it lives, in a meeting's notes or in your own list.
    func updateActionItem(_ id: UUID, _ change: (inout ActionItem) -> Void) {
        if let i = looseItems.firstIndex(where: { $0.id == id }) {
            change(&looseItems[i])
            saveLoose()
            return
        }
        for m in meetings.indices {
            if let i = meetings[m].notes?.actionItems.firstIndex(where: { $0.id == id }) {
                let meetingID = meetings[m].id
                update(meetingID, immediate: false) { meeting in
                    guard var notes = meeting.notes else { return }
                    change(&notes.actionItems[i])
                    meeting.notes = notes
                }
                refreshAlerts()
                return
            }
        }
    }

    func deleteActionItem(_ id: UUID) {
        if looseItems.contains(where: { $0.id == id }) { deleteLooseItem(id) }
        else {
            for m in meetings {
                if m.notes?.actionItems.contains(where: { $0.id == id }) == true {
                    update(m.id, immediate: false) { $0.notes?.actionItems.removeAll { $0.id == id } }
                    refreshAlerts()
                    break
                }
            }
        }
        if focus.ids.contains(id.uuidString) { setFocus(focus.ids.filter { $0 != id.uuidString }) }
    }

    func actionItem(_ id: UUID) -> ActionItem? {
        if let i = meetingIndex(forItem: id), meetings.indices.contains(i),
           let item = meetings[i].notes?.actionItems.first(where: { $0.id == id }) { return item }
        return looseItems.first { $0.id == id }
    }

    /// The tags an item gets from the meeting it came from. Items you added yourself have none.
    func meetingTags(for id: UUID) -> [String] {
        guard let i = meetingIndex(forItem: id), meetings.indices.contains(i) else { return [] }
        return meetings[i].tags ?? []
    }

    /// Items with no due date first, then tagged ones, then untagged ones, otherwise in the order they came.
    func tagsFirst(_ items: [ActionItem]) -> [ActionItem] {
        func rank(_ item: ActionItem) -> Int { (item.dueDate == nil ? 0 : 2) + (tags(for: item).isEmpty ? 1 : 0) }
        return items.enumerated().sorted { rank($0.element) == rank($1.element) ? $0.offset < $1.offset : rank($0.element) < rank($1.element) }.map(\.element)
    }

    /// The item's own tags plus its meeting's tags, without repeats.
    func tags(for item: ActionItem) -> [String] {
        var seen = Set<String>(), out: [String] = []
        for t in (item.tags ?? []) + meetingTags(for: item.id) where seen.insert(t.lowercased()).inserted { out.append(t) }
        return out
    }

    /// The pinned items that still exist. On a new day, finished ones drop off. Finished ones sit at the bottom.
    var focusItems: [ActionItem] {
        let stale = focus.day != TodayFocus.today
        var seen = Set<String>()
        let rows = focus.ids.compactMap { raw -> ActionItem? in
            guard let id = UUID(uuidString: raw), seen.insert(raw.uppercased()).inserted,
                  let item = actionItem(id), !(stale && item.done) else { return nil }
            return item
        }
        return tagsFirst(rows.filter { !$0.done }) + tagsFirst(rows.filter(\.done))
    }

    func isPinned(_ id: UUID) -> Bool {
        let raw = id.uuidString
        guard focus.ids.contains(where: { $0.caseInsensitiveCompare(raw) == .orderedSame }),
              let item = actionItem(id) else { return false }
        return focus.day == TodayFocus.today || !item.done
    }

    func setFocus(_ ids: [String]) {
        focus = TodayFocus(day: TodayFocus.today, ids: ids)
        focus.save()
        scheduleSync()
    }

    func togglePin(_ id: UUID) {
        var ids = focusItems.map { $0.id.uuidString }
        if let i = ids.firstIndex(of: id.uuidString) { ids.remove(at: i) } else { ids.append(id.uuidString) }
        setFocus(ids)
    }

    func addLooseItem(_ item: ActionItem) {
        looseItems.insert(item, at: 0)
        saveLoose()
    }

    func toggleLooseItem(_ id: UUID) {
        guard let i = looseItems.firstIndex(where: { $0.id == id }) else { return }
        looseItems[i].done.toggle()
        saveLoose()
    }

    func deleteLooseItem(_ id: UUID) {
        looseItems.removeAll { $0.id == id }
        saveLoose()
    }

    private func saveLoose() {
        guard let data = try? JSONEncoder().encode(looseItems) else { return }
        try? data.write(to: Self.looseURL, options: .atomic)
        refreshAlerts()
    }

    /// Redoes the due date notifications for the items the banner counts (Settings > Action items banner).
    func refreshAlerts() {
        let people = BannerSettings.people(from: UserDefaults.standard.string(forKey: BannerSettings.peopleKey) ?? "")
        let myName = UserDefaults.standard.string(forKey: BannerSettings.myNameKey) ?? ""
        let mine = allActionItems.filter { BannerSettings.matches($0, people: people, myName: myName) }
        DueAlerts.reschedule(mine)
        writeWidget(mine)
        scheduleSync()
    }

    // MARK: Web sync

    /// The last web sync result, shown in Settings > Web sync.
    @Published private(set) var syncStatus = ""
    private var syncTask: Task<Void, Never>?
    private var syncing = false

    /// Syncs a few seconds after the last change, so typing doesn't send a file per keystroke.
    func scheduleSync(after seconds: Double = 4) {
        guard WebSync.enabled else { return }
        syncTask?.cancel()
        syncTask = Task { [weak self] in
            try? await Task.sleep(nanoseconds: UInt64(seconds * 1_000_000_000))
            if Task.isCancelled { return }
            await self?.syncNow()
        }
    }

    func syncNow() async {
        guard WebSync.enabled, !syncing else { return }
        syncing = true
        defer { syncing = false }
        do {
            let result = try await WebSync.sync(self)
            var parts = ["Synced " + Date().formatted(date: .omitted, time: .shortened)]
            if result.sent > 0 { parts.append("\(result.sent) sent") }
            if result.received > 0 { parts.append("\(result.received) brought in from the web") }
            syncStatus = parts.joined(separator: " \u{00B7} ")
        } catch {
            syncStatus = error.localizedDescription
        }
    }

    /// Finishes a sync after you leave the app, within the little time iOS allows.
    func syncInBackground() {
        guard WebSync.enabled else { return }
        syncTask?.cancel()
        var taskID = UIBackgroundTaskIdentifier.invalid
        taskID = UIApplication.shared.beginBackgroundTask(withName: "web-sync") {
            UIApplication.shared.endBackgroundTask(taskID)
        }
        Task {
            await syncNow()
            UIApplication.shared.endBackgroundTask(taskID)
        }
    }

    /// Takes notes, title and tags edited on the web.
    func applyWebEdit(_ record: WebSync.Record) {
        update(record.id) { m in
            if m.title != record.title { m.title = record.title; m.titleEdited = true }
            m.tags = record.tags
            if m.notes != record.notes { m.notes = record.notes; m.notesEdited = true }
            if let names = record.attendeeNames, m.attendeeNames != names { m.attendeeNames = names }
        }
    }

    /// Takes today's focus as pinned on the website.
    func replaceFocus(_ state: TodayFocus) {
        focus = state
        state.save()
    }

    /// Takes your own action items as edited on the web.
    func replaceLooseItems(_ items: [ActionItem]) {
        looseItems = items
        saveLoose()
    }

    /// Hands the open items to the Home Screen and Lock Screen widgets, soonest due first.
    private func writeWidget(_ items: [ActionItem]) {
        let ticks = WidgetStore.readTicks()
        let shown = items.compactMap { item -> WidgetItem? in
            let key = item.id.uuidString
            let done = ticks[key] ?? item.done
            // Items ticked in the app drop off; ones ticked on the widget stay struck through until the app catches up.
            guard !item.task.isEmpty, !item.done || ticks[key] != nil else { return nil }
            return WidgetItem(id: key, task: item.task, due: item.dueDate, done: done)
        }
        let sorted = shown.enumerated().sorted { a, b in
            switch (a.element.due, b.element.due) {
            case let (x?, y?): return x == y ? a.offset < b.offset : x < y
            case (.some, nil): return true
            case (nil, .some): return false
            default: return a.offset < b.offset
            }
        }.map(\.element)
        WidgetStore.write(WidgetSnapshot(items: sorted))
    }

    /// Copies items ticked on the widget into the notes and your own list.
    func applyWidgetTicks(saving: Bool = true) {
        let ticks = WidgetStore.readTicks()
        guard !ticks.isEmpty else { return }
        for (key, done) in ticks {
            guard let id = UUID(uuidString: key) else { continue }
            if let i = looseItems.firstIndex(where: { $0.id == id }) { looseItems[i].done = done }
            for m in meetings.indices {
                if let i = meetings[m].notes?.actionItems.firstIndex(where: { $0.id == id }) {
                    meetings[m].notes?.actionItems[i].done = done
                }
            }
        }
        WidgetStore.clearTicks()
        if let data = try? JSONEncoder().encode(looseItems) { try? data.write(to: Self.looseURL, options: .atomic) }
        if saving { save() }
    }

    /// Every tag used on any meeting, A to Z.
    var allTags: [String] {
        var seen = Set<String>()
        return meetings.flatMap { $0.tags ?? [] }
            .filter { seen.insert($0.lowercased()).inserted }
            .sorted { $0.localizedCaseInsensitiveCompare($1) == .orderedAscending }
    }

    /// Adds a recording brought in from Files and starts turning it into notes.
    func addImported(_ file: AudioImport.Imported) {
        let id = add(fileName: file.fileName, duration: file.duration, date: file.date)
        if !file.title.isEmpty { update(id) { $0.title = file.title; $0.sourceName = file.title } }
        Task { await process(id) }
    }

    func delete(_ id: UUID) {
        guard let m = meeting(id) else { return }
        try? FileManager.default.removeItem(at: Self.audioURL(for: m.audioFile))
        let contentFile = Self.contentURL(id)
        disk.async { try? FileManager.default.removeItem(at: contentFile) }
        loaded.remove(id)
        savedContent[id] = nil
        meetings.removeAll { $0.id == id }
        save()
    }

    /// Meetings whose call review is being drafted right now.
    @Published private(set) var reviewing: Set<UUID> = []
    /// Why the last call review failed, by meeting.
    @Published var reviewErrors: [UUID: String] = [:]

    /// Reviews a help desk call against your process. Runs beside the notes, never instead of them.
    func reviewCall(_ id: UUID) async {
        ensureLoaded(id)
        guard let m = meeting(id), !reviewing.contains(id) else { return }
        reviewing.insert(id)
        reviewErrors[id] = nil
        defer { reviewing.remove(id) }
        do {
            let result = try await CallReviewer.review(m)
            update(id) {
                $0.callReview = result.review
                $0.usage = ($0.usage ?? []) + [TokenUsage(kind: .review, model: NotesGenerator.model, json: result.usage)]
            }
        } catch {
            reviewErrors[id] = error.localizedDescription
        }
    }

    /// The saved people, used to suggest names for voices.
    weak var people: PeopleStore?

    /// Transcribes and separates voices (unless a transcript already exists), then drafts the notes.
    /// `writeNotes` nil follows Settings > After a meeting (and its tags); true writes them now,
    /// optionally with another `model` for this meeting only.
    func process(_ id: UUID, regenerateTranscript: Bool = false, voiceCount: Int? = nil,
                 template: NoteTemplate? = nil, standardNotes: Bool = false,
                 writeNotes: Bool? = nil, model: String? = nil) async {
        ensureLoaded(id)
        guard let m = meeting(id), !m.isBusy else { return }
        // One meeting is transcribed at a time, so you can keep recording while an earlier one is still being processed.
        update(id) { $0.status = .transcribing; $0.errorMessage = nil }
        await ProcessingGate.shared.enter()
        await processNow(id, regenerateTranscript: regenerateTranscript, voiceCount: voiceCount,
                         template: template, standardNotes: standardNotes, writeNotes: writeNotes, model: model)
        await ProcessingGate.shared.leave()
    }

    private func processNow(_ id: UUID, regenerateTranscript: Bool, voiceCount: Int?,
                            template: NoteTemplate?, standardNotes: Bool,
                            writeNotes: Bool?, model: String?) async {
        guard let m = meeting(id) else { return }

        if (m.transcript ?? "").trimmingCharacters(in: .whitespacesAndNewlines).isEmpty || regenerateTranscript {
            update(id) { $0.status = .transcribing; $0.errorMessage = nil }
            let fileURL = Self.audioURL(for: m.audioFile)
            let transcription: TranscriptionResult
            do {
                transcription = try await WordListener.$keep.withValue(meetingPeopleNames()) {
                    try await Transcriber.transcribe(fileURL: fileURL, vocabulary: listeningWords())
                }
            } catch {
                update(id) { $0.status = .failed; $0.errorMessage = error.localizedDescription }
                return
            }
            update(id) {
                $0.transcript = transcription.text
                $0.lines = nil
                $0.timeline = TranscriptBuilder.chunks(words: transcription.words)
                $0.voices = nil
                $0.speakersConfirmed = nil
                $0.voiceNote = nil
                if !transcription.gaps.isEmpty {
                    let spans = transcription.gaps.prefix(3)
                        .map { "\(formatDuration($0.start)) to \(formatDuration($0.end))" }.joined(separator: ", ")
                    $0.voiceNote = "Some speech may be missing from the transcript (around \(spans)). Tap \u{22EF} > Re-transcribe and find voices to try again."
                }
            }

            // Almost nothing recognized: say so instead of asking Claude to write notes from nothing.
            let spoken = transcription.text.trimmingCharacters(in: .whitespacesAndNewlines)
            if m.duration >= 20 && spoken.count < 15 {
                update(id) {
                    $0.status = .failed
                    $0.errorMessage = "Almost no speech was recognized (\(transcription.words.count) words in a \(formatDuration(m.duration)) recording). The audio may have been too quiet or too far from the phone, or speech recognition stopped early. Tap Try again to read it a second time."
                }
                return
            }

            // Telling voices apart is a bonus: if it fails, the notes still get written.
            if !transcription.words.isEmpty {
                update(id) { $0.status = .diarizing }
                do {
                    let found = try await SpeakerDiarizer.run(fileURL: fileURL, speakers: voiceCount)
                    let suggest: ([Float]) -> Person? = { [weak self] embedding in self?.people?.suggest(for: embedding) }
                    let built = TranscriptBuilder.build(words: transcription.words, diarization: found, suggest: suggest)
                    update(id) {
                        if built.voices.count > 1 {
                            $0.lines = built.lines
                            $0.voices = built.voices
                        } else if voiceCount == nil {
                            $0.voiceNote = [$0.voiceNote, Self.oneVoiceNote].compactMap { $0 }.joined(separator: " ")
                        }
                    }
                } catch {
                    update(id) {
                        let why = "Voices could not be told apart: \(error.localizedDescription) \(Self.tryVoicesAgain)"
                        $0.voiceNote = [$0.voiceNote, why].compactMap { $0 }.joined(separator: " ")
                    }
                }
            }
        }

        if let template { update(id) { $0.noteTemplate = template.name } } else if standardNotes { update(id) { $0.noteTemplate = "" } }
        guard let before = meeting(id) else { return }

        // Transcript only: find names cheaply, then wait until notes are asked for.
        if !(writeNotes ?? AfterMeeting.writesNotes(for: before)) {
            await findNames(id)
            update(id) { $0.status = .done }
            if let done = meeting(id), done.callReview == nil, CallReviewSettings.applies(to: done) {
                Task { await reviewCall(id) }
            }
            return
        }

        // Fixing misheard words first lets the notes read the corrected transcript.
        if Vocabulary.claudeFixes { await findNames(id) }
        guard let current = meeting(id) else { return }
        update(id) { $0.status = .generating; $0.errorMessage = nil }
        let notesModel = model ?? NotesGenerator.model
        do {
            let result = try await NotesGenerator.generate(
                transcript: current.timedTranscript,
                meetingDate: current.date,
                attendees: current.attendeeNames ?? [],
                voicesIdentified: current.hasVoices && (current.speakersConfirmed ?? false),
                template: NoteTemplates.chosen(current.noteTemplate, date: current.date, tags: current.tags),
                model: notesModel)
            update(id) {
                var notes = result.notes
                let hadNotes = $0.usage?.contains { $0.kind == .draft || $0.kind == .redraft } ?? false
                $0.usage = ($0.usage ?? []) + [TokenUsage(kind: hadNotes ? .redraft : .draft,
                                                          model: notesModel, json: result.usage)]
                Self.carryOverTicks(from: $0.notes, into: &notes)
                if var voices = $0.voices {
                    for i in voices.indices {
                        voices[i].mentionedName = result.speakerNames[voices[i].id] ?? voices[i].mentionedName
                    }
                    $0.voices = voices
                }
                notes.fillAttendees(voices: $0.voices)
                if !$0.titleEdited { $0.title = result.title }
                $0.notes = notes
                $0.notesEdited = nil
                $0.status = .done
            }
            // Calls with the call review tag are reviewed as soon as their notes are ready.
            if let done = meeting(id), done.callReview == nil, CallReviewSettings.applies(to: done) {
                Task { await reviewCall(id) }
            }
        } catch {
            update(id) { $0.status = .failed; $0.errorMessage = error.localizedDescription }
        }
    }

    private static let tryVoicesAgain = "Tap \u{22EF} > Find voices to try again; the transcript stays as it is."
    private static let oneVoiceNote = "Only one voice was found. If more people spoke, tap \u{22EF} > Find voices and choose how many."

    /// The note without what an earlier attempt at finding voices said.
    private static func dropVoiceNotes(_ note: String?) -> String? {
        guard var note else { return nil }
        for marker in ["Voices could not be told apart:", oneVoiceNote] {
            if let r = note.range(of: marker) { note = String(note[..<r.lowerBound]) }
        }
        note = note.trimmingCharacters(in: .whitespacesAndNewlines)
        return note.isEmpty ? nil : note
    }

    /// Finds who spoke in a meeting that has a transcript but no voices, without transcribing it again,
    /// so corrections and word fixes stay. Word times are guessed from the transcript's timed pieces.
    func findVoices(_ id: UUID, voiceCount: Int? = nil) async {
        ensureLoaded(id)
        guard let m = meeting(id), !m.isBusy, !m.audioFile.isEmpty,
              let timeline = m.timeline, !timeline.isEmpty else { return }
        let previous = m.status
        update(id) { $0.status = .diarizing; $0.errorMessage = nil }
        await ProcessingGate.shared.enter()
        let words = TranscriptBuilder.words(from: timeline)
        do {
            let found = try await SpeakerDiarizer.run(fileURL: Self.audioURL(for: m.audioFile), speakers: voiceCount)
            let suggest: ([Float]) -> Person? = { [weak self] embedding in self?.people?.suggest(for: embedding) }
            let built = TranscriptBuilder.build(words: words, diarization: found, suggest: suggest)
            update(id) {
                $0.voiceNote = Self.dropVoiceNotes($0.voiceNote)
                if built.voices.count > 1 {
                    $0.lines = built.lines
                    $0.voices = built.voices
                    $0.speakersConfirmed = nil
                } else {
                    $0.voiceNote = [$0.voiceNote, Self.oneVoiceNote].compactMap { $0 }.joined(separator: " ")
                }
            }
        } catch {
            update(id) {
                let why = "Voices could not be told apart: \(error.localizedDescription) \(Self.tryVoicesAgain)"
                $0.voiceNote = [Self.dropVoiceNotes($0.voiceNote), why].compactMap { $0 }.joined(separator: " ")
            }
        }
        await ProcessingGate.shared.leave()
        await findNames(id)
        update(id) { $0.status = previous }
    }

    /// Names unnamed voices from the conversation with the small model, and gives the meeting a title.
    /// Skipped when turned off, without an API key, or when every voice already has a name.
    private func findNames(_ id: UUID) async {
        guard AfterMeeting.findsNames, let m = meeting(id),
              !(Keychain.get(NotesGenerator.apiKeyName) ?? "").isEmpty else { return }
        let needsNames = m.hasVoices && (m.voices ?? []).contains { $0.name == nil && $0.suggestedName == nil }
        let alreadyFixed = (m.wordFixes ?? []).contains { $0.byClaude }
        let fixes = Vocabulary.claudeFixes && !alreadyFixed
        let fixNames = AfterMeeting.fixesNames && !alreadyFixed
        guard needsNames || !m.titleEdited || fixes || fixNames else { return }
        update(id) { $0.status = .diarizing }
        var present = m.attendeeNames ?? []
        present += (m.voices ?? []).compactMap { $0.name ?? $0.suggestedName }
        var seen = Set<String>()
        present = present.filter { !MeetingNotes.isSpeakerLabel($0) && seen.insert($0.lowercased()).inserted }
        let me = UserDefaults.standard.string(forKey: BannerSettings.myNameKey)
        guard let found = try? await NameFinder.find(in: m, fixWords: fixes, fixNames: fixNames, inMeeting: present,
                                                    recordedBy: me, vocabulary: listeningWords().map(\.text)) else { return }
        update(id) {
            $0.usage = ($0.usage ?? []) + [TokenUsage(kind: .names, model: NameFinder.model, json: found.usage)]
            for fix in found.fixes { Self.replace(fix.heard, with: fix.fixed, in: &$0, byClaude: true) }
            if var voices = $0.voices {
                for i in voices.indices where voices[i].name == nil && voices[i].suggestedName == nil {
                    if let name = found.names[voices[i].id] { voices[i].mentionedName = name }
                }
                $0.voices = voices
            }
            if !$0.titleEdited, let title = found.title { $0.title = title }
        }
    }

    /// Every name and first name of people in your meetings, which the word list must never replace.
    func meetingPeopleNames() -> Set<String> {
        var names: [String] = []
        for person in people?.people ?? [] { names.append(person.name); names += person.aliases ?? [] }
        for m in meetings.prefix(300) {
            names += m.attendeeNames ?? []
            names += (m.voices ?? []).compactMap(\.name)
        }
        let listed = Set(Vocabulary.words.map { $0.text.lowercased() })
        var out = Set<String>()
        for name in names {
            for part in name.split(whereSeparator: \.isWhitespace).map({ $0.lowercased() }) where part.count >= 2 {
                if !listed.contains(part) && !MeetingNotes.isSpeakerLabel(part) { out.insert(part) }
            }
        }
        return out
    }

    /// The words Parakeet listens for: the list in Settings, then people's names and tags when those are on.
    /// Terms under three letters are left out, since the listener can't tell them apart reliably.
    func listeningWords() -> [Vocabulary.Word] {
        var seen = Set<String>()
        var out: [Vocabulary.Word] = []
        func add(_ word: Vocabulary.Word, auto: Bool) {
            let text = word.text.trimmingCharacters(in: .whitespacesAndNewlines)
            // Picked-up names must be long enough not to sound like everyday words.
            guard text.count >= (auto ? 5 : 3), !MeetingNotes.isSpeakerLabel(text),
                  seen.insert(text.lowercased()).inserted else { return }
            out.append(Vocabulary.Word(text: text, aliases: auto ? [] : word.aliases, auto: auto ? true : nil))
        }
        Vocabulary.words.forEach { add($0, auto: false) }
        // Only saved people's full names, never their aliases (those are often earlier wrong guesses).
        if Vocabulary.usesNames {
            for person in people?.people ?? [] { add(Vocabulary.Word(text: person.name), auto: true) }
        }
        if Vocabulary.usesTags { allTags.forEach { add(Vocabulary.Word(text: $0), auto: true) } }
        return Array(out.prefix(100))
    }

    /// How many names the word list picks up from people and meetings, for Settings.
    var listeningNameCount: Int {
        Set((people?.people ?? []).map { $0.name.lowercased() }.filter { $0.count >= 5 }).count
    }

    /// Swaps a word or phrase in a meeting's transcript, everywhere or in one line, and remembers it for undo.
    /// Returns how many places changed.
    @discardableResult
    func correct(_ id: UUID, heard: String, fixed: String, line: UUID? = nil) -> Int {
        ensureLoaded(id)
        var changed = 0
        update(id) { changed = Self.replace(heard, with: fixed, in: &$0, onlyLine: line, byClaude: false) }
        return changed
    }

    /// Puts a fixed word back to what was heard, and forgets the fix.
    func undo(_ id: UUID, fix: WordFix) {
        ensureLoaded(id)
        update(id) {
            Self.replace(fix.fixed, with: fix.heard, in: &$0, record: false)
            $0.wordFixes?.removeAll { $0.id == fix.id }
        }
    }

    @discardableResult
    private static func replace(_ heard: String, with fixed: String, in m: inout Meeting, onlyLine: UUID? = nil,
                                byClaude: Bool = false, record: Bool = true) -> Int {
        let heard = heard.trimmingCharacters(in: .whitespacesAndNewlines)
        let fixed = fixed.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !heard.isEmpty, !fixed.isEmpty, heard != fixed else { return 0 }
        // The transcript is kept twice: lines by voice and timed chunks. Count changes in the one on screen.
        let primaryIsLines = m.hasVoices
        var count = 0
        func fix(_ lines: inout [TranscriptLine]?, primary: Bool, span: TranscriptLine?) {
            guard var list = lines else { return }
            for i in list.indices {
                if let span {
                    if primary && primaryIsLines { guard list[i].id == span.id else { continue } }
                    else if primary { guard list[i].start >= span.start && list[i].start <= span.end else { continue } }
                    else { guard list[i].end > span.start && list[i].start < span.end else { continue } }
                }
                let r = WordReplace.replace(heard, with: fixed, in: list[i].text)
                if r.count > 0 {
                    list[i].text = r.text
                    if primary { count += r.count }
                }
            }
            lines = list
        }
        // The line on screen: a voice's turn, or a paragraph of timed pieces.
        let span = onlyLine.flatMap { id in m.shownLines.first { $0.id == id } }
        if onlyLine != nil && span == nil { return 0 }
        fix(&m.lines, primary: primaryIsLines, span: span)
        fix(&m.timeline, primary: !primaryIsLines, span: span)
        if span == nil, let t = m.transcript {
            let r = WordReplace.replace(heard, with: fixed, in: t)
            m.transcript = r.text
            if (primaryIsLines ? m.lines : m.timeline) == nil { count += r.count }
        }
        if record, count > 0 {
            m.wordFixes = (m.wordFixes ?? []) + [WordFix(heard: heard, fixed: fixed, byClaude: byClaude)]
        }
        return count
    }

    /// Saves who is who, remembers the voices, and puts the real names into the notes.
    /// Notes that already exist get the names swapped in place, so no request goes to Claude.
    func applyIdentification(_ id: UUID, assignments: [String: Person], attendeeNames: [String],
                             people: PeopleStore) async {
        ensureLoaded(id)
        let oldLabels = Dictionary(uniqueKeysWithValues: (meeting(id)?.voices ?? []).map { ($0.id, $0.shownLabel) })
        // Names you had confirmed before, as opposed to guesses: only those become another name for the person.
        let oldConfirmed = Set((meeting(id)?.voices ?? []).compactMap(\.name).map { $0.lowercased() })
        let previousNames = meeting(id)?.attendeeNames ?? meeting(id)?.notes?.attendees ?? []
        update(id) { m in
            m.attendeeNames = attendeeNames
            if var voices = m.voices {
                for i in voices.indices {
                    if let person = assignments[voices[i].id] {
                        voices[i].personID = person.id
                        voices[i].name = person.name
                    } else {
                        voices[i].personID = nil
                        voices[i].name = nil
                    }
                }
                m.voices = voices
            }
            m.speakersConfirmed = true
        }
        if let voices = meeting(id)?.voices {
            for voice in voices {
                if let person = assignments[voice.id] { people.remember(embedding: voice.embedding, for: person.id) }
            }
        }
        guard let m = meeting(id), m.status == .done, m.notes != nil else {
            // A transcript-only meeting stays that way: naming people doesn't write notes.
            if meeting(id)?.status != .done { await process(id) }
            return
        }
        var renames: [String: String] = [:]
        for voice in m.voices ?? [] {
            if let old = oldLabels[voice.id], old != voice.label { renames[old] = voice.label }
            // Notes written before the guess showed may still say "Speaker 1" for a voice that now has a name.
            let generic = "Speaker \(voice.id)"
            if voice.name != nil, renames[generic] == nil, generic != voice.label { renames[generic] = voice.label }
        }
        for (old, new) in renames where !MeetingNotes.isSpeakerLabel(old) && oldConfirmed.contains(old.lowercased()) {
            people.addAlias(old, to: new)
        }
        // An attendee edited in the list: pair removed and added names so the old one is replaced, not kept beside the new one.
        func isIn(_ list: [String], _ name: String) -> Bool { list.contains { $0.caseInsensitiveCompare(name) == .orderedSame } }
        let removedNames = previousNames.filter { !isIn(attendeeNames, $0) && !MeetingNotes.isSpeakerLabel($0) }
        let addedNames = attendeeNames.filter { !isIn(previousNames, $0) }
        if removedNames.count == addedNames.count {
            for (old, new) in zip(removedNames, addedNames) where renames[old] == nil { renames[old] = new }
        }
        update(id) { m in
            guard var notes = m.notes else { return }
            notes.replaceNames(renames)
            notes.attendees.removeAll { name in removedNames.contains { $0.caseInsensitiveCompare(name) == .orderedSame } }
            for name in attendeeNames where !notes.attendees.contains(where: { $0.caseInsensitiveCompare(name) == .orderedSame }) {
                notes.attendees.append(name)
            }
            notes.fillAttendees(voices: m.voices)
            m.notes = notes
            if !m.titleEdited { m.title = Self.replacingNames(renames, in: m.title) }
        }
    }

    /// Swaps whole names in one pass, so "Speaker 1" never matches inside "Speaker 10" and A to B, B to C can't chain.
    nonisolated static func replacingNames(_ renames: [String: String], in text: String) -> String {
        guard !renames.isEmpty else { return text }
        let alternatives = renames.keys.sorted { $0.count > $1.count }.map(NSRegularExpression.escapedPattern(for:))
        guard let regex = try? NSRegularExpression(pattern: "(?<![\\p{L}\\p{N}])(?:" + alternatives.joined(separator: "|") + ")(?![\\p{L}\\p{N}])")
        else { return text }
        let ns = text as NSString
        var out = ""
        var last = 0
        for match in regex.matches(in: text, range: NSRange(location: 0, length: ns.length)) {
            out += ns.substring(with: NSRange(location: last, length: match.range.location - last))
            let found = ns.substring(with: match.range)
            out += renames[found] ?? found
            last = match.range.location + match.range.length
        }
        return out + ns.substring(from: last)
    }

    /// Keeps ticks and notes on action items when the notes are redrafted, even if the wording shifted a little.
    private static func carryOverTicks(from old: MeetingNotes?, into new: inout MeetingNotes) {
        guard let old else { return }
        func words(_ s: String) -> Set<String> {
            Set(s.lowercased().split { !$0.isLetter && !$0.isNumber }.map(String.init))
        }
        func similar(_ a: Set<String>, _ b: Set<String>) -> Bool {
            let total = Double(a.union(b).count)
            return total > 0 && Double(a.intersection(b).count) / total >= 0.5
        }
        let done = old.actionItems.filter(\.done).map { words($0.task) }
        let notes = old.actionItems.compactMap { item -> (Set<String>, String)? in
            guard let note = item.note, !note.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty else { return nil }
            return (words(item.task), note)
        }
        guard !done.isEmpty || !notes.isEmpty else { return }
        for i in new.actionItems.indices {
            let w = words(new.actionItems[i].task)
            if done.contains(where: { similar($0, w) }) { new.actionItems[i].done = true }
            if new.actionItems[i].note == nil, let match = notes.first(where: { similar($0.0, w) }) {
                new.actionItems[i].note = match.1
            }
        }
    }

    /// Reads meetings.json, then the content of every meeting that isn't archived. The first launch of 1.7 (42)
    /// moves each meeting's transcript out of meetings.json into its own file, keeping a copy of the old file.
    private func load() {
        guard let data = try? Data(contentsOf: Self.indexURL),
              var decoded = try? JSONDecoder().decode([Meeting].self, from: data) else { return }
        let fm = FileManager.default
        try? fm.createDirectory(at: Self.contentFolder, withIntermediateDirectories: true)

        if UserDefaults.standard.integer(forKey: Self.storageVersionKey) < 2 {
            // Everything is still in one file: write each meeting's content out before meetings.json is slimmed.
            let backup = Self.documents.appendingPathComponent("meetings-before-1.7.42.json")
            if !fm.fileExists(atPath: backup.path) { try? fm.copyItem(at: Self.indexURL, to: backup) }
            let encoder = JSONEncoder()
            var ok = true
            for m in decoded {
                let c = m.content
                do {
                    try encoder.encode(c).write(to: Self.contentURL(m.id), options: .atomic)
                    savedContent[m.id] = c
                } catch {
                    ok = false
                }
            }
            guard ok else {
                // Keep the old layout this time rather than risk losing a transcript.
                meetings = decoded
                loaded = Set(decoded.map(\.id))
                return
            }
            UserDefaults.standard.set(2, forKey: Self.storageVersionKey)
            let cutoff = ArchiveSettings.cutoff
            for i in decoded.indices {
                if ArchiveSettings.isArchived(decoded[i], cutoff: cutoff) {
                    decoded[i] = decoded[i].stripped
                    savedContent[decoded[i].id] = nil
                } else {
                    loaded.insert(decoded[i].id)
                }
            }
            meetings = decoded
            return
        }

        let cutoff = ArchiveSettings.cutoff
        for i in decoded.indices where !ArchiveSettings.isArchived(decoded[i], cutoff: cutoff) {
            if let c = Self.readContent(decoded[i].id) {
                decoded[i].apply(c)
                savedContent[decoded[i].id] = c
            }
            loaded.insert(decoded[i].id)
        }
        meetings = decoded
    }

    private nonisolated static func readContent(_ id: UUID) -> MeetingContent? {
        guard let data = try? Data(contentsOf: contentURL(id)) else { return nil }
        return try? JSONDecoder().decode(MeetingContent.self, from: data)
    }

    /// Loads an archived meeting's transcript and voice prints, if they aren't in memory yet.
    /// Call before opening a meeting, or before anything that reads or changes its transcript.
    func ensureLoaded(_ id: UUID) {
        guard !loaded.contains(id), let i = meetings.firstIndex(where: { $0.id == id }) else { return }
        loaded.insert(id)
        guard let c = Self.readContent(id) else { return }
        savedContent[id] = c
        meetings[i].apply(c)
    }

    /// Every meeting, or the ones given, with its transcript, reading archived ones from disk off the main thread.
    /// For searching transcripts and asking across all meetings; nothing is kept in memory afterwards.
    func fullMeetings(_ only: Set<UUID>? = nil) async -> [Meeting] {
        let all = meetings.filter { only?.contains($0.id) ?? true }
        let missing = all.filter { !loaded.contains($0.id) }.map(\.id)
        guard !missing.isEmpty else { return all }
        let contents: [UUID: MeetingContent] = await Task.detached(priority: .userInitiated) {
            var out: [UUID: MeetingContent] = [:]
            for id in missing { if let c = Self.readContent(id) { out[id] = c } }
            return out
        }.value
        return all.map { m in
            guard let c = contents[m.id] else { return m }
            var full = m
            full.apply(c)
            return full
        }
    }

    // MARK: Archive

    func isArchived(_ m: Meeting) -> Bool { ArchiveSettings.isArchived(m) }

    /// Meetings on the main list: everything not archived.
    var activeMeetings: [Meeting] {
        let cutoff = ArchiveSettings.cutoff
        return meetings.filter { !ArchiveSettings.isArchived($0, cutoff: cutoff) }
    }

    var archivedMeetings: [Meeting] {
        let cutoff = ArchiveSettings.cutoff
        return meetings.filter { ArchiveSettings.isArchived($0, cutoff: cutoff) }
    }

    /// Archives a meeting by hand, or brings it back (it then stays out of the archive whatever its age).
    func setArchived(_ id: UUID, _ archived: Bool) {
        update(id) { $0.archived = archived }
    }

    private func loadLoose() {
        guard let data = try? Data(contentsOf: Self.looseURL),
              let decoded = try? JSONDecoder().decode([ActionItem].self, from: data) else { return }
        looseItems = decoded
    }

    private var saveTask: Task<Void, Never>?

    private func scheduleSave() {
        saveTask?.cancel()
        saveTask = Task { [weak self] in
            try? await Task.sleep(nanoseconds: 600_000_000)
            if Task.isCancelled { return }
            self?.save()
        }
    }

    /// Writes meetings.json (summaries only) and the content file of each meeting whose transcript changed.
    /// Encoding and writing happen off the main thread, content files first.
    private func save() {
        if UserDefaults.standard.integer(forKey: Self.storageVersionKey) < 2 {
            // Migration didn't finish: keep the old single-file layout.
            let all = meetings
            let url = Self.indexURL
            disk.async { if let data = try? JSONEncoder().encode(all) { try? data.write(to: url, options: .atomic) } }
            syncUsageLog()
            refreshAlerts()
            return
        }
        var changed: [(UUID, MeetingContent)] = []
        for m in meetings where loaded.contains(m.id) {
            let c = m.content
            if savedContent[m.id] != c {
                savedContent[m.id] = c
                changed.append((m.id, c))
            }
        }
        let index = meetings.map(\.stripped)
        let indexURL = Self.indexURL
        disk.async {
            let encoder = JSONEncoder()
            for (id, c) in changed {
                if let data = try? encoder.encode(c) { try? data.write(to: Self.contentURL(id), options: .atomic) }
            }
            if let data = try? encoder.encode(index) { try? data.write(to: indexURL, options: .atomic) }
        }
        syncUsageLog()
        refreshAlerts()
    }

    private func loadUsageLog() {
        guard let data = try? Data(contentsOf: Self.usageURL),
              let decoded = try? JSONDecoder().decode([UsageLogEntry].self, from: data) else { return }
        usageLog = decoded
    }

    /// Adds requests the log hasn't seen yet and keeps titles and tags of meetings still on the phone current.
    /// The first run fills the log from every meeting there is.
    private func syncUsageLog() {
        var log = usageLog
        var index = [UUID: Int]()
        for (i, e) in log.enumerated() { index[e.usage.id] = i }
        var changed = false
        for m in meetings {
            for u in m.usage ?? [] {
                if let i = index[u.id] {
                    if log[i].meetingTitle != m.title || log[i].tags != m.tags || log[i].usage != u {
                        log[i].meetingTitle = m.title
                        log[i].tags = m.tags
                        log[i].usage = u
                        changed = true
                    }
                } else {
                    index[u.id] = log.count
                    log.append(UsageLogEntry(usage: u, meetingID: m.id, meetingTitle: m.title, tags: m.tags))
                    changed = true
                }
            }
        }
        guard changed else { return }
        usageLog = log
        if let data = try? JSONEncoder().encode(log) { try? data.write(to: Self.usageURL, options: .atomic) }
    }
}
