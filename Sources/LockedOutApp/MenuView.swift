import SwiftUI
import LockedOutCore

/// The menu bar window, laid out like the system's own menu bar panels (Wi-Fi, Control
/// Center): a title row, rounded modules, selectable list rows, and menu-style rows at the bottom.
struct MenuView: View {
    @Environment(AppModel.self) private var model
    @Environment(\.openWindow) private var openWindow
    @State private var selectedList: UUID?
    @State private var minutes = 60
    @State private var custom = false
    @State private var customDays = 1
    @State private var customHours = 0
    @State private var customMinutes = 0
    @State private var enforce = false
    @State private var confirmEnforce = false
    @State private var askPassword = false

    private let durations = [30, 60, 240, 1440]

    var body: some View {
        VStack(alignment: .leading, spacing: 0) {
            titleRow
                .padding(.horizontal, 14).padding(.top, 12).padding(.bottom, 10)

            if hasActive {
                VStack(spacing: 6) { ActiveBlocks() }
                    .padding(.horizontal, 10).padding(.bottom, 10)
            }

            MenuSeparator()
            startSection
                .padding(.horizontal, 10).padding(.vertical, 8)

            if hasCallouts {
                MenuSeparator()
                VStack(spacing: 6) { StatusCallouts() }
                    .padding(.horizontal, 10).padding(.vertical, 8)
            }

            MenuSeparator()
            VStack(spacing: 0) {
                MenuRow(title: "Open LockedOut") {
                    model.mainPage = .home
                    NSApp.activate()
                    openWindow(id: "main")
                }
                MenuRow(title: "Settings…", shortcut: "⌘,") {
                    model.mainPage = .general
                    NSApp.activate()
                    openWindow(id: "main")
                }
                .keyboardShortcut(",", modifiers: .command)
                MenuRow(title: "Check for Updates…", disabled: !Updater.shared.canCheckForUpdates) {
                    Updater.shared.checkForUpdates()
                }
                MenuRow(title: "Quit LockedOut", shortcut: "⌘Q", disabled: model.policy.isEnforced) {
                    Task { await model.flushSave(); NSApp.terminate(nil) }
                }
                .keyboardShortcut("q", modifiers: .command)
                .help(model.policy.isEnforced ? "LockedOut can’t be quit during a locked block." : "")
            }
            .padding(.horizontal, 5).padding(.vertical, 5)
        }
        .frame(width: 300)
        .task { await model.refreshDaemon() }
        .alert("Lock this block?", isPresented: $confirmEnforce) {
            Button("Cancel", role: .cancel) {}
            Button("Start and Lock") { start(enforced: true) }
        } message: {
            Text("You won’t be able to stop it, quit LockedOut, or uninstall LockedOut until it ends.")
        }
        .passwordPrompt("Enter Password to Restart Block", confirm: "Restart", isPresented: $askPassword) {
            if enforce {
                // Let the password alert close before the next one opens.
                Task { try? await Task.sleep(for: .milliseconds(300)); confirmEnforce = true }
            } else {
                start(enforced: false)
            }
        }
    }

    // MARK: Title

    private var titleRow: some View {
        HStack(alignment: .firstTextBaseline) {
            Text("LockedOut").font(.system(size: 13, weight: .semibold))
            Spacer()
            Text(statusText)
                .font(.system(size: 12))
                .foregroundStyle(.secondary)
        }
        .accessibilityElement(children: .combine)
    }

    private var statusText: String {
        if model.policy.isActive { return model.policy.isEnforced ? "Locked" : "Blocking" }
        let focus = model.stats.day(Date()).focusSeconds
        return focus >= 60 ? "\(formatDuration(focus)) focused today" : "Not blocking"
    }

    // MARK: Start a block

    private var hasActive: Bool { model.hasActiveBlocks }
    private var hasCallouts: Bool { model.hasStatusCallouts }

