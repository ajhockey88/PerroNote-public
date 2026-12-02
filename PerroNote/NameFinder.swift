import Foundation

/// What happens once a meeting is transcribed: show the transcript and wait (the default, so you only pay
/// for notes you want), or write the notes straight away. Tags can always write notes.
enum AfterMeeting {
    static let writeNotesKey = "after-meeting-write-notes"
    static let tagsKey = "after-meeting-note-tags"
    static let findNamesKey = "after-meeting-find-names"

    static var writesNotes: Bool { UserDefaults.standard.bool(forKey: writeNotesKey) }

    /// Tags whose meetings always get notes right away, lower-cased.
    static var noteTags: Set<String> {
        get { Set((UserDefaults.standard.stringArray(forKey: tagsKey) ?? []).map { $0.lowercased() }) }
        set { UserDefaults.standard.set(newValue.sorted(), forKey: tagsKey) }
    }

    /// On unless turned off: a small, cheap request that only works out who is speaking.
    static var findsNames: Bool { UserDefaults.standard.object(forKey: findNamesKey) as? Bool ?? true }

    static func writesNotes(for meeting: Meeting) -> Bool {
        if writesNotes { return true }
        let tags = noteTags
        return (meeting.tags ?? []).contains { tags.contains($0.lowercased()) }
    }

    /// A rough price for writing this meeting's notes with a model, from the transcript length.
    static func estimatedNotesCost(for meeting: Meeting, model: String) -> Double? {
        guard let price = ClaudeModelGuide.info(for: model)?.price else { return nil }
        let chars = Double(meeting.timedTranscript.count)
        let input = chars / 4 + 4000          // transcript plus instructions
        let output = max(1500, input * 0.15)   // notes run to a fraction of the transcript
        return (input * price.input + output * price.output) / 1_000_000
    }
}

struct FoundNames {
    var title: String?
    /// Name by voice id ("2" for Speaker 2).
    var names: [String: String]
    /// Misheard words to swap, when asked for.
    var fixes: [(heard: String, fixed: String)] = []
    var usage: [String: Any]?
}

/// Works out who is who from what people say (introductions, someone called by name and answering),
/// with the smallest model, without writing any notes. It also suggests a short title.
enum NameFinder {
    static let model = "claude-haiku-5-5"

    private static let systemPrompt = """
    You read an automatically transcribed meeting whose turns are labelled "Speaker 1", "Speaker 2" and so on, \
    and save your answer with the save_speakers tool. Always call that tool.

    - speaker_names: for each label, the person's name only when the conversation makes it reasonably clear \
    (they introduce themselves, someone addresses them by name and they answer, or they are thanked or called \
    on by name right before or after speaking). Leave a speaker out when it is not clear. Never give two \
    speakers the same name. Labels that are already real names need no entry.
    - title: a short title for the meeting, 2 to 6 words, from its main subject.
    """

    private static let fixPrompt = """

    - word_fixes: only when asked. Words speech recognition clearly misheard, where the context makes the right \
    word certain: a listed name or term written as something that sounds alike ("in tune" for Intune), or a \
    product, company or person's name spelled wrong. Give the exact words as they appear in the transcript and \
    the correction. Fix single words or short names only, never rephrase, never fix grammar, filler words or \
    style, and leave out anything you are not sure of. Most transcripts need few fixes or none.
    """

    private static let tool: [String: Any] = [
        "name": "save_speakers",
        "description": "Save the speaker names and a short title.",
        "input_schema": [
            "type": "object",
            "properties": [
                "title": ["type": "string"],
                "speaker_names": [
                    "type": "array",
                    "items": [
                        "type": "object",
                        "properties": [
                            "speaker": ["type": "string", "description": "The label, like Speaker 2"],
                            "name": ["type": "string"],
                        ],
                        "required": ["speaker", "name"],
                    ],
                ],
            ],
            "required": ["title", "speaker_names"],
        ],
    ]

    private static var fixProperty: [String: Any] {
        [
            "type": "array",
            "items": [
                "type": "object",
                "properties": [
                    "heard": ["type": "string", "description": "The words exactly as written in the transcript"],
                    "fixed": ["type": "string"],
                ],
                "required": ["heard", "fixed"],
            ],
        ]
    }

    static func find(in meeting: Meeting, fixWords: Bool = false, vocabulary: [String]? = nil) async throws -> FoundNames {
        guard let key = Keychain.get(NotesGenerator.apiKeyName), !key.isEmpty else { throw NotesError.missingKey }
        let text = meeting.timedTranscript.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !text.isEmpty else { throw NotesError.emptyTranscript }
        var message = ""
        let vocabulary = Array((vocabulary ?? Vocabulary.terms).prefix(200))
        if !vocabulary.isEmpty {
            message += "Names and terms that may come up, spelled correctly: \(vocabulary.joined(separator: ", "))\n\n"
        }
        if fixWords { message += "Also list word_fixes.\n\n" }
        message += "Transcript:\n\(text)"

        var tool = Self.tool
        if fixWords, var schema = tool["input_schema"] as? [String: Any],
           var properties = schema["properties"] as? [String: Any] {
            properties["word_fixes"] = fixProperty
            schema["properties"] = properties
            tool["input_schema"] = schema
        }

        let body: [String: Any] = [
            "model": model,
            "max_tokens": 4000,
            "stream": true,
            "output_config": ["effort": "low"],
            "system": fixWords ? systemPrompt + fixPrompt : systemPrompt,
            "tools": [tool],
            "tool_choice": ["type": "auto"],
            "messages": [["role": "user", "content": message]],
        ]
        let json = try await NotesGenerator.streamMessage(body: body, key: key)
        guard let content = json["content"] as? [[String: Any]],
              let input = content.first(where: { $0["type"] as? String == "tool_use" })?["input"] as? [String: Any]
        else { throw NotesError.badResponse }

        var names: [String: String] = [:]
        for raw in input["speaker_names"] as? [[String: Any]] ?? [] {
            guard let label = raw["speaker"] as? String,
                  let name = (raw["name"] as? String)?.trimmingCharacters(in: .whitespacesAndNewlines),
                  !name.isEmpty, !MeetingNotes.isSpeakerLabel(name) else { continue }
            let id = label.replacingOccurrences(of: "speaker", with: "", options: .caseInsensitive)
                .trimmingCharacters(in: .whitespacesAndNewlines)
            if !id.isEmpty { names[id] = name }
        }
        var fixes: [(heard: String, fixed: String)] = []
        for raw in input["word_fixes"] as? [[String: Any]] ?? [] {
            guard let heard = (raw["heard"] as? String)?.trimmingCharacters(in: .whitespacesAndNewlines),
                  let fixed = (raw["fixed"] as? String)?.trimmingCharacters(in: .whitespacesAndNewlines),
                  !heard.isEmpty, !fixed.isEmpty, heard != fixed,
                  heard.split(separator: " ").count <= 4, fixed.split(separator: " ").count <= 4,
                  !WordReplace.ranges(of: heard, in: text).isEmpty else { continue }
            fixes.append((heard, fixed))
        }
        let title = (input["title"] as? String)?.trimmingCharacters(in: .whitespacesAndNewlines)
        return FoundNames(title: (title?.isEmpty ?? true) ? nil : title, names: names, fixes: fixes,
                          usage: json["usage"] as? [String: Any])
    }
}
