import Foundation

/// Stored separately from the configuration read by the background service.
public struct SessionReason: Codable, Identifiable, Equatable, Sendable {
    public enum Action: Codable, Equatable, Sendable {
        case end, restart, takeBreak(Int)
    }

    public let id: UUID
    public let date: Date
    public let action: Action
    public let text: String

    public init?(_ reason: String, action: Action, settings: AppSettings, date: Date = Date()) {
        guard settings.intentionalAccess, settings.saveReasons else { return nil }
        let text = reason.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !text.isEmpty else { return nil }
        self.id = UUID()
        self.date = date
        self.action = action
        self.text = text
    }
}
