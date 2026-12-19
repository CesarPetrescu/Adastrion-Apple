// SPDX-License-Identifier: GPL-3.0-only
import SwiftUI
import AdastrionClient

private extension Record {
    var healthColor: Color {
        switch text("state") {
        case "up": return .green
        case "busy": return .orange
        case "down", "timeout", "invalid": return .red
        default: return .secondary
        }
    }
}

struct HealthPicker<Extra: View>: View {
    let workspace: Workspace
    let models: [Record]
    @Binding var selection: String
    var title = "Model"
    @ViewBuilder let extra: () -> Extra
    @Environment(\.scenePhase) private var phase
    @State private var checks = Record()

    var body: some View {
        Picker(title, selection: $selection) {
            extra()
            ForEach(models) { model in
                let sample = checks.object(model.id)
                Label {
                    Text(model.text("label", model.id) + " · " + sample.healthLabel)
                } icon: {
                    Image(systemName: "circle.fill").foregroundStyle(sample.healthColor)
                }.tag(model.id)
            }
        }
        .accessibilityHint("Status reflects recent requests and occasional checks on idle models. Larger requests may still queue or fail.")
        .task(id: phase) {
            guard phase == .active else { return }
            checks = Record()
            await workspace.api.watchModelHealth { checks = $0 }
        }
    }
}

struct AdminModelHealth: View {
    let workspace: Workspace
    @Environment(\.scenePhase) private var phase
    @State private var days = 1
    @State private var report = Record()
    @State private var error: String?

    var body: some View {
        List {
            Section {
                Picker("History range", selection: $days) {
                    Text("24 hours").tag(1)
                    Text("7 days").tag(7)
                    Text("30 days").tag(30)
                }.pickerStyle(.segmented)
            } footer: {
                Text("Status reflects recent requests and occasional checks on idle models. Larger requests may still queue or fail. Green means online, orange means some failures, red means all failed. Gray means no checks. Percentages count observed results only.")
            }
            if let error { Text(error).foregroundStyle(.secondary) }
            else if report.fields.isEmpty { ProgressView() }
            ForEach(report.records("models"), id: \.routeKey) { model in
                ModelHistoryRow(model: model, report: report)
            }
        }
        .navigationTitle("Model health")
        .task(id: phase == .active ? days : 0) {
            guard phase == .active else { return }
            report = Record()
            error = nil
            await workspace.api.watchModelHealth { _ in
                do {
                    let result = try await workspace.admin {
                        try await workspace.api.call("/api/admin/ai-gateway/health", query: ["days":String(days)])
                    }
                    guard !Task.isCancelled else { return }
                    report = result
                    error = nil
                } catch {
                    guard !Task.isCancelled else { return }
                    report = Record()
                    self.error = error.localizedDescription
                }
            }
        }
    }
}

private extension Record {
    var routeKey: String { text("route", id) }
}

private struct ModelHistoryRow: View {
    let model: Record
    let report: Record
    private var buckets: [Record] { model.records("history") }
    private var count: Int {
        let span = (report.number("until") ?? 0) - (report.number("since") ?? 0)
        return min(60, max(0, span / max(1, report.number("width") ?? 1)))
    }
    private func date(_ key: String) -> String {
        Date(timeIntervalSince1970: Double(report.number(key) ?? 0) / 1000)
            .formatted(date: .abbreviated, time: .shortened)
    }
    private func color(_ i: Int) -> Color {
        guard let entry = buckets.first(where: { $0.number("bucket") == i }) else { return .secondary.opacity(0.18) }
        if entry.number("failed") == 0 { return .green }
        return entry.number("failed") == entry.number("checks") ? .red : .orange
    }
    private func time(_ value: String) -> String {
        ISOTime.date(value)?.formatted(date: .abbreviated, time: .shortened) ?? value
    }
    var body: some View {
        let checks = buckets.reduce(0) { $0 + ($1.number("checks") ?? 0) }
        let failed = buckets.reduce(0) { $0 + ($1.number("failed") ?? 0) }
        let rate = checks > 0 ? String(format: "%.2f%% · %d failed of %d", 100.0 - 100.0 * Double(failed)/Double(checks), failed, checks) : "No checks"
        let last = model.object("last")
        VStack(alignment: .leading, spacing: 6) {
            Text(model.text("label", model.id)).font(.headline)
            if model.flag("enabled") {
                HStack {
                    Circle().fill(last.healthColor).frame(width: 8, height: 8)
                    Text(last.healthLabel)
                    if let code = last.number("httpStatus") { Text("HTTP \(code)") }
                }.font(.subheadline)
            } else { Text("Monitoring off").foregroundStyle(.secondary) }
            HStack(spacing: 1) {
                ForEach(0..<count, id: \.self) { i in RoundedRectangle(cornerRadius: 1).fill(color(i)) }
            }.frame(height: 24).accessibilityHidden(true)
            HStack { Text(date("since")); Spacer(); Text(date("until")) }
                .font(.caption2).foregroundStyle(.secondary)
            DisclosureGroup(rate) {
                Text(model.id + " · " + model.text("kind"))
                if !last.text("checkedAt").isEmpty { Text("Checked " + time(last.text("checkedAt"))) }
                ForEach(buckets.indices.reversed(), id: \.self) { i in
                    let b = buckets[i]
                    if let n = b.number("failed"), n > 0 {
                        Text("\(n) failed · First " + time(b.text("firstFailure")) +
                             (n > 1 ? " · Last " + time(b.text("lastFailure")) : ""))
                    }
                }
            }.font(.caption).monospacedDigit()
        }.padding(.vertical, 6)
    }
}
