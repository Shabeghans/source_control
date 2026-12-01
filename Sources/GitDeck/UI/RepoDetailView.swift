import GitDeckCore
import SwiftUI

struct RepoDetailView: View {
    @Environment(AppState.self) private var app
    let repo: Repository

    var body: some View {
        @Bindable var app = app
        VStack(spacing: 0) {
            RepoHeader(repo: repo)
            Divider()
            BannerStack(repo: repo)
            HSplitView {
                VStack(spacing: 0) {
                    Picker("", selection: $app.detailTab) {
                        ForEach(DetailTab.allCases) { tab in
                            Text(tabTitle(tab)).tag(tab)
                        }
                    }
                    .pickerStyle(.segmented)
                    .labelsHidden()
                    .padding(8)
                    Divider()
                    switch app.detailTab {
                    case .changes: ChangesPanel(repo: repo)
                    case .graph: GraphPanel(repo: repo)
                    case .branches: BranchesPanel(repo: repo)
                    case .stashes: StashesPanel(repo: repo)
                    case .worktrees: WorktreesPanel(repo: repo)
                    }
                }
                .frame(minWidth: 340, idealWidth: app.detailTab == .graph ? 620 : 420, maxWidth: 1100)

                DetailRightPane(repo: repo)
                    .frame(minWidth: 380, maxWidth: .infinity, maxHeight: .infinity)
            }
        }
        .task { await repo.loadDetails() }
    }

    private func tabTitle(_ tab: DetailTab) -> String {
        switch tab {
        case .changes: repo.changeCount > 0 ? "Changes \(repo.changeCount)" : "Changes"
        case .stashes: repo.status.map { $0.stashCount > 0 ? "Stashes \($0.stashCount)" : "Stashes" } ?? "Stashes"
        case .worktrees: repo.worktrees.count > 1 ? "Worktrees \(repo.worktrees.count)" : "Worktrees"
        default: tab.title
        }
    }
}

struct DetailRightPane: View {
    @Environment(AppState.self) private var app
    let repo: Repository

    var body: some View {
        switch app.detailTab {
        case .changes:
            if repo.selectedChangeIDs.count == 1, let id = repo.selectedChangeIDs.first, let change = repo.change(withID: id) {
                WorkingDiffView(repo: repo, change: change)
                    .id(change.id)
            } else if repo.selectedChangeIDs.count > 1 {
                placeholder("\(repo.selectedChangeIDs.count) files selected", "doc.on.doc")
            } else {
                placeholder(repo.status?.isClean == true ? "No changes" : "Select a file to see its changes", "doc.text.magnifyingglass")
            }
        case .graph:
            if let hash = repo.selectedCommitHash {
                CommitDetailView(repo: repo, hash: hash).id(hash)
            } else {
                placeholder("Select a commit", "point.3.connected.trianglepath.dotted")
            }
        case .branches:
            if let id = repo.selectedRefID, let ref = repo.refs.first(where: { $0.id == id }) {
                CommitDetailView(repo: repo, hash: ref.hash).id(ref.id + ref.hash)
            } else {
                placeholder("Select a branch or tag to see its latest commit", "arrow.triangle.branch")
            }
        case .stashes:
            if let hash = repo.selectedStashHash {
                CommitDetailView(repo: repo, hash: hash, isStash: true).id(hash)
            } else {
                placeholder("Select a stash", "archivebox")
            }
        case .worktrees:
            placeholder("Worktrees are listed in the sidebar under their repository", "folder.badge.plus")
        }
    }

    private func placeholder(_ text: String, _ icon: String) -> some View {
        ContentUnavailableView(text, systemImage: icon)
            .frame(maxWidth: .infinity, maxHeight: .infinity)
    }
}

// MARK: - Header

struct RepoHeader: View {
    @Environment(AppState.self) private var app
    @Environment(\.openWindow) private var openWindow
    let repo: Repository

