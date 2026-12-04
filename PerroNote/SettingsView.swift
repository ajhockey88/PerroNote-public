import SwiftUI
import UIKit

struct SettingsView: View {
    @Environment(\.dismiss) private var dismiss
    @EnvironmentObject private var people: PeopleStore
    @State private var confirmForget = false
    @State private var senderAddress = MailSettings.address
    @State private var appPassword = MailSettings.appPassword
    @AppStorage(AppAppearance.key) private var appearance = AppAppearance.system.rawValue
    @AppStorage(SpeakerDiarizer.sensitivityKey) private var voiceSensitivity = SpeakerDiarizer.autoSetting
    @AppStorage(Transcriber.engineKey) private var engine = 0
    @State private var testing = false
    @State private var testResult: String?
    @State private var apiKey = Keychain.get(NotesGenerator.apiKeyName) ?? ""
    @State private var model = UserDefaults.standard.string(forKey: NotesGenerator.modelDefaultsKey) ?? ""
    @State private var claudeModels = ClaudeModels.cached
    @AppStorage(AfterMeeting.writeNotesKey) private var writeNotesRightAway = false
    @AppStorage(AfterMeeting.findNamesKey) private var findNames = true
    @AppStorage(AfterMeeting.fixNamesKey) private var fixNames = true
    @State private var noteTags = AfterMeeting.noteTags
    @State private var refreshingModels = false
    @State private var modelsMessage: String?
    @State private var accounts = OutlookSettings.accounts
    @State private var vocabWords = Vocabulary.words
    @State private var editingWord: Vocabulary.Word?
    @AppStorage(Vocabulary.useNamesKey43) private var vocabNames = false
    @AppStorage(Vocabulary.useTagsKey43) private var vocabTags = false
    @AppStorage(Vocabulary.claudeFixesKey) private var claudeFixes = false
    @AppStorage(BannerSettings.showKey) private var showBanner = true
    @AppStorage(BannerSettings.dueKey) private var bannerDue = BannerSettings.Due.all.rawValue
    @AppStorage(BannerSettings.peopleKey) private var bannerPeople = ""
    @AppStorage(BannerSettings.myNameKey) private var myName = ""
    @AppStorage(DueAlerts.enabledKey) private var dueAlerts = false
    @AppStorage(DueAlerts.timeKey) private var dueAlertMinutes = 8 * 60
    @State private var alertTimes = DueAlerts.times
    @EnvironmentObject private var store: MeetingStore
    @State private var alertsDenied = false
    @AppStorage(WebSync.enabledKey) private var webSync = false
    @AppStorage(WebSync.repoKey) private var webRepo = ""
    @State private var webToken = WebSync.token
    @State private var webSyncing = false

    private var bannerPeopleSummary: String {
        let chosen = BannerSettings.people(from: bannerPeople)
        if chosen.isEmpty { return "Everyone" }
        let names = chosen.map { $0 == BannerSettings.me ? "Me" : $0 }
        return names.count <= 2 ? names.joined(separator: ", ") : "\(names[0]) + \(names.count - 1) more"
    }

