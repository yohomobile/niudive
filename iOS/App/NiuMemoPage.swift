import SwiftUI

@MainActor
struct NiuMemoPage: View {
    let available: Bool
    var startVoice = false
    var close: (() -> Void)?
    @Environment(\.isSceneCaptured) private var captured
    @Environment(\.scenePhase) private var scene
    @AppStorage("brain") private var brain = Brain.skydive
    @FocusState private var searchFocused: Bool
    @State private var workspaces: [MemoWorkspace]?
    @State private var workspace: MemoWorkspace?
    @State private var callMemoryEnabled = false
    @State private var callPreferencesEnabled = false
    @State private var hasCallDraft = false
    @State private var localChoices = false
    @State private var diagnostic: String?
    @State private var seatPreview: String?
    @State private var onlyPersonal = false
    @State private var history: [MemoEntry] = []
    @State private var nextPage: String?
    @State private var editing: MemoPersonalEdit?
    @State private var pendingChange: MemoPersonalEdit?
    @State private var query = ""
    @State private var results: [MemoEntry] = []
    @State private var readMode: ReadMode?
    @State private var entry: MemoEntry?
    @State private var draft: MemoDraft?
    @State private var notice: String?
    @State private var reviewWorkspace: String?
    @State private var problem: String?
    @State private var confirmDisconnect = false
    @State private var initialVoiceHandled = false
    @State private var startRecording = false
    @State private var voiceControlID = UUID()
    @State private var work: Work? = .restoring
    @State private var task: Task<Void, Never>?
    @State private var ticket = UUID()

    private enum ReadMode { case recent, search }
    private enum Work { case restoring, connecting, reading, fetching, disconnecting, proposing, saving }
    private var client: NiuMemoClient { .shared }
    private var blocked: Bool { !available || captured }
    private var accountBusy: Bool { work == .restoring || work == .connecting || work == .disconnecting || (work == .proposing || work == .saving) }
    private var searchTerm: String { query.trimmingCharacters(in: .whitespacesAndNewlines) }

    var body: some View {
        ChoicePage(title: "NiuMemo Beta") {
            if blocked {
                FlightRow(title: "Stop sharing to open NiuMemo.", icon: "lock").flightCard()
            } else if scene == .active {
                if let problem { status(problem, color: FlightPalette.stop, id: "memo.problem") }
                if let notice { status(notice, color: FlightPalette.detail, id: "memo.notice") }
                if let name = reviewWorkspace { reviewLink(workspaceName: name) }
                if let editing {
                    MemoPersonalForm(edit: Binding(get: { self.editing ?? editing }, set: { self.editing = $0 }),
                                     busy: work == .saving, cancel: { self.editing = nil },
                                     save: { pendingChange = self.editing })
                } else if let entry {
                    detail(entry)
                } else if let draft, let workspace {
                    MemoDraftView(
                        draft: Binding(get: { self.draft ?? draft }, set: { self.draft = $0 }),
                        workspaceName: workspace.name, busy: (work == .proposing || work == .saving),
                        cancel: closeDraft, submit: submit)
                } else if let workspaces {
                    library(workspaces)
                } else if work == .restoring {
                    progress("Checking NiuMemo connection…")
                } else {
                    connection
                }
            }
        }
        .toolbar {
            if let close {
                ToolbarItem(placement: .topBarTrailing) {
                    Button("Done", systemImage: "xmark", action: close)
                        .disabled((work == .proposing || work == .saving)).accessibilityIdentifier("memo.done")
                }
            }
        }
        .privacySensitive()
        .interactiveDismissDisabled((work == .proposing || work == .saving))
        .navigationBarBackButtonHidden((work == .proposing || work == .saving))
        .confirmationDialog(pendingChange?.removing == true ? "Forget this personal memory?" : "Save this personal memory?",
                            isPresented: Binding(get: { pendingChange != nil }, set: { if !$0 { pendingChange = nil } }),
                            titleVisibility: .visible, presenting: pendingChange) { change in
            if change.removing {
                Button("Forget all versions", role: .destructive) { commit(change) }
            } else {
                Button("Confirm save") { commit(change) }
            }
            Button("Cancel", role: .cancel) {}
        } message: { change in
            Text(verbatim: change.title + "\n" + (change.removing ? "All versions will be removed from your active library. Backups may retain copies." : String(change.content.prefix(300))))
        }
        .confirmationDialog("Disconnect NiuMemo?", isPresented: $confirmDisconnect, titleVisibility: .visible) {
            Button("Disconnect", role: .destructive, action: disconnect)
            Button("Cancel", role: .cancel) {}
        } message: {
            Text("This revokes the NiuMemo permissions you granted to NiuDive.")
        }
        .task(id: blocked) {
            if blocked { reset() } else { restore() }
        }
        .onChange(of: scene) { _, next in
            if next == .active {
                if !blocked, work == nil, client.connected { restore() }
            } else {
                initialVoiceHandled = true
                stopSpeech()
                clearRead()
                query = ""
                draft = nil
                editing = nil
                pendingChange = nil
                confirmDisconnect = false
            }
        }
        .onDisappear(perform: reset)
    }

