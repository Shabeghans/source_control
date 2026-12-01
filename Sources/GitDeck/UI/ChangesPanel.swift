import GitDeckCore
import SwiftUI

struct ChangesPanel: View {
    @Environment(AppState.self) private var app
    let repo: Repository

    var body: some View {
        VStack(spacing: 0) {
            CommitBox(repo: repo)
            Divider()
            ChangeList(repo: repo)
        }
    }
}

// MARK: - Commit box

struct CommitBox: View {
    @Environment(AppState.self) private var app
    @Bindable var repo: Repository
    @FocusState private var focused: Bool

    var body: some View {
        let branch = repo.status?.branch.displayName ?? "HEAD"
        VStack(alignment: .leading, spacing: 8) {
            ZStack(alignment: .topLeading) {
                TextEditor(text: $repo.commitMessage)
                    .font(.body)
                    .scrollContentBackground(.hidden)
                    .focused($focused)
                    .onKeyPress(.upArrow) { repo.recallMessage(older: true) ? .handled : .ignored }
                    .onKeyPress(.downArrow) { repo.recallMessage(older: false) ? .handled : .ignored }
                if repo.commitMessage.isEmpty {
                    Text("Message (⌘↩ to commit on \"\(branch)\")")
                        .foregroundStyle(.tertiary)
                        .padding(.leading, 5)
                        .allowsHitTesting(false)
                }
            }
            .padding(6)
            .frame(minHeight: 54, maxHeight: 140)
            .fixedSize(horizontal: false, vertical: true)
            .background(RoundedRectangle(cornerRadius: 6).fill(Color(nsColor: .textBackgroundColor)))
            .overlay(RoundedRectangle(cornerRadius: 6).stroke(focused ? Color.accentColor : Color.secondary.opacity(0.3)))

            HStack(spacing: 8) {
                Menu {
                    Button("Commit") { Task { await repo.commit(.standard) } }
                    Button("Commit Staged") { Task { await repo.commit(.staged) } }
                    Button("Commit All") { Task { await repo.commit(.all) } }
                    Divider()
                    Button("Commit (Amend)") { Task { await repo.commit(.amend) } }
                    Button("Commit (Signed Off)") { Task { await repo.commit(.signoff) } }
                    Divider()
                    Button("Commit & Push") { Task { await repo.commit(.andPush) } }
                    Button("Commit & Sync") { Task { await repo.commit(.andSync) } }
                    Divider()
                    Button("Undo Last Commit") { Task { await repo.undoLastCommit() } }
                } label: {
                    Label("Commit", systemImage: "checkmark")
                        .frame(maxWidth: .infinity)
                } primaryAction: {
                    Task { await repo.commit(.standard) }
                }
                .menuStyle(.button)
                .buttonStyle(.borderedProminent)
                .controlSize(.large)
                .disabled(repo.status == nil || repo.operation == .rebase)
            }
        }
        .padding(10)
    }
}

// MARK: - Change list

struct ChangeList: View {
    @Environment(AppState.self) private var app
    @Bindable var repo: Repository

    var body: some View {
        @Bindable var app = app
        let status = repo.status
        VStack(spacing: 0) {
            HStack {
                Text(status == nil ? "Loading…" : status!.isClean ? "No changes" : "\(repo.changeCount) changed")
                    .font(.caption)
                    .foregroundStyle(.secondary)
                Spacer()
                Toggle(isOn: $app.prefs.changesAsTree) {
                    Image(systemName: app.prefs.changesAsTree ? "list.bullet.indent" : "list.bullet")
                }
                .toggleStyle(.button)
                .buttonStyle(.borderless)
                .help(app.prefs.changesAsTree ? "View as list" : "View as tree")
            }
            .padding(.horizontal, 10)
            .padding(.vertical, 4)

            List(selection: $repo.selectedChangeIDs) {
                if let status {
                    ForEach(ChangeGroup.allCases, id: \.self) { group in
                        let changes = status.changes(in: group)
                        if !changes.isEmpty {
                            Section {
                                if app.prefs.changesAsTree {
                                    OutlineGroup(FileTreeNode.build(changes), children: \.children) { node in
                                        if let change = node.change {
                                            ChangeRow(repo: repo, change: change, showDirectory: false).tag(change.id)
                                        } else {
                                            Label(node.name, systemImage: "folder").foregroundStyle(.secondary)
                                        }
                                    }
                                } else {
                                    ForEach(changes) { change in
                                        ChangeRow(repo: repo, change: change, showDirectory: true).tag(change.id)
                                    }
                                }
                            } header: {
                                GroupHeader(repo: repo, group: group, count: changes.count)
                            }
                        }
                    }
                }
            }
            .listStyle(.inset)
            .contextMenu(forSelectionType: String.self) { ids in
                selectionMenu(ids)
            } primaryAction: { ids in
                for id in ids { if let c = repo.change(withID: id), c.kind != .deleted { repo.open(c.path) } }
            }
            .onKeyPress(.space) {
                let changes = selected(repo.selectedChangeIDs)
                guard !changes.isEmpty else { return .ignored }
                Task {
                    if changes.allSatisfy({ $0.group == .staged }) { await repo.unstage(changes) } else { await repo.stage(changes) }
                }
                return .handled
            }
        }
    }