    var body: some View {
        NavigationStack {
            Form {
                Section {
                    Picker("Appearance", selection: $appearance) {
                        ForEach(AppAppearance.allCases) { Text($0.title).tag($0.rawValue) }
                    }
                    .pickerStyle(.segmented)
                } header: {
                    Text("Appearance")
                } footer: {
                    Text("System follows your iPhone's Light or Dark setting. Paper puts every screen except Settings on a yellow legal pad.")
                }

                Section("Meetings") {
                    NavigationLink { recordingPage } label: { SettingsRow(title: "Recording and transcription", icon: "waveform", color: .red) }
                    NavigationLink { claudePage } label: { SettingsRow(title: "Notes and Claude", icon: "sparkles", color: .indigo) }
                    NavigationLink { ClaudeUsageView() } label: { SettingsRow(title: "Claude usage", icon: "chart.pie.fill", color: .purple) }
                    NavigationLink { TagColorsView() } label: { SettingsRow(title: "Tags and colors", icon: "tag.fill", color: .orange) }
                    NavigationLink { StorageSettingsView() } label: { SettingsRow(title: "Storage and archive", icon: "archivebox.fill", color: .gray) }
                }

                Section("Action items") {
                    NavigationLink { actionItemsPage } label: { SettingsRow(title: "Banner and alerts", icon: "checklist", color: .green) }
                }

                Section("Sharing") {
                    NavigationLink { emailPage } label: { SettingsRow(title: "Email", icon: "envelope.fill", color: .blue) }
                    NavigationLink { webPage } label: { SettingsRow(title: "Web sync", icon: "globe", color: .teal) }
                }

                Section("About") {
                    NavigationLink { widgetsPage } label: { SettingsRow(title: "Widgets", icon: "square.grid.2x2.fill", color: .gray) }
                }

                Section("Privacy") {
                    Text("Audio stays on your iPhone. It is converted to text and split by voice on the device, and the voice models are downloaded once. Only the transcript text and the names you give are sent to Anthropic to write the notes. With Web sync on, the finished notes and action items are also copied to your private GitHub repo.")
                        .font(.footnote)
                }
            }
            .navigationTitle("Settings")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .confirmationAction) {
                    Button("Done") { save(); dismiss() }
                }
            }
        }
        // Whose items count, or your name, may have changed: redo the due date alerts to match.
        .onDisappear { store.refreshAlerts() }
    }

    private var recordingPage: some View {
        Form {
            Section {
                Picker("Speech to text", selection: $engine) {
                    Text("Parakeet Ultra").tag(0)
                    Text("Parakeet v2").tag(2)
                    Text("Apple's built-in").tag(1)
                }
            } header: {
                Text("Transcription")
            } footer: {
                Text("Parakeet Ultra is the most accurate, especially on long calls and harder audio. Parakeet v2 is the earlier model, kept so you can compare: change this, then open a meeting's \u{22EF} menu and tap Re-transcribe and find voices. Each Parakeet model downloads once (Ultra about 630 MB, v2 about half a gigabyte, use Wi-Fi) and then works offline. If one cannot run, Apple's built-in recognizer is used. Audio never leaves the phone either way.")
            }

            Section {
                Picker("Telling voices apart", selection: $voiceSensitivity) {
                    Text("Automatic").tag(SpeakerDiarizer.autoSetting)
                    Text("Fewer voices").tag(0)
                    Text("Balanced").tag(1)
                    Text("More voices").tag(2)
                    Text("Even more").tag(3)
                }
            } header: {
                Text("Voice separation")
            } footer: {
                Text("Automatic looks for every voice, then folds tiny fragments back into the person they sound like. If different people end up as one voice, choose More voices. If one person is split into several, choose Fewer voices. Then open the meeting's \u{22EF} menu and tap Re-transcribe and find voices.")
            }

            Section {
                Toggle(isOn: $vocabNames) {
                    VStack(alignment: .leading, spacing: 2) {
                        Text("Use saved people's names")
                        Text("\(store.listeningNameCount) full names from People. Short names are left out.")
                            .font(.caption).foregroundStyle(.secondary)
                    }
                }
                Toggle(isOn: $vocabTags) {
                    VStack(alignment: .leading, spacing: 2) {
                        Text("Use tag names")
                        if !store.allTags.isEmpty {
                            Text(store.allTags.prefix(3).joined(separator: ", ") + (store.allTags.count > 3 ? "…" : ""))
                                .font(.caption).foregroundStyle(.secondary).lineLimit(1)
                        }
                    }
                }
                ForEach(vocabWords) { word in
                    Button { editingWord = word } label: {
                        HStack {
                            VStack(alignment: .leading, spacing: 2) {
                                Text(word.text).foregroundStyle(.primary)
                                if !word.aliases.isEmpty {
                                    Text("also heard as: " + word.aliases.joined(separator: ", "))
                                        .font(.caption).foregroundStyle(.secondary).lineLimit(2)
                                }
                            }
                            Spacer()
                            Image(systemName: "chevron.right").font(.caption.weight(.semibold)).foregroundStyle(.tertiary)
                        }
                    }
                }
                .onDelete { offsets in
                    vocabWords.remove(atOffsets: offsets)
                    Vocabulary.words = vocabWords
                }
                Button { editingWord = Vocabulary.Word(text: "") } label: {
                    Label("Add a word or name", systemImage: "plus")
                }
            } header: {
                Text("Words to listen for")
            } footer: {
                Text("Names, products and jargon that come up in your meetings. With Parakeet, a small extra model listens for them on the phone (it downloads once) and fixes them where they were heard as something that sounds alike. Claude uses these spellings too. Add full, distinctive names and terms: short everyday-sounding words can be swapped in by mistake. Works best with up to about 100 words. Swipe to delete.")
            }

            Section {
                Toggle(isOn: $claudeFixes) {
                    VStack(alignment: .leading, spacing: 2) {
                        Text("Fix misheard words")
                        Text("Done in the same Haiku request that finds names").font(.caption).foregroundStyle(.secondary)
                    }
                }
                LabeledContent("Cost", value: "about $0.002 per hour")
            } header: {
                Text("Clean-up with Claude")
            } footer: {
                Text("Claude reads the transcript and suggests word fixes only, like “in tune” to “Intune” when the meeting is about laptops. It never rewrites sentences. Fixed words are shown in green in the transcript: tap one to see what was heard and undo it. The transcript leaves the phone for this step, as it already does for names and notes.")
            }

            Section {
                Toggle("Remember voices", isOn: Binding(
                    get: { people.rememberVoices },
                    set: { people.rememberVoices = $0 }))
                ForEach(people.people) { person in
                    HStack {
                        Text(person.name)
                        Spacer()
                        if person.voice != nil {
                            Label("voice saved", systemImage: "waveform")
                                .font(.caption).foregroundStyle(.secondary)
                        }
                    }
                }
                .onDelete { offsets in offsets.map { people.people[$0].id }.forEach(people.delete) }
                if people.people.contains(where: { $0.voice != nil }) {
                    Button("Forget all saved voices", role: .destructive) { confirmForget = true }
                }
            } header: {
                Text("People and voices")
            } footer: {
                Text("When you say who is who after a meeting, the app can keep a voice print of that person on this phone so it can suggest their name next time. Voice prints never leave the phone. Swipe a person to delete them.")
            }
            .confirmationDialog("Forget every saved voice?", isPresented: $confirmForget, titleVisibility: .visible) {
                Button("Forget voices", role: .destructive) { people.forgetAllVoices() }
                Button("Cancel", role: .cancel) {}
            }
        }
        .sheet(item: $editingWord) { word in
            VocabularyWordEditor(word: word) { saved in
                if let saved {
                    if let i = vocabWords.firstIndex(where: { $0.id == saved.id }) { vocabWords[i] = saved } else { vocabWords.append(saved) }
                } else {
                    vocabWords.removeAll { $0.id == word.id }
                }
                Vocabulary.words = vocabWords
            }
        }
        .onAppear { vocabWords = Vocabulary.words }
        .navigationTitle("Recording and transcription")
        .navigationBarTitleDisplayMode(.inline)
    }

    private var claudePage: some View {
        Form {
            Section {
                Picker("After a meeting", selection: $writeNotesRightAway) {
                    Text("Show the transcript").tag(false)
                    Text("Write notes right away").tag(true)
                }
                .pickerStyle(.inline)
                .labelsHidden()
            } header: {
                Text("After a meeting")
            } footer: {
                Text("Show the transcript finds names but writes no notes until you tap Write notes on the meeting, so you only pay for notes you use. Meetings without notes have no action items, so they don't reach the banner, alerts or web sync.")
            }

            if !writeNotesRightAway {
                Section {
                    if store.allTags.isEmpty {
                        Text("Tag a meeting and the tag shows up here.").foregroundStyle(.secondary)
                    }
                    ForEach(store.allTags, id: \.self) { tag in
                        Toggle(tag, isOn: Binding(
                            get: { noteTags.contains(tag.lowercased()) },
                            set: { on in
                                if on { noteTags.insert(tag.lowercased()) } else { noteTags.remove(tag.lowercased()) }
                                AfterMeeting.noteTags = noteTags
                            }))
                    }
                } header: {
                    Text("Always write notes for these tags")
                } footer: {
                    Text("Calls tagged \(CallReviewSettings.current.tag) still get their call review automatically (Call review settings).")
                }
            }

            Section {
                Toggle("Find names from the transcript", isOn: $findNames)
                Toggle(isOn: $fixNames) {
                    VStack(alignment: .leading, spacing: 2) {
                        Text("Fix misheard names")
                        Text("In the same request, no extra cost").font(.caption).foregroundStyle(.secondary)
                    }
                }
                .disabled(!findNames)
            } header: {
                Text("Names")
            } footer: {
                Text("Uses Haiku 5.5 to read who is speaking and give the meeting a title, usually well under a cent. Saved voices are always named on the phone for free. Off: only saved voices get names until you write notes. Fix misheard names corrects a name that fits nobody in the meeting to the person clearly meant, like \u{201C}Hey Karen\u{201D} to \u{201C}Hey Anthony\u{201D} when you just joined. It uses your name from Settings and the speakers. Fixed names are green: tap one to undo it.")
            }

            Section {
                SecureField("sk-ant-…", text: $apiKey)
                    .textInputAutocapitalization(.never)
                    .autocorrectionDisabled()
            } header: {
                Text("Anthropic API key")
            } footer: {
                Text("Used to draft notes from the transcript. It is stored in the iPhone Keychain and sent only to api.anthropic.com. Get one at console.anthropic.com.")
            }

            Section {
                Picker("Model", selection: $model) {
                    Text("Default (\(defaultModelName))").tag("")
                    ForEach(ClaudeModelGuide.sorted(claudeModels)) { Text($0.displayName).tag($0.id) }
                    if !model.isEmpty, !claudeModels.contains(where: { $0.id == model }) {
                        Text(model).tag(model)
                    }
                }
                modelDescription
                Button {
                    Task { await refreshModels() }
                } label: {
                    HStack {
                        Text("Refresh models")
                        Spacer()
                        if refreshingModels { ProgressView() }
                    }
                }
                .disabled(refreshingModels || apiKey.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty)
            } header: {
                Text("Claude model")
            } footer: {
                Text((modelsMessage.map { $0 + " " } ?? "") + "Refresh models asks Anthropic for every model your API key can use. The best and newest are at the top. The list comes from your API account at console.anthropic.com, which is separate from a Claude Pro subscription.")
            }
            .task {
                // First visit after the update: fill the list once so the dropdown isn't empty.
                if claudeModels.isEmpty, !apiKey.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
                    await refreshModels()
                }
            }

            Section {
                NavigationLink("Note templates") { NoteTemplatesView() }
                NavigationLink("Call review") { CallReviewSettingsView() }
            } header: {
                Text("Templates and reviews")
            } footer: {
                Text("Daily stand-up notes with a section for each person are picked automatically by tag or start time.")
            }
        }
        .navigationTitle("Notes and Claude")
        .navigationBarTitleDisplayMode(.inline)
    }

    private var actionItemsPage: some View {
        Form {
            Section {
                Toggle("Show on the meetings page", isOn: $showBanner)
                TextField("Your name, like Anthony Perrone", text: $myName)
                    .textInputAutocapitalization(.words)
                    .autocorrectionDisabled()
                NavigationLink {
                    BannerPeopleView()
                } label: {
                    LabeledContent("Whose items", value: bannerPeopleSummary)
                }
                Picker("Due", selection: $bannerDue) {
                    ForEach(BannerSettings.Due.allCases) { Text($0.title).tag($0.rawValue) }
                }
            } header: {
                Text("Action items banner")
            } footer: {
                Text("The card at the top of the meetings page. Choose whose action items it counts (pick as many as you like) and which due dates. Your name lets it find items assigned to you.")
            }

            Section {
                Toggle("Due date alerts", isOn: Binding(get: { dueAlerts }, set: { on in
                    if on {
                        Task {
                            if await DueAlerts.requestPermission() {
                                dueAlerts = true
                                store.refreshAlerts()
                            } else {
                                alertsDenied = true
                            }
                        }
                    } else {
                        dueAlerts = false
                        store.refreshAlerts()
                    }
                }))
                if dueAlerts {
                    ForEach(Array(alertTimes.enumerated()), id: \.offset) { index, minutes in
                        DatePicker(alertTimes.count == 1 ? "Every day at" : "Alert \(index + 1)", selection: Binding(
                            get: { Calendar.current.date(byAdding: .minute, value: minutes, to: Calendar.current.startOfDay(for: Date())) ?? Date() },
                            set: { d in
                                let c = Calendar.current.dateComponents([.hour, .minute], from: d)
                                var list = alertTimes
                                list[index] = (c.hour ?? 8) * 60 + (c.minute ?? 0)
                                saveAlertTimes(list, resort: false)
                            }), displayedComponents: .hourAndMinute)
                    }
                    .onDelete { offsets in
                        var list = alertTimes
                        list.remove(atOffsets: offsets)
                        if list.isEmpty { list = [8 * 60] }
                        saveAlertTimes(list, resort: true)
                    }
                    if alertTimes.count < DueAlerts.maxTimes {
                        Button {
                            // An hour after the last one, or 8 AM.
                            let next = min((alertTimes.max() ?? 7 * 60) + 60, 23 * 60 + 59)
                            saveAlertTimes(alertTimes + [next], resort: true)
                        } label: {
                            Label("Add another time", systemImage: "plus")
                        }
                    }
                }
            } header: {
                Text("Notifications")
            } footer: {
                Text("An alert at each time you set when action items are overdue, due today or due tomorrow. Add up to \(DueAlerts.maxTimes) times a day, and swipe a time to remove it. It counts the same people as the banner. Worked out on this phone; nothing is sent anywhere.")
            }
            .alert("Notifications are off", isPresented: $alertsDenied) {
                Button("OK", role: .cancel) {}
            } message: {
                Text("Turn on notifications for PerroNote in the iPhone Settings app, then try again.")
            }
        }
        .navigationTitle("Banner and alerts")
        .navigationBarTitleDisplayMode(.inline)
    }

    /// Saves the alert times and reschedules. Sorting waits for add and delete, so a time being edited doesn't jump around.
    private func saveAlertTimes(_ list: [Int], resort: Bool) {
        DueAlerts.times = list
        alertTimes = resort ? DueAlerts.times : list
        store.refreshAlerts()
    }

    private var emailPage: some View {
        Form {
            Section {
                TextField("you@gmail.com", text: $senderAddress)
                    .keyboardType(.emailAddress)
                    .textContentType(.emailAddress)
                    .textInputAutocapitalization(.never)
                    .autocorrectionDisabled()
                SecureField("Google app password", text: $appPassword)
                    .textInputAutocapitalization(.never)
                    .autocorrectionDisabled()
                Button {
                    testing = true
                    let credentials = GmailMailer.Credentials(
                        address: senderAddress.trimmingCharacters(in: .whitespaces),
                        appPassword: appPassword.filter { !$0.isWhitespace })
                    let target = OutlookAccount(name: "Me", email: credentials.address)
                    Task {
                        do {
                            try await GmailMailer.send(
                                from: credentials, to: target, subject: "PerroNote test email",
                                html: "<p>This is a test from PerroNote. Sending is set up.</p>",
                                plain: "This is a test from PerroNote. Sending is set up.")
                            testResult = "A test email was sent to \(credentials.address)."
                        } catch {
                            testResult = error.localizedDescription
                        }
                        testing = false
                    }
                } label: {
                    if testing { ProgressView() } else { Label("Send a test email to myself", systemImage: "paperplane") }
                }
                .disabled(senderAddress.isEmpty || appPassword.isEmpty || testing)
                NavigationLink("How to get a Google app password") { GmailSetupView() }
            } header: {
                Text("Send to Outlook: sent from")
            } footer: {
                Text("Emails go out from this Gmail account. The app password is kept in the iPhone Keychain, and you can delete it any time at myaccount.google.com/apppasswords.")
            }
            .alert("Test email", isPresented: Binding(get: { testResult != nil }, set: { if !$0 { testResult = nil } })) {
                Button("OK", role: .cancel) {}
            } message: {
                Text(testResult ?? "")
            }

            Section {
                ForEach($accounts) { $account in
                    VStack(alignment: .leading, spacing: 6) {
                        TextField("Name (for example Work)", text: $account.name)
                            .font(.body.weight(.semibold))
                        TextField("name@example.com", text: $account.email)
                            .keyboardType(.emailAddress)
                            .textContentType(.emailAddress)
                            .textInputAutocapitalization(.never)
                            .autocorrectionDisabled()
                            .foregroundStyle(.secondary)
                        if !account.email.isEmpty && !account.isValid {
                            Text("Enter a full email address.")
                                .font(.caption).foregroundStyle(.red)
                        }
                    }
                    .padding(.vertical, 2)
                }
                .onDelete { accounts.remove(atOffsets: $0) }
                Button { accounts.append(OutlookAccount()) } label: {
                    Label("Add account", systemImage: "plus.circle.fill")
                }
            } header: {
                Text("Send to Outlook: who to send to")
            } footer: {
                Text("Send to Outlook lists these by name. Tap a name and the notes are emailed straight away to that address, with the Word document attached.")
            }
        }
        .navigationTitle("Email")
        .navigationBarTitleDisplayMode(.inline)
    }

    private var webPage: some View {
        Form {
            Section {
                Toggle("Sync notes to the web", isOn: $webSync)
                if webSync {
                    TextField(WebSync.defaultRepo, text: $webRepo)
                        .textInputAutocapitalization(.never)
                        .autocorrectionDisabled()
                    SecureField("GitHub token", text: $webToken)
                        .textInputAutocapitalization(.never)
                        .autocorrectionDisabled()
                        .onChange(of: webToken) { value in
                            Keychain.set(value.trimmingCharacters(in: .whitespacesAndNewlines), for: WebSync.tokenKey)
                        }
                    Button {
                        webSyncing = true
                        Task {
                            await store.syncNow()
                            webSyncing = false
                        }
                    } label: {
                        if webSyncing { ProgressView() } else { Label("Sync now", systemImage: "arrow.triangle.2.circlepath") }
                    }
                    .disabled(webToken.isEmpty || webSyncing)
                    if !store.syncStatus.isEmpty {
                        Text(store.syncStatus)
                            .font(.footnote)
                            .foregroundStyle(.secondary)
                    }
                    Link(destination: WebSync.siteURL) {
                        Label("Open PerroNote on the web", systemImage: "safari")
                    }
                }
            } header: {
                Text("Web sync")
            } footer: {
                Text("Sends each meeting's notes and your action items to a private GitHub repo, so you can read and edit them at ajhockey88.github.io/PerroNote-public. Edits made there come back to the app. Audio and transcripts stay on this phone. The token is kept in the iPhone Keychain.")
            }
            .onChange(of: webSync) { on in if on { store.scheduleSync(after: 0.5) } }
        }
        .navigationTitle("Web sync")
        .navigationBarTitleDisplayMode(.inline)
    }

    private var widgetsPage: some View {
        Form {
            Section {
                Text(WidgetStore.groupStatus)
                    .font(.footnote)
                    .textSelection(.enabled)
                Text(WidgetStore.signingReport())
                    .font(.caption2.monospaced())
                    .foregroundStyle(.secondary)
                    .textSelection(.enabled)
                let widgetLog = WidgetStore.readLog()
                Text(widgetLog.isEmpty ? "The widget hasn't reported anything yet." : widgetLog.joined(separator: "\n"))
                    .font(.caption2.monospaced())
                    .foregroundStyle(.secondary)
                    .textSelection(.enabled)
            } header: {
                Text("Widgets")
            } footer: {
                Text("The Home Screen and Lock Screen widgets read your action items from a folder the app shares with them.")
            }
        }
        .navigationTitle("Widgets")
        .navigationBarTitleDisplayMode(.inline)
    }


    private var defaultModelName: String {
        claudeModels.first { $0.id == NotesGenerator.defaultModel }?.displayName ?? NotesGenerator.defaultModel
    }

    /// What the chosen model is good at and what it costs, under the dropdown.
    @ViewBuilder private var modelDescription: some View {
        let id = model.isEmpty ? NotesGenerator.defaultModel : model
        let name = claudeModels.first { $0.id == id }?.displayName ?? id
        VStack(alignment: .leading, spacing: 6) {
            if let info = ClaudeModelGuide.info(for: id) {
                Text(name).font(.subheadline.weight(.semibold))
                Text(info.summary).font(.subheadline)
                Label(ClaudeModelGuide.priceText(info.price), systemImage: "dollarsign.circle")
                    .font(.footnote).foregroundStyle(.secondary)
                if let perMeeting = costPerMeeting(at: info.price) {
                    Label("About \(perMeeting.formatted(.currency(code: "USD").precision(.fractionLength(2)))) per meeting, going by your meetings so far",
                          systemImage: "doc.text")
                        .font(.footnote).foregroundStyle(.secondary)
                }
            } else {
                Text(name).font(.subheadline.weight(.semibold))
                Text("A model PerroNote doesn't have a description for yet. Its price is listed at console.anthropic.com.")
                    .font(.subheadline).foregroundStyle(.secondary)
            }
        }
        .padding(.vertical, 4)
    }

    /// What an average meeting's Claude requests would cost at this price, from the tokens recorded so far.
    private func costPerMeeting(at price: (input: Double, output: Double)) -> Double? {
        let costs = store.meetings.compactMap { m -> Double? in
            guard let usage = m.usage, !usage.isEmpty else { return nil }
            return usage.reduce(0) { $0 + $1.cost(at: price) }
        }
        return costs.isEmpty ? nil : costs.reduce(0, +) / Double(costs.count)
    }

    private func refreshModels() async {
        refreshingModels = true
        defer { refreshingModels = false }
        do {
            let key = apiKey.trimmingCharacters(in: .whitespacesAndNewlines)
            claudeModels = try await ClaudeModels.refresh(apiKey: key)
            modelsMessage = "Found \(claudeModels.count) models."
        } catch {
            modelsMessage = error.localizedDescription
        }
    }

    private func save() {
        Keychain.set(apiKey.trimmingCharacters(in: .whitespacesAndNewlines), for: NotesGenerator.apiKeyName)
        UserDefaults.standard.set(model.trimmingCharacters(in: .whitespacesAndNewlines),
                                  forKey: NotesGenerator.modelDefaultsKey)
        MailSettings.address = senderAddress
        MailSettings.appPassword = appPassword
        OutlookSettings.accounts = accounts.compactMap { a in
            var a = a
            a.name = a.name.trimmingCharacters(in: .whitespacesAndNewlines)
            a.email = a.email.trimmingCharacters(in: .whitespacesAndNewlines)
            guard a.isValid else { return nil }
            if a.name.isEmpty { a.name = a.email }
            return a
        }
    }
}