    private var connection: some View {
        VStack(alignment: .leading, spacing: 18) {
            Text("Connect to read memories from your test workspace. You’ll review the Beta terms in your browser. Use synthetic data only.")
                .font(.subheadline).foregroundStyle(FlightPalette.detail)
            if client.connected {
                Button("Retry connection", action: restore).buttonStyle(FlightButton()).disabled(accountBusy)
                disconnectButton
            } else {
                Button(work == .connecting ? "Connecting…" : "Connect NiuMemo") { connect(allowWriting: false) }
                    .buttonStyle(FlightButton()).disabled(accountBusy).accessibilityIdentifier("memo.connect")
            }
        }
    }

    @ViewBuilder private func library(_ workspaces: [MemoWorkspace]) -> some View {
        if workspaces.isEmpty {
            FlightRow(title: "No authorized test workspace", note: "Disconnect, then reconnect to choose a workspace.", icon: "folder")
                .flightCard()
        } else {
            FlightSection(footer: "NiuMemo receives the queries and proposals you submit. Use synthetic data only.") {
                workspaceRow(workspaces)
                if workspace != nil {
                    TextField("Search memories", text: Binding(get: { query }, set: { editQuery($0) }))
                        .textInputAutocapitalization(.never).autocorrectionDisabled()
                        .focused($searchFocused).submitLabel(.search).onSubmit { search() }
                        .padding(.horizontal, 18).frame(minHeight: 54).disabled(accountBusy)
                        .accessibilityIdentifier("memo.query")
                }
            }
            if workspace == nil {
                Text("Choose a workspace to browse or search its approved memories.")
                    .font(.subheadline).foregroundStyle(FlightPalette.detail)
            } else {
                if hasCallDraft { pendingVoiceDraft }
                if let diagnostic, callMemoryEnabled {
                    Text(verbatim: "Last Skydive turn · " + diagnostic + "\nFrom final transcript to dispatch or memory result. Excludes speech and playback.")
                        .font(.footnote).foregroundStyle(FlightPalette.detail).padding(.horizontal, 16)
                }
                Button(searchTerm.isEmpty ? "Browse recent" : "Search", action: search).buttonStyle(FlightButton())
                    .disabled(accountBusy).accessibilityIdentifier("memo.search")
                voiceControls.padding(16).flightCard()
                if !results.isEmpty && readMode == .recent {
                    Button("Test memory playback", systemImage: "speaker.wave.2") {
                        if let workspace { load("", in: workspace, voice: true) }
                    }.buttonStyle(FlightTextButton()).disabled(accountBusy).accessibilityIdentifier("memo.test.playback")
                }
                callMemorySettings
                personalSettings
                memoryList
                if nextPage != nil {
                    Button("More memories", action: more).buttonStyle(FlightTextButton()).disabled(work != nil)
                }
                if client.canWrite {
                    Button("New memory", systemImage: "square.and.pencil") { openDraft() }
                        .buttonStyle(FlightButton(.quiet)).disabled(accountBusy).accessibilityIdentifier("memo.new")
                }
            }
        }
        if work == .restoring { progress("Checking NiuMemo connection…") }
        if !workspaces.isEmpty && !client.canWrite {
            FlightSection(footer: "Read-only by default. Enable proposals to submit a draft for review.") {
                Button {
                    connect(allowWriting: true)
                } label: {
                    FlightRow(title: work == .connecting ? "Connecting…" : "Enable proposals", icon: "square.and.pencil") { RowArrow(leaves: true) }
                }
                .buttonStyle(RowButton()).disabled(accountBusy).accessibilityIdentifier("memo.enable.write")
            }
        }
        disconnectButton
    }