    private var startSection: some View {
        VStack(alignment: .leading, spacing: 4) {
            SectionHeader(model.startReplacesBlock ? "Change Block" : "Start a Block")

            VStack(spacing: 0) {
                ForEach(model.config.blocklists) { list in
                    BlocklistRow(list: list, selected: chosenList == list.id) { selectedList = list.id }
                }
                if model.config.blocklists.isEmpty {
                    Text("Make a blocklist in Settings.").font(.callout).foregroundStyle(.secondary).padding(8)
                }
            }

            HStack(spacing: 6) {
                ForEach(durations, id: \.self) { m in
                    DurationPill(label: Self.shortLabel(m), selected: !custom && minutes == m) { minutes = m; custom = false }
                        .accessibilityLabel(formatDuration(TimeInterval(m * 60)))
                }
                DurationPill(label: "Custom", selected: custom) { custom = true }
            }
            .padding(.horizontal, 4).padding(.top, 6)

            if custom {
                CustomDurationRow(days: $customDays, hours: $customHours, minutes: $customMinutes)
                    .padding(.horizontal, 4).padding(.top, 6)
            }

            SwitchRow(title: "Lock until it ends", detail: "Can’t be stopped early", isOn: $enforce)
                .padding(.top, 4)

            Button {
                begin()
            } label: {
                Text(blockMinutes > 0 ? "\(model.startReplacesBlock ? "Restart" : "Block") for \(formatDuration(TimeInterval(blockMinutes * 60)))" : "Start Block")
                    .font(.system(size: 13, weight: .semibold))
                    .frame(maxWidth: .infinity)
            }
            .buttonStyle(.borderedProminent)
            .buttonBorderShape(.capsule)
            .controlSize(.large)
            .keyboardShortcut(.defaultAction)
            .disabled(chosenList == nil || blockMinutes <= 0 || model.lockedSession != nil)
            .padding(.horizontal, 4).padding(.top, 8).padding(.bottom, 2)

            if let locked = model.lockedSession {
                Text("Locked until \(locked.end.formatted(date: .omitted, time: .shortened)).")
                    .font(.system(size: 11)).foregroundStyle(.secondary)
                    .padding(.horizontal, 6)
            } else if model.startReplacesBlock {
                Text("Replaces the block that’s running.")
                    .font(.system(size: 11)).foregroundStyle(.secondary)
                    .padding(.horizontal, 6)
            }
        }
    }

    private var chosenList: UUID? { model.config.chosenList(selectedList) }

    private var blockMinutes: Int {
        FocusSession.minutes(custom: custom, preset: minutes, days: customDays, hours: customHours, minutes: customMinutes)
    }

    static func shortLabel(_ m: Int) -> String {
        m >= 1440 ? "\(m / 1440)d" : m >= 60 ? "\(m / 60)h" : "\(m)m"
    }

    /// Restarting replaces the running block, which ends it early, so it needs the password.
    private func begin() {
        if model.hasPassword && model.startReplacesBlock {
            askPassword = true
        } else if enforce {
            confirmEnforce = true
        } else {
            start(enforced: false)
        }
    }

    private func start(enforced: Bool) {
        guard let id = chosenList, blockMinutes > 0 else { return }
        model.startBlock(blocklistIDs: [id], minutes: blockMinutes, enforced: enforced)
        enforce = false
    }
}

// MARK: - Shared with the main window

extension AppModel {
    /// Locks the daemon holds that aren't for a block shown above them.
    var otherLocks: [EnforcedLock] {
        locks.filter { lock in !activeSessions.contains { $0.id == lock.id } }
    }
    var hasActiveBlocks: Bool { !activeSessions.isEmpty || !otherLocks.isEmpty }
    var hasStatusCallouts: Bool { !daemonStatus.isOn || browserProblem != nil || lastError != nil }
}

/// Every running block, with End buttons (behind the password, if one is set).
struct ActiveBlocks: View {
    @Environment(AppModel.self) private var model
    /// Glass panels for the main window instead of menu cards.
    var large = false
    @State private var endingSession: FocusSession?

