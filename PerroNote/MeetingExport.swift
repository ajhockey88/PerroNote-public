import Foundation

/// Builds the email versions of a meeting's notes.
/// The HTML sticks to what Outlook (desktop, web and mobile) renders reliably: nested tables,
/// inline styles, point font sizes, web-safe fonts, and no flexbox, classes or external CSS.
enum MeetingExport {
    /// The transcript as plain text: who spoke and when, one turn per paragraph.
    static func transcriptText(for meeting: Meeting) -> String {
        let lines = (meeting.hasVoices ? meeting.lines : meeting.timeline) ?? []
        var header = "\(meeting.title)\n\(meeting.date.formatted(date: .long, time: .shortened))\n\n"
        let summary = (meeting.notes?.summary ?? "").trimmingCharacters(in: .whitespacesAndNewlines)
        if !summary.isEmpty { header += "Meeting summary: \(summary)\n\n" }
        let attendees = attendeeList(meeting)
        header += "Attendees: \(attendees.isEmpty ? "Not recorded" : attendees.joined(separator: ", "))\n\n"
        header += "Transcript\n\n"
        guard !lines.isEmpty else { return header + (meeting.transcript ?? "") + "\n" }
        let body = lines.filter { !$0.text.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty }.map { line in
            let who = (meeting.hasVoices && line.speaker != nil) ? " \(meeting.label(for: line.speaker)):" : ""
            return "[\(formatDuration(line.start))]\(who) \(line.text.trimmingCharacters(in: .whitespacesAndNewlines))"
        }.joined(separator: "\n\n")
        return header + body + "\n"
    }

    /// Who was there: the notes' attendees, or else the names given and the names guessed for each voice.
    static func attendeeList(_ meeting: Meeting) -> [String] {
        var attendees: [String] = []
        let named = (meeting.notes?.attendees ?? []).isEmpty
            ? (meeting.attendeeNames ?? []) + (meeting.voices ?? []).compactMap { $0.name ?? $0.suggestedName ?? $0.mentionedName }
            : (meeting.notes?.attendees ?? [])
        for name in named.map({ $0.trimmingCharacters(in: .whitespacesAndNewlines) }) where !name.isEmpty
            && !attendees.contains(where: { $0.caseInsensitiveCompare(name) == .orderedSame }) {
            attendees.append(name)
        }
        return attendees
    }

    static func transcriptSubject(_ meeting: Meeting) -> String {
        "Transcript: \(meeting.title) (\(meeting.date.formatted(date: .abbreviated, time: .omitted)))"
    }

    /// The transcript as an email body: title, date, who was there, then each turn with its time and speaker.
    static func transcriptHTML(for meeting: Meeting) -> String {
        let lines = ((meeting.hasVoices ? meeting.lines : meeting.timeline) ?? [])
            .filter { !$0.text.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty }
        let attendees = attendeeList(meeting)
        var rows = ""
        if lines.isEmpty {
            rows = "<p style=\"margin:0 0 10px 0;\">\(esc(meeting.transcript ?? ""))</p>"
        } else {
            for line in lines {
                let who = (meeting.hasVoices && line.speaker != nil) ? "<b>\(esc(meeting.label(for: line.speaker)))</b> " : ""
                rows += """
                <p style="margin:0 0 10px 0;"><span style="color:\(muted);">[\(formatDuration(line.start))]</span> \
                \(who)\(esc(line.text.trimmingCharacters(in: .whitespacesAndNewlines)))</p>
                """
            }
        }
        return """
        <!DOCTYPE html>
        <html lang="en"><head><meta charset="utf-8"><meta name="viewport" content="width=device-width, initial-scale=1"></head>
        <body style="margin:0;padding:0;background-color:#ffffff;">
        <div style="max-width:640px;font-family:\(font);font-size:11pt;line-height:1.4;color:\(ink);">
        <div style="font-size:20pt;font-weight:bold;padding:0 0 4px 0;">\(esc(meeting.title))</div>
        <div style="font-size:10pt;color:\(muted);padding:0 0 8px 0;">\
        \(esc(meeting.date.formatted(date: .complete, time: .shortened))) &nbsp;|&nbsp; \(formatDuration(meeting.duration))</div>
        <div style="padding:20px 0 6px 0;font-size:13pt;font-weight:bold;color:\(blue);border-bottom:1px solid \(rule);">Attendees</div>
        <div style="padding:8px 0 0 0;">\(esc(attendees.isEmpty ? "Not recorded" : attendees.joined(separator: ", ")))</div>
        <div style="padding:20px 0 6px 0;margin-bottom:10px;font-size:13pt;font-weight:bold;color:\(blue);border-bottom:1px solid \(rule);">Transcript</div>
        \(rows)
        <div style="padding:10px 0 0 0;font-size:10pt;color:\(muted);">No notes were written for this meeting. The transcript is also attached as a text file.</div>
        </div></body></html>
        """
    }