/// Step by step: make a Google app password so PerroNote can send mail from your Gmail.
struct GmailSetupView: View {
    var body: some View {
        List {
            Section {
                Text("An app password is a 16-letter password Google makes just for one app. It lets PerroNote send email from your Gmail without your normal password, and you can delete it any time.")
                    .font(.subheadline)
            }
            Section("Steps") {
                step(1, "Open myaccount.google.com and sign in. Choose Security.")
                step(2, "Turn on 2-Step Verification if it is not already on. Google requires it for app passwords.")
                step(3, "Search for App passwords, or go to myaccount.google.com/apppasswords.")
                step(4, "Name it PerroNote and choose Create. Google shows a 16-letter password once.")
                step(5, "Copy it, come back here, and paste it into Google app password. Enter your Gmail address too.")
                step(6, "Tap Send a test email to myself. If it arrives in your Gmail, sending is ready.")
            }
            Section {
                Text("Treat the app password like a password. It can send mail as you, so don't share it. If you ever lose track of it, delete it on the same Google page and make a new one.")
                    .font(.footnote).foregroundStyle(.secondary)
                Text("Google changes its pages now and then, so a button may be named a little differently. App passwords are not offered on some work or school accounts.")
                    .font(.footnote).foregroundStyle(.secondary)
            }
        }
        .navigationTitle("Google app password")
        .navigationBarTitleDisplayMode(.inline)
    }