    private var callMemorySettings: some View {
        VStack(alignment: .leading, spacing: 16) {
            FlightSection(footer: "Works in every call mode. Changing workspaces or reauthorizing turns this off.") {
                callSwitch("Use NiuMemo during calls", icon: "books.vertical", id: "memo.call.enabled", value: callMemoryEnabled) {
                    setCallMemory($0, sharePreferences: false)
                }
            }
            VStack(alignment: .leading, spacing: 8) {
                Text("Your iPhone transcribes speech on-device and sends relevant searches to NiuMemo. Memory replies play aloud with the call mic muted.")
                if brain == .skydive {
                    Text("Skydive receives ordinary commands as text and still sees your shared screen. You can also tap Ask NiuMemo during a call.")
                }
                Text("Choose the language you speak. Ask “What do you remember about me?” or “读一下我的记忆”. If nothing matches, check the workspace above.")
            }
                .font(.footnote).foregroundStyle(FlightPalette.detail).padding(.horizontal, 18)
            if callMemoryEnabled {
                FlightSection(footer: "Try “Pick my seat” or “帮我选座”. Preview a saved choice privately. This never books or pays.") {
                    callSwitch("Preview my seat on iPhone", icon: "airplane", id: "memo.call.local", value: localChoices) {
                        setCallMemory(true, sharePreferences: callPreferencesEnabled, choices: $0)
                    }
                }
            }
            if callMemoryEnabled && localChoices {
                VStack(alignment: .leading, spacing: 9) {
                    Button("Preview my seat", systemImage: "airplane.seat.class.economy", action: previewSeat)
                        .buttonStyle(FlightTextButton()).disabled(work != nil)
                    if let seatPreview {
                        Picker("This preview only", selection: Binding(get: { self.seatPreview ?? seatPreview }, set: { self.seatPreview = $0 })) {
                            Text("Window").tag("window")
                            Text("Aisle").tag("aisle")
                        }.pickerStyle(.segmented)
                        Text("Changes here apply to this preview only. Nothing is booked.")
                            .font(.footnote).foregroundStyle(FlightPalette.detail)
                    }
                }.padding(.horizontal, 16)
            }
            if callMemoryEnabled && brain != .skydive {
                FlightSection(footer: "Share a relevant seat or coffee preference with your selected AI, which may be a remote provider.") {
                    callSwitch("Use preferences for tasks", icon: "wand.and.stars", id: "memo.call.preferences", value: callPreferencesEnabled) {
                        setCallMemory(true, sharePreferences: $0)
                    }
                }
            }
        }
        .disabled(accountBusy || confirmDisconnect)
    }

    @ViewBuilder private var personalSettings: some View {
        if client.canPersonal {
            FlightSection(title: "Personal memories", footer: "Only you in this workspace. To save in a call, say “Remember I prefer a window seat” or “记住蓝鲸项目进度是已完成初稿”. Confirm after hearing the preview. Use test data only.") {
                callSwitch("Show personal only", icon: "person.crop.circle", id: "memo.personal.only", value: onlyPersonal) {
                    onlyPersonal = $0
                    search()
                }
                Button {
                    stopSpeech()
                    editing = .init(kind: "project", key: "", title: "", content: "", state: "open")
                } label: {
                    FlightRow(title: "Add a personal record", icon: "plus.circle") { RowArrow() }
                }.buttonStyle(RowButton()).accessibilityIdentifier("memo.personal.new")
            }.disabled(accountBusy)
        } else {
            FlightSection(footer: "Optional. Save and update private preferences, project progress and decisions with your confirmation. Reconnect and turn call memory back on after granting access.") {
                Button { connect(allowWriting: client.canWrite, personal: true) } label: {
                    FlightRow(title: "Enable personal memories", icon: "person.badge.plus") { RowArrow(leaves: true) }
                }.buttonStyle(RowButton()).disabled(accountBusy).accessibilityIdentifier("memo.personal.enable")
            }
        }
    }

    private func callSwitch(_ title: LocalizedStringKey, icon: String, id: String, value: Bool,
                            set: @escaping @MainActor @Sendable (Bool) -> Void) -> some View {
        FlightRow(title: title, icon: icon) {
            Toggle(title, isOn: Binding(get: { value }, set: set)).labelsHidden().tint(FlightPalette.good)
                .accessibilityIdentifier(id)
        }
    }

    private var pendingVoiceDraft: some View {
        FlightSection(footer: "Review within 15 minutes of dictating. Locking your iPhone, leaving this workspace or disabling call memory discards the unsent draft.") {
            Button(action: reviewCallDraft) {
                FlightRow(title: "Review voice draft", icon: "square.and.pencil") { RowArrow() }
            }
            .buttonStyle(RowButton()).accessibilityIdentifier("memo.call.draft.review")
            Button(role: .destructive, action: discardCallDraft) {
                FlightRow(title: "Discard voice draft", icon: "trash").foregroundStyle(FlightPalette.stop)
            }
            .buttonStyle(RowButton()).accessibilityIdentifier("memo.call.draft.discard")
        }
        .disabled(accountBusy || confirmDisconnect)
    }

