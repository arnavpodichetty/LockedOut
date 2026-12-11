import AppKit
import SwiftUI
import LockedOutCore
import os

private let log = Logger(subsystem: LockedOutIdentifiers.appBundleID, category: "usage")

/// Samples what's in front every 5 seconds for usage statistics. Idle time (no input for
/// 2 minutes) doesn't count. Pauses while the screen is asleep.
@MainActor
final class UsageTracker {
    private unowned let model: AppModel
    private var timer: Task<Void, Never>?
    private var lastSample = Date()
    private var lastSave = Date()
    private var dirty = false
    private var paused = false
    private var observers: [NSObjectProtocol] = []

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
                await self?.sample()
            }
        }
    }

    private var needed: Bool {
        model.config.settings.trackUsage
    }

    private func sample() async {
        let now = Date()
        // Never credit more than one interval (sleep, a stalled timer, a clock change).
        let elapsed = min(max(0, now.timeIntervalSince(lastSample)), Self.interval * 2)
        lastSample = now
        guard !paused, needed else { return }

        let idle = CGEventSource.secondsSinceLastEventType(.combinedSessionState, eventType: CGEventType(rawValue: ~0)!)
        guard idle < Self.idleThreshold, let front = NSWorkspace.shared.frontmostApplication,
              front.processIdentifier != getpid() else { return }

        let identity = model.blocker.identity(of: front)
        var url: String?
        if let b = BrowserCatalog.info(bundleID: front.bundleIdentifier), b.family != .unreadable {
            url = await model.browsers.frontPage(b)
        }
        record(identity: identity, url: url, seconds: elapsed, now: now)
        if dirty, now.timeIntervalSince(lastSave) >= 30 { save() }
    }

    private func record(identity: AppIdentity, url: String?, seconds: TimeInterval, now: Date) {
        let settings = model.config.settings
        if settings.trackUsage {
            let host = url.flatMap(NormalizedURL.init).map(\.host)
            let focusing = model.policy.isActive
            model.recordStats { day in
                day.apps[identity.name, default: 0] += seconds
                if let host, !host.isEmpty { day.sites[host, default: 0] += seconds }
                if focusing { day.focusSeconds += seconds }
            }
            dirty = true
        }
    }

    func save() {
        guard dirty else { return }
        dirty = false
        lastSave = Date()
        model.saveUsage()
    }
}
