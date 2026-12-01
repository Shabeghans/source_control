import GitDeckCore
import SwiftUI

struct OutputLogView: View {
    @Environment(AppModel.self) private var app
    @State private var showReads = false
    @State private var repoFilter = ""
    @State private var errorsOnly = false

    var body: some View {
        let q = repoFilter.lowercased()
        let entries = app.output.entries.reversed().filter { e in
            (showReads || !e.readOnly || e.exitCode != 0)
                && (q.isEmpty || e.repoPath.lowercased().contains(q))
                && (!errorsOnly || e.exitCode != 0)
        }
        VStack(spacing: 0) {
            HStack {
                TextField("Filter by repository", text: $repoFilter)
                    .textFieldStyle(.roundedBorder)
                    .frame(maxWidth: 220)
                Toggle("Show read-only commands", isOn: $showReads)
                Toggle("Errors only", isOn: $errorsOnly)
                Spacer()
                Text("\(entries.count) entries").font(.caption).foregroundStyle(.secondary)
                Button("Clear") { app.output.clear() }
            }
            .toggleStyle(.checkbox)
            .padding(8)
            Divider()
            ScrollView {
                LazyVStack(alignment: .leading, spacing: 0) {
                    ForEach(entries.prefix(1500)) { entry in
                        LogEntryRow(entry: entry)
                        Divider()
                    }
                }
            }
            .background(Color(nsColor: .textBackgroundColor))
        }
    }
}

private struct LogEntryRow: View {
    let entry: GitCommandLogEntry

    var body: some View {
        VStack(alignment: .leading, spacing: 2) {
            HStack(spacing: 8) {
                Text(entry.date.formatted(date: .omitted, time: .standard)).foregroundStyle(.secondary)
                Text((entry.repoPath as NSString).lastPathComponent).foregroundStyle(.blue)
                Text(entry.commandLine).textSelection(.enabled).lineLimit(2)
                Spacer()
                Text(String(format: "%.0f ms", entry.duration * 1000)).foregroundStyle(.tertiary)
                Text(entry.exitCode == 0 ? "ok" : "exit \(entry.exitCode)")
                    .foregroundStyle(entry.exitCode == 0 ? Color.green : Color.red)
            }
            let output = entry.output.trimmingCharacters(in: .whitespacesAndNewlines)
            if !output.isEmpty {
                Text(output)
                    .foregroundStyle(entry.exitCode == 0 ? .secondary : .primary)
                    .textSelection(.enabled)
                    .lineLimit(entry.exitCode == 0 ? 6 : 40)
                    .padding(.leading, 16)
            }
        }
        .font(.system(size: 11, design: .monospaced))
        .padding(.horizontal, 8)
        .padding(.vertical, 4)
    }
}

struct SettingsView: View {
    @Environment(AppModel.self) private var app
    @State private var skipText = ""

    var body: some View {
        @Bindable var app = app
        Form {
            Section("Appearance") {
                Picker("Theme", selection: $app.prefs.appearance) {
                    ForEach(AppearanceMode.allCases, id: \.self) { Text($0.title).tag($0) }
                }
                .pickerStyle(.segmented)
            }
            Section("Scanning") {
                Stepper("Scan depth: \(app.prefs.scanDepth)", value: $app.prefs.scanDepth, in: 1...8)
                TextField("Skip folders (comma separated)", text: $skipText, axis: .vertical)
                    .lineLimit(2...4)
                    .onSubmit(applySkip)
                HStack {
                    Button("Apply & Rescan") {
                        applySkip()
                        app.rescanAll()
                    }
                    Spacer()
                    Text("Hidden folders (starting with \".\") are always skipped.").font(.caption).foregroundStyle(.secondary)
                }
            }
            Section("Fetching") {
                Toggle("Fetch in the background", isOn: $app.prefs.autoFetch)
                Stepper("Every \(app.prefs.autoFetchMinutes) minutes", value: $app.prefs.autoFetchMinutes, in: 1...60)
                    .disabled(!app.prefs.autoFetch)
                Toggle("Confirm before Sync", isOn: $app.prefs.confirmSync)
            }
            Section("Committing") {
                Picker("When nothing is staged", selection: $app.prefs.smartCommit) {
                    Text("Ask").tag(Bool?.none)
                    Text("Stage all and commit").tag(Bool?.some(true))
                    Text("Don't commit").tag(Bool?.some(false))
                }
            }
        }
        .formStyle(.grouped)
        .frame(width: 520, height: 620)
        .onAppear { skipText = app.prefs.skipFolders.joined(separator: ", ") }
    }

    private func applySkip() {
        app.prefs.skipFolders = skipText.split(separator: ",").map { $0.trimmingCharacters(in: .whitespacesAndNewlines) }.filter { !$0.isEmpty }
    }
}