    private var voiceControls: some View {
        let current = voiceControlID
        return MemoVoiceControls(autoStart: startRecording) { intent in
            guard current == voiceControlID, !confirmDisconnect else { return }
            voiceIntent(intent)
        }
        .id(current).disabled(accountBusy || work == .fetching || confirmDisconnect)
    }

    @ViewBuilder private func workspaceRow(_ workspaces: [MemoWorkspace]) -> some View {
        if let only = workspaces.first, workspaces.count == 1 {
            FlightRow(title: "Test workspace", icon: "folder") {
                Text(verbatim: only.name).foregroundStyle(FlightPalette.detail).lineLimit(1)
            }
            .accessibilityElement(children: .combine).accessibilityIdentifier("memo.workspace")
        } else {
            Menu {
                ForEach(workspaces) { option in
                    Button { select(option) } label: {
                        Label {
                            Text(verbatim: "\(option.name) (\(option.slug))")
                        } icon: {
                            if option.id == workspace?.id { Image(systemName: "checkmark") }
                        }
                    }
                }
            } label: {
                FlightRow(title: "Test workspace", icon: "folder") {
                    HStack(spacing: 8) {
                        Text(verbatim: workspace?.name ?? "Choose").lineLimit(1)
                        Image(systemName: "chevron.up.chevron.down").font(.footnote).accessibilityHidden(true)
                    }
                    .foregroundStyle(FlightPalette.detail)
                }
            }
            .buttonStyle(RowButton()).disabled(accountBusy).accessibilityIdentifier("memo.workspace")
        }
    }

    @ViewBuilder private var memoryList: some View {
        if work == .fetching {
            progress("Opening memory…")
        } else if work == .reading {
            progress(readMode == .recent ? "Loading approved memories…" : "Searching…")
        } else if let readMode {
            if results.isEmpty {
                if readMode == .recent {
                    FlightRow(title: "No approved memories yet", note: "New proposals appear here after they’re approved.", icon: "books.vertical")
                        .flightCard()
                } else {
                    FlightRow(title: "No matches", note: "Try different words or clear the query to browse recent memories.", icon: "magnifyingglass")
                        .flightCard()
                }
            } else {
                FlightSection(title: readMode == .recent ? "Recent approved memories" : "Search results") {
                    ForEach(results) { result in memoryRow(result) }
                }
            }
        }
    }

    private func memoryRow(_ result: MemoEntry) -> some View {
        Button { open(result) } label: {
            VStack(alignment: .leading, spacing: 4) {
                Text(verbatim: result.title).font(.body).foregroundStyle(FlightPalette.ink)
                flags(result)
            }
            .frame(maxWidth: .infinity, alignment: .leading).frame(minHeight: 29)
            .padding(.horizontal, 18).padding(.vertical, 12).contentShape(Rectangle())
        }
        .buttonStyle(RowButton())
        .disabled(accountBusy).accessibilityIdentifier("memo.result")
    }

    private func detail(_ entry: MemoEntry) -> some View {
        VStack(alignment: .leading, spacing: 18) {
            Button("Back to memories", systemImage: "chevron.left") { self.entry = nil; history = [] }
                .buttonStyle(FlightTextButton()).accessibilityIdentifier("memo.search.back")
            VStack(alignment: .leading, spacing: 10) {
                Text(verbatim: entry.title).font(.title3.bold()).accessibilityAddTraits(.isHeader)
                flags(entry)
                Text(verbatim: entry.content).font(.body).accessibilityIdentifier("memo.content")
            }
            .frame(maxWidth: .infinity, alignment: .leading).padding(18).flightCard()
            if entry.isPersonal, let key = entry.key, let kind = entry.kind, client.canPersonal {
                let edit = MemoPersonalEdit(kind: kind, key: key, title: entry.title, content: entry.content,
                                            state: entry.state, replacing: entry)
                Button("Update record", systemImage: "pencil") { editing = edit }.buttonStyle(FlightButton()).disabled(accountBusy)
                Button("Forget this record", role: .destructive) {
                    var deletion = edit
                    deletion.removing = true
                    pendingChange = deletion
                }.disabled(accountBusy)
                if history.count > 1 {
                    Text("Previous versions · most recent first").font(.headline)
                    ForEach(history.dropFirst(), id: \.version) { row in
                        VStack(alignment: .leading) {
                            flags(row)
                            Text(verbatim: row.content)
                        }.frame(maxWidth: .infinity, alignment: .leading).padding(16).flightCard()
                    }
                }
            }
        }
    }

