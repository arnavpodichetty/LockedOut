import SwiftUI
import UniformTypeIdentifiers
import LockedOutCore

struct BlocklistsPage: View {
    let width: CGFloat
    @Environment(AppModel.self) private var model
    @State private var selection: UUID?
    @State private var confirmDelete = false
    @State private var importError: String?

    var body: some View {
        // Leave room for the rule picker and action buttons in narrow windows.
        let fullSidebar: CGFloat = 230
        let sidebarWidth = min(fullSidebar, max(164, width - 480))
        HStack(spacing: 0) {
            VStack(spacing: 0) {
                List(model.config.blocklists, selection: $selection) { list in
                    HStack {
                        Label(list.name, systemImage: list.symbol)
                        Spacer()
                        if model.lockedUntil(blocklist: list.id) != nil {
                            Image(systemName: "lock.fill").font(.caption).foregroundStyle(.secondary)
                                .accessibilityLabel("Locked")
                        }
                    }
                    .tag(list.id)
                    .listRowSeparator(.hidden)
                    .contextMenu { listMenu(list.id) }
                }
                .listStyle(.inset)
                .scrollContentBackground(.hidden)
                Divider()
                AddRemoveBar(add: { selection = model.addBlocklist() },
                             remove: { confirmDelete = true },
                             canRemove: selection.map { canDelete($0) } ?? false,
                             extra: AnyView(addMenu))
            }
            .frame(width: sidebarWidth)
            .glassPanel(cornerRadius: 22)
            .padding(.leading, PageLayout.inset)
            .padding(.vertical, PageLayout.inset)
            Group {
                if let id = selection, model.config.blocklist(id) != nil {
                    BlocklistEditor(id: id).id(id)
                } else {
                    ContentUnavailableView("No Blocklist Selected", systemImage: "nosign",
                                           description: Text("Choose a blocklist, or click + to make one."))
                }
            }
            .frame(maxWidth: .infinity, maxHeight: .infinity)
        }
        .frame(maxWidth: fullSidebar + PageLayout.column + 3 * PageLayout.inset)
        .frame(maxWidth: .infinity)
        .onAppear { if selection == nil { selection = model.config.blocklists.first?.id } }
        .confirmationDialog("Delete “\(selection.flatMap { model.config.blocklist($0)?.name } ?? "")”?",
                            isPresented: $confirmDelete) {
            Button("Delete", role: .destructive) {
                if let id = selection { model.deleteBlocklist(id); selection = model.config.blocklists.first?.id }
            }
        } message: {
            Text("This can’t be undone.")
        }
        .alert("Couldn’t Import", isPresented: Binding(get: { importError != nil }, set: { if !$0 { importError = nil } })) {
            Button("OK") { importError = nil }
        } message: { Text(importError ?? "") }
    }

    private var addMenu: some View {
        Menu {
            Section("New from Preset") {
                ForEach(Presets.builtIn, id: \.name) { preset in
                    Button(preset.name) { selection = model.addBlocklist(preset.make()) }
                }
                Divider()
                ForEach(Presets.urlPresets) { preset in
                    Button(preset.name) {
                        selection = model.addBlocklist(Blocklist(name: preset.name, symbol: preset.symbol, websites: preset.rules))
                    }
                }
            }
            Divider()
            Button("Import from Text File…", action: importList)
        } label: {
            Image(systemName: "ellipsis.circle")
        }
        .menuStyle(.borderlessButton)
        .menuIndicator(.hidden)
        .fixedSize()
        .help("Presets and import")
        .accessibilityLabel("More")
    }

    @ViewBuilder private func listMenu(_ id: UUID) -> some View {
        Button("Duplicate") {
            if var copy = model.config.blocklist(id) {
                copy.id = UUID()
                copy.websites = copy.websites.map { WebRule($0.pattern, kind: $0.kind) }
                copy.apps = copy.apps.map { var a = $0; a.id = UUID(); return a }
                selection = model.addBlocklist(copy)
            }
        }
        Button("Export as Text…") { export(id) }
        Divider()
        Button("Delete", role: .destructive) { selection = id; confirmDelete = true }
            .disabled(!canDelete(id))
        if !model.config.canDeleteBlocklist(id) {
            Text("You need at least one blocklist")
        }
    }

