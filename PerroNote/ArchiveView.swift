import SwiftUI

/// Older meetings, a month at a time. Search covers every archived meeting, transcripts included.
struct ArchiveView: View {
    /// Opens a meeting (its transcript is loaded first).
    var open: (UUID) -> Void
    @EnvironmentObject private var store: MeetingStore
    @State private var query = ""
    @State private var expanded: Set<Date> = []
    /// Archived meetings with their transcripts, read from disk once a transcript search starts.
    @State private var full: [Meeting]?
    @State private var loadingFull = false

    private var months: [(month: Date, meetings: [Meeting])] {
        let cal = Calendar.current
        let byMonth = Dictionary(grouping: store.archivedMeetings) {
            cal.dateInterval(of: .month, for: $0.date)?.start ?? cal.startOfDay(for: $0.date)
        }
        return byMonth.keys.sorted(by: >).map { ($0, byMonth[$0]!.sorted { $0.date > $1.date }) }
    }

    /// Meetings whose title, notes, people or tags match, plus transcript lines once those are loaded.
    private var results: [(meeting: Meeting, hits: [TranscriptSearch.Hit])] {
        let words = TranscriptSearch.terms(query)
        guard !words.isEmpty else { return [] }
        var out: [UUID: (meeting: Meeting, hits: [TranscriptSearch.Hit])] = [:]
        for m in store.archivedMeetings where m.matches(query) { out[m.id] = (m, []) }
        if let full {
            for r in TranscriptSearch.search(query, in: full) {
                out[r.meeting.id] = (store.meeting(r.meeting.id) ?? r.meeting, r.hits)
            }
        }
        return out.values.sorted { $0.meeting.date > $1.meeting.date }
    }

    var body: some View {
        List {
            if query.trimmingCharacters(in: .whitespaces).isEmpty {
                browse
            } else {
                search
            }
        }
        .listStyle(.insetGrouped)
        .searchable(text: $query, placement: .navigationBarDrawer(displayMode: .always), prompt: "Search archived meetings")
        .navigationTitle("Archive")
        .navigationBarTitleDisplayMode(.inline)
        .onChange(of: query) { _, q in
            guard q.trimmingCharacters(in: .whitespaces).count >= 2, full == nil, !loadingFull else { return }
            loadingFull = true
            Task {
                let ids = Set(store.archivedMeetings.map(\.id))
                full = await store.fullMeetings(ids)
                loadingFull = false
            }
        }
        .onAppear {
            if expanded.isEmpty, let first = months.first { expanded = [first.month] }
        }
    }

    @ViewBuilder private var browse: some View {
        let all = months
        if all.isEmpty {
            Text("Nothing is archived. Meetings move here when they are older than the age set in Settings > Storage and archive, or when you swipe one and tap Archive.")
                .foregroundStyle(.secondary)
        }
        ForEach(all, id: \.month) { group in
            Section {
                if expanded.contains(group.month) {
                    ForEach(group.meetings) { row($0, detail: nil) }
                } else {
                    Button("Show \(group.month.formatted(.dateTime.month(.wide)))") {
                        withAnimation { _ = expanded.insert(group.month) }
                    }
                }
            } header: {
                Text("\(group.month.formatted(.dateTime.month(.wide).year())) \u{00B7} \(group.meetings.count) meeting\(group.meetings.count == 1 ? "" : "s")")
            }
        }
    }

    @ViewBuilder private var search: some View {
        let found = results
        Section {
            if loadingFull {
                HStack(spacing: 8) {
                    ProgressView()
                    Text("Searching transcripts…").foregroundStyle(.secondary)
                }
            }
            if found.isEmpty && !loadingFull {
                Text("No archived meeting matches.").foregroundStyle(.secondary)
            }
            ForEach(found, id: \.meeting.id) { r in
                row(r.meeting, detail: r.hits.first.map { TranscriptSearch.snippet($0.text, TranscriptSearch.terms(query)) },
                    more: r.hits.count)
            }
        } header: {
            if !found.isEmpty { Text("\(found.count) archived meeting\(found.count == 1 ? "" : "s")") }
        }
    }

    private func row(_ m: Meeting, detail: AttributedString?, more: Int = 0) -> some View {
        Button {
            store.ensureLoaded(m.id)
            open(m.id)
        } label: {
            VStack(alignment: .leading, spacing: 3) {
                Text(m.title).font(.body.weight(.semibold)).foregroundStyle(.primary).lineLimit(2)
                Text(subtitle(m)).font(.caption).foregroundStyle(.secondary)
                if let detail {
                    Text(detail).font(.footnote).foregroundStyle(.primary).lineLimit(3)
                    if more > 1 {
                        Text("+ \(more - 1) more in this meeting").font(.caption2).foregroundStyle(.secondary)
                    }
                }
            }
        }
        .swipeActions(edge: .trailing) {
            Button { store.setArchived(m.id, false) } label: {
                Label("Restore", systemImage: "arrow.uturn.backward")
            }
            .tint(.indigo)
        }
    }

    private func subtitle(_ m: Meeting) -> String {
        var parts = [m.date.formatted(.dateTime.month(.abbreviated).day().year())]
        let items = m.notes?.actionItems.filter { !$0.task.isEmpty } ?? []
        let open = items.filter { !$0.done }.count
        if open > 0 { parts.append("\(open) open item\(open == 1 ? "" : "s")") }
        else if !items.isEmpty { parts.append("all done") }
        if m.callReview != nil { parts.append("call review") }
        if m.notes == nil { parts.append("transcript only") }
        return parts.joined(separator: " \u{00B7} ")
    }
}
