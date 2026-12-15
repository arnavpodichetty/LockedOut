import AppKit
import SwiftUI
import LockedOutCore
import os
import IOKit.pwr_mgt

private let log = Logger(subsystem: LockedOutIdentifiers.appBundleID, category: "usage")

/// Samples what's in front every 5 seconds, for usage statistics and daily limits. Idle time
/// (no input for 2 minutes) doesn't count, except toward a daily limit while a video plays.
/// Pauses while the screen is asleep.
@MainActor
final class UsageTracker {
    private unowned let model: AppModel
    private var timer: Task<Void, Never>?
    private var lastSample = Date()
    private var lastSave = Date()
    private var dirty = false
    func markDirty() { dirty = true }
    private var paused = false
    private var observers: [NSObjectProtocol] = []
    private var limits = DailyLimitMatcher(blocklists: [])
    private var limitLists: [Blocklist] = []
    /// Lists already warned about today ("5 minutes left").
    private var warned: Set<UUID> = []
    private var warnedDay = ""
    private var lastLimitSave = Date()

    static let interval: TimeInterval = 5
    static let idleThreshold: TimeInterval = 120

    init(model: AppModel) { self.model = model }

    func start() {
        guard timer == nil else { return }
        let nc = NSWorkspace.shared.notificationCenter
        for (name, value) in [(NSWorkspace.screensDidSleepNotification, true), (NSWorkspace.screensDidWakeNotification, false),
                              (NSWorkspace.sessionDidResignActiveNotification, true), (NSWorkspace.sessionDidBecomeActiveNotification, false)] {
            observers.append(nc.addObserver(forName: name, object: nil, queue: .main) { [weak self] _ in
                MainActor.assumeIsolated {
                    self?.paused = value
                    self?.lastSample = Date()
                }
            })
        }
        observers.append(nc.addObserver(forName: NSWorkspace.willSleepNotification, object: nil, queue: .main) { [weak self] _ in
            MainActor.assumeIsolated { self?.save() }
        })
        timer = Task { [weak self] in
            while !Task.isCancelled {
                try? await Task.sleep(for: .seconds(Self.interval), tolerance: .seconds(1))
                guard !Task.isCancelled else { return }
                await self?.sample()
            }
        }
    }

    private var needed: Bool {
        model.config.settings.trackUsage || !limits.isEmpty
    }

    /// Rebuilds the limit matcher when the blocklists change.
    private func refreshLimits() {
        let lists = model.config.blocklists
        guard lists != limitLists else { return }
        limitLists = lists
        limits = DailyLimitMatcher(blocklists: lists)
    }

    private func sample() async {
        let now = Date()
        // Never credit more than one interval (sleep, a stalled timer, a clock change).
        let elapsed = min(max(0, now.timeIntervalSince(lastSample)), Self.interval * 2)
        lastSample = now
        refreshLimits()
        if model.limitUsage.rollOver(now) { model.saveLimitUsage() }
        checkLimits(now: now)
        defer { if dirty, now.timeIntervalSince(lastSave) >= 30 { save() } }
        guard !paused, needed else { return }

        let idle = CGEventSource.secondsSinceLastEventType(.combinedSessionState, eventType: CGEventType(rawValue: ~0)!)
        // Watching a video counts toward a limit even without touching the Mac.
        let watching = idle >= Self.idleThreshold && !limits.isEmpty && Self.displaySleepPrevented()
        guard idle < Self.idleThreshold || watching, let front = NSWorkspace.shared.frontmostApplication,
              front.processIdentifier != getpid() else { return }

        let identity = model.blocker.identity(of: front)
        var page: (url: String, title: String)?
        if let b = BrowserCatalog.info(bundleID: front.bundleIdentifier),
           model.config.settings.trackUsage || limits.needsPages {
            page = await model.browsers.frontPage(b)
            guard !paused, !Task.isCancelled else { return }
        }
        if !watching { record(identity: identity, url: page?.url, seconds: elapsed, now: now) }
        countLimits(identity: identity, url: page?.url, title: page?.title, seconds: elapsed, now: now)
    }

    /// Adds time to each limited list in use, unless a block already covers it.
    private func countLimits(identity: AppIdentity, url: String?, title: String?, seconds: TimeInterval, now: Date) {
        guard !limits.isEmpty, seconds > 0 else { return }
        let blocked = Set(model.policy.groups.map(\.blocklistID))
        let inUse = limits.lists(app: identity, url: url, title: title).filter { !blocked.contains($0.id) }
        guard !inUse.isEmpty else { return }
        for list in inUse { model.limitUsage.add(seconds, to: list.id, at: now) }
        checkLimits(now: now)
        if now.timeIntervalSince(lastLimitSave) >= 15 {
            lastLimitSave = now
            model.saveLimitUsage()
        }
    }

    /// Blocks lists whose limit has run out, and warns once when 5 minutes are left.
    private func checkLimits(now: Date) {
        guard !limits.isEmpty else { return }
        let day = UsageStats.dayKey(now)
        if day != warnedDay { warnedDay = day; warned = [] }
        for entry in limits.entries {
            let used = model.limitUsage.used(entry.list.id, at: now)
            if used >= entry.limit {
                if model.config.dailyLimitSession(for: entry.list.id, at: now) == nil {
                    model.saveLimitUsage()
                    model.startDailyLimit(entry.list)
                }
            } else if entry.limit > 5 * 60, entry.limit - used <= 5 * 60, !warned.contains(entry.list.id) {
                warned.insert(entry.list.id)
                if model.config.settings.showHUD {
                    model.blocker.hud.show(symbol: "hourglass", message: "5 minutes left for \(entry.list.name) today", duration: 3)
                }
            }
        }
    }

    /// An app is keeping the display awake, as browsers and video players do during playback.
    static func displaySleepPrevented() -> Bool {
        var status: Unmanaged<CFDictionary>?
        guard IOPMCopyAssertionsStatus(&status) == kIOReturnSuccess,
              let dict = status?.takeRetainedValue() as? [String: Any] else { return false }
        let key = kIOPMAssertPreventUserIdleDisplaySleep as String
        return (dict[key] as? Int ?? 0) > 0
    }

    private func record(identity: AppIdentity, url: String?, seconds: TimeInterval, now: Date) {
        let settings = model.config.settings
        if settings.trackUsage {
            let host = url.flatMap(NormalizedURL.init).map(\.host)
            // A daily limit running out isn't focusing; a block you started (or a lock) is.
            let limitIDs = Set(model.config.sessions.filter(\.isDailyLimit).map(\.id))
            let focusing = model.policy.sources.contains { !limitIDs.contains($0.id) }
            model.recordStats { day in
                day.apps[identity.name, default: 0] += seconds
                if let host, !host.isEmpty { day.sites[host, default: 0] += seconds }
                if focusing { day.focusSeconds += seconds }
            }
        }
    }

    func stop() {
        timer?.cancel()
        timer = nil
        for observer in observers { NSWorkspace.shared.notificationCenter.removeObserver(observer) }
        observers.removeAll()
    }

    func save() {
        model.saveLimitUsage()
        guard dirty else { return }
        dirty = false
        lastSave = Date()
        model.saveUsage()
    }
}
