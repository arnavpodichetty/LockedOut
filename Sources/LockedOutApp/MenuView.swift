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
    @State private var customDays = 0
    @State private var customHours = 0
    @State private var customMinutes = 0
    @State private var enforce = false
    @State private var controlsHeight: CGFloat?
    @State private var sessionPrompt: SessionPrompt?

    private let durations = [30, 45, 60, 120]

    var body: some View {
        VStack(alignment: .leading, spacing: 0) {
            titleRow
                .padding(.horizontal, 14).padding(.top, 12).padding(.bottom, 10)

            // Keep the app commands reachable with many lists, blocks or permission notices.
            let available = max(280, (NSScreen.main?.visibleFrame.height ?? 800) - 200)
            ScrollView {
                blockControls
                    .onGeometryChange(for: CGFloat.self) { $0.size.height.rounded(.up) } action: {
                        controlsHeight = $0
                    }
            }
            .scrollBounceBehavior(.basedOnSize)
            .frame(height: min(controlsHeight ?? available, available))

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
                .help(model.policy.isEnforced ? "LockedOut can’t be quit during a lockdown." : "")
            }
            .padding(.horizontal, 5).padding(.vertical, 5)
        }
        .frame(width: 300)
        .task { await model.refreshDaemon() }
        .sessionPrompt($sessionPrompt)
    }

    private var blockControls: some View {
        VStack(alignment: .leading, spacing: 0) {
            if hasActive {
                VStack(spacing: 6) { ActiveBlocks(prompt: $sessionPrompt) }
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
        }
    }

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
        if model.policy.isActive { return model.policy.isEnforced ? "Lockdown" : "Blocking" }
        if model.breakEnds != nil { return "On a break" }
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

            SwitchRow(title: "Lockdown", detail: "Can’t be ended early", isOn: $enforce)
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
                Text("Lockdown until \(locked.end.formatted(date: .omitted, time: .shortened)).")
                    .font(.system(size: 11)).foregroundStyle(.secondary)
                    .padding(.horizontal, 4)
            } else if model.startReplacesBlock {
                Text("Replaces the block that’s running.")
                    .font(.system(size: 11)).foregroundStyle(.secondary)
                    .padding(.horizontal, 4)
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

    private func begin() {
        guard let id = chosenList, blockMinutes > 0 else { return }
        let duration = blockMinutes, lockdown = enforce
        SessionPrompt.request(.start(lockdown: lockdown), model: model, prompt: $sessionPrompt) { reason in
            let started = model.startBlock(blocklistIDs: [id], minutes: duration, enforced: lockdown, reason: reason)
            if started { enforce = false }
            return started
        }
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

/// Every running block, with Break and End buttons (End is behind the password, if one is set).
struct ActiveBlocks: View {
    @Environment(AppModel.self) private var model
    /// Glass panels for the main window instead of menu cards.
    var large = false
    @Binding var prompt: SessionPrompt?

    var body: some View {
        Group {
            ForEach(model.activeSessions) { session in
                let locked = session.enforced || model.lockedUntil(session: session.id) != nil
                ActiveCard(symbol: session.isDailyLimit ? "hourglass" : locked ? "lock.fill" : "lock", title: session.name,
                           start: session.start, end: session.end, large: large,
                           trailing: trailing(for: session, locked: locked))
            }
            ForEach(model.otherLocks) { lock in
                ActiveCard(symbol: "lock.fill", title: lock.reason,
                           start: lock.createdAt, end: lock.until, large: large, trailing: .locked)
            }
        }
    }

    private func trailing(for session: FocusSession, locked: Bool) -> ActiveCard.Trailing {
        if session.isDailyLimit { return .dailyLimit }
        if locked { return .locked }
        if session.isOnBreak(at: Date()), let until = session.breakEnd {
            return .onBreak(until: until) { model.endBreak(session.id) }
        }
        return .controls(nextBreak: model.config.nextBreakAllowed(at: Date()), takeBreak: { minutes in
            SessionPrompt.request(.takeBreak(minutes), model: model, prompt: $prompt) { reason in
                model.mutate { $0.startBreak(session.id, minutes: minutes, now: Date(), reason: reason) }
            }
        }, end: {
            SessionPrompt.request(.end, model: model, prompt: $prompt) { reason in
                model.mutate { $0.endSession(session.id, now: Date(), reason: reason) }
            }
        })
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
            .padding(.horizontal, 4).padding(.bottom, 2)
            .accessibilityAddTraits(.isHeader)
    }
}

/// A running block: icon in a circle with a progress ring, name, countdown, and what can be
/// done about it.
struct ActiveCard: View {
    enum Trailing {
        /// Can't be paused or ended early.
        case locked
        /// Blocked until midnight by a daily limit.
        case dailyLimit
        /// Break (once `nextBreak` has passed, or now if nil) and End.
        case controls(nextBreak: Date?, takeBreak: (Int) -> Void, end: () -> Void)
        /// On a break until `until`.
        case onBreak(until: Date, endBreak: () -> Void)
    }

    let symbol: String
    let title: String
    let start: Date
    let end: Date
    var large = false
    let trailing: Trailing

    var body: some View {
        if large {
            content.padding(14).glassPanel(cornerRadius: 20)
        } else {
            content.padding(8)
                .background(.quaternary.opacity(0.45), in: RoundedRectangle(cornerRadius: 12, style: .continuous))
        }
    }

    private var breakEnd: Date? { if case .onBreak(let until, _) = trailing { until } else { nil } }

    private var content: some View {
        // Redrawn every few seconds so Break turns on when the time between breaks has passed.
        TimelineView(.periodic(from: .now, by: 5)) { context in
            let onBreak = breakEnd.map { $0 > context.date } ?? false
            HStack(spacing: large ? 14 : 10) {
                ZStack {
                    Circle().fill(onBreak ? AnyShapeStyle(Color.orange.gradient) : AnyShapeStyle(Color.accentColor.gradient))
                    Image(systemName: onBreak ? "cup.and.saucer.fill" : symbol)
                        .font(.system(size: large ? 17 : 12, weight: .semibold))
                        .foregroundStyle(.white)
                    if end > start {
                        let progress = min(1, max(0, context.date.timeIntervalSince(start) / end.timeIntervalSince(start)))
                        Circle().inset(by: -3).stroke(.quaternary, lineWidth: 2.5)
                        Circle().inset(by: -3).trim(from: 0, to: progress)
                            .stroke(onBreak ? Color.orange : Color.accentColor, style: StrokeStyle(lineWidth: 2.5, lineCap: .round))
                            .rotationEffect(.degrees(-90))
                    }
                }
                .frame(width: large ? 44 : 28, height: large ? 44 : 28)
                .padding(large ? 4 : 3)
                .accessibilityHidden(true)

                VStack(alignment: .leading, spacing: 1) {
                    Text(title).font(.system(size: large ? 16 : 13, weight: large ? .semibold : .medium)).lineLimit(1)
                    subtitle(now: context.date, onBreak: onBreak)
                        .font(.system(size: large ? 13 : 11))
                        .lineLimit(1)
                }
                Spacer(minLength: 6)
                buttons(now: context.date)
            }
        }
        .accessibilityElement(children: .contain)
    }

    @ViewBuilder private func subtitle(now: Date, onBreak: Bool) -> some View {
        if onBreak, let breakEnd {
            HStack(spacing: 0) {
                Text("On a break · resumes in ")
                Text(timerInterval: now...max(now, breakEnd), countsDown: true).monospacedDigit()
            }
            .foregroundStyle(.orange)
        } else {
            HStack(spacing: 0) {
                Text(timerInterval: now...max(now, end), countsDown: true).monospacedDigit()
                Text(" left")
                if case .controls(let next?, _, _) = trailing, next > now {
                    Text(" · next break in \(formatDuration(max(60, next.timeIntervalSince(now))))")
                }
            }
            .foregroundStyle(.secondary)
        }
    }

    @ViewBuilder private func buttons(now: Date) -> some View {
        switch trailing {
        case .locked:
            Image(systemName: "lock.fill")
                .font(.system(size: 11))
                .foregroundStyle(.secondary)
                .help("Lockdown: can’t be ended early")
                .accessibilityLabel("Lockdown")
        case .dailyLimit:
            Text("Daily limit")
                .font(.system(size: 11, weight: .medium))
                .foregroundStyle(.secondary)
                .help("This list’s time ran out today. It’s blocked until midnight.")
        case .controls(let next, let takeBreak, let end):
            let available = next.map { $0 <= now } ?? true
            HStack(spacing: 6) {
                Menu {
                    ForEach(AppSettings.breakLengthChoices, id: \.self) { m in
                        Button("\(m) Minute\(m == 1 ? "" : "s")") { takeBreak(m) }
                    }
                } label: {
                    Text("Break")
                }
                .menuStyle(.button)
                .menuIndicator(.hidden)
                .fixedSize()
                .glassButtonStyle()
                .buttonBorderShape(.capsule)
                .controlSize(large ? .large : .small)
                .disabled(!available)
                .help(available ? "Stop blocking for a few minutes. The block starts again by itself."
                                : "Your next break is at \(next?.formatted(date: .omitted, time: .shortened) ?? "")")
                .accessibilityLabel("Take a break from \(title)")
                Button("End", action: end)
                    .glassButtonStyle()
                    .buttonBorderShape(.capsule)
                    .controlSize(large ? .large : .small)
                    .accessibilityLabel("End \(title)")
            }
        case .onBreak(_, let endBreak):
            Button("End Break", action: endBreak)
                .glassButtonStyle(prominent: true)
                .buttonBorderShape(.capsule)
                .controlSize(large ? .large : .small)
                .help("Start blocking again now")
        }
    }
}

/// A selectable blocklist, like a network in the Wi-Fi menu.
struct BlocklistRow: View {
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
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
                    Text(list.name).font(.system(size: 13)).lineLimit(1)
                    Text(list.summary).font(.system(size: 11)).foregroundStyle(.secondary).lineLimit(1)
                }
                Spacer()
                Image(systemName: "checkmark")
                    .font(.system(size: 11, weight: .semibold))
                    .foregroundStyle(.secondary)
                    .opacity(selected ? 1 : 0)
                    .accessibilityHidden(true)
            }
            .padding(.horizontal, 4).padding(.vertical, 4)
            .contentShape(Rectangle())
            .background(hovering ? AnyShapeStyle(.quaternary.opacity(0.6)) : AnyShapeStyle(.clear),
                        in: RoundedRectangle(cornerRadius: 6, style: .continuous))
        }
        .buttonStyle(.plain)
        .onHover { hovering = $0 }
        .animation(reduceMotion ? nil : .easeOut(duration: 0.1), value: hovering)
        .animation(reduceMotion ? nil : .easeOut(duration: 0.14), value: selected)
        .accessibilityAddTraits(selected ? .isSelected : [])
    }
}

struct DurationPill: View {
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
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
        .animation(reduceMotion ? nil : .easeOut(duration: 0.14), value: selected)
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
        .padding(.horizontal, 4).padding(.vertical, 4)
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
                if let shortcut { Text(shortcut).font(.system(size: 12)).foregroundStyle(hovering && !disabled ? Color.white : Color.secondary) }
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