    private func step(_ n: Int, _ text: String) -> some View {
        HStack(alignment: .top, spacing: 12) {
            Text("\(n)")
                .font(.footnote.weight(.bold))
                .frame(width: 22, height: 22)
                .background(Color.accentColor.opacity(0.15), in: Circle())
            Text(text).font(.subheadline)
        }
        .padding(.vertical, 2)
    }
}

/// One row on the main Settings page: a coloured icon tile and a title, like the iPhone Settings app.
private struct SettingsRow: View {
    let title: String
    let icon: String
    let color: Color

    var body: some View {
        Label {
            Text(title)
        } icon: {
            Image(systemName: icon)
                .font(.system(size: 14, weight: .semibold))
                .foregroundStyle(.white)
                .frame(width: 28, height: 28)
                .background(color, in: RoundedRectangle(cornerRadius: 7))
        }
    }
}

/// Adds or edits one word to listen for, with the ways it tends to be misheard.
struct VocabularyWordEditor: View {
    let word: Vocabulary.Word
    /// The saved word, or nil when it was deleted.
    let done: (Vocabulary.Word?) -> Void
    @Environment(\.dismiss) private var dismiss
    @State private var text = ""
    @State private var aliases = ""

    private var isNew: Bool { word.text.isEmpty }

    var body: some View {
        NavigationStack {
            Form {
                Section {
                    TextField("ServiceNow", text: $text).autocorrectionDisabled()
                } header: {
                    Text("Word or name")
                } footer: {
                    Text("Spelled the way it should appear in transcripts and notes.")
                }
                Section {
                    TextField("service now, servus now", text: $aliases, axis: .vertical)
                        .lineLimit(2...5)
                        .autocorrectionDisabled()
                        .textInputAutocapitalization(.never)
                } header: {
                    Text("Also heard as")
                } footer: {
                    Text("Optional. How the transcript tends to get it wrong, separated by commas. These are swapped for the right spelling when the audio matches.")
                }
                if !isNew {
                    Section {
                        Button("Delete", role: .destructive) { done(nil); dismiss() }
                    }
                }
            }
            .navigationTitle(isNew ? "Add a word" : "Edit word")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) { Button("Cancel") { dismiss() } }
                ToolbarItem(placement: .confirmationAction) {
                    Button("Save") {
                        var saved = word
                        saved.text = text.trimmingCharacters(in: .whitespacesAndNewlines)
                        saved.aliases = aliases.split(separator: ",")
                            .map { $0.trimmingCharacters(in: .whitespacesAndNewlines) }
                            .filter { !$0.isEmpty }
                        done(saved)
                        dismiss()
                    }
                    .disabled(text.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty)
                }
            }
            .onAppear {
                text = word.text
                aliases = word.aliases.joined(separator: ", ")
            }
        }
        .presentationDetents([.medium, .large])
    }
}

