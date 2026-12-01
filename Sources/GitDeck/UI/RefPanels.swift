import GitDeckCore
import SwiftUI

// MARK: - Branches, tags, remotes

struct BranchesPanel: View {
    @Bindable var repo: Repository
    @State private var filter = ""

    var body: some View {
        let q = filter.lowercased()
        let match: (GitRef) -> Bool = { q.isEmpty || $0.name.lowercased().contains(q) }
        let locals = repo.localBranches.filter(match).sorted { $0.isHead && !$1.isHead }
        let remoteGroups = Dictionary(grouping: repo.remoteBranches.filter(match), by: { $0.remoteName ?? "" })
        let tags = repo.tags.filter(match)

        VStack(spacing: 0) {
            HStack(spacing: 8) {
                TextField("Filter", text: $filter).textFieldStyle(.roundedBorder)
                Button { Task { await repo.createBranchPrompt() } } label: { Image(systemName: "plus") }
                    .help("Create branch")
                Menu {
                    Button("Create Branch…") { Task { await repo.createBranchPrompt() } }
                    Button("Create Branch From…") { Task { await repo.createBranchFromPicker() } }
                    Button("Create Tag…") { Task { await repo.createTagPrompt() } }
                    Button("Add Remote…") { Task { await repo.addRemotePrompt() } }
                    Divider()
                    Button("Merge Branch…") { Task { await repo.mergePicker() } }
                    Button("Rebase Branch…") { Task { await repo.rebasePicker() } }
                    Divider()
                    Button("Fetch (Prune)") { Task { await repo.fetch(prune: true) } }
                    Button("Push All Tags…") { Task { await repo.pushAllTags() } }
                } label: { Image(systemName: "ellipsis.circle") }
                    .menuIndicator(.hidden)
                    .fixedSize()
            }
            .padding(8)
            Divider()
            List(selection: $repo.selectedRefID) {
                Section("Local (\(locals.count))") {
                    ForEach(locals) { ref in
                        branchRow(ref).tag(ref.id).contextMenu { localMenu(ref) }
                    }
                }
                ForEach(remoteGroups.keys.sorted(), id: \.self) { remote in
                    Section("Remote: \(remote) (\(remoteGroups[remote]!.count))") {
                        ForEach(remoteGroups[remote]!) { ref in
                            branchRow(ref).tag(ref.id).contextMenu { remoteMenu(ref) }
                        }
                    }
                }
                if !tags.isEmpty {
                    Section("Tags (\(tags.count))") {
                        ForEach(tags) { ref in
                            branchRow(ref).tag(ref.id).contextMenu { tagMenu(ref) }
                        }
                    }
                }
                Section("Remotes (\(repo.remotes.count))") {
                    ForEach(repo.remotes) { remote in
                        VStack(alignment: .leading, spacing: 1) {
                            Text(remote.name).fontWeight(.medium)
                            Text(remote.fetchURL).font(.caption).foregroundStyle(.secondary).textSelection(.enabled)
                            if remote.pushURL != remote.fetchURL {
                                Text("push: " + remote.pushURL).font(.caption).foregroundStyle(.secondary)
                            }
                        }
                        .contextMenu {
                            Button("Fetch") { Task { await repo.perform("Fetch") { try await $0.fetch(remote: remote.name) } } }
                            Button("Copy URL") {
                                NSPasteboard.general.clearContents()
                                NSPasteboard.general.setString(remote.fetchURL, forType: .string)
                            }
                            Divider()
                            Button("Remove Remote") { Task { await repo.removeRemote(remote.name) } }
                        }
                    }
                    Button { Task { await repo.addRemotePrompt() } } label: { Label("Add Remote…", systemImage: "plus") }
                        .buttonStyle(.borderless)
                }
            }
            .listStyle(.inset)
            .contextMenu(forSelectionType: String.self) { _ in } primaryAction: { ids in
                guard let id = ids.first, let ref = repo.refs.first(where: { $0.id == id }), !ref.isHead else { return }
                Task { await repo.checkout(ref) }
            }
        }
    }