    private func canDelete(_ id: UUID) -> Bool {
        model.lockedUntil(blocklist: id) == nil && model.config.canDeleteBlocklist(id)
    }

    private func importList() {
        let panel = NSOpenPanel()
        panel.allowedContentTypes = [.plainText]
        panel.message = "Choose a text file with one website, keyword (keyword:…), app (app:bundle.id) or exception (allow:…) per line."
        guard panel.runModal() == .OK, let url = panel.url else { return }
        guard let text = try? String(contentsOf: url, encoding: .utf8) else { importError = "The file couldn’t be read as text."; return }
        let parsed = RuleListText.parse(text)
        var list = Blocklist(name: url.deletingPathExtension().lastPathComponent, websites: parsed.websites,
                             exceptions: parsed.exceptions, apps: parsed.apps, keywords: parsed.keywords)
        list.symbol = "doc.text"
        if list.isEmpty && list.exceptions.isEmpty { importError = "No rules were found in that file."; return }
        selection = model.addBlocklist(list)
        if !parsed.problems.isEmpty {
            importError = "Imported, but skipped \(parsed.problems.count) line(s): " +
                parsed.problems.prefix(3).map { "line \($0.line): \($0.message)" }.joined(separator: "; ")
        }
    }

    private func export(_ id: UUID) {
        guard let list = model.config.blocklist(id) else { return }
        let panel = NSSavePanel()
        panel.allowedContentTypes = [.plainText]
        panel.nameFieldStringValue = list.name + ".txt"
        guard panel.runModal() == .OK, let url = panel.url else { return }
        try? RuleListText.export(list).write(to: url, atomically: true, encoding: .utf8)
    }
}

// MARK: - Editor

struct BlocklistEditor: View {
    @Environment(AppModel.self) private var model
    let id: UUID
    @State private var newWebsite = ""
    @State private var newException = ""
    @State private var newKeyword = ""
    @State private var showCustomApp = false
    @State private var showRuleHelp = false

    private var list: Binding<Blocklist> {
        Binding(get: { model.config.blocklist(id) ?? Blocklist(name: "") },
                set: { model.saveBlocklist($0) })
    }

    private var locked: Date? { model.lockedUntil(blocklist: id) }

    var body: some View {
        GlassForm {
            if let locked {
                GlassSection { LockedBanner(until: locked) }
            }
            GlassSection("Blocklist") {
                LabeledContent("Name") {
                    TextField("Name", text: list.name)
                        .labelsHidden()
                        .textFieldStyle(.roundedBorder)
                        .frame(maxWidth: 260)
                }
                LabeledContent("Icon") {
                    Picker("Icon", selection: list.symbol) {
                        ForEach(Self.symbols, id: \.self) { s in Label(s, systemImage: s).labelStyle(.iconOnly).tag(s) }
                    }
                    .labelsHidden()
                    .fixedSize()
                }
                let onlyOneOnHome = list.wrappedValue.showOnHome && !model.config.canHideFromHome(id)
                Toggle(isOn: list.showOnHome) {
                    Text("Show on Home")
                    Text(onlyOneOnHome
                         ? "At least one blocklist has to be on the Home page, so this one can’t be hidden."
                         : "When off, this list doesn’t get a tile on the Home page. You can still start it from the menu bar.")
                }
                .disabled(onlyOneOnHome)
            }

            DailyLimitSection(list: list)

            websitesSection
            exceptionsSection
            keywordsSection
            appsSection

            GlassSection("When an App Is Blocked") {
                LabeledContent {
                    Picker("Action", selection: list.method) {
                        Text("Close").tag(BlockMethod.close)
                        Text("Force Quit").tag(BlockMethod.kill)
                    }
                    .pickerStyle(.segmented)
                    .labelsHidden()
                    .frame(width: 200)
                } label: {
                    Text("Action")
                    Text(list.wrappedValue.method == .close
                         ? "Asks the app to quit, like ⌘Q. Unsaved work may prompt to be saved."
                         : "Ends the app immediately. Unsaved work in it is lost.")
                }
                Toggle("Also close the app’s helper processes", isOn: list.includeBackgroundProcesses)
            }
        }
        .disabled(locked != nil)
        .sheet(isPresented: $showCustomApp) { CustomAppRuleSheet { list.wrappedValue.apps.append($0) } }
    }