/// Settings > Storage and archive: when meetings move to the Archive and finished items stop showing,
/// and what takes up space on the phone.
struct StorageSettingsView: View {
    @EnvironmentObject private var store: MeetingStore
    @AppStorage(ArchiveSettings.monthsKey) private var months = 3
    @AppStorage(ArchiveSettings.keepOpenKey) private var keepOpen = true
    @AppStorage(ArchiveSettings.hideDoneKey) private var hideDays = 14
    @State private var sizes: (audio: Int64, transcripts: Int64, index: Int64)?

    var body: some View {
        Form {
            Section {
                Picker("Archive meetings after", selection: $months) {
                    Text("1 month").tag(1)
                    Text("3 months").tag(3)
                    Text("6 months").tag(6)
                    Text("1 year").tag(12)
                    Text("Never").tag(0)
                }
                Toggle(isOn: $keepOpen) {
                    VStack(alignment: .leading, spacing: 2) {
                        Text("Keep their open action items")
                        Text("Still listed on Action items until done").font(.caption).foregroundStyle(.secondary)
                    }
                }
            } header: {
                Text("Archive")
            } footer: {
                Text("Archived meetings stay on this phone, in search and in Ask all meetings. Their transcripts just aren't loaded until you open one. Swipe a meeting to archive or restore it by hand.")
            }

            Section {
                Picker("Hide finished items after", selection: $hideDays) {
                    Text("1 week").tag(7)
                    Text("2 weeks").tag(14)
                    Text("1 month").tag(30)
                    Text("3 months").tag(90)
                    Text("Never").tag(0)
                }
            } header: {
                Text("Action items")
            } footer: {
                Text("Finished items older than this leave the All view on Action items. They are still in their meeting.")
            }

            Section("On this phone") {
                let archived = store.archivedMeetings.count
                LabeledContent("Meetings", value: "\(store.meetings.count)")
                LabeledContent("In the archive", value: "\(archived)")
                if let sizes {
                    LabeledContent("Audio", value: bytes(sizes.audio))
                    LabeledContent("Transcripts", value: bytes(sizes.transcripts))
                    LabeledContent("Meeting list and notes", value: bytes(sizes.index))
                } else {
                    HStack { Text("Working out sizes…").foregroundStyle(.secondary); Spacer(); ProgressView() }
                }
            }
        }
        .navigationTitle("Storage and archive")
        .navigationBarTitleDisplayMode(.inline)
        .task {
            sizes = await Task.detached(priority: .utility) {
                let docs = FileManager.default.urls(for: .documentDirectory, in: .userDomainMask)[0]
                func folder(_ name: String) -> Int64 {
                    let url = docs.appendingPathComponent(name, isDirectory: true)
                    let files = (try? FileManager.default.contentsOfDirectory(at: url, includingPropertiesForKeys: [.fileSizeKey])) ?? []
                    return files.reduce(Int64(0)) { $0 + Int64((try? $1.resourceValues(forKeys: [.fileSizeKey]).fileSize) ?? 0) }
                }
                let index = (try? docs.appendingPathComponent("meetings.json").resourceValues(forKeys: [.fileSizeKey]).fileSize) ?? 0
                return (folder("Audio"), folder("Meetings"), Int64(index))
            }.value
        }
    }

    private func bytes(_ n: Int64) -> String { ByteCountFormatter.string(fromByteCount: n, countStyle: .file) }
}