    var body: some View {
        Group {
            ForEach(model.activeSessions) { session in
                let locked = session.enforced || model.lockedUntil(session: session.id) != nil
                ActiveCard(symbol: locked ? "lock.fill" : "lock", title: session.name,
                           start: session.start, end: session.end, locked: locked, large: large,
                           onEnd: { if model.hasPassword { endingSession = session } else { model.endSession(session.id) } })
            }
            ForEach(model.otherLocks) { lock in
                ActiveCard(symbol: "lock.fill", title: lock.reason,
                           start: lock.createdAt, end: lock.until, locked: true, large: large, onEnd: nil)
            }
        }
        .passwordPrompt("Enter Password to End Block", confirm: "End Block",
                        isPresented: Binding(get: { endingSession != nil }, set: { if !$0 { endingSession = nil } })) {
            if let s = endingSession { model.endSession(s.id) }
        }
    }
}

/// Problems that need the user: the background service, browser access, errors.
struct StatusCallouts: View {
    @Environment(AppModel.self) private var model
    var large = false

    var body: some View {
        if model.daemonStatus == .requiresApproval {
            LoginItemsApprovalCard(large: large)
        } else if !model.daemonStatus.isOn {
            Callout(symbol: "exclamationmark.shield.fill", tint: .orange,
                    title: "Background protection is off",
                    text: "Needed to block websites in every browser and to keep blocks running if LockedOut quits.",
                    action: "Turn On…", large: large) { model.enableDaemon() }
        }
        if let problem = model.browserProblem {
            Callout(symbol: "safari.fill", tint: .blue, title: "Browser access needed", text: problem,
                    action: "Open Settings…", large: large) { BrowserAccess.openAutomationSettings() }
        }
        if let error = model.lastError {
            Callout(symbol: "exclamationmark.triangle.fill", tint: .yellow, title: "Something went wrong", text: error,
                    action: "Dismiss", large: large) { model.lastError = nil }
        }
    }
}

// MARK: - Components

struct MenuSeparator: View {
    var body: some View { Divider().padding(.horizontal, 14) }
}

struct SectionHeader: View {
    let text: String
    init(_ text: String) { self.text = text }
    var body: some View {
        Text(text)
            .font(.system(size: 12, weight: .semibold))
            .foregroundStyle(.secondary)
            .padding(.horizontal, 6).padding(.bottom, 2)
            .accessibilityAddTraits(.isHeader)
    }
}

/// A running block: icon in a circle with a progress ring, name, countdown, End.
struct ActiveCard: View {
    let symbol: String
    let title: String
    let start: Date
    let end: Date
    let locked: Bool
    var large = false
    let onEnd: (() -> Void)?

    var body: some View {
        if large {
            content.padding(14).glassPanel(cornerRadius: 20)
        } else {
            content.padding(8)
                .background(.quaternary.opacity(0.45), in: RoundedRectangle(cornerRadius: 12, style: .continuous))
        }
    }

    private var content: some View {
        HStack(spacing: large ? 14 : 10) {
            TimelineView(.periodic(from: .now, by: 15)) { context in
                ZStack {
                    Circle().fill(Color.accentColor.gradient)
                    Image(systemName: symbol)
                        .font(.system(size: large ? 19 : 13, weight: .semibold))
                        .foregroundStyle(.white)
                    if end > start {
                        let progress = min(1, max(0, context.date.timeIntervalSince(start) / end.timeIntervalSince(start)))
                        Circle().inset(by: -3).stroke(.quaternary, lineWidth: 2.5)
                        Circle().inset(by: -3).trim(from: 0, to: progress)
                            .stroke(Color.accentColor, style: StrokeStyle(lineWidth: 2.5, lineCap: .round))
                            .rotationEffect(.degrees(-90))
                    }
                }
                .frame(width: large ? 44 : 28, height: large ? 44 : 28)
                .padding(large ? 4 : 3)
            }
            .accessibilityHidden(true)

            VStack(alignment: .leading, spacing: 1) {
                Text(title).font(.system(size: large ? 16 : 13, weight: large ? .semibold : .medium)).lineLimit(1)
                HStack(spacing: 0) {
                    Text(timerInterval: Date()...max(Date(), end), countsDown: true).monospacedDigit()
                    Text(" left")
                }
                .font(.system(size: large ? 13 : 11))
                .foregroundStyle(.secondary)
            }
            Spacer(minLength: 6)
            if locked {
                Image(systemName: "lock.fill")
                    .font(.system(size: 11))
                    .foregroundStyle(.secondary)
                    .help("Locked until it ends")
                    .accessibilityLabel("Locked")
            } else if let onEnd {
                Button("End", action: onEnd)
                    .glassButtonStyle()
                    .buttonBorderShape(.capsule)
                    .controlSize(large ? .large : .small)
                    .accessibilityLabel("End \(title)")
            }
        }
        .accessibilityElement(children: .contain)
    }
}

