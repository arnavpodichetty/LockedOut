import SwiftUI

/// Shows how to allow the background service: a picture of the row in System Settings ›
/// General › Login Items & Extensions › Allow in the Background, the steps, and a button that
/// opens that page. LockedOut notices the switch being turned on within a couple of seconds.
struct LoginItemsSteps: View {
    var compact = false

    var body: some View {
        VStack(alignment: .leading, spacing: compact ? 8 : 10) {
            VStack(alignment: .leading, spacing: 4) {
                step(1, "Click Open Login Items.")
                step(2, "Under **Allow in the Background**, turn on **LockedOut**.")
                step(3, "Enter your Mac password if asked.")
            }
            AllowInBackgroundPreview()
            HStack {
                Button("Open Login Items…") { DaemonService.openLoginItemsSettings() }
                    .buttonStyle(.borderedProminent)
                    .buttonBorderShape(.capsule)
                    .controlSize(compact ? .small : .regular)
                Spacer()
                HStack(spacing: 5) {
                    ProgressView().controlSize(.mini)
                    Text("Waiting…").font(.system(size: 11)).foregroundStyle(.secondary)
                }
                .accessibilityElement(children: .combine)
            }
        }
    }

    private func step(_ n: Int, _ text: LocalizedStringKey) -> some View {
        HStack(alignment: .firstTextBaseline, spacing: 6) {
            Text("\(n)")
                .font(.system(size: 10, weight: .bold))
                .foregroundStyle(.white)
                .frame(width: 15, height: 15)
                .background(Color.accentColor, in: Circle())
            Text(text).font(.system(size: compact ? 11 : 12)).fixedSize(horizontal: false, vertical: true)
        }
    }
}

/// A small picture of the "Allow in the Background" list with LockedOut's switch on.
struct AllowInBackgroundPreview: View {
    var body: some View {
        VStack(alignment: .leading, spacing: 4) {
            Text("Allow in the Background")
                .font(.system(size: 10, weight: .semibold))
                .foregroundStyle(.secondary)
                .padding(.leading, 4)
            HStack(spacing: 8) {
                Image(nsImage: NSApp.applicationIconImage)
                    .resizable()
                    .frame(width: 20, height: 20)
                VStack(alignment: .leading, spacing: 0) {
                    Text("LockedOut").font(.system(size: 11, weight: .medium))
                    Text("1 background item").font(.system(size: 9)).foregroundStyle(.secondary)
                }
                Spacer()
                // A drawing of a switch that's on, not a control.
                Capsule()
                    .fill(Color.accentColor)
                    .frame(width: 26, height: 15)
                    .overlay(alignment: .trailing) {
                        Circle().fill(.white).frame(width: 13, height: 13).padding(1)
                            .shadow(color: .black.opacity(0.2), radius: 0.5, y: 0.5)
                    }
            }
            .padding(.horizontal, 8).padding(.vertical, 6)
            .background(.background.opacity(0.7), in: RoundedRectangle(cornerRadius: 7, style: .continuous))
            .overlay(RoundedRectangle(cornerRadius: 7, style: .continuous).strokeBorder(.separator))
        }
        .accessibilityElement(children: .ignore)
        .accessibilityLabel("In System Settings, the LockedOut switch under Allow in the Background should be on.")
    }
}

/// The card shown until the background service is allowed: a glass panel in the main
/// window, a compact card in the menu bar.
struct LoginItemsApprovalCard: View {
    var large = false

    var body: some View {
        if large {
            content.padding(16).glassPanel(cornerRadius: 20, tint: Color.orange.opacity(0.18))
        } else {
            content.padding(10)
                .background(.quaternary.opacity(0.45), in: RoundedRectangle(cornerRadius: 12, style: .continuous))
        }
    }

    private var content: some View {
        HStack(alignment: .top, spacing: 10) {
            Image(systemName: "exclamationmark.shield.fill")
                .font(.system(size: 13))
                .foregroundStyle(.orange)
                .frame(width: 18)
                .accessibilityHidden(true)
            VStack(alignment: .leading, spacing: 6) {
                Text("Allow LockedOut in Login Items").font(.system(size: large ? 14 : 12, weight: .semibold))
                Text("Needed to block websites in every browser and keep blocks running if LockedOut quits.")
                    .font(.system(size: large ? 13 : 11)).foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
                LoginItemsSteps(compact: !large)
            }
        }
    }
}
