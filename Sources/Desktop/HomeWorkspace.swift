import SwiftUI
import ChatCore

struct HomeWorkspace: View {
    @ObservedObject var chat: ChatModel
    @Binding var panel: ActionPanel?
    @Binding var deletion: Conversation?
    let newChat: UUID
    @State private var expanded = false
    @State private var expandedScope: AssistantContext?
    @State private var choices: [AssistantContext?: UUID] = [:]
    @State private var drafts: [String: String] = [:]
    @State private var optedIn = Set<String>()
    @State private var draftModes: [String: Mode] = [:]
    @State private var library = false
    @State private var reportID: String?
    @State private var noteID: UUID?
    @State private var line: Int?
    @State private var snapshot = ActivitySnapshot()
    @State private var assistant = true
    @State private var reading: ReadingTarget?

    private enum Tone {
        static let canvas = Color(red: 0.964, green: 0.961, blue: 0.937)
        static let sidebar = Color(red: 0.919, green: 0.933, blue: 0.900)
        static let panel = Color(red: 0.944, green: 0.950, blue: 0.922)
        static let paper = Color(red: 0.989, green: 0.987, blue: 0.963)
        static let edge = Color(red: 0.839, green: 0.865, blue: 0.827)
        static let ink = Color(red: 0.13, green: 0.20, blue: 0.16)
        static let secondary = Color(red: 0.33, green: 0.39, blue: 0.34)
        static let accent = Color(red: 0.19, green: 0.36, blue: 0.28)
        static let mint = Color(red: 0.879, green: 0.930, blue: 0.860)
        static let amber = Color(red: 0.971, green: 0.919, blue: 0.813)
        static let ochre = Color(red: 0.44, green: 0.28, blue: 0.12)
    }

    private func navigation(_ name: String, icon: String, selected: Bool,
                            action: @escaping () -> Void) -> some View {
        Button(action: action) {
            Label(name, systemImage: icon)
                .font(.system(size: 13, weight: selected ? .semibold : .medium))
                .frame(maxWidth: .infinity, alignment: .leading)
                .padding(.vertical, 9).padding(.horizontal, 10)
                .background(selected ? Tone.mint : .clear, in: .rect(cornerRadius: 7))
                .contentShape(Rectangle())
        }.buttonStyle(.plain)
            .accessibilityAddTraits(selected ? .isSelected : [])
    }

    private func heading(_ title: String, subtitle: String) -> some View {
        VStack(alignment: .leading, spacing: 8) {
            Text(verbatim: title).font(.system(size: 42, weight: .regular, design: .serif))
                .accessibilityAddTraits(.isHeader)
                .fixedSize(horizontal: false, vertical: true)
            Text(verbatim: subtitle).font(.system(size: 14)).foregroundStyle(Tone.secondary)
        }.padding(.bottom, 3)
    }

    private func section<Content: View>(_ title: String, @ViewBuilder content: () -> Content) -> some View {
        VStack(alignment: .leading, spacing: 10) {
            Text(title).font(.system(size: 15, weight: .semibold)).accessibilityAddTraits(.isHeader)
            content()
        }.frame(maxWidth: .infinity, alignment: .leading)
    }

    private func item(_ title: String, subtitle: String, icon: String, color: Color, iconColor: Color,
                      button: String, action: @escaping () -> Void) -> some View {
        HStack(spacing: 13) {
            symbol(icon, background: color, foreground: iconColor)
            VStack(alignment: .leading, spacing: 5) {
                Text(title).font(.system(size: 14, weight: .semibold))
                Text(verbatim: subtitle).font(.system(size: 12)).foregroundStyle(Tone.secondary)
                    .fixedSize(horizontal: false, vertical: true)
            }
            Spacer(minLength: 7)
            Button(button, action: action).buttonStyle(.bordered)
                .font(.system(size: 12, weight: .medium))
                .fixedSize()
        }.padding(14).frame(maxWidth: .infinity, alignment: .leading)
            .background(Tone.paper, in: .rect(cornerRadius: 12))
            .overlay(RoundedRectangle(cornerRadius: 12).strokeBorder(Tone.edge))
    }

