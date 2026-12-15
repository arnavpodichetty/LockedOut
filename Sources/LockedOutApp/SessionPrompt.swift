import SwiftUI
import LockedOutCore

/// Both windows use the same confirmation for actions that interrupt a block.
struct SessionPrompt: Identifiable {
    let id = UUID()
    enum Action {
        case end, start(lockdown: Bool), takeBreak(Int)

        var title: String {
            switch self {
            case .end: "End This Block Early?"
            case .start(let lockdown): lockdown ? "Start a Lockdown?" : "Restart This Block?"
            case .takeBreak(let minutes): "Take a \(minutes)-Minute Break?"
            }
        }

        var confirm: String {
            switch self {
            case .end: "End Block"
            case .start(let lockdown): lockdown ? "Start Lockdown" : "Restart"
            case .takeBreak: "Take Break"
            }
        }

        var lockdown: Bool {
            if case .start(true) = self { return true }
            return false
        }

        var historyAction: SessionReason.Action? {
            switch self {
            case .end: .end
            case .start: nil
            case .takeBreak(let minutes): .takeBreak(minutes)
            }
        }

        var checksPassword: Bool {
            if case .takeBreak = self { return false }
            return true
        }
    }

    let action: Action
    let interruptsBlock: Bool
    let perform: (String) -> Bool

    @MainActor
    static func request(_ action: Action, model: AppModel, prompt: Binding<SessionPrompt?>,
                        perform: @escaping (String) -> Bool) {
        let interrupts: Bool
        if case .start = action { interrupts = model.startReplacesBlock } else { interrupts = true }
        let needsReason = action.historyAction != nil && model.config.settings.intentionalAccess
        let needsInput = needsReason || (action.checksPassword && model.hasPassword)
        if action.lockdown || (interrupts && needsInput) {
            prompt.wrappedValue = SessionPrompt(action: action, interruptsBlock: interrupts, perform: perform)
        } else {
            _ = perform("")
        }
    }
}

private struct SessionPromptSheet: View {
    @Environment(AppModel.self) private var model
    @Environment(\.dismiss) private var dismiss
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    let request: SessionPrompt
    private enum Field { case reason, password }
    @FocusState private var focus: Field?
    @State private var reason = ""
    @State private var password = ""
    @State private var failedAttempts = 0
    @State private var wrongPassword = false
    @State private var submitted = false

    private var needsReason: Bool { request.action.historyAction != nil && model.config.settings.intentionalAccess }
    private var needsPassword: Bool { request.interruptsBlock && request.action.checksPassword && model.hasPassword }
    private var missingReason: Bool { failedAttempts > 0 && !model.config.settings.acceptsReason(reason) }

    var body: some View {
        VStack(alignment: .leading, spacing: 16) {
            Text(request.action.title).font(.title3.bold())
            if request.action.lockdown {
                Text("No ending early, no breaks, no quitting or uninstalling LockedOut until it’s over.")
                    .foregroundStyle(.secondary)
            }
            if needsReason {
                VStack(alignment: .leading, spacing: 8) {
                    Text("What do you need to do right now?")
                    TextField("Short reason", text: $reason, axis: .vertical)
                        .lineLimit(2...6)
                        .textFieldStyle(.plain)
                        .focused($focus, equals: .reason)
                        .padding(10)
                        .background(.background, in: RoundedRectangle(cornerRadius: 9))
                        .overlay {
                            RoundedRectangle(cornerRadius: 9)
                                .strokeBorder(missingReason ? Color.red : focus == .reason ? Color.accentColor : Color.secondary.opacity(0.35))
                        }
                        .keyframeAnimator(initialValue: CGFloat.zero, trigger: failedAttempts) { [reduceMotion] field, x in
                            field.offset(x: reduceMotion ? 0 : x)
                        } keyframes: { _ in
                            LinearKeyframe(-7, duration: 0.05)
                            LinearKeyframe(7, duration: 0.08)
                            LinearKeyframe(-5, duration: 0.07)
                            LinearKeyframe(4, duration: 0.06)
                            LinearKeyframe(0, duration: 0.05)
                        }
                    if missingReason {
                        Text("Enter a reason to continue.").font(.callout).foregroundStyle(.red)
                    }
                }
            }
            if needsPassword {
                SecureField("Password", text: $password)
                    .focused($focus, equals: .password)
                    .textFieldStyle(.roundedBorder)
                    .onChange(of: password) { wrongPassword = false }
                if wrongPassword {
                    Text("That password isn’t right.").font(.callout).foregroundStyle(.red)
                }
            }
            HStack {
                Spacer()
                Button("Cancel") { dismiss() }.keyboardShortcut(.cancelAction)
                Button(request.action.confirm, action: submit)
                    .keyboardShortcut(.defaultAction)
            }
        }
        .dialogLayout()
        .onSubmit { submit() }
        .onAppear { focus = needsReason ? .reason : needsPassword ? .password : nil }
    }

    private func submit() {
        guard !submitted else { return }
        let settings = model.config.settings
        guard !needsReason || settings.acceptsReason(reason) else {
            failedAttempts += 1
            focus = .reason
            return
        }
        guard !needsPassword || model.checkPassword(password) else {
            wrongPassword = true
            focus = .password
            return
        }
        submitted = true
        let interrupted = needsReason && model.startReplacesBlock
        if request.perform(reason), interrupted, let action = request.action.historyAction,
           let entry = SessionReason(reason, action: action, settings: settings) {
            model.saveReason(entry)
        }
        dismiss()
    }
}

extension View {
    func sessionPrompt(_ prompt: Binding<SessionPrompt?>) -> some View {
        sheet(item: prompt) { request in SessionPromptSheet(request: request) }
    }
}