    /// The transcript as a .txt attachment for Send to Outlook, or nothing when the meeting has no transcript.
    static func transcriptAttachment(for meeting: Meeting) -> [GmailMailer.Attachment] {
        let hasText = !(meeting.transcript ?? "").trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
            || !((meeting.hasVoices ? meeting.lines : meeting.timeline) ?? []).isEmpty
        guard hasText else { return [] }
        return [GmailMailer.Attachment(
            name: exportFileName(meeting.title + " transcript", fallback: "Transcript", ext: "txt"),
            mimeType: "text/plain; charset=UTF-8",
            data: Data(transcriptText(for: meeting).utf8))]
    }

    static func subject(_ meeting: Meeting) -> String {
        "Meeting notes: \(meeting.title) (\(meeting.date.formatted(date: .abbreviated, time: .omitted)))"
    }

    private static func esc(_ s: String) -> String {
        s.replacingOccurrences(of: "&", with: "&amp;")
            .replacingOccurrences(of: "<", with: "&lt;")
            .replacingOccurrences(of: ">", with: "&gt;")
            .replacingOccurrences(of: "\"", with: "&quot;")
            .replacingOccurrences(of: "\n", with: "<br>")
    }

    private static let font = "Calibri, 'Segoe UI', Arial, sans-serif"
    private static let ink = "#201f1e"
    private static let muted = "#605e5c"
    private static let blue = "#0f6cbd"
    private static let rule = "#d1d1d1"