    private func symbol(_ name: String, background: Color, foreground: Color) -> some View {
        Image(systemName: name).font(.system(size: 15, weight: .medium))
            .foregroundStyle(foreground).frame(width: 36, height: 36)
            .background(background, in: .rect(cornerRadius: 9))
            .accessibilityHidden(true)
    }
    private var notes: [KnowledgeSource] { chat.sources.filter { $0.kind == .note } }
    private var entry: ActivityReport? { snapshot.reports.first { $0.id == reportID } }
    private var note: KnowledgeSource? { notes.first { $0.id == noteID } }
    private var context: AssistantContext? {
        if let noteID { return .note(noteID) }
        if let reportID { return .digest(reportID) }
        return nil
    }

    private func browse(_ all: Bool) {
        expanded = false
        library = all
        noteID = nil
        reportID = nil
    }

    var body: some View {
        HStack(spacing: 0) {
            sidebar
            Divider()
            ZStack {
                HStack(spacing: 0) {
                    page
                    if assistant && !expanded {
                        Divider()
                        conversation.frame(width: 322).background(Tone.panel)
                    }
                }.opacity(expanded ? 0 : 1).allowsHitTesting(!expanded).accessibilityHidden(expanded)
                if expanded { chatRoom }
            }
        }.background(Tone.canvas).foregroundStyle(Tone.ink).tint(Tone.accent)
            .environment(\.colorScheme, .light)
            .sheet(isPresented: $chat.settings) { Preferences(initial: provider, chat: chat) }
            .sheet(item: $reading) { DocumentReader(chat: chat, target: $0) }
            .onChange(of: chat.filesToAsk) { _, files in
                guard let files, !files.isEmpty else { return }
                expandedScope = .library(files)
                choices[.library(files)] = UUID()
                expanded = true
                chat.filesToAsk = nil
            }
            .onChange(of: newChat) {
                expandedScope = nil
                expanded = true
                choices[nil] = UUID()
            }
            .onChange(of: canAttach) {
                if !canAttach { optedIn.remove(draftKey) }
            }
            .onChange(of: chat.chats.map(\.id)) { before, after in
                for removed in Set(before).subtracting(after) {
                    drafts[removed.uuidString] = nil
                    draftModes[removed.uuidString] = nil
                    optedIn.remove(removed.uuidString)
                }
            }
            .task(id: chat.digest?.id) {
                repeat {
                    let status = chat.digest?.status
                    snapshot = .read(chat)
                    guard status == .running || status == .starting else { return }
                    do { try await Task.sleep(for: .seconds(2)) } catch { return }
                } while !Task.isCancelled
            }
    }

    private var page: some View {
            VStack(spacing: 0) {
                HStack {
                    if context != nil {
                        Button {
                            if noteID != nil { noteID = nil } else { reportID = nil }
                        } label: { Label("Back", systemImage: "chevron.left") }
                    }
                    Text(library ? "My workspace" : "Home").fontWeight(.semibold)
                    Spacer()
                    Button { assistant.toggle() } label: {
                        Label(assistant ? "Hide assistant" : "Show assistant", systemImage: "sidebar.right")
                    }
                }.buttonStyle(.plain).padding(18)
                Divider()
                ScrollView {
                    VStack(alignment: .leading, spacing: 24) {
                        if chat.busy && !assistant {
                            Button("Running in background · Show assistant") { assistant = true }
                        }
                        if chat.unsaved && !assistant {
                            Button("Reply unsaved · Retry save") { chat.retrySave() }
                        }
                        if !assistant, let error = chat.error { Text(verbatim: error).foregroundStyle(Tone.ochre) }
                        if snapshot.reportError { Text("Some results could not be verified.") }
                        if noteID != nil {
                            if let note {
                                heading(note.title, subtitle: "Imported note")
                                if let line {
                                    let lines = note.text.split(omittingEmptySubsequences: false, whereSeparator: \.isNewline)
                                    if lines.indices.contains(line - 1) {
                                        section("Line \(line)") {
                                            Text(verbatim: String(lines[line - 1])).padding().background(Tone.mint)
                                        }
                                    }
                                }
                                Text(verbatim: note.text).textSelection(.enabled).fixedSize(horizontal: false, vertical: true)
                            } else { Text("Note no longer available.") }
                        } else if reportID != nil {
                            if let entry { digest(entry) } else { Text("Digest no longer available.") }
                        } else { overview }
                    }.frame(maxWidth: .infinity, alignment: .leading).padding(28)
                }.id(context).frame(maxWidth: .infinity, maxHeight: .infinity)
            }

    }