/// A selectable blocklist, like a network in the Wi-Fi menu.
struct BlocklistRow: View {
    let list: Blocklist
    let selected: Bool
    let select: () -> Void
    @State private var hovering = false

    var body: some View {
        Button(action: select) {
            HStack(spacing: 9) {
                Image(systemName: list.symbol)
                    .font(.system(size: 11, weight: .semibold))
                    .foregroundStyle(selected ? Color.white : Color.primary)
                    .frame(width: 24, height: 24)
                    .background(selected ? AnyShapeStyle(Color.accentColor) : AnyShapeStyle(.quaternary), in: Circle())
                VStack(alignment: .leading, spacing: 0) {
                    Text(list.name).font(.system(size: 13))
                    Text(list.summary).font(.system(size: 11)).foregroundStyle(.secondary).lineLimit(1)
                }
                Spacer()
                if selected {
                    Image(systemName: "checkmark").font(.system(size: 11, weight: .semibold)).foregroundStyle(.secondary)
                }
            }
            .padding(.horizontal, 6).padding(.vertical, 4)
            .contentShape(Rectangle())
            .background(hovering ? AnyShapeStyle(.quaternary.opacity(0.6)) : AnyShapeStyle(.clear),
                        in: RoundedRectangle(cornerRadius: 6, style: .continuous))
        }
        .buttonStyle(.plain)
        .onHover { hovering = $0 }
        .accessibilityAddTraits(selected ? .isSelected : [])
    }
}

struct DurationPill: View {
    let label: String
    let selected: Bool
    let action: () -> Void

    var body: some View {
        Button(action: action) {
            Text(label)
                .font(.system(size: 12, weight: selected ? .semibold : .regular))
                .monospacedDigit()
                .foregroundStyle(selected ? Color.white : Color.primary)
                .frame(maxWidth: .infinity, minHeight: 24)
                .background(selected ? AnyShapeStyle(Color.accentColor) : AnyShapeStyle(.quaternary.opacity(0.7)), in: Capsule())
                .contentShape(Capsule())
        }
        .buttonStyle(.plain)
        .accessibilityAddTraits(selected ? .isSelected : [])
    }
}

/// Days, hours and minutes for a custom block, up to two weeks, with the end time below.
struct CustomDurationRow: View {
    @Binding var days: Int
    @Binding var hours: Int
    @Binding var minutes: Int

    private static let maxDays = Int(FocusSession.maximumDuration / 86400)

    var body: some View {
        VStack(alignment: .leading, spacing: 6) {
            HStack(spacing: 10) {
                UnitField(value: $days, range: 0...Self.maxDays, step: 1, unit: "days")
                UnitField(value: $hours, range: 0...23, step: 1, unit: "hr")
                UnitField(value: $minutes, range: 0...55, step: 5, unit: "min")
            }
            Group {
                if total > 0 {
                    TimelineView(.periodic(from: .now, by: 30)) { context in
                        Text("Ends \(context.date.addingTimeInterval(TimeInterval(total * 60)).formatted(.dateTime.weekday(.abbreviated).month(.abbreviated).day().hour().minute()))")
                    }
                } else {
                    Text("Choose how long to block.")
                }
            }
            .font(.system(size: 11))
            .foregroundStyle(.secondary)
            .padding(.leading, 2)
        }
        .padding(8)
        .frame(maxWidth: .infinity, alignment: .leading)
        .background(.quaternary.opacity(0.45), in: RoundedRectangle(cornerRadius: 10, style: .continuous))
        .onChange(of: days) { clamp() }
        .onChange(of: hours) { clamp() }
        .onChange(of: minutes) { clamp() }
    }