    private func selected(_ ids: Set<String>) -> [FileChange] { ids.compactMap { repo.change(withID: $0) } }

    @ViewBuilder
    private func selectionMenu(_ ids: Set<String>) -> some View {
        let changes = selected(ids)
        if !changes.isEmpty {
            let stageable = changes.filter { $0.group != .staged }
            let staged = changes.filter { $0.group == .staged }
            let discardable = changes.filter { $0.group == .unstaged || $0.group == .untracked }
            let conflicts = changes.filter { $0.group == .conflicts }
            if !stageable.isEmpty { Button("Stage") { Task { await repo.stage(stageable) } } }
            if !staged.isEmpty { Button("Unstage") { Task { await repo.unstage(staged) } } }
            if !discardable.isEmpty { Button("Discard Changes") { Task { await repo.discard(discardable) } } }
            if !conflicts.isEmpty {
                Divider()
                Button("Accept Ours (Current)") { Task { await repo.resolve(conflicts, using: .ours) } }
                Button("Accept Theirs (Incoming)") { Task { await repo.resolve(conflicts, using: .theirs) } }
                Button("Mark as Resolved") { Task { await repo.resolve(conflicts, using: .marked) } }
            }
            Divider()
            Button("Open File") { for c in changes where c.kind != .deleted { repo.open(c.path) } }
            Button("Reveal in Finder") { if let c = changes.first { repo.reveal(c.path) } }
            Button("Copy Path") {
                NSPasteboard.general.clearContents()
                NSPasteboard.general.setString(changes.map { repo.fileURL($0.path).path }.joined(separator: "\n"), forType: .string)
            }
            Button("Copy Relative Path") {
                NSPasteboard.general.clearContents()
                NSPasteboard.general.setString(changes.map(\.path).joined(separator: "\n"), forType: .string)
            }
            if changes.count == 1, changes[0].group == .untracked {
                Divider()
                Button("Add to .gitignore") { addToGitignore(changes[0].path) }
            }
        }
    }

    private func addToGitignore(_ path: String) {
        let url = repo.fileURL(".gitignore")
        var content = (try? String(contentsOf: url, encoding: .utf8)) ?? ""
        if !content.isEmpty && !content.hasSuffix("\n") { content += "\n" }
        content += "/" + path + "\n"
        try? content.write(to: url, atomically: true, encoding: .utf8)
        repo.refresh()
    }
}

struct GroupHeader: View {
    let repo: Repository
    let group: ChangeGroup
    let count: Int
    @State private var hovering = false

    var body: some View {
        HStack(spacing: 6) {
            Text(group.title)
            Text("\(count)")
                .font(.caption.monospacedDigit())
                .padding(.horizontal, 5)
                .background(Capsule().fill(Color.secondary.opacity(0.2)))
            Spacer()
            HStack(spacing: 8) {
                switch group {
                case .staged:
                    iconButton("minus", "Unstage All") { await repo.unstageAll() }
                case .unstaged, .untracked:
                    iconButton("arrow.uturn.backward", "Discard All") {
                        await repo.discard(repo.status?.changes(in: group) ?? [])
                    }
                    iconButton("plus", "Stage All") { await repo.stageAll(group) }
                case .conflicts:
                    iconButton("plus", "Stage All (mark resolved)") {
                        await repo.resolve(repo.status?.changes(in: .conflicts) ?? [], using: .marked)
                    }
                }
            }
            .opacity(hovering ? 1 : 0.35)
        }
        .onHover { hovering = $0 }
    }

    private func iconButton(_ icon: String, _ help: String, _ action: @escaping @MainActor () async -> Void) -> some View {
        Button { Task { await action() } } label: { Image(systemName: icon) }
            .buttonStyle(.borderless)
            .help(help)
    }
}