    private var sidebar: some View {
        VStack(alignment: .leading, spacing: 5) {
            Label("localGPT", systemImage: "leaf.fill").font(.title2.bold()).padding(10).padding(.bottom, 14)
            navigation("Home", icon: "house", selected: !expanded && !library && context == nil) { browse(false) }
            navigation("My workspace", icon: "folder", selected: !expanded && (library || context != nil)) { browse(true) }
            navigation("Chats", icon: "bubble.left.and.bubble.right", selected: expanded) { expand() }
            Divider().padding(.vertical, 10)
            Group {
                navigation("Knowledge", icon: "books.vertical", selected: false) { chat.knowledgeOpen = true }
                navigation("Digest", icon: "doc.text", selected: false) { panel = .digest }
                navigation("Schedules", icon: "calendar", selected: false) { panel = .schedules }
                navigation("Activity", icon: "clock", selected: false) { panel = .activity }
                Spacer()
                navigation("Settings", icon: "gearshape", selected: false) { chat.settings = true }
            }.disabled(chat.busy)
        }.padding(14).frame(width: 190).background(Tone.sidebar)
    }

    private var librarySummary: String {
        let count = chat.digestActions.count
        let noteLabel = notes.count == 1 ? "1 note" : "\(notes.count) notes"
        let digestLabel = count == 1 ? "1 saved digest" : "\(count) saved digests"
        return noteLabel + " · " + digestLabel
    }

    private var overview: some View {
        VStack(alignment: .leading, spacing: 24) {
            heading(library ? "My workspace" : "Home",
                    subtitle: library ? librarySummary : Date.now.formatted(date: .complete, time: .omitted))
            if let interrupted = chat.chats.first(where: { $0.needsReview && $0.id != chat.job?.chatID }) {
                section("Needs attention") {
                    item(interrupted.title, subtitle: "Reply interrupted · Check before resending", icon: "exclamationmark.bubble", color: Tone.amber, iconColor: Tone.ochre, button: "Chats") { open(interrupted) }
                }
            }
            section("Ready to read") {
                if snapshot.reports.isEmpty {
                    Text("Completed digests will appear here.").foregroundStyle(Tone.secondary)
                }
                ForEach(snapshot.reports.prefix(library ? 8 : 3)) { result in
                    item(result.ticket.action.name, subtitle: "Completed · Scheduled for " + result.report.due.formatted(),
                         icon: "checkmark.seal", color: Tone.mint, iconColor: Tone.accent, button: "Open digest") {
                        reportID = result.id
                    }
                }
            }
            section("Up next") {
                if let ticket = chat.digest {
                    item(ticket.action.name, subtitle: scheduleDescription(ticket.timing) + " · " + status(ticket),
                         icon: "calendar", color: Tone.amber, iconColor: Tone.ochre, button: "Schedules") { panel = .schedules }.disabled(chat.busy)
                } else {
                    item("No schedule yet", subtitle: "Choose a saved digest to run once, daily or weekly.",
                         icon: "calendar", color: Tone.amber, iconColor: Tone.ochre,
                         button: chat.digestActions.isEmpty ? "Digest" : "Schedules") {
                        panel = chat.digestActions.isEmpty ? .digest : .schedules
                    }.disabled(chat.busy)
                }
            }
            section(library ? "Notes" : "Recently added") {
                ForEach(notes.reversed().prefix(library ? notes.count : 3)) { source in
                    item(source.title, subtitle: "Local note", icon: "doc.text", color: Tone.sidebar, iconColor: Tone.accent, button: "Read") {
                        line = nil
                        noteID = source.id
                    }
                }
                if library || notes.isEmpty {
                    Button("Import notes in Knowledge") { chat.knowledgeOpen = true }.disabled(chat.busy)
                } else { Button("View all notes") { browse(true) } }
            }
            if library {
                section("Saved digests") {
                    ForEach(chat.digestActions) { action in
                        item(action.name, subtitle: action.sourceSummary(in: chat.sources), icon: "doc.on.doc", color: Tone.mint, iconColor: Tone.accent, button: "Manage") { panel = .digest }.disabled(chat.busy)
                    }
                    Button("Create digest") { panel = .digest }.disabled(chat.busy)
                }
            }
        }
    }