    private var total: Int { days * 1440 + hours * 60 + minutes }

    /// Two weeks is the longest block: at 14 days, hours and minutes go to zero.
    private func clamp() {
        if days >= Self.maxDays { days = Self.maxDays; hours = 0; minutes = 0 }
    }
}

/// A small number field with a stepper and a unit, like the fields in Date & Time settings.
struct UnitField: View {
    @Binding var value: Int
    let range: ClosedRange<Int>
    let step: Int
    let unit: String

    var body: some View {
        HStack(spacing: 3) {
            TextField(unit, value: Binding(get: { value },
                                           set: { value = min(range.upperBound, max(range.lowerBound, $0)) }),
                      format: .number)
                .textFieldStyle(.roundedBorder)
                .multilineTextAlignment(.trailing)
                .monospacedDigit()
                .frame(width: 34)
                .controlSize(.small)
            Stepper(unit, value: $value, in: range, step: step)
                .labelsHidden()
                .controlSize(.small)
            Text(unit).font(.system(size: 11)).foregroundStyle(.secondary)
        }
        .accessibilityElement(children: .combine)
        .accessibilityLabel(unit)
        .accessibilityValue("\(value)")
    }
}

struct SwitchRow: View {
    let title: String
    let detail: String
    @Binding var isOn: Bool

    var body: some View {
        HStack(spacing: 8) {
            VStack(alignment: .leading, spacing: 0) {
                Text(title).font(.system(size: 13))
                Text(detail).font(.system(size: 11)).foregroundStyle(.secondary)
            }
            Spacer(minLength: 8)
            Toggle(title, isOn: $isOn)
                .labelsHidden()
                .toggleStyle(.switch)
                .controlSize(.mini)
        }
        .padding(.horizontal, 6).padding(.vertical, 4)
        .contentShape(Rectangle())
        .onTapGesture { isOn.toggle() }
        .accessibilityElement(children: .combine)
        .accessibilityAddTraits(.isToggle)
    }
}

/// A plain row that highlights on hover, like an item in a native menu.
struct MenuRow: View {
    let title: String
    var shortcut: String? = nil
    var disabled = false
    let action: () -> Void
    @State private var hovering = false

    var body: some View {
        Button(action: action) {
            HStack {
                Text(title).font(.system(size: 13))
                Spacer()
                if let shortcut { Text(shortcut).font(.system(size: 12)).foregroundStyle(.tertiary) }
            }
            .padding(.horizontal, 9).padding(.vertical, 4)
            .foregroundStyle(hovering && !disabled ? Color.white : (disabled ? Color.secondary : Color.primary))
            .background(hovering && !disabled ? AnyShapeStyle(Color.accentColor) : AnyShapeStyle(.clear),
                        in: RoundedRectangle(cornerRadius: 5, style: .continuous))
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .disabled(disabled)
        .onHover { hovering = $0 }
    }
}

struct Callout: View {
    let symbol: String, tint: Color, title: String, text: String, action: String
    var large = false
    var perform: () -> Void

    var body: some View {
        if large {
            content.padding(16).glassPanel(cornerRadius: 20, tint: tint.opacity(0.18))
        } else {
            content.padding(10)
                .background(.quaternary.opacity(0.45), in: RoundedRectangle(cornerRadius: 12, style: .continuous))
        }
    }

    private var content: some View {
        HStack(alignment: .top, spacing: 10) {
            Image(systemName: symbol)
                .font(.system(size: 13))
                .foregroundStyle(tint)
                .frame(width: 18)
                .accessibilityHidden(true)
            VStack(alignment: .leading, spacing: 5) {
                Text(title).font(.system(size: large ? 14 : 12, weight: .semibold))
                Text(text).font(.system(size: large ? 13 : 11)).foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
                Button(action, action: perform)
                    .glassButtonStyle()
                    .buttonBorderShape(.capsule)
                    .controlSize(large ? .regular : .small)
            }
            Spacer(minLength: 0)
        }
    }
}