    // MARK: Websites

    private var websitesSection: some View {
        GlassSection {
            ForEach(list.websites) { $rule in WebRuleRow(rule: $rule) { list.wrappedValue.websites.removeAll { $0.id == rule.id } } }
            HStack {
                TextField("Add a website, page or pattern", text: $newWebsite, prompt: Text("youtube.com/shorts"))
                    .labelsHidden()
                    .textFieldStyle(.roundedBorder)
                    .onSubmit { add(&newWebsite, to: \.websites) }
                Button("Add") { add(&newWebsite, to: \.websites) }
                    .disabled(newWebsite.trimmingCharacters(in: .whitespaces).isEmpty)
            }
        } header: {
            HStack {
                Text("Websites")
                Spacer()
                Menu("Add Preset") {
                    ForEach(Presets.urlPresets) { p in
                        Button(p.name) { list.wrappedValue.websites.append(contentsOf: p.rules.map { WebRule($0.pattern, kind: $0.kind) }) }
                    }
                }
                .menuStyle(.borderlessButton)
                .fixedSize()
                Button { showRuleHelp.toggle() } label: { Image(systemName: "questionmark.circle") }
                    .buttonStyle(.borderless)
                    .help("Rule types")
                    .popover(isPresented: $showRuleHelp, arrowEdge: .bottom) { RuleHelp() }
            }
        } footer: {
            Text("Whole sites are blocked in every browser. Pages, patterns and keywords are checked in Safari, Chrome, Arc, Brave, Edge and other Chromium browsers.")
        }
    }

    private var exceptionsSection: some View {
        GlassSection {
            ForEach(list.exceptions) { $rule in WebRuleRow(rule: $rule) { list.wrappedValue.exceptions.removeAll { $0.id == rule.id } } }
            HStack {
                TextField("Add an exception", text: $newException, prompt: Text("youtube.com/watch?v=…"))
                    .labelsHidden()
                    .textFieldStyle(.roundedBorder)
                    .onSubmit { add(&newException, to: \.exceptions) }
                Button("Add") { add(&newException, to: \.exceptions) }
                    .disabled(newException.trimmingCharacters(in: .whitespaces).isEmpty)
            }
        } header: {
            Text("Always Allow")
        } footer: {
            Text("Pages that stay open even when the rules above match them.")
        }
    }

    private func add(_ text: inout String, to path: WritableKeyPath<Blocklist, [WebRule]>) {
        let t = text.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !t.isEmpty else { return }
        list.wrappedValue[keyPath: path].append(WebRule(t))
        text = ""
    }

    // MARK: Keywords

    private var keywordsSection: some View {
        GlassSection {
            ForEach(Array(list.wrappedValue.keywords.enumerated()), id: \.offset) { i, word in
                HStack {
                    Text(word)
                    Spacer()
                    RemoveButton { list.wrappedValue.keywords.remove(at: i) }
                }
            }
            HStack {
                TextField("Add a keyword", text: $newKeyword, prompt: Text("casino"))
                    .labelsHidden()
                    .textFieldStyle(.roundedBorder)
                    .onSubmit(addKeyword)
                Button("Add", action: addKeyword)
                    .disabled(newKeyword.trimmingCharacters(in: .whitespaces).count < 2)
            }
        } header: {
            Text("Keywords")
        } footer: {
            Text("Blocks any page whose address or title contains one of these words.")
        }
    }

    private func addKeyword() {
        let t = newKeyword.trimmingCharacters(in: .whitespacesAndNewlines)
        guard t.count >= 2, !list.wrappedValue.keywords.contains(where: { $0.caseInsensitiveCompare(t) == .orderedSame }) else { return }
        list.wrappedValue.keywords.append(t)
        newKeyword = ""
    }

    // MARK: Apps