    private func status(_ ticket: DigestTicket) -> String {
        let worker = ticket.status
        if !ticket.timing.repeats && snapshot.latest != nil { return "Completed · No next run" }
        if worker == .stopped { return "Stopped · No next run" }
        if snapshot.currentError { return "Could not verify results" }
        guard worker == .running || worker == .starting,
              let next = ticket.nextRun(now: Date(), latest: snapshot.latest) else { return "Needs attention · No next run" }
        return (worker == .starting ? "Starting" : "Scheduled") + " · Next run " + formatted(next, zoneID: ticket.timing.zoneID)
    }

    private func digest(_ result: ActivityReport) -> some View {
        VStack(alignment: .leading, spacing: 18) {
            heading(result.ticket.action.name, subtitle: "Completed offline · Scheduled for " + result.report.due.formatted())
            if result.report.citations.isEmpty { Text("No open items or excerpts found.") }
            ForEach(result.report.citations) { citation in
                if let source = notes.first(where: { $0.id == citation.sourceID }),
                   let quote = citation.resolve(in: chat.sources, scope: result.ticket.sourceIDs) {
                    VStack(alignment: .leading, spacing: 10) {
                        Text(verbatim: quote).textSelection(.enabled)
                        Button("\(source.title) · Line \(citation.line)") {
                            line = citation.line
                            noteID = source.id
                        }.buttonStyle(.link)
                    }.padding().frame(maxWidth: .infinity, alignment: .leading).background(Tone.paper, in: .rect(cornerRadius: 12))
                } else { Text("Source no longer available.") }
            }
        }
    }

    private var scope: AssistantContext? { expanded ? expandedScope : context }

    private var thread: Conversation? {
        if let id = choices[scope] { return chat.chats.first { $0.id == id && $0.workspace == scope } }
        return chat.chats.first { $0.workspace == scope && ($0.usedReference != true || scope != nil) }
    }

    private var draftKey: String {
        if let id = thread?.id ?? choices[scope] { return id.uuidString }
        switch scope {
        case .note(let id): return "note-" + id.uuidString
        case .digest(let id): return "digest-" + id
        case .library(let ids): return "library-" + ids.map(\.uuidString).sorted().joined(separator: ",")
        case nil: return "home"
        }
    }

    private var provider: Mode { thread?.mode ?? draftModes[draftKey] ?? chat.assistantMode }
    private var model: String { thread?.model ?? (provider == .nvidia ? Nemotron.model : chat.model) }
    private var files: Set<UUID>? {
        if case .library(let ids) = scope { return ids }
        return nil
    }

