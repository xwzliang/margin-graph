import SwiftUI

extension CloudOverview {
    var counts: (verified: Int, pending: Int, cloudOnly: Int) {
        let checked = active.intersection(verified).intersection(local.keys).count
        return (checked, active.count - checked, remote.keys.filter { local[$0] == nil }.count)
    }
}

struct LocalIntegrity: Sendable {
    var checked = 0
    var changed = 0
    var issues: [String] = []
    var message: String {
        var text = "Checked \(checked) local items · \(changed) changed since sync"
        if issues.isEmpty { return text + "\nNo local integrity issues found." }
        text += "\n\(issues.count) issues\n" + issues.prefix(8).joined(separator: "\n")
        if issues.count > 8 { text += "\nAnd \(issues.count - 8) more" }
        return text
    }
}

struct CloudHealth: View {
    @Bindable var controller: CloudController
    private var automation: CloudAutomation { controller.automation }

    var body: some View {
        let counts = controller.overview.counts
        ScrollView {
            VStack(alignment: .leading, spacing: 14) {
                LabeledContent("Active space", value: controller.boundSpace?.title ?? "None")
                LabeledContent("Last sync", value: controller.lastSync?.formatted() ?? "None")
                HStack {
                    count("Verified", counts.verified)
                    count("Pending", counts.pending)
                    count("Cloud only", counts.cloudOnly)
                }.padding(12).background(.secondary.opacity(0.08), in: RoundedRectangle(cornerRadius: 10))
                Button("Verify Local Integrity") { controller.verifyLocalIntegrity() }
                    .buttonStyle(.bordered).frame(minHeight: 44).disabled(controller.busy)
                Text(automation.integrity ?? "Check the database and re-read selected local files without uploading or downloading.")
                    .font(.callout).foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
                Divider()
                Toggle("Smart Auto-Sync", isOn: Binding(get: { automation.enabled }, set: {
                    automation.configure(enabled: $0, wifiOnly: automation.wifiOnly)
                })).toggleStyle(.switch)
                Text("Sync saved changes after a pause in typing. Regular checks continue every 30 seconds. Low Power Mode pauses automatic checks.")
                    .font(.caption).foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
                #if os(iOS)
                Toggle("Automatic sync on Wi-Fi only", isOn: Binding(get: { automation.wifiOnly }, set: {
                    automation.configure(enabled: automation.enabled, wifiOnly: $0)
                })).toggleStyle(.switch)
                #endif
                Divider()
                Text("Recent activity").notesEyebrow()
                if automation.events.isEmpty { Text("No activity this session.").foregroundStyle(.secondary) }
                ForEach(automation.events) { event in
                    HStack(alignment: .firstTextBaseline) {
                        Text(event.date, style: .time).monospacedDigit().foregroundStyle(.secondary)
                        Text(event.message)
                    }.font(.callout)
                }
            }.padding(.horizontal, 16).padding(.vertical, 10)
        }.accessibilityIdentifier("Sync diagnostics")
    }

    private func count(_ label: String, _ count: Int) -> some View {
        VStack(alignment: .leading) {
            Text(count.formatted()).font(.system(.title2, design: .serif).bold()).monospacedDigit()
            Text(label).font(.caption).foregroundStyle(.secondary)
        }.frame(maxWidth: .infinity, alignment: .leading)
    }
}