    var body: some View {
        let branch = repo.status?.branch
        HStack(spacing: 10) {
            VStack(alignment: .leading, spacing: 1) {
                Text(repo.displayName).font(.headline).lineLimit(1).truncationMode(.middle)
                HStack(spacing: 4) {
                    Text((repo.path as NSString).abbreviatingWithTildeInPath)
                        .font(.caption)
                        .foregroundStyle(.secondary)
                        .lineLimit(1)
                        .truncationMode(.middle)
                        .textSelection(.enabled)
                        .help(repo.path)
                    CopyPathButton(path: repo.path)
                }
            }
            .frame(minWidth: 120, alignment: .leading)

            Button {
                Task { await repo.checkoutPicker() }
            } label: {
                Label(branch?.displayName ?? "…", systemImage: "arrow.triangle.branch")
                    .lineLimit(1)
            }
            .help("Checkout branch (⌘B)")

            if let branch {
                if branch.upstream != nil {
                    Button {
                        Task { await repo.sync() }
                    } label: {
                        HStack(spacing: 4) {
                            Image(systemName: "arrow.triangle.2.circlepath")
                            Text("\(branch.behind)↓ \(branch.ahead)↑").monospacedDigit()
                        }
                    }
                    .help("Sync with \(branch.upstream ?? ""): pull, then push (⇧⌘Y)")
                } else if !branch.isDetached && !branch.isUnborn {
                    Button {
                        Task { await repo.publish() }
                    } label: {
                        Label("Publish Branch", systemImage: "icloud.and.arrow.up")
                    }
                }
            }

            Spacer()

            if let label = repo.activeOperations.first {
                ProgressView().controlSize(.small)
                Text(label + "…").font(.callout).foregroundStyle(.secondary).lineLimit(1)
            }

            ControlGroup {
                Button { Task { await repo.fetch() } } label: { Image(systemName: "arrow.down.circle") }
                    .help("Fetch (⇧⌘F)")
                Button { Task { await repo.pull() } } label: { Image(systemName: "arrow.down.to.line") }
                    .help("Pull (⇧⌘L)")
                Button { Task { await repo.push() } } label: { Image(systemName: "arrow.up.to.line") }
                    .help("Push (⇧⌘P)")
            }
            .fixedSize()

            Button { repo.refresh(); Task { await repo.loadDetails() } } label: { Image(systemName: "arrow.clockwise") }
                .help("Refresh (⌘R)")

            Menu {
                moreMenu
            } label: {
                Image(systemName: "ellipsis.circle")
            }
            .menuIndicator(.hidden)
            .fixedSize()
        }
        .padding(.horizontal, 12)
        .padding(.vertical, 8)
    }

    @ViewBuilder
    private var moreMenu: some View {
        Section("Pull, Push") {
            Button("Pull") { Task { await repo.pull() } }
            Button("Pull (Rebase)") { Task { await repo.pull(rebase: true) } }
            Button("Pull from…") { Task { await repo.pullFrom() } }
            Button("Push") { Task { await repo.push() } }
            Button("Force Push (with lease)") { Task { await repo.push(mode: .forceWithLease) } }
            Button("Force Push") { Task { await repo.push(mode: .force) } }
            Button("Publish Branch…") { Task { await repo.publish() } }
            if repo.detailsLoaded && repo.remotes.isEmpty {
                Button("Publish to GitHub…") { Task { await repo.publishToGitHub() } }
            }
            Button("Fetch") { Task { await repo.fetch() } }
            Button("Fetch (Prune)") { Task { await repo.fetch(prune: true) } }
            Button("Fetch from All Remotes") { Task { await repo.fetch(all: true) } }
            Button("Sync") { Task { await repo.sync() } }
        }
        Section("Commit") {
            Button("Commit Staged") { Task { await repo.commit(.staged) } }
            Button("Commit All") { Task { await repo.commit(.all) } }
            Button("Amend Last Commit") { Task { await repo.commit(.amend) } }
            Button("Commit (Signed Off)") { Task { await repo.commit(.signoff) } }
            Button("Undo Last Commit") { Task { await repo.undoLastCommit() } }
        }
        Section("Changes") {
            Button("Stage All Changes") { Task { await repo.stageAll() } }
            Button("Unstage All Changes") { Task { await repo.unstageAll() } }
            Button("Discard All Changes") { Task { await repo.discardAll() } }
        }
        Section("Branch") {
            Button("Checkout…") { Task { await repo.checkoutPicker() } }
            Button("Create Branch…") { Task { await repo.createBranchPrompt() } }
            Button("Create Branch From…") { Task { await repo.createBranchFromPicker() } }
            Button("Merge Branch…") { Task { await repo.mergePicker() } }
            Button("Rebase Branch…") { Task { await repo.rebasePicker() } }
            Button("Create Tag…") { Task { await repo.createTagPrompt() } }
            Button("Push All Tags…") { Task { await repo.pushAllTags() } }
        }
        Section("Stash") {
            Button("Stash") { Task { await repo.stash() } }
            Button("Stash (Include Untracked)") { Task { await repo.stash(includeUntracked: true) } }
            Button("Stash Staged") { Task { await repo.stash(stagedOnly: true) } }
            if let latest = repo.stashes.first {
                Button("Pop Latest Stash") { Task { await repo.applyStash(latest, pop: true) } }
                Button("Apply Latest Stash") { Task { await repo.applyStash(latest, pop: false) } }
            }
        }
        Section("Worktrees, Remotes") {
            Button("New Worktree…") { Task { await repo.addWorktreePrompt() } }
            Button("Add Remote…") { Task { await repo.addRemotePrompt() } }
        }
        Divider()
        Button("Reveal in Finder") { repo.reveal() }
        Button("Show Git Output") { openWindow(id: "output") }
        Button("Close Repository") { app.close(repo) }
    }
}