    private var sharing: Bool {
        if files != nil { return provider != .demo && canAttach }
        return thread?.usedReference == true || (optedIn.contains(draftKey) && canAttach)
    }

    private var sourceName: String? {
        switch scope {
        case .note(let id): return notes.first { $0.id == id }?.title
        case .digest(let id): return snapshot.reports.first { $0.id == id }?.ticket.action.name
        case .library(let ids):
            guard !ids.isEmpty, ids.isSubset(of: chat.libraryIDs) else { return nil }
            return ids.count == 1 ? ids.first.flatMap { chat.title(of: $0) } : "\(ids.count) files"
        case nil: return nil
        }
    }

    private var canAttach: Bool {
        if case .digest(let id) = scope {
            guard let result = snapshot.reports.first(where: { $0.id == id }) else { return false }
            return !result.report.citations.isEmpty && result.report.citations.allSatisfy { citation in
                notes.contains { $0.id == citation.sourceID && $0.fingerprint == citation.fingerprint }
            }
        }
        return sourceName != nil
    }

    private func expand() {
        guard !expanded else { return }
        expandedScope = context
        expanded = true
    }

    private func open(_ chat: Conversation) {
        expandedScope = chat.workspace
        choices[chat.workspace] = chat.id
        expanded = true
    }

    private func startFresh() {
        choices[scope] = UUID()
    }

    private func send() {
        let key = draftKey
        let selected = provider
        chat.assistantMode = selected
        guard let id = chat.askAssistant(drafts[key] ?? "", including: sharing ? scope : nil,
                                         continuing: thread?.id, workspace: scope) else { return }
        drafts[key] = nil
        draftModes[key] = nil
        optedIn.remove(key)
        choices[scope] = id
    }

    private var chatRoom: some View {
        let selectedID = thread?.id
        return VStack(spacing: 0) {
            HStack {
                Button { expanded = false; assistant = true } label: {
                    Label("Back to " + (note?.title ?? entry?.ticket.action.name ?? (library ? "My workspace" : "Home")), systemImage: "chevron.left")
                        .lineLimit(1)
                }.buttonStyle(.plain).keyboardShortcut("[", modifiers: .command)
                Spacer()
                if scope != nil && scope != context && files == nil, let name = sourceName {
                    Button("Open " + name) {
                        browse(true)
                        switch expandedScope {
                        case .note(let id): noteID = id; line = nil
                        case .digest(let id): reportID = id
                        case .library, nil: break
                        }
                        assistant = true
                    }.lineLimit(1)
                }
            }.padding(18)
            Divider()
            HStack(spacing: 0) {
                VStack(alignment: .leading, spacing: 16) {
                    Text("Chats").font(.system(size: 30, design: .serif))
                    Button { expandedScope = nil; choices[nil] = UUID() } label: {
                        Label("New chat", systemImage: "square.and.pencil")
                    }
                    ScrollView {
                        LazyVStack(alignment: .leading, spacing: 6) {
                            ForEach(chat.chats) { saved in
                                Button { open(saved) } label: {
                                    VStack(alignment: .leading, spacing: 5) {
                                        Text(verbatim: saved.title).lineLimit(2).fontWeight(.medium)
                                        Text(saved.mode.rawValue + (saved.needsReview ? (chat.job?.chatID == saved.id ? " · Running" : " · Interrupted") : ""))
                                            .font(.caption).foregroundStyle(Tone.secondary)
                                    }.padding(10).frame(maxWidth: .infinity, alignment: .leading)
                                        .background(selectedID == saved.id ? Tone.mint : Tone.paper, in: .rect(cornerRadius: 9))
                                        .contentShape(Rectangle())
                                }.buttonStyle(.plain).contextMenu {
                                    Button("Delete…", role: .destructive) { deletion = saved }.disabled(chat.busy)
                                }
                            }
                        }
                    }
                }.padding(16).frame(width: 222).background(Tone.panel)
                Divider()
                conversation.frame(maxWidth: 790).frame(maxWidth: .infinity)
            }
        }.background(Tone.canvas)
    }