    @ViewBuilder private func flags(_ entry: MemoEntry) -> some View {
        if let kind = entry.kind {
            Text(verbatim: (["Personal", kind, entry.state, entry.updatedAt.map { String($0.prefix(10)) }].compactMap { $0 }).joined(separator: " · "))
                .font(.caption).foregroundStyle(FlightPalette.detail)
        }
        if entry.stale || entry.disputed {
            Text(entry.stale && entry.disputed ? "Stale and disputed" : entry.stale ? "Stale" : "Disputed")
                .font(.footnote).foregroundStyle(FlightPalette.detail)
        }
    }

    private var disconnectButton: some View {
        FlightSection {
            Button(role: .destructive) {
                stopSpeech()
                confirmDisconnect = true
            } label: {
                FlightRow(title: work == .disconnecting ? "Disconnecting…" : "Disconnect NiuMemo", icon: "rectangle.portrait.and.arrow.right")
                    .foregroundStyle(FlightPalette.stop)
            }
            .buttonStyle(RowButton()).disabled(accountBusy).accessibilityIdentifier("memo.disconnect")
        }
    }

    private func progress(_ title: LocalizedStringKey) -> some View {
        ProgressView(title).font(.subheadline).foregroundStyle(FlightPalette.detail)
            .frame(maxWidth: .infinity, alignment: .leading).padding(18).flightCard()
    }

    private func status(_ value: String, color: Color, id: String) -> some View {
        Text(verbatim: value).font(.subheadline).foregroundStyle(color).accessibilityIdentifier(id)
    }

    @ViewBuilder private func reviewLink(workspaceName: String) -> some View {
        if let url = client.reviewURL {
            VStack(alignment: .leading, spacing: 4) {
                Link(destination: url) { Label("Review in NiuMemo", systemImage: "arrow.up.right") }
                    .buttonStyle(FlightTextButton()).accessibilityIdentifier("memo.review.web")
                Text("Choose \(workspaceName) in the browser.")
                    .font(.footnote).foregroundStyle(FlightPalette.detail)
            }
        }
    }

    private func select(_ workspace: MemoWorkspace) {
        guard !blocked, scene == .active, !accountBusy else { return }
        do {
            try client.selectWorkspace(workspace)
        } catch {
            problem = error.localizedDescription
            return
        }
        query = ""
        self.workspace = workspace
        syncCallMemory()
        load("", in: workspace)
    }

    private func editQuery(_ value: String) {
        guard query != value else { return }
        stopSpeech()
        clearRead()
        problem = nil
        notice = nil
        reviewWorkspace = nil
        query = value
    }

    private func restore() {
        stopSpeech()
        clearRead()
        let initialRequest = startVoice && !initialVoiceHandled && scene == .active
        initialVoiceHandled = true
        let voiceID = voiceControlID
        request(.restoring, operation: { try await client.restore() }) {
            let startHere = initialRequest && voiceControlID == voiceID && scene == .active && !blocked
            showWorkspaces($0, launchVoice: startHere)
        }
    }

    private func connect(allowWriting: Bool, personal: Bool = false) {
        guard scene == .active, !accountBusy else { return }
        stopSpeech()
        initialVoiceHandled = true
        clearRead()
        request(.connecting, operation: { try await client.connect(allowWriting: allowWriting, personal: personal) }) {
            showWorkspaces($0)
            if personal { notice = client.canPersonal ? "Personal access granted. Turn on call memory to use it during calls." : "Personal access wasn’t granted." }
            if allowWriting && !client.canWrite { notice = "Proposal access was not granted. You can still read memories." }
        }
    }

    private func showWorkspaces(_ workspaces: [MemoWorkspace]?, launchVoice: Bool = false) {
        self.workspaces = workspaces
        workspace = workspaces.flatMap { client.preferredWorkspace(in: $0) }
        query = ""
        if let workspace, scene == .active {
            load("", in: workspace)
            startRecording = launchVoice
            do {
                try client.selectWorkspace(workspace)
            } catch {
                problem = "Couldn’t remember this workspace on your iPhone."
            }
        }
        syncCallMemory()
    }

    private func syncCallMemory() {
        callMemoryEnabled = workspace.map { $0.id == client.callWorkspaceID } ?? false
        callPreferencesEnabled = callMemoryEnabled && client.sharePreferences
        seatPreview = nil
        localChoices = callMemoryEnabled && client.localChoices
        diagnostic = callMemoryEnabled ? client.lastTurnDiagnostic : nil
        if !client.canPersonal { onlyPersonal = false }
        hasCallDraft = callMemoryEnabled && client.canWrite && client.pendingCallDraft != nil
    }