struct ChangeRow: View {
    let repo: Repository
    let change: FileChange
    let showDirectory: Bool
    @State private var hovering = false

    var body: some View {
        HStack(spacing: 6) {
            Image(systemName: icon)
                .foregroundStyle(.secondary)
                .frame(width: 16)
            Text(change.fileName)
                .strikethrough(change.kind == .deleted)
                .lineLimit(1)
            if let orig = change.origPath {
                Text("← " + (orig as NSString).lastPathComponent)
                    .font(.caption)
                    .foregroundStyle(.secondary)
                    .lineLimit(1)
            }
            if showDirectory && !change.directory.isEmpty {
                Text(change.directory)
                    .font(.caption)
                    .foregroundStyle(.tertiary)
                    .lineLimit(1)
                    .truncationMode(.head)
            }
            Spacer(minLength: 4)
            if hovering {
                HStack(spacing: 6) {
                    if change.kind != .deleted {
                        rowButton("arrow.up.forward.square", "Open File") { repo.open(change.path) }
                    }
                    switch change.group {
                    case .staged:
                        rowButton("minus", "Unstage") { Task { await repo.unstage([change]) } }
                    case .unstaged, .untracked:
                        rowButton("arrow.uturn.backward", "Discard Changes") { Task { await repo.discard([change]) } }
                        rowButton("plus", "Stage") { Task { await repo.stage([change]) } }
                    case .conflicts:
                        rowButton("plus", "Mark Resolved") { Task { await repo.resolve([change], using: .marked) } }
                    }
                }
            }
            Text(change.kind.letter)
                .font(.caption.monospaced().bold())
                .foregroundStyle(change.kind.color)
                .frame(width: 14)
                .help(change.kind.label)
        }
        .contentShape(Rectangle())
        .onHover { hovering = $0 }
    }

    private var icon: String {
        switch (change.fileName as NSString).pathExtension.lowercased() {
        case "swift", "py", "js", "ts", "tsx", "jsx", "go", "rs", "c", "cpp", "h", "m", "java", "kt", "rb", "sh", "css", "html": "chevron.left.forwardslash.chevron.right"
        case "md", "txt": "doc.text"
        case "json", "yml", "yaml", "toml", "plist", "xml": "curlybraces"
        case "png", "jpg", "jpeg", "gif", "svg", "webp", "ico": "photo"
        default: "doc"
        }
    }

    private func rowButton(_ icon: String, _ help: String, _ action: @escaping () -> Void) -> some View {
        Button(action: action) { Image(systemName: icon) }
            .buttonStyle(.borderless)
            .help(help)
    }
}

extension ChangeKind {
    var color: Color {
        switch self {
        case .modified, .typeChanged: .orange
        case .added, .copied: .green
        case .untracked: .green
        case .deleted: .red
        case .renamed: .blue
        case .conflicted: .red
        }
    }
}

// MARK: - Tree

struct FileTreeNode: Identifiable {
    let id: String
    let name: String
    var change: FileChange?
    var children: [FileTreeNode]?

    static func build(_ changes: [FileChange]) -> [FileTreeNode] {
        final class Builder {
            var folders: [String: Builder] = [:]
            var files: [FileChange] = []
        }
        let root = Builder()
        for change in changes {
            var node = root
            let parts = change.path.split(separator: "/").map(String.init)
            for part in parts.dropLast() {
                if node.folders[part] == nil { node.folders[part] = Builder() }
                node = node.folders[part]!
            }
            node.files.append(change)
        }
        func convert(_ b: Builder, prefix: String) -> [FileTreeNode] {
            var result: [FileTreeNode] = []
            for name in b.folders.keys.sorted(by: { $0.localizedStandardCompare($1) == .orderedAscending }) {
                var child = b.folders[name]!
                var label = name
                // Compact single-child folder chains, like VS Code: "src/app/ui".
                while child.files.isEmpty && child.folders.count == 1, let (n, c) = child.folders.first {
                    label += "/" + n
                    child = c
                }
                let path = prefix + label
                result.append(FileTreeNode(id: "dir:" + path, name: label, change: nil, children: convert(child, prefix: path + "/")))
            }
            for f in b.files.sorted(by: { $0.fileName.localizedStandardCompare($1.fileName) == .orderedAscending }) {
                result.append(FileTreeNode(id: f.id, name: f.fileName, change: f, children: nil))
            }
            return result
        }
        return convert(root, prefix: "")
    }
}