    private var conversation: some View {
        VStack(alignment: .leading, spacing: 12) {
            HStack {
                Label("Assistant", systemImage: "sparkles").font(.title3.bold())
                Spacer()
                if thread != nil {
                    Button(action: startFresh) { Image(systemName: "square.and.pencil") }
                        .help("New conversation here").accessibilityLabel("New conversation here")
                }
                if !expanded {
                    Button(action: expand) { Label("Expand", systemImage: "arrow.up.left.and.arrow.down.right") }
                }
            }
            if let thread {
                Text(thread.mode.rawValue + (provider == .demo ? " · Scripted replies" : " · " + model))
                    .font(.caption.bold()).foregroundStyle(Tone.secondary)
            } else {
                Picker("Provider", selection: Binding(get: { provider }, set: { value in
                    draftModes[draftKey] = value
                    optedIn.remove(draftKey)
                    chat.assistantMode = value
                })) {
                    Text("NVIDIA").tag(Mode.nvidia)
                    Text("OpenAI").tag(Mode.openAI)
                    Text("Offline demo").tag(Mode.demo)
                }
                Text(provider == .demo ? "Scripted replies · No network" : model).font(.caption).foregroundStyle(Tone.secondary)
            }
            if scope != nil {
                Label(sourceName ?? "Source unavailable", systemImage: "doc.text")
                    .lineLimit(2).fontWeight(.medium)
            }
            Divider()
            messages
            if let error = chat.error { Text(verbatim: error).font(.caption).foregroundStyle(Tone.ochre) }
            if chat.unsaved { Button("Retry saving reply") { chat.retrySave() } }
            if chat.busy {
                HStack {
                    if let running = chat.chats.first(where: { $0.id == chat.job?.chatID }), running.id != thread?.id {
                        Button("View running chat") { open(running) }
                    } else { Text("Running in background") }
                    Spacer()
                    Button("Stop") { chat.stop() }
                }
            } else if (thread?.usedReference == true && !canAttach) {
                Text("Read-only · Original reference unavailable.").foregroundStyle(Tone.ochre)
            } else if files != nil && thread == nil && !canAttach {
                Text("These files are no longer in Knowledge.").foregroundStyle(Tone.ochre)
            } else { composer }
        }.padding(18).frame(maxWidth: .infinity, maxHeight: .infinity)
    }

    private var messages: some View {
        ScrollViewReader { reader in
            ScrollView {
                VStack(alignment: .leading, spacing: 14) {
                    if let thread {
                        ForEach(thread.messages) { message in
                            let mine = message.role != "assistant"
                            VStack(alignment: .leading, spacing: 5) {
                                Text(mine ? "You" : "Assistant").font(.caption.bold()).foregroundStyle(Tone.secondary)
                                Text(verbatim: message.text).textSelection(.enabled).fixedSize(horizontal: false, vertical: true)
                                if message.role == "assistant" { citations(message) }
                                if message.role == "interrupted" && chat.job?.messageID != message.id {
                                    Text("Interrupted · Check before resending. A live request may have been billed.").font(.caption).foregroundStyle(Tone.ochre)
                                    Button("Copy to composer") { drafts[draftKey] = message.text }
                                        .disabled(!(drafts[draftKey] ?? "").isEmpty || (sharing && !canAttach))
                                }
                            }.padding(12).background(mine ? Tone.mint : Tone.paper, in: .rect(cornerRadius: 12))
                                .frame(maxWidth: .infinity, alignment: mine ? .trailing : .leading)
                        }
                    } else {
                        Text("What would you like to work on?").font(.system(size: expanded ? 32 : 23, design: .serif))
                        Text(files != nil ? "Answers cite the page or lines they came from." :
                             scope == nil ? "Open a note or digest, or choose files in Knowledge." : "Follow-ups stay in this conversation.")
                            .foregroundStyle(Tone.secondary)
                    }
                    Color.clear.frame(height: 1).id("end")
                }.frame(maxWidth: .infinity, alignment: .leading)
            }.onChange(of: thread?.messages.last?.id, initial: true) { reader.scrollTo("end", anchor: .bottom) }
        }
    }