    private func branchRow(_ ref: GitRef) -> some View {
        HStack(spacing: 6) {
            Image(systemName: ref.isHead ? "checkmark.circle.fill" : ref.kind == .tag ? "tag" : ref.kind == .remote ? "cloud" : "arrow.triangle.branch")
                .foregroundStyle(ref.isHead ? Color.accentColor : .secondary)
                .frame(width: 16)
            VStack(alignment: .leading, spacing: 1) {
                HStack(spacing: 6) {
                    Text(ref.name).fontWeight(ref.isHead ? .semibold : .regular).lineLimit(1)
                    if let up = ref.upstream {
                        Text("→ \(up)").font(.caption).foregroundStyle(.tertiary).lineLimit(1)
                    }
                    if !ref.track.isEmpty {
                        Text(ref.track).font(.caption).foregroundStyle(ref.track == "gone" ? .red : .orange)
                    }
                }
                Text(ref.subject).font(.caption).foregroundStyle(.secondary).lineLimit(1)
            }
            Spacer()
            if let date = ref.date {
                Text(date, format: .relative(presentation: .numeric, unitsStyle: .abbreviated))
                    .font(.caption.monospacedDigit()).foregroundStyle(.tertiary)
            }
        }
    }

    @ViewBuilder
    private func localMenu(_ ref: GitRef) -> some View {
        if !ref.isHead {
            Button("Checkout") { Task { await repo.checkout(ref) } }
            Button("Merge into Current Branch") { Task { await repo.merge(ref.name) } }
            Button("Rebase Current Branch onto This") { Task { await repo.rebase(onto: ref.name) } }
        }
        Button("Create Branch From…") { Task { await repo.createBranchPrompt(from: ref.name, startLabel: ref.name) } }
        Button("Create Tag Here…") { Task { await repo.createTagPrompt(at: ref.name, label: ref.name) } }
        Divider()
        Button("Rename…") { Task { await repo.renameBranch(ref) } }
        if !ref.isHead {
            Button("Delete…") { Task { await repo.deleteBranch(ref) } }
        }
        Divider()
        Button("Copy Name") { copy(ref.name) }
    }

    @ViewBuilder
    private func remoteMenu(_ ref: GitRef) -> some View {
        Button("Checkout") { Task { await repo.checkout(ref) } }
        Button("Merge into Current Branch") { Task { await repo.merge(ref.name) } }
        Button("Rebase Current Branch onto This") { Task { await repo.rebase(onto: ref.name) } }
        Button("Create Branch From…") { Task { await repo.createBranchPrompt(from: ref.name, startLabel: ref.name) } }
        Divider()
        Button("Delete Remote Branch…") { Task { await repo.deleteBranch(ref) } }
        Button("Copy Name") { copy(ref.name) }
    }

    @ViewBuilder
    private func tagMenu(_ ref: GitRef) -> some View {
        Button("Checkout (Detached)") { Task { await repo.checkout(ref) } }
        Button("Create Branch From…") { Task { await repo.createBranchPrompt(from: "refs/tags/" + ref.name, startLabel: ref.name) } }
        Divider()
        Button("Push Tag…") { Task { await repo.pushTag(ref.name) } }
        Button("Delete Tag…") { Task { await repo.deleteTag(ref.name) } }
        Button("Copy Name") { copy(ref.name) }
    }

    private func copy(_ s: String) {
        NSPasteboard.general.clearContents()
        NSPasteboard.general.setString(s, forType: .string)
    }
}

// MARK: - Stashes

struct StashesPanel: View {
    @Bindable var repo: Repository