    private func setCallMemory(_ enabled: Bool, sharePreferences: Bool, choices: Bool? = nil) {
        guard !blocked, scene == .active, !accountBusy, let workspace else { return }
        do {
            try client.setCallMemory(enabled, in: workspace, sharePreferences: sharePreferences, localChoices: choices ?? localChoices)
            problem = nil
        } catch {
            problem = error.localizedDescription
        }
        syncCallMemory()
    }

    private func reviewCallDraft() {
        guard !blocked, scene == .active, !accountBusy, client.canWrite,
              let workspace, workspace.id == client.callWorkspaceID,
              let words = client.pendingCallDraft else { syncCallMemory(); return }
        discardCallDraft()
        openDraft(words)
    }

    private func discardCallDraft() {
        guard !blocked, scene == .active, !accountBusy,
              let workspace, workspace.id == client.callWorkspaceID else { syncCallMemory(); return }
        client.discardCallDraft()
        syncCallMemory()
    }

    private func search() {
        guard scene == .active, !accountBusy, let workspace else { return }
        load(searchTerm, in: workspace)
    }

    private func load(_ term: String, in workspace: MemoWorkspace, voice: Bool = false) {
        stopSpeech()
        searchFocused = false
        clearRead()
        let mode: ReadMode = term.isEmpty ? .recent : .search
        readMode = mode
        let filter = MemoSearchFilter(personalOnly: onlyPersonal)
        if voice {
            request(.reading, operation: {
                if term.isEmpty { return try await client.search("", in: workspace, voice: filter) }
                return try await client.recall(term, in: workspace, voice: filter)
            }) { found in
                results = found
                if scene == .active, !blocked { MemoSpeech.sayMatches(found, question: term) }
            }
        } else {
            request(.reading, operation: {
                try await client.searchPage(term, in: workspace, voice: filter)
            }) { page in
                results = page.memories
                nextPage = page.nextCursor
            }
        }
    }

    private func previewSeat() {
        guard let workspace, !blocked, scene == .active, localChoices, work == nil else { return }
        stopSpeech()
        seatPreview = nil
        request(.fetching, operation: { try await client.seatPreview(in: workspace) }) { choice in
            guard scene == .active, !blocked, client.localChoices else { return }
            seatPreview = choice
            if choice == nil { notice = "No single current seat preference. Try saving one in a call." }
        }
    }

    private func more() {
        guard let workspace, let cursor = nextPage, scene == .active, !blocked, work == nil else { return }
        request(.reading, operation: {
            try await client.searchPage(searchTerm, in: workspace, voice: .init(personalOnly: onlyPersonal), cursor: cursor)
        }) { page in
            let existing = Set(results.map(\.id))
            results += page.memories.filter { !existing.contains($0.id) }
            nextPage = page.nextCursor
        }
    }

    private func voiceIntent(_ intent: MemoVoiceIntent) {
        guard !blocked, scene == .active, !accountBusy, let workspace else { return }
        startRecording = false
        switch intent {
        case .search(let question):
            query = question
            load(question, in: workspace, voice: true)
        case .remember(let words):
            guard client.canWrite else {
                notice = "Enable proposals, then dictate the memory again."
                MemoSpeech.say("Enable proposals first. Then use the microphone again.")
                return
            }
            openDraft(words)
        }
    }

    private func stopSpeech() {
        startRecording = false
        voiceControlID = UUID()
        MemoSpeech.stop()
    }

    private func open(_ row: MemoEntry) {
        guard scene == .active, !accountBusy, let workspace, !blocked else { return }
        stopSpeech()
        if row.isPersonal, let kind = row.kind, let key = row.key {
            let filter = MemoSearchFilter(kind: kind, personalOnly: true, key: key, historyId: row.id)
            request(.fetching, operation: {
                try await client.search("", in: workspace, voice: filter)
            }) { revisions in
                guard let latest = revisions.first, latest.id == row.id, revisions.allSatisfy({ $0.id == row.id }) else {
                    clearResults()
                    problem = "Record unavailable. Refresh your library."
                    return
                }
                entry = latest
                history = revisions
            }
        } else {
            request(.fetching, operation: { try await client.get(row.id, in: workspace) }) { entry = $0 }
        }
    }

