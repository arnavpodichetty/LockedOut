import SwiftUI
import Charts
import LockedOutCore

struct StatisticsPage: View {
    @Environment(AppModel.self) private var model
    @State private var confirmReset = false

    var body: some View {
        let today = model.stats.day(Date())
        let week = model.stats.recent(7, endingAt: Date())
        GlassForm {
            if !model.config.settings.trackUsage {
                GlassSection {
                    Label("Usage tracking is off. Turn it on in Settings to see your statistics.", systemImage: "chart.bar.xaxis")
                        .foregroundStyle(.secondary)
                }
            }
            VStack(alignment: .leading, spacing: 14) {
                PageSectionTitle("Today")
                TodayTiles()
            }
            .padding(22)
            .glassPanel()

            GlassSection("Focus Time, Last 7 Days") {
                // Minutes until there's an hour or more on some day, so small numbers stay readable.
                let inHours = week.contains { $0.day.focusSeconds >= 3600 }
                let unit = inHours ? "Hours" : "Minutes"
                Chart(week, id: \.date) { entry in
                    BarMark(x: .value("Day", entry.date, unit: .day),
                            y: .value(unit, entry.day.focusSeconds / (inHours ? 3600 : 60)))
                        .foregroundStyle(Color.accentColor.gradient)
                        .cornerRadius(5)
                }
                .chartXAxis { AxisMarks(values: .stride(by: .day)) { _ in AxisValueLabel(format: .dateTime.weekday(.abbreviated)) } }
                .chartYAxisLabel(unit)
                .frame(height: 170)
            }

            GlassSection("Most Used Apps Today") { topList(today.top(\.apps, 6), total: today.activeSeconds) }
            GlassSection("Most Visited Websites Today") { topList(today.top(\.sites, 6), total: today.sites.values.reduce(0, +)) }

            GlassSection {
                LabeledContent("Reset Statistics") {
                    Button("Reset…", role: .destructive) { confirmReset = true }
                }
            } footer: {
                Text("Statistics stay on this Mac and are kept for 60 days.")
            }
        }
        .confirmationDialog("Reset all statistics?", isPresented: $confirmReset) {
            Button("Reset", role: .destructive) { model.resetStats() }
        } message: { Text("This can’t be undone.") }
    }

    @ViewBuilder private func topList(_ items: [(name: String, seconds: TimeInterval)], total: TimeInterval) -> some View {
        if items.isEmpty {
            Text("Nothing yet.").foregroundStyle(.secondary)
        }
        ForEach(items, id: \.name) { item in
            VStack(alignment: .leading, spacing: 4) {
                HStack {
                    Text(item.name).lineLimit(1)
                    Spacer()
                    Text(formatDuration(item.seconds)).foregroundStyle(.secondary).monospacedDigit()
                }
                ProgressView(value: total > 0 ? item.seconds / total : 0)
                    .progressViewStyle(.linear)
                    .tint(.accentColor)
            }
            .accessibilityElement(children: .combine)
        }
    }
}