    var body: some View {
        VStack(spacing: 0) {
            HStack {
                Menu {
                    Button("Stash") { Task { await repo.stash() } }
                    Button("Stash (Include Untracked)") { Task { await repo.stash(includeUntracked: true) } }
                    Button("Stash Staged") { Task { await repo.stash(stagedOnly: true) } }
                } label: {
                    Label("Stash Changes", systemImage: "archivebox")
                } primaryAction: {
                    Task { await repo.stash(includeUntracked: true) }
                }
                .fixedSize()
                .disabled(repo.status?.isClean ?? true)
                .help("Stashes all changes including untracked files. Use the arrow for other options.")
                Spacer()
            }
            .padding(8)
            Divider()
            if repo.stashes.isEmpty {
                ContentUnavailableView("No stashes", systemImage: "archivebox")
            } else {
                List(selection: $repo.selectedStashHash) {
                    ForEach(repo.stashes) { stash in
                        HStack {
                            VStack(alignment: .leading, spacing: 2) {
                                Text(stash.message).lineLimit(2)
                                HStack {
                                    Text(stash.ref).font(.caption.monospaced())
                                    Text(stash.date, format: .relative(presentation: .named))
                                }
                                .font(.caption)
                                .foregroundStyle(.secondary)
                            }
                            Spacer()
                            Button("Apply") { Task { await repo.applyStash(stash, pop: false) } }.buttonStyle(.borderless)
                            Button("Pop") { Task { await repo.applyStash(stash, pop: true) } }.buttonStyle(.borderless)
                        }
                        .tag(stash.hash)
                        .contextMenu {
                            Button("Apply") { Task { await repo.applyStash(stash, pop: false) } }
                            Button("Pop") { Task { await repo.applyStash(stash, pop: true) } }
                            Button("Create Branch from Stash…") {
                                Task {
                                    guard let name = await repo.app?.promptText("Branch from \(stash.ref)", label: "Branch name",
                                                                                      confirm: "Create") else { return }
                                    let ref = stash.ref
                                    await repo.perform("Stash Branch") { try await $0.run(["stash", "branch", name, ref]) }
                                }
                            }
                            Divider()
                            Button("Drop…") { Task { await repo.dropStash(stash) } }
                        }
                    }
                }
                .listStyle(.inset)
            }
        }
    }
}

// MARK: - Worktrees

struct WorktreesPanel: View {
    @Environment(AppState.self) private var app
    let repo: Repository

    var body: some View {
        VStack(spacing: 0) {
            HStack {
                Button { Task { await repo.addWorktreePrompt() } } label: { Label("New Worktree…", systemImage: "plus") }
                Button("Prune") { Task { await repo.pruneWorktrees() } }
                    .help("Remove records of worktrees whose folders were deleted")
                Spacer()
            }
            .padding(8)
            Divider()
            List {
                ForEach(repo.worktrees) { wt in
                    let isThis = canonicalPath(wt.path) == repo.path
                    HStack(spacing: 8) {
                        Image(systemName: wt.isMain ? "folder.fill" : "folder")
                            .foregroundStyle(isThis ? Color.accentColor : .secondary)
                        VStack(alignment: .leading, spacing: 2) {
                            HStack(spacing: 6) {
                                Text((wt.path as NSString).lastPathComponent).fontWeight(isThis ? .semibold : .regular)
                                if wt.isMain { tag("main") }
                                if isThis { tag("this") }
                                if wt.isLocked { tag("locked") }
                                if wt.isPrunable { tag("missing") }
                            }
                            Text(wt.branch ?? (wt.isDetached ? "detached at \(wt.head?.prefix(8) ?? "")" : "bare"))
                                .font(.caption).foregroundStyle(.secondary)
                            Text((wt.path as NSString).abbreviatingWithTildeInPath)
                                .font(.caption).foregroundStyle(.tertiary).lineLimit(1).truncationMode(.middle)
                        }
                        Spacer()
                        if !isThis && !wt.isPrunable {
                            Button("Open") { open(wt) }.buttonStyle(.borderless)
                        }
                    }
                    .padding(.vertical, 2)
                    .contextMenu {
                        if !isThis && !wt.isPrunable { Button("Open in Source Control") { open(wt) } }
                        Button("Reveal in Finder") { NSWorkspace.shared.activateFileViewerSelecting([URL(fileURLWithPath: wt.path)]) }
                        Button("Copy Full Path") { copyToClipboard(wt.path) }
                        if !wt.isMain {
                            Divider()
                            Button("Remove Worktree…") { Task { await repo.removeWorktree(wt) } }
                        }
                    }
                }
            }
            .listStyle(.inset)
        }
    }

    private func tag(_ s: String) -> some View {
        Text(s).font(.caption2).padding(.horizontal, 4).background(Capsule().fill(Color.secondary.opacity(0.2)))
    }

    private func open(_ wt: Worktree) {
        Task {
            let id = canonicalPath(wt.path)
            if app.repos[id] == nil { _ = await app.addRepository(path: wt.path, root: repo.rootPath) }
            if app.closedRepos.contains(id) { app.reopen(id) } else { app.selectedID = id }
        }
    }
}
