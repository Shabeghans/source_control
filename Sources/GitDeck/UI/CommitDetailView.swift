import GitDeckCore
import SwiftUI

private struct CommitInfo: Sendable {
    let hash: String
    let parents: [String]
    let author: String
    let email: String
    let date: Date
    let committer: String
    let message: String
}

/// A commit (or stash): message, metadata, changed files and the diff of the selected file.
struct CommitDetailView: View {
    @Environment(AppState.self) private var app
    let repo: Repository
    let hash: String
    var isStash = false

    @State private var info: CommitInfo?
    @State private var files: [CommitFileChange] = []
    @State private var selectedFile: String?
    @State private var diff: FileDiff?
    @State private var error: String?

    var body: some View {
        VSplitView {
            VStack(alignment: .leading, spacing: 0) {
                if let info {
                    header(info)
                    Divider()
                    List(selection: $selectedFile) {
                        Section("\(files.count) \(files.count == 1 ? "file" : "files") changed\(info.parents.count > 1 ? " (vs first parent)" : "")") {
                            ForEach(files) { file in
                                HStack(spacing: 6) {
                                    Text(file.kind.letter)
                                        .font(.caption.monospaced().bold())
                                        .foregroundStyle(file.kind.color)
                                        .frame(width: 14)
                                    Text((file.path as NSString).lastPathComponent)
                                    if let orig = file.origPath {
                                        Text("← " + (orig as NSString).lastPathComponent).font(.caption).foregroundStyle(.secondary)
                                    }
                                    Text((file.path as NSString).deletingLastPathComponent)
                                        .font(.caption).foregroundStyle(.tertiary).lineLimit(1).truncationMode(.head)
                                }
                                .tag(file.path)
                                .contextMenu {
                                    Button("Open File") { repo.open(file.path) }
                                    Button("Copy Path") {
                                        NSPasteboard.general.clearContents()
                                        NSPasteboard.general.setString(file.path, forType: .string)
                                    }
                                }
                            }
                        }
                    }
                    .listStyle(.inset)
                } else if let error {
                    ContentUnavailableView("Couldn't load commit", systemImage: "exclamationmark.triangle", description: Text(error))
                } else {
                    ProgressView().frame(maxWidth: .infinity, maxHeight: .infinity)
                }
            }
            .frame(minHeight: 160, idealHeight: 280)

            Group {
                if let diff {
                    if diff.isBinary {
                        ContentUnavailableView("Binary file", systemImage: "doc.zipper")
                    } else if diff.hunks.isEmpty {
                        ContentUnavailableView("No content changes", systemImage: "doc")
                    } else {
                        DiffContentView(diff: diff, sideBySide: app.prefs.diffSideBySide)
                    }
                } else if selectedFile != nil {
                    ProgressView().frame(maxWidth: .infinity, maxHeight: .infinity)
                } else {
                    ContentUnavailableView("Select a file", systemImage: "doc.text.magnifyingglass")
                }
            }
            .frame(minHeight: 160, maxHeight: .infinity)
        }
        .task { await load() }
        .task(id: selectedFile) { await loadDiff() }
    }

    private func header(_ info: CommitInfo) -> some View {
        VStack(alignment: .leading, spacing: 6) {
            ScrollView {
                Text(info.message.isEmpty ? "(no message)" : info.message)
                    .font(.body)
                    .textSelection(.enabled)
                    .frame(maxWidth: .infinity, alignment: .leading)
            }
            .frame(maxHeight: 120)
            .fixedSize(horizontal: false, vertical: true)
            HStack(spacing: 6) {
                Text(info.author).fontWeight(.medium)
                Text("<\(info.email)>").foregroundStyle(.secondary)
                Spacer()
                Text(info.date.formatted(date: .abbreviated, time: .shortened)).foregroundStyle(.secondary)
            }
            .font(.caption)
            HStack(spacing: 6) {
                Text(info.hash).font(.caption.monospaced()).textSelection(.enabled).foregroundStyle(.secondary)
                Button {
                    NSPasteboard.general.clearContents()
                    NSPasteboard.general.setString(info.hash, forType: .string)
                } label: { Image(systemName: "doc.on.doc") }
                    .buttonStyle(.borderless)
                    .help("Copy hash")
                if !info.parents.isEmpty {
                    Text("parents: " + info.parents.map { String($0.prefix(8)) }.joined(separator: ", "))
                        .font(.caption.monospaced())
                        .foregroundStyle(.tertiary)
                }
                Spacer()
                if isStash {
                    Text("Untracked files in the stash aren't listed").font(.caption2).foregroundStyle(.tertiary)
                }
            }
        }
        .padding(10)
    }

    private func load() async {
        do {
            let r = try await repo.client.run(["show", "-s", "--format=%H%x1f%P%x1f%an%x1f%ae%x1f%at%x1f%cn%x1f%B", hash], readOnly: true)
            let f = r.stdout.split(separator: "\u{1f}", maxSplits: 6, omittingEmptySubsequences: false).map(String.init)
            guard f.count == 7 else { throw GitError(args: ["show"], exitCode: 1, stderr: "Unexpected output", stdout: "") }
            let parsed = CommitInfo(hash: f[0], parents: f[1].split(separator: " ").map(String.init), author: f[2], email: f[3],
                                    date: Date(timeIntervalSince1970: TimeInterval(f[4]) ?? 0), committer: f[5],
                                    message: f[6].trimmingCharacters(in: .whitespacesAndNewlines))
            files = try await repo.client.changedFiles(commit: parsed.hash, parent: parsed.parents.first)
            info = parsed
            if selectedFile == nil { selectedFile = files.first?.path }
        } catch {
            self.error = error.localizedDescription
        }
    }

    private func loadDiff() async {
        diff = nil
        guard let info, let path = selectedFile, let file = files.first(where: { $0.path == path }) else { return }
        diff = try? await repo.client.diff(commit: info.hash, parent: info.parents.first, file: file)
    }
}
