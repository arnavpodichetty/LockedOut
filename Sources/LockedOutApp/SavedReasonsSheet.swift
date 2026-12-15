import SwiftUI
import LockedOutCore

struct SavedReasonsSheet: View {
    @Environment(AppModel.self) private var model
    @Environment(\.dismiss) private var dismiss
    @State private var entries: [SessionReason] = []
    @State private var loading = true
    @State private var confirmClear = false
    @State private var errorMessage: String?

    var body: some View {
        VStack(alignment: .leading, spacing: 16) {
            Text("Saved Reasons").font(.title3.bold())
            Group {
                if loading {
                    ProgressView()
                } else if entries.isEmpty && errorMessage != nil {
                    Image(systemName: "exclamationmark.triangle").font(.largeTitle)
                } else if entries.isEmpty {
                    ContentUnavailableView("No Saved Reasons", systemImage: "text.bubble",
                        description: Text(model.config.settings.intentionalAccess && model.config.settings.saveReasons
                            ? "Reasons will appear here after you take a break, end a block early, or restart it."
                            : "Turn on Intentional Access and Save Reasons to keep a history here."))
                } else {
                    ScrollView {
                        LazyVStack(alignment: .leading, spacing: 12) {
                            ForEach(entries.reversed()) { entry in
                                VStack(alignment: .leading, spacing: 6) {
                                    HStack {
                                        Text(label(entry.action)).font(.headline)
                                        Spacer()
                                        Text(entry.date, format: .dateTime.month().day().year().hour().minute())
                                            .font(.callout).foregroundStyle(.secondary)
                                    }
                                    Text(entry.text).textSelection(.enabled).fixedSize(horizontal: false, vertical: true)
                                }
                                Divider()
                            }
                        }
                    }
                }
            }
            .frame(maxWidth: .infinity, maxHeight: .infinity)
            if let errorMessage { Text(errorMessage).foregroundStyle(.red) }
            HStack {
                Button("Clear History…", role: .destructive) { confirmClear = true }
                    .disabled(loading || (entries.isEmpty && errorMessage == nil))
                Spacer()
                Button("Done") { dismiss() }.keyboardShortcut(.defaultAction)
            }
        }
        .dialogLayout(width: 480)
        .frame(height: 410)
        .task {
            defer { loading = false }
            do { entries = try await model.savedReasons() }
            catch { errorMessage = "Couldn’t load saved reasons." }
        }
        .confirmationDialog("Delete all saved reasons?", isPresented: $confirmClear) {
            Button("Delete All Reasons", role: .destructive) {
                Task {
                    do {
                        try await model.clearReasons()
                        entries = []
                        errorMessage = nil
                    } catch { errorMessage = "Couldn’t clear saved reasons." }
                }
            }
        } message: { Text("This can’t be undone.") }
    }

    private func label(_ action: SessionReason.Action) -> String {
        switch action {
        case .end: "Ended early"
        case .restart: "Restarted block"
        case .takeBreak(let minutes): "\(minutes)-minute break"
        }
    }
}
