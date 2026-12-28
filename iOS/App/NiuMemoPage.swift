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
    private enum Work { case restoring, connecting, reading, fetching, disconnecting, proposing }
    private var client: NiuMemoClient { .shared }
    private var blocked: Bool { !available || captured }
    private var accountBusy: Bool { work == .restoring || work == .connecting || work == .disconnecting || work == .proposing }
    private var searchTerm: String { query.trimmingCharacters(in: .whitespacesAndNewlines) }

    var body: some View {
        ChoicePage(title: "NiuMemo Beta") {
            if blocked {
                FlightRow(title: "Stop sharing to open NiuMemo.", icon: "lock").flightCard()
            } else if scene == .active {
                if let problem { status(problem, color: FlightPalette.stop, id: "memo.problem") }
                if let notice { status(notice, color: FlightPalette.detail, id: "memo.notice") }
                if let name = reviewWorkspace { reviewLink(workspaceName: name) }
                if let entry {
                    detail(entry)
                } else if let draft, let workspace {
                    MemoDraftView(
                        draft: Binding(get: { self.draft ?? draft }, set: { self.draft = $0 }),
                        workspaceName: workspace.name, busy: work == .proposing,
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
                        .disabled(work == .proposing).accessibilityIdentifier("memo.done")
                }
            }
        }
        .privacySensitive()
        .interactiveDismissDisabled(work == .proposing)
        .navigationBarBackButtonHidden(work == .proposing)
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
                Button(searchTerm.isEmpty ? "Browse recent" : "Search", action: search).buttonStyle(FlightButton())
                    .disabled(accountBusy).accessibilityIdentifier("memo.search")
                voiceControls.padding(16).flightCard()
                callMemorySettings
                memoryList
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
                Text("Choose your speech language above. To test it during a call, ask “Can you access my memories?”")
            }
                .font(.footnote).foregroundStyle(FlightPalette.detail).padding(.horizontal, 18)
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
        Button { open(result.id) } label: {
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
            Button("Back to memories", systemImage: "chevron.left") { self.entry = nil }
                .buttonStyle(FlightTextButton()).accessibilityIdentifier("memo.search.back")
            VStack(alignment: .leading, spacing: 10) {
                Text(verbatim: entry.title).font(.title3.bold()).accessibilityAddTraits(.isHeader)
                flags(entry)
                Text(verbatim: entry.content).font(.body).accessibilityIdentifier("memo.content")
            }
            .frame(maxWidth: .infinity, alignment: .leading).padding(18).flightCard()
        }
    }

    @ViewBuilder private func flags(_ entry: MemoEntry) -> some View {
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

    private func connect(allowWriting: Bool) {
        guard scene == .active, !accountBusy else { return }
        stopSpeech()
        initialVoiceHandled = true
        clearRead()
        request(.connecting, operation: { try await client.connect(allowWriting: allowWriting) }) {
            showWorkspaces($0)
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
        hasCallDraft = callMemoryEnabled && client.canWrite && client.pendingCallDraft != nil
    }

    private func setCallMemory(_ enabled: Bool, sharePreferences: Bool) {
        guard !blocked, scene == .active, !accountBusy, let workspace else { return }
        do {
            try client.setCallMemory(enabled, in: workspace, sharePreferences: sharePreferences)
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
        request(.reading, operation: {
            if voice { return try await client.recall(term, in: workspace) }
            return try await client.search(term, in: workspace)
        }) { found in
            results = found
            if voice, scene == .active, !blocked { MemoSpeech.sayMatches(found, question: term) }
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

    private func open(_ id: UUID) {
        guard scene == .active, !accountBusy, let workspace else { return }
        stopSpeech()
        request(.fetching, operation: { try await client.get(id, in: workspace) }) { entry = $0 }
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
                if next == .reading { clearResults() }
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