    private func commit(_ change: MemoPersonalEdit) {
        guard !accountBusy, !blocked, client.canPersonal, scene == .active, let workspace else { return }
        pendingChange = nil
        request(.saving, operation: { try await client.commitConfirmed(change, in: workspace) }) { applied in
            editing = nil
            clearResults()
            if !applied {
                problem = "This record already exists or changed. Refresh it before editing."
                return
            }
            query = ""
            onlyPersonal = true
            load("", in: workspace)
            notice = change.removing ? "Personal record removed." : "Personal record saved."
        }
    }

    private func openDraft(_ words: String = "") {
        stopSpeech()
        clearRead()
        notice = nil
        reviewWorkspace = nil
        guard !MemoVoiceIntent.sensitive(words) else {
            problem = "Keep passwords, credentials and other sensitive information out of NiuMemo."
            return
        }
        problem = nil
        let title = words.split(whereSeparator: \.isWhitespace).prefix(7).joined(separator: " ")
        draft = MemoDraft(title: String(title.prefix(80)), content: words)
    }

    private func closeDraft() {
        draft = nil
        notice = nil
        problem = nil
        if let workspace { load(searchTerm, in: workspace) }
    }

    private func submit() {
        guard !blocked, scene == .active, !accountBusy, client.canWrite, let workspace, let draft,
              draft.reviewing, draft.valid else { return }
        request(.proposing, operation: {
            try await client.propose(title: draft.checkedTitle, content: draft.checkedContent, in: workspace)
        }) { result in
            self.draft = nil
            query = ""
            if scene == .active { load("", in: workspace) }
            switch result {
            case .pending:
                notice = "Proposal submitted. Your memory will appear after approval."
                reviewWorkspace = workspace.name
            case .duplicate: notice = "A matching memory or proposal already exists."
            case .needsReview:
                notice = "A similar memory needs review in NiuMemo. The approved library has not changed."
                reviewWorkspace = workspace.name
            }
        }
    }

    private func disconnect() {
        guard scene == .active else { return }
        stopSpeech()
        clearRead()
        draft = nil
        query = ""
        request(.disconnecting, operation: { try await client.revoke() }) { showWorkspaces(nil) }
    }

    private func clearRead() {
        if work == .reading || work == .fetching { cancelRequest() }
        clearResults()
    }

    private func clearResults() {
        results = []
        history = []
        seatPreview = nil
        nextPage = nil
        readMode = nil
        entry = nil
    }

    private func reset() {
        initialVoiceHandled = true
        stopSpeech()
        cancelRequest()
        clearResults()
        showWorkspaces(nil)
        searchFocused = false
        draft = nil
        editing = nil
        pendingChange = nil
        confirmDisconnect = false
        notice = nil
        reviewWorkspace = nil
        problem = nil
    }

    private func cancelRequest() {
        ticket = UUID()
        task?.cancel()
        task = nil
        work = nil
    }

    private func request<Value>(_ next: Work, operation: @escaping @MainActor () async throws -> Value, receive: @escaping @MainActor (Value) -> Void) {
        guard !blocked else { return }
        cancelRequest()
        let current = ticket
        work = next
        problem = nil
        notice = nil
        reviewWorkspace = nil
        task = Task {
            defer {
                if ticket == current { task = nil; work = nil }
            }
            do {
                let value = try await operation()
                guard ticket == current, !Task.isCancelled else { return }
                task = nil
                work = nil
                receive(value)
            } catch is CancellationError {
                return
            } catch {
                guard ticket == current, !Task.isCancelled else { return }
                if !client.connected {
                    clearResults()
                    showWorkspaces(nil)
                    draft = nil
                }
                if next == .reading || next == .fetching || next == .saving { clearResults() }
                if next == .saving {
                    editing = nil
                    problem = "Couldn’t verify the change. Refresh and check the record before retrying."
                    return
                }
                problem = next == .proposing && client.connected
                    ? "Couldn’t confirm submission. Check the NiuMemo review queue before sending the proposal again."
                    : error.localizedDescription
            }
        }
    }
}

private struct MemoDraft {
    var title: String
    var content: String
    var reviewing = false
    var checkedTitle: String { title.trimmingCharacters(in: .whitespacesAndNewlines) }
    var checkedContent: String { content.trimmingCharacters(in: .whitespacesAndNewlines) }
    var tooLong: Bool { checkedTitle.utf16.count > 200 || checkedContent.utf16.count > 20_000 }
    var valid: Bool { !checkedTitle.isEmpty && !checkedContent.isEmpty && !tooLong }
}

private struct MemoDraftView: View {
    @Binding var draft: MemoDraft
    let workspaceName: String
    let busy: Bool
    let cancel: () -> Void
    let submit: () -> Void
    @FocusState private var focus: Field?
    private enum Field { case title, content }