/// A small copy icon that briefly turns into a checkmark after copying.
struct CopyPathButton: View {
    let path: String
    @State private var copied = false

    var body: some View {
        Button {
            copyToClipboard(path)
            copied = true
            Task {
                try? await Task.sleep(for: .seconds(1.2))
                copied = false
            }
        } label: {
            Image(systemName: copied ? "checkmark" : "doc.on.doc")
                .font(.caption)
                .foregroundStyle(copied ? Color.green : Color.secondary)
                .frame(width: 14)
        }
        .buttonStyle(.borderless)
        .help("Copy full path (⌥⌘C)")
    }
}

// MARK: - Banners

struct BannerStack: View {
    @Environment(\.openWindow) private var openWindow
    let repo: Repository

    var body: some View {
        VStack(spacing: 0) {
            if let op = repo.operation {
                banner(color: .orange, icon: "arrow.triangle.merge") {
                    Text("\(op.title) in progress").bold()
                    if repo.status?.hasConflicts == true {
                        Text("Resolve the conflicts, then continue.").foregroundStyle(.secondary)
                    } else {
                        Text("No conflicts left.").foregroundStyle(.secondary)
                    }
                    Spacer()
                    Button("Continue") { Task { await repo.continueOperation() } }
                        .disabled(repo.status?.hasConflicts == true)
                    if op != .merge {
                        Button("Skip") { Task { await repo.skipOperation() } }
                    }
                    Button("Abort", role: .destructive) { Task { await repo.abortOperation() } }
                }
            }
            if let error = repo.errorMessage ?? repo.loadError {
                banner(color: .red, icon: "exclamationmark.triangle.fill") {
                    ScrollView {
                        Text(error)
                            .font(.callout)
                            .textSelection(.enabled)
                            .frame(maxWidth: .infinity, alignment: .leading)
                    }
                    .frame(maxHeight: 90)
                    .fixedSize(horizontal: false, vertical: true)
                    Button("Show Output") { openWindow(id: "output") }
                    if repo.errorMessage != nil {
                        Button { repo.errorMessage = nil } label: { Image(systemName: "xmark") }
                            .buttonStyle(.borderless)
                            .help("Dismiss")
                    }
                }
            }
        }
    }

    private func banner<Content: View>(color: Color, icon: String, @ViewBuilder content: () -> Content) -> some View {
        VStack(spacing: 0) {
            HStack(alignment: .center, spacing: 8) {
                Image(systemName: icon).foregroundStyle(color)
                content()
            }
            .padding(.horizontal, 12)
            .padding(.vertical, 7)
            .background(color.opacity(0.12))
            Divider()
        }
    }
}