    static func html(for meeting: Meeting, notes: MeetingNotes) -> String {
        func heading(_ text: String) -> String {
            """
            <tr><td style="padding:20px 0 6px 0;font-family:\(font);font-size:13pt;font-weight:bold;color:\(blue);\
            border-bottom:1px solid \(rule);">\(esc(text))</td></tr>
            """
        }
        func bullets(_ items: [String]) -> String {
            let lis = items.map {
                "<li style=\"margin:0 0 4px 0;font-family:\(font);font-size:11pt;color:\(ink);\">\(esc($0))</li>"
            }.joined()
            return "<tr><td style=\"padding:8px 0 0 0;\"><ul style=\"margin:0;padding-left:22px;\">\(lis)</ul></td></tr>"
        }
        func section(_ title: String, _ items: [String]) -> String {
            items.isEmpty ? "" : heading(title) + bullets(items)
        }

        var rows = ""
        rows += """
        <tr><td style="padding:0 0 4px 0;font-family:\(font);font-size:20pt;font-weight:bold;color:\(ink);">\(esc(meeting.title))</td></tr>
        <tr><td style="padding:0 0 8px 0;font-family:\(font);font-size:10pt;color:\(muted);">\
        \(esc(meeting.date.formatted(date: .complete, time: .shortened))) &nbsp;|&nbsp; \(formatDuration(meeting.duration))</td></tr>
        """
        rows += heading("Summary")
        rows += "<tr><td style=\"padding:8px 0 0 0;font-family:\(font);font-size:11pt;line-height:1.4;color:\(ink);\">\(esc(notes.summary))</td></tr>"
        rows += section("Attendees", notes.attendees)
        if let topics = notes.topics, !topics.isEmpty {
            rows += heading("Discussion")
            for t in topics {
                rows += "<tr><td style=\"padding:12px 0 0 0;font-family:\(font);font-size:11pt;font-weight:bold;color:\(ink);\">\(esc(t.title))</td></tr>"
                let lis = t.points.enumerated().map { i, p -> String in
                    let inner = t.subPoints(at: i).map {
                        "<li style=\"margin:0 0 2px 0;font-family:\(font);font-size:10.5pt;color:\(muted);\">\(esc($0))</li>"
                    }.joined()
                    let nested = inner.isEmpty ? "" : "<ul style=\"margin:3px 0 0 0;padding-left:20px;list-style-type:circle;\">\(inner)</ul>"
                    return "<li style=\"margin:0 0 4px 0;font-family:\(font);font-size:11pt;color:\(ink);\">\(esc(p))\(nested)</li>"
                }.joined()
                rows += "<tr><td style=\"padding:8px 0 0 0;\"><ul style=\"margin:0;padding-left:22px;\">\(lis)</ul></td></tr>"
            }
        } else {
            rows += section("Discussion", notes.discussion)
        }
        rows += section("Decisions", notes.decisions)
        rows += section("Risks and Blockers", notes.riskList)

        if !notes.actionItems.isEmpty {
            rows += heading("Action Items")
            let th = "padding:6px 8px;font-family:\(font);font-size:10pt;font-weight:bold;color:\(muted);text-align:left;border-bottom:1px solid \(rule);"
            var table = """
            <table role="presentation" width="100%" cellpadding="0" cellspacing="0" border="0" style="border-collapse:collapse;width:100%;">
            <tr bgcolor="#f3f2f1"><td width="28" style="\(th)">&nbsp;</td><td style="\(th)">Task</td>\
            <td width="110" style="\(th)">Owner</td><td width="110" style="\(th)">Due</td></tr>
            """
            for item in notes.actionItems {
                let td = "padding:7px 8px;font-family:\(font);font-size:11pt;color:\(item.done ? muted : ink);vertical-align:top;border-bottom:1px solid #edebe9;"
                let task = item.done ? "<s>\(esc(item.task))</s>" : esc(item.task)
                table += """
                <tr><td width="28" style="\(td)">\(item.done ? "&#9745;" : "&#9744;")</td><td style="\(td)">\(task)</td>\
                <td width="110" style="\(td)">\(esc(item.owner ?? ""))</td><td width="110" style="\(td)">\(esc(item.due ?? ""))</td></tr>
                """
            }
            table += "</table>"
            rows += "<tr><td style=\"padding:8px 0 0 0;\">\(table)</td></tr>"
        }

        rows += section("Key Dates", notes.keyDateList)
        rows += section("Open Questions", notes.openQuestions)
        rows += section("Next Steps", notes.nextSteps)

        return """
        <!DOCTYPE html>
        <html lang="en"><head><meta charset="utf-8"><meta name="viewport" content="width=device-width, initial-scale=1">\
        <title>\(esc(meeting.title))</title></head>
        <body style="margin:0;padding:0;background-color:#ffffff;">
        <table role="presentation" width="100%" cellpadding="0" cellspacing="0" border="0" bgcolor="#ffffff"><tr><td align="left" style="padding:0;">
        <table role="presentation" width="640" cellpadding="0" cellspacing="0" border="0" style="width:640px;max-width:100%;">
        \(rows)
        </table></td></tr></table></body></html>
        """
    }

    static func plainText(for meeting: Meeting, notes: MeetingNotes) -> String {
        var out = "\(meeting.title)\n\(meeting.date.formatted(date: .complete, time: .shortened)) | \(formatDuration(meeting.duration))\n\n"
        out += "SUMMARY\n\(notes.summary)\n\n"
        func list(_ heading: String, _ items: [String]) {
            guard !items.isEmpty else { return }
            out += heading.uppercased() + "\n" + items.map { "- \($0)" }.joined(separator: "\n") + "\n\n"
        }
        list("Attendees", notes.attendees)
        if let topics = notes.topics, !topics.isEmpty {
            out += "DISCUSSION\n"
            for t in topics {
                out += "\(t.title)\n"
                for (i, p) in t.points.enumerated() {
                    out += "  - \(p)\n"
                    for s in t.subPoints(at: i) { out += "      - \(s)\n" }
                }
                out += "\n"
            }
        } else {
            list("Discussion", notes.discussion)
        }
        list("Decisions", notes.decisions)
        list("Risks and blockers", notes.riskList)
        if !notes.actionItems.isEmpty {
            out += "ACTION ITEMS\n"
            for i in notes.actionItems {
                var line = "[\(i.done ? "x" : " ")] \(i.task)"
                if let o = i.owner, !o.isEmpty { line += " (\(o))" }
                if let d = i.due, !d.isEmpty { line += " - due \(d)" }
                out += line + "\n"
            }
            out += "\n"
        }
        list("Key dates", notes.keyDateList)
        list("Open questions", notes.openQuestions)
        list("Next steps", notes.nextSteps)
        return out.trimmingCharacters(in: .whitespacesAndNewlines) + "\n"
    }
}