    var body: some View {
        VStack(alignment: .leading, spacing: 18) {
            if draft.reviewing {
                FlightSection(title: "Review proposal", footer: "The memory will appear in the library after approval.") {
                    FlightRow(title: "Test workspace", icon: "folder") {
                        Text(verbatim: workspaceName).foregroundStyle(FlightPalette.detail)
                    }
                    VStack(alignment: .leading, spacing: 8) {
                        Text(verbatim: draft.checkedTitle).font(.headline)
                        Text(verbatim: draft.checkedContent)
                    }
                    .frame(maxWidth: .infinity, alignment: .leading).padding(18)
                    .accessibilityIdentifier("memo.draft.preview")
                }
                Button(busy ? "Submitting…" : "Submit proposal", action: submit)
                    .buttonStyle(FlightButton()).disabled(busy).accessibilityIdentifier("memo.draft.submit")
                Button("Edit draft") { draft.reviewing = false }
                    .buttonStyle(FlightTextButton()).disabled(busy).accessibilityIdentifier("memo.draft.edit")
            } else {
                FlightSection(title: "New memory", footer: "Use synthetic data only. Keep personal information, passwords and API keys out of memories.") {
                    TextField("Title", text: $draft.title).focused($focus, equals: .title)
                        .padding(.horizontal, 18).frame(minHeight: 54).accessibilityIdentifier("memo.draft.title")
                    VStack(alignment: .leading, spacing: 2) {
                        Text("Memory").font(.subheadline.weight(.medium)).foregroundStyle(FlightPalette.detail)
                        TextEditor(text: $draft.content).focused($focus, equals: .content).frame(minHeight: 130)
                            .accessibilityLabel("Memory").accessibilityIdentifier("memo.draft.content")
                    }
                    .padding(.horizontal, 18).padding(.vertical, 10)
                }
                if draft.tooLong {
                    Text("Keep the title to 200 characters and the memory to 20,000 characters.")
                        .font(.footnote).foregroundStyle(FlightPalette.stop)
                }
                Button("Review proposal") { focus = nil; draft.reviewing = true }
                    .buttonStyle(FlightButton()).disabled(!draft.valid).accessibilityIdentifier("memo.draft.review")
            }
            Button("Discard draft", role: .destructive, action: cancel)
                .buttonStyle(FlightTextButton(color: FlightPalette.stop)).disabled(busy)
        }
    }
}

@MainActor private struct MemoPersonalForm: View {
    @Binding var edit: MemoPersonalEdit
    let busy: Bool
    let cancel: () -> Void
    let save: () -> Void

    private var progress: Bool { ["task", "project"].contains(edit.kind) }
    private var valid: Bool {
        for value in [edit.title, edit.content] {
            guard !value.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty,
                  !MemoVoiceIntent.sensitive(value) else { return false }
        }
        return edit.title.count <= 120 && edit.content.count <= 280
    }
    var body: some View {
        VStack(alignment: .leading, spacing: 18) {
            FlightSection(title: "Personal record", footer: "Use test data only. Choose a unique title. Keep notes under 280 characters. Never enter credentials.") {
                Picker("Type", selection: $edit.kind) {
                    Text("Project").tag("project")
                    Text("Task").tag("task")
                    Text("Decision").tag("decision")
                    Text("Preference").tag("preference")
                    Text("Note").tag("note")
                }.disabled(edit.replacing != nil).padding(.horizontal, 18)
                TextField("Title", text: $edit.title).padding(.horizontal, 18).frame(minHeight: 44)
                    .disabled(edit.replacing != nil).accessibilityIdentifier("memo.personal.title")
                TextField("Progress, next step or decision", text: $edit.content, axis: .vertical)
                    .lineLimit(3...8).padding(18).accessibilityIdentifier("memo.personal.content")
                if progress {
                    Picker("Status", selection: Binding(get: { edit.state ?? "open" }, set: { edit.state = $0 })) {
                        Text("Open").tag("open")
                        Text("Done").tag("done")
                        Text("Cancelled").tag("cancelled")
                        Text("Outcome unknown").tag("unknown")
                    }.padding(.horizontal, 18)
                }
            }
            Button("Review change") {
                if edit.replacing == nil {
                    edit.title = edit.title.trimmingCharacters(in: .whitespacesAndNewlines)
                    edit.key = MemoPersonalEdit.canonical(edit.title)
                }
                edit.state = progress ? edit.state ?? "open" : nil
                save()
            }.buttonStyle(FlightButton()).disabled(!valid || busy)
            Button("Cancel", action: cancel).buttonStyle(FlightTextButton()).disabled(busy)
        }
    }
}