    @ViewBuilder private func citations(_ message: Message) -> some View {
        if let references = message.references {
            VStack(alignment: .leading, spacing: 4) {
                ForEach(references) { reference in
                    Button("[\(reference.marker)] \(reference.title) · \(reference.place.label)") {
                        reading = ReadingTarget(reference)
                    }.buttonStyle(.link).lineLimit(1)
                        .disabled(!chat.libraryIDs.contains(reference.sourceID))
                }
                if references.isEmpty {
                    Text("No source cited. Check this answer against your files.").foregroundStyle(Tone.ochre)
                } else if !message.unmatchedCitations.isEmpty {
                    Text("Some citations match no passage that was sent: "
                         + message.unmatchedCitations.map { "S\($0)" }.joined(separator: ", ")).foregroundStyle(Tone.ochre)
                }
            }.font(.caption).padding(.top, 4)
        }
    }

    private var composer: some View {
        let key = draftKey
        return VStack(alignment: .leading, spacing: 10) {
            if provider != .demo {
                if files != nil {
                    Label("Searches these files for every question", systemImage: "text.magnifyingglass")
                        .font(.caption.bold())
                } else if thread?.usedReference == true {
                    Label("Included with every follow-up · Start a new chat to detach", systemImage: "paperclip")
                        .font(.caption.bold())
                } else if canAttach {
                    Toggle(isDigest ? "Include cited lines and titles in this chat" : "Include full note and title in this chat",
                           isOn: Binding(get: { sharing }, set: { enabled in
                        if enabled {
                            draftModes[draftKey] = provider
                            optedIn.insert(draftKey)
                        } else { optedIn.remove(draftKey) }
                    }))
                }
                Text(files != nil ? "Each send shares the best-matching passages, file names, this chat and app instructions. API charges may apply." :
                    sharing ? "Each send shares this source, chat history and app instructions. API charges may apply." :
                    "Sends this chat, app instructions and local time. No source attached. API charges may apply.")
                    .font(.caption).foregroundStyle(Tone.secondary)
            } else if files != nil {
                Text("The offline demo cannot read files. Choose NVIDIA or OpenAI to ask about them.")
                    .font(.caption).foregroundStyle(Tone.ochre)
            }
            TextField(thread == nil ? "Ask a question" : "Ask a follow-up", text: Binding(get: { drafts[key] ?? "" }, set: { value in
                drafts[key] = value
                draftModes[key] = provider
            }), axis: .vertical)
                .id(draftKey).lineLimit(2...6).textFieldStyle(.plain).padding(12).background(Tone.paper, in: .rect(cornerRadius: 10))
                .overlay(RoundedRectangle(cornerRadius: 10).strokeBorder(Tone.edge))
            if (provider == .openAI && !chat.hasKey) || (provider == .nvidia && !chat.hasNvidiaKey) {
                Button("Configure " + provider.rawValue) { chat.assistantMode = provider; chat.settings = true }
            } else {
                Button(provider == .demo ? "Run offline demo" : "Send to " + provider.rawValue, action: send)
                    .buttonStyle(.borderedProminent).keyboardShortcut(.return, modifiers: .command)
                    .disabled(chat.unsaved || (files != nil && provider == .demo) || (drafts[draftKey] ?? "").trimmingCharacters(in: .whitespacesAndNewlines).isEmpty)
            }
        }
    }

    private var isDigest: Bool {
        if case .digest = scope { return true }
        return false
    }
}