    private var appsSection: some View {
        GlassSection {
            ForEach(list.wrappedValue.apps) { rule in
                HStack(spacing: 10) {
                    AppIconView(bundleID: rule.field == .bundleID && rule.mode == .exact ? rule.value : nil)
                    VStack(alignment: .leading, spacing: 1) {
                        Text(rule.displayName)
                        if !(rule.field == .bundleID && rule.mode == .exact) {
                            Text("\(rule.field.label) \(rule.mode.label.lowercased()) “\(rule.value)”")
                                .font(.caption).foregroundStyle(.secondary)
                        }
                    }
                    Spacer()
                    RemoveButton { list.wrappedValue.apps.removeAll { $0.id == rule.id } }
                }
            }
            HStack {
                Button("Add App…", action: chooseApps)
                Menu("Running Apps") {
                    ForEach(runningApps, id: \.bundleIdentifier) { app in
                        Button(app.localizedName ?? app.bundleIdentifier ?? "App") {
                            if let id = app.bundleIdentifier { addApp(id, name: app.localizedName ?? id) }
                        }
                    }
                }
                .fixedSize()
                Spacer()
                Button("Custom Rule…") { showCustomApp = true }
            }
        } header: {
            Text("Apps")
        }
    }

    private var runningApps: [NSRunningApplication] {
        NSWorkspace.shared.runningApplications
            .filter { $0.activationPolicy == .regular && $0.bundleIdentifier != nil &&
                !ProcessSafety.isProtected(bundleID: $0.bundleIdentifier, path: $0.bundleURL?.path) }
            .sorted { ($0.localizedName ?? "") < ($1.localizedName ?? "") }
    }

    private func chooseApps() {
        let panel = NSOpenPanel()
        panel.allowedContentTypes = [.application]
        panel.allowsMultipleSelection = true
        panel.directoryURL = URL(fileURLWithPath: "/Applications")
        panel.prompt = "Block"
        guard panel.runModal() == .OK else { return }
        for url in panel.urls {
            guard let bundle = Bundle(url: url), let id = bundle.bundleIdentifier else { continue }
            let name = FileManager.default.displayName(atPath: url.path).replacingOccurrences(of: ".app", with: "")
            addApp(id, name: name)
        }
    }

    private func addApp(_ bundleID: String, name: String) {
        guard !list.wrappedValue.apps.contains(where: { $0.field == .bundleID && $0.value.caseInsensitiveCompare(bundleID) == .orderedSame }) else { return }
        list.wrappedValue.apps.append(.bundle(bundleID, name: name))
    }

    static let symbols = ["nosign", "message", "bubble.left.and.bubble.right", "tv", "play.rectangle", "gamecontroller", "cart",
                          "newspaper", "music.note", "camera", "film", "globe", "person.2", "briefcase", "book", "bolt",
                          "flame", "moon", "star", "heart", "doc.text"]
}

/// A daily limit for a blocklist: once its apps and sites have been used this long today,
/// the list is blocked until midnight.
struct DailyLimitSection: View {
    @Environment(AppModel.self) private var model
    @Binding var list: Blocklist

    var body: some View {
        GlassSection {
            Toggle(isOn: Binding(get: { list.dailyLimitMinutes != nil },
                                 set: { list.dailyLimitMinutes = $0 ? 30 : nil })) {
                Text("Daily time limit")
                Text("Use these apps and websites for a set time each day, then they’re blocked until midnight.")
            }
            if let minutes = list.dailyLimitMinutes {
                LabeledContent("Time per day") {
                    Picker("Time per day", selection: Binding(get: { minutes }, set: { list.dailyLimitMinutes = $0 })) {
                        ForEach(Self.choices(including: minutes), id: \.self) { m in
                            Text(formatDuration(TimeInterval(m * 60))).tag(m)
                        }
                    }
                    .labelsHidden()
                    .fixedSize()
                }
                TimelineView(.periodic(from: .now, by: 30)) { context in
                    LabeledContent("Used today") {
                        Text(usedText(at: context.date)).monospacedDigit()
                    }
                }
            }
        } header: {
            Text("Daily Limit")
        } footer: {
            if list.dailyLimitMinutes != nil {
                Text("Time counts while one of the list’s apps is in front, or a browser shows one of its websites or keywords.")
            }
        }
    }

    private func usedText(at now: Date) -> String {
        let used = model.limitUsage.used(list.id, at: now)
        if model.config.dailyLimitSession(for: list.id, at: now) != nil { return "Time’s up until midnight" }
        return "\(formatDuration(used)) of \(formatDuration(TimeInterval((list.dailyLimitMinutes ?? 0) * 60)))"
    }

    private static func choices(including m: Int) -> [Int] {
        Array(Set(Blocklist.dailyLimitChoices + [m])).sorted()
    }
}

