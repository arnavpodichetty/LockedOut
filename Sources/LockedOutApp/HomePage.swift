import SwiftUI
import LockedOutCore

/// The main window's Focus page: what's blocked now, starting a block, and today at a glance,
/// in glass panels.
struct HomePage: View {
    @Environment(AppModel.self) private var model
    @State private var selectedList: UUID?
    @State private var minutes = 60
    @State private var custom = false
    @State private var customDays = 0
    @State private var customHours = 0
    @State private var customMinutes = 0
    @State private var enforce = false
    @State private var confirmEnforce = false
    @State private var askPassword = false

    private let durations = [30, 45, 60, 120]

    var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 22) {
                header

                if model.hasActiveBlocks {
                    VStack(alignment: .leading, spacing: 10) {
                        PageSectionTitle("Blocking Now")
                        ActiveBlocks(large: true)
                    }
                }

                if model.hasStatusCallouts {
                    VStack(spacing: 10) { StatusCallouts(large: true) }
                }

                startPanel
                todayPanel
            }
            .frame(maxWidth: 680)
            .padding(.horizontal, 32)
            .padding(.vertical, 28)
            .frame(maxWidth: .infinity)
        }
        .task { await model.refreshDaemon() }
        .alert("Start a Lockdown?", isPresented: $confirmEnforce) {
            Button("Cancel", role: .cancel) {}
            Button("Start Lockdown") { start(enforced: true) }
        } message: {
            Text("No ending early, no breaks, no quitting or uninstalling LockedOut until it’s over.")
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

    // MARK: Header

    private var header: some View {
        HStack(spacing: 16) {
            Image(systemName: model.policy.isActive ? "lock" : "lock.open")
                .font(.system(size: 26, weight: .semibold))
                .foregroundStyle(Color.primary)
                .contentTransition(.symbolEffect(.replace))
                .frame(width: 64, height: 64)
                .glassPanel(cornerRadius: 32)
                .accessibilityHidden(true)
            VStack(alignment: .leading, spacing: 3) {
                Text(headline)
                    .font(.system(size: 28, weight: .bold))
                Text(subheadline)
                    .font(.title3)
                    .foregroundStyle(.secondary)
            }
            Spacer()
        }
        .accessibilityElement(children: .combine)
    }

    private var headline: String {
        if model.policy.isEnforced { return "In Lockdown" }
        if model.breakEnds != nil { return "On a Break" }
        return model.policy.isActive ? "Blocking" : "Ready to Focus"
    }

    private var subheadline: String {
        if let until = model.policy.blockedUntil, model.policy.isActive {
            return "Until \(until.formatted(date: Calendar.current.isDateInToday(until) ? .omitted : .abbreviated, time: .shortened))"
        }
        if let resumes = model.breakEnds {
            return "Blocking starts again at \(resumes.formatted(date: .omitted, time: .shortened))"
        }
        return "Choose what to block and for how long."
    }

    // MARK: Start a block

    private var startPanel: some View {
        VStack(alignment: .leading, spacing: 18) {
            PageSectionTitle(model.startReplacesBlock ? "Change Block" : "Start a Block")

            if model.config.blocklists.isEmpty {
                HStack {
                    Text("Make a blocklist to get started.").foregroundStyle(.secondary)
                    Spacer()
                    Button("New Blocklist…") { model.mainPage = .blocklists }
                        .glassButtonStyle()
                }
            } else {
                LazyVGrid(columns: [GridItem(.adaptive(minimum: 180), spacing: 10)], spacing: 10) {
                    ForEach(shownLists) { list in
                        BlocklistTile(list: list, selected: chosenList == list.id) { selectedList = list.id }
                    }
                }
            }

            VStack(alignment: .leading, spacing: 10) {
                Text("How Long").font(.headline)
                GlassGroup(spacing: 6) {
                    HStack(spacing: 6) {
                        ForEach(durations, id: \.self) { m in
                            DurationChip(label: formatDuration(TimeInterval(m * 60)), selected: !custom && minutes == m) {
                                withAnimation(.snappy) { minutes = m; custom = false }
                            }
                        }
                        DurationChip(label: "Custom", selected: custom) {
                            withAnimation(.snappy) { custom = true }
                        }
                    }
                }
                if custom {
                    CustomDurationRow(days: $customDays, hours: $customHours, minutes: $customMinutes)
                        .transition(.opacity.combined(with: .move(edge: .top)))
                }
            }

            HStack {
                VStack(alignment: .leading, spacing: 2) {
                    Text("Lockdown")
                    Text("No ending early, no breaks, no quitting or uninstalling LockedOut until it’s over.")
                        .font(.callout)
                        .foregroundStyle(.secondary)
                }
                Spacer(minLength: 12)
                Toggle("Lockdown", isOn: $enforce)
                    .labelsHidden()
                    .toggleStyle(.switch)
            }

            Button {
                begin()
            } label: {
                Label(blockMinutes > 0 ? "\(model.startReplacesBlock ? "Restart" : "Block") for \(formatDuration(TimeInterval(blockMinutes * 60)))" : "Start Block",
                      systemImage: enforce ? "lock.fill" : model.startReplacesBlock ? "arrow.clockwise" : "play.fill")
                    .font(.system(size: 15, weight: .semibold))
                    .frame(maxWidth: .infinity)
                    .padding(.vertical, 4)
            }
            .glassButtonStyle(prominent: true)
            .buttonBorderShape(.capsule)
            .controlSize(.extraLarge)
            .keyboardShortcut(.defaultAction)
            .disabled(chosenList == nil || blockMinutes <= 0 || model.lockedSession != nil)

            if let locked = model.lockedSession {
                Label("In lockdown until \(locked.end.formatted(date: .omitted, time: .shortened)). You can start a new block when it’s over.",
                      systemImage: "lock.fill")
                    .font(.callout)
                    .foregroundStyle(.secondary)
            } else if model.startReplacesBlock {
                Label("Replaces the block that’s running and restarts the timer.", systemImage: "arrow.clockwise")
                    .font(.callout)
                    .foregroundStyle(.secondary)
            }
        }
        .padding(22)
        .glassPanel()
    }

    /// The picked blocklist if it still has a tile, otherwise the first tile.
    private var chosenList: UUID? {
        let shown = shownLists
        if let id = selectedList, shown.contains(where: { $0.id == id }) { return id }
        return shown.first?.id
    }

    /// The blocklists with Show on Home turned on.
    private var shownLists: [Blocklist] {
        model.config.blocklists.filter(\.showOnHome)
    }

    private var blockMinutes: Int {
        FocusSession.minutes(custom: custom, preset: minutes, days: customDays, hours: customHours, minutes: customMinutes)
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

    // MARK: Today

    private var todayPanel: some View {
        VStack(alignment: .leading, spacing: 14) {
            PageSectionTitle("Today")
            TodayTiles()
            LimitsToday()
        }
        .padding(22)
        .glassPanel()
    }
}

/// Today's focus time, blocks and time on the Mac. Its own view, so the usage updates every
/// few seconds redraw only these tiles, not the page around them.
struct TodayTiles: View {
    @Environment(AppModel.self) private var model

    var body: some View {
        let today = model.stats.day(Date())
        HStack(spacing: 10) {
            GlanceTile(symbol: "target", tint: .indigo, value: formatDuration(today.focusSeconds), label: "Focused")
            GlanceTile(symbol: "hand.raised.fill", tint: .red, value: "\(today.blocks)", label: today.blocks == 1 ? "Block" : "Blocks")
            GlanceTile(symbol: "desktopcomputer", tint: .teal, value: formatDuration(today.activeSeconds), label: "On Your Mac")
        }
    }
}

/// Time used today on each blocklist with a daily limit.
struct LimitsToday: View {
    @Environment(AppModel.self) private var model

    var body: some View {
        let limited = model.config.blocklists.filter { $0.dailyLimitMinutes != nil }
        if !limited.isEmpty {
            VStack(alignment: .leading, spacing: 10) {
                Text("Daily Limits").font(.headline)
                ForEach(limited) { list in
                    LimitRow(list: list,
                             used: model.limitUsage.used(list.id, at: Date()),
                             timeUp: model.config.dailyLimitSession(for: list.id, at: Date()) != nil)
                }
            }
            .padding(.top, 4)
        }
    }
}

struct LimitRow: View {
    let list: Blocklist
    let used: TimeInterval
    let timeUp: Bool

    private var limit: TimeInterval { TimeInterval((list.dailyLimitMinutes ?? 0) * 60) }

    var body: some View {
        HStack(spacing: 10) {
            Image(systemName: list.symbol)
                .font(.system(size: 12, weight: .semibold))
                .foregroundStyle(Color.accentColor)
                .frame(width: 26, height: 26)
                .background(Color.accentColor.opacity(0.14), in: Circle())
            VStack(alignment: .leading, spacing: 4) {
                HStack {
                    Text(list.name).font(.system(size: 13, weight: .medium))
                    Spacer()
                    Text(timeUp ? "Time’s up until midnight" : "\(formatDuration(used)) of \(formatDuration(limit))")
                        .font(.system(size: 12))
                        .monospacedDigit()
                        .foregroundStyle(timeUp ? AnyShapeStyle(Color.orange) : AnyShapeStyle(.secondary))
                }
                ProgressView(value: timeUp ? 1 : min(1, limit > 0 ? used / limit : 0))
                    .tint(timeUp || limit - used <= 5 * 60 ? .orange : .accentColor)
            }
        }
        .accessibilityElement(children: .combine)
    }
}

extension Blocklist {
    /// "10 apps, 8 sites".
    var summary: String {
        func count(_ n: Int, _ noun: String) -> String? { n == 0 ? nil : "\(n) \(noun)\(n == 1 ? "" : "s")" }
        let parts = [count(apps.count, "app"), count(websites.count, "site"), count(keywords.count, "keyword")].compactMap { $0 }
        return parts.isEmpty ? "Empty" : parts.joined(separator: ", ")
    }
}

extension LockedOutConfig {
    /// `id` if that blocklist still exists, otherwise the first blocklist.
    func chosenList(_ id: UUID?) -> UUID? {
        if let id, blocklist(id) != nil { return id }
        return blocklists.first?.id
    }
}

extension FocusSession {
    /// The length picked in a start panel, in minutes, capped at two weeks.
    static func minutes(custom: Bool, preset: Int, days: Int, hours: Int, minutes: Int) -> Int {
        let total = custom ? days * 1440 + hours * 60 + minutes : preset
        return min(total, Int(maximumDuration / 60))
    }
}

// MARK: - Components

struct PageSectionTitle: View {
    let text: String
    init(_ text: String) { self.text = text }
    var body: some View {
        Text(text)
            .font(.title3.weight(.semibold))
            .accessibilityAddTraits(.isHeader)
    }
}

/// A blocklist to pick, as a tile with its symbol and what it blocks.
struct BlocklistTile: View {
    let list: Blocklist
    let selected: Bool
    let select: () -> Void
    @State private var hovering = false

    var body: some View {
        Button(action: select) {
            HStack(spacing: 12) {
                Image(systemName: list.symbol)
                    .font(.system(size: 15, weight: .semibold))
                    .foregroundStyle(selected ? Color.white : Color.accentColor)
                    .frame(width: 36, height: 36)
                    .background(selected ? AnyShapeStyle(Color.accentColor.gradient) : AnyShapeStyle(Color.accentColor.opacity(0.14)),
                                in: Circle())
                    // A badge on the icon, not a trailing column, so the summary keeps its width.
                    .overlay(alignment: .bottomTrailing) {
                        if selected {
                            Image(systemName: "checkmark.circle.fill")
                                .font(.system(size: 14))
                                .symbolRenderingMode(.palette)
                                .foregroundStyle(.white, Color.accentColor)
                                .background(Circle().fill(.background).padding(-1.5))
                                .offset(x: 4, y: 4)
                                .transition(.scale.combined(with: .opacity))
                        }
                    }
                VStack(alignment: .leading, spacing: 2) {
                    Text(list.name).font(.system(size: 14, weight: .semibold)).lineLimit(1)
                    Text(list.summary).font(.system(size: 12)).foregroundStyle(.secondary).lineLimit(1)
                }
                Spacer(minLength: 0)
            }
            .padding(12)
            .background(fill, in: RoundedRectangle(cornerRadius: 16, style: .continuous))
            .overlay(
                RoundedRectangle(cornerRadius: 16, style: .continuous)
                    .strokeBorder(selected ? Color.accentColor.opacity(0.7) : Color.primary.opacity(0.06), lineWidth: selected ? 1.5 : 1)
            )
            .contentShape(RoundedRectangle(cornerRadius: 16, style: .continuous))
        }
        .buttonStyle(.plain)
        .onHover { hovering = $0 }
        .animation(.snappy(duration: 0.2), value: selected)
        .animation(.easeOut(duration: 0.15), value: hovering)
        .accessibilityAddTraits(selected ? .isSelected : [])
    }

    private var fill: AnyShapeStyle {
        if selected { return AnyShapeStyle(Color.accentColor.opacity(0.12)) }
        return AnyShapeStyle(Color.primary.opacity(hovering ? 0.08 : 0.04))
    }
}

/// A length to pick: tinted glass when chosen, clear glass otherwise.
struct DurationChip: View {
    let label: String
    let selected: Bool
    let action: () -> Void

    var body: some View {
        Button(action: action) {
            Text(label)
                .font(.system(size: 13, weight: selected ? .semibold : .medium))
                .monospacedDigit()
                .frame(maxWidth: .infinity)
        }
        .glassButtonStyle(prominent: selected)
        .buttonBorderShape(.capsule)
        .controlSize(.large)
        .accessibilityAddTraits(selected ? .isSelected : [])
    }
}

struct GlanceTile: View {
    let symbol: String, tint: Color, value: String, label: String

    var body: some View {
        VStack(alignment: .leading, spacing: 6) {
            Image(systemName: symbol)
                .font(.system(size: 14, weight: .semibold))
                .foregroundStyle(tint)
            Text(value)
                .font(.system(size: 22, weight: .bold, design: .rounded))
                .monospacedDigit()
                .lineLimit(1)
                .minimumScaleFactor(0.7)
            Text(label)
                .font(.system(size: 12))
                .foregroundStyle(.secondary)
        }
        .frame(maxWidth: .infinity, alignment: .leading)
        .padding(14)
        .background(tint.opacity(0.08), in: RoundedRectangle(cornerRadius: 16, style: .continuous))
        .accessibilityElement(children: .combine)
    }
}