struct WebRuleRow: View {
    @Binding var rule: WebRule
    var remove: () -> Void

    var body: some View {
        HStack(spacing: 8) {
            TextField("Pattern", text: $rule.pattern)
                .labelsHidden()
                .textFieldStyle(.plain)
            if let error = rule.validationError {
                Image(systemName: "exclamationmark.triangle.fill")
                    .foregroundStyle(.orange)
                    .help(error)
                    .accessibilityLabel("Problem: \(error)")
            }
            Picker("Type", selection: $rule.kind) {
                ForEach(WebRuleKind.allCases) { Text($0.label).tag($0) }
            }
            .labelsHidden()
            .fixedSize()
            .help(rule.kind.explanation)
            RemoveButton(action: remove)
        }
    }
}

struct RemoveButton: View {
    var action: () -> Void
    var body: some View {
        Button(action: action) {
            Image(systemName: "minus.circle.fill").foregroundStyle(.secondary)
        }
        .buttonStyle(.borderless)
        .accessibilityLabel("Remove")
    }
}

struct AppIconView: View {
    let bundleID: String?

    /// Icons by bundle ID, so lists don't ask Launch Services again on every redraw.
    @MainActor private static var cache: [String: NSImage] = [:]

    @MainActor private static func icon(_ bundleID: String) -> NSImage? {
        if let cached = cache[bundleID] { return cached }
        guard let url = NSWorkspace.shared.urlForApplication(withBundleIdentifier: bundleID) else { return nil }
        let image = NSWorkspace.shared.icon(forFile: url.path)
        cache[bundleID] = image
        return image
    }

    var body: some View {
        Group {
            if let bundleID, let image = Self.icon(bundleID) {
                Image(nsImage: image)
                    .resizable()
            } else {
                Image(systemName: "app.dashed").resizable().foregroundStyle(.secondary).padding(2)
            }
        }
        .frame(width: 22, height: 22)
        .accessibilityHidden(true)
    }
}

struct RuleHelp: View {
    var body: some View {
        VStack(alignment: .leading, spacing: 10) {
            Text("Rule Types").font(.headline)
            Grid(alignment: .leading, horizontalSpacing: 14, verticalSpacing: 8) {
                ForEach(WebRuleKind.allCases) { kind in
                    GridRow {
                        Text(kind.label).fontWeight(.medium)
                        VStack(alignment: .leading, spacing: 1) {
                            Text(kind.example).font(.system(.callout, design: .monospaced))
                            Text(kind.explanation).font(.caption).foregroundStyle(.secondary)
                        }
                    }
                }
            }
            Text("LockedOut picks the type from what you type; you can change it.")
                .font(.caption).foregroundStyle(.secondary)
        }
        .padding(16)
        .frame(width: 440)
    }
}

struct CustomAppRuleSheet: View {
    @Environment(\.dismiss) private var dismiss
    var add: (AppRule) -> Void
    @State private var field: AppMatchField = .name
    @State private var mode: TextMatchMode = .contains
    @State private var value = ""

    var body: some View {
        VStack(alignment: .leading, spacing: 16) {
            Text("Custom App Rule").font(.title3.bold())
            Form {
                Picker("Match", selection: $field) {
                    ForEach(AppMatchField.allCases) { Text($0.label).tag($0) }
                }
                Picker("Rule", selection: $mode) {
                    ForEach(TextMatchMode.allCases) { Text($0.label).tag($0) }
                }
                TextField("Text", text: $value, prompt: Text(field == .path ? "/Applications/Games/" : "Steam"))
            }
            .formStyle(.columns)
            Text("Blocks any app whose \(field.label.lowercased()) \(mode.label.lowercased()) this text. Parts of macOS like Finder and the Dock are never blocked.")
                .font(.callout).foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
            HStack {
                Spacer()
                Button("Cancel", role: .cancel) { dismiss() }.keyboardShortcut(.cancelAction)
                Button("Add") {
                    add(AppRule(displayName: value, field: field, mode: mode, value: value))
                    dismiss()
                }
                .keyboardShortcut(.defaultAction)
                .disabled(value.trimmingCharacters(in: .whitespaces).isEmpty)
            }
        }
        .dialogLayout()
    }
}
