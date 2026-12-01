import AppKit
import GitDeckCore
import Observation

/// One git repository (or linked worktree): its status, details for the selected repo, and actions.
@MainActor @Observable
final class Repository: Identifiable {
    let id: String
    let location: RepoLocation
    let rootPath: String
    @ObservationIgnored let client: GitRepoClient
    @ObservationIgnored private let queue = SerialQueue()
    @ObservationIgnored weak var app: AppState?

    // Live state (every open repo)
    private(set) var status: RepoStatus?
    private(set) var statusVersion = 0
    private(set) var operation: InProgressOperation?
    private(set) var loadError: String?
    var errorMessage: String?
    private(set) var activeOperations: [String] = []

    // Details (loaded for the selected repo)
    private(set) var refs: [GitRef] = []
    private(set) var remotes: [Remote] = []
    private(set) var stashes: [Stash] = []
    private(set) var worktrees: [Worktree] = []
    private(set) var detailsLoaded = false
    /// Changes whenever HEAD or any ref moves; the graph reloads on change.
    private(set) var historySignature = ""

    // UI state
    var commitMessage: String { didSet { app?.saveDraft(id, commitMessage) } }
    var selectedChangeIDs: Set<String> = []
    var selectedCommitHash: String?
    var selectedRefID: String?
    var selectedStashHash: String?
    @ObservationIgnored var historyCursor = -1
    @ObservationIgnored lazy var graph = GraphModel(repo: self)

    @ObservationIgnored private var refreshing = false
    @ObservationIgnored private var refreshQueued = false

    init(location: RepoLocation, rootPath: String, git: Git, app: AppState) {
        self.id = location.toplevel
        self.location = location
        self.rootPath = rootPath
        self.client = GitRepoClient(git: git, path: location.toplevel)
        self.app = app
        self.commitMessage = app.drafts[location.toplevel] ?? ""
    }

    var path: String { location.toplevel }
    var name: String { (path as NSString).lastPathComponent }

    /// Path relative to the scan root ("trader/backend"), or the folder name when outside it.
    var displayName: String {
        if path.hasPrefix(rootPath + "/") { return String(path.dropFirst(rootPath.count + 1)) }
        if path == rootPath { return name }
        return name
    }

    var changeCount: Int { status?.changedPathCount ?? 0 }
    var isBusy: Bool { !activeOperations.isEmpty }
    var currentBranch: String? { status?.branch.head }
    var localBranches: [GitRef] { refs.filter { $0.kind == .local } }
    var remoteBranches: [GitRef] { refs.filter { $0.kind == .remote } }
    var tags: [GitRef] { refs.filter { $0.kind == .tag } }

    // MARK: Refresh

    /// Re-reads status. Coalesced: at most one runs at a time and one more can be queued.
    func refresh() {
        if refreshing { refreshQueued = true; return }
        refreshing = true
        Task { await refreshLoop() }
    }

    private func refreshLoop() async {
        repeat {
            refreshQueued = false
            do {
                let s = try await client.status()
                let op = GitRepoClient.inProgressOperation(gitDir: location.gitDir)
                if s != status {
                    status = s
                    statusVersion += 1
                    pruneSelection()
                }
                if op != operation { operation = op }
                if loadError != nil { loadError = nil }
            } catch {
                loadError = FileManager.default.fileExists(atPath: path) ? error.localizedDescription : "Folder no longer exists"
            }
            if app?.selectedID == id { await loadDetails() }
        } while refreshQueued
        refreshing = false
    }

    private func pruneSelection() {
        guard let status, !selectedChangeIDs.isEmpty else { return }
        let ids = Set(status.changes.map(\.id))
        let kept = selectedChangeIDs.intersection(ids)
        if kept != selectedChangeIDs {
            // A staged file leaves "Changes" and appears in "Staged": follow it so the diff stays open.
            if kept.isEmpty, selectedChangeIDs.count == 1, let old = selectedChangeIDs.first,
               let path = old.split(separator: "\u{1}", maxSplits: 1).last.map(String.init),
               let moved = status.changes.first(where: { $0.path == path }) {
                selectedChangeIDs = [moved.id]
            } else {
                selectedChangeIDs = kept
            }
        }
    }

    func loadDetails() async {
        let client = self.client
        async let r = try? client.refs()
        async let rm = try? client.remotes()
        async let st = try? client.stashes()
        async let wt = try? client.worktrees()
        let (newRefs, newRemotes, newStashes, newWorktrees) = await (r, rm, st, wt)
        if let newRefs, newRefs != refs { refs = newRefs }
        if let newRemotes, newRemotes != remotes { remotes = newRemotes }
        if let newStashes, newStashes != stashes { stashes = newStashes }
        if let newWorktrees, newWorktrees != worktrees { worktrees = newWorktrees }
        let signature = (status?.branch.oid ?? "-") + "|" + (status?.branch.upstream ?? "") + "|"
            + refs.map { $0.fullName + "=" + $0.hash }.joined(separator: ",")
        if signature != historySignature { historySignature = signature }
        detailsLoaded = true
    }

    // MARK: Running commands

    /// Runs a mutating command through this repo's serial queue, then refreshes.
    /// Errors show in the repo's error bar (or only in the output log when `silent`).
    @discardableResult
    func perform(_ label: String, silent: Bool = false,
                 _ operation: @escaping @Sendable (GitRepoClient) async throws -> Void) async -> Bool {
        (try? await performValue(label, silent: silent, operation)) != nil
    }

    func performValue<T: Sendable>(_ label: String, silent: Bool = false,
                                   _ operation: @escaping @Sendable (GitRepoClient) async throws -> T) async throws -> T {
        if !silent { activeOperations.append(label) }
        defer {
            if !silent, let i = activeOperations.firstIndex(of: label) { activeOperations.remove(at: i) }
            refresh()
        }
        let client = self.client
        do {
            return try await queue.enqueue { try await operation(client) }
        } catch {
            if !silent && !(error is CancellationError) {
                errorMessage = "\(label) failed: " + (error.localizedDescription)
            }
            throw error
        }
    }

    func backgroundFetch() {
        Task { await perform("Auto-fetch", silent: true) { try await $0.fetch(background: true) } }
    }

    // MARK: Files

    func fileURL(_ relative: String) -> URL { URL(fileURLWithPath: path).appendingPathComponent(relative) }

    func open(_ relative: String) { NSWorkspace.shared.open(fileURL(relative)) }

    func reveal(_ relative: String? = nil) {
        let url = relative.map(fileURL) ?? URL(fileURLWithPath: path)
        NSWorkspace.shared.activateFileViewerSelecting([url])
    }

    func change(withID id: String) -> FileChange? { status?.changes.first { $0.id == id } }
}

// MARK: - Graph data

@MainActor @Observable
final class GraphModel {
    @ObservationIgnored weak var repo: Repository?
    private(set) var commits: [Commit] = []
    private(set) var rows: [GraphRow] = []
    private(set) var maxWidth = 1
    private(set) var loading = false
    private(set) var reachedEnd = false
    @ObservationIgnored private var layout = GraphLayout()
    @ObservationIgnored private var loadedKey: String?
    @ObservationIgnored private var generation = 0
    static let pageSize = 200

    init(repo: Repository) { self.repo = repo }

    func reloadIfNeeded(allBranches: Bool) async {
        guard let repo else { return }
        let key = repo.historySignature + (allBranches ? "|all" : "|head")
        guard key != loadedKey else { return }
        loadedKey = key
        await load(reset: true, allBranches: allBranches)
    }

    func loadMore(allBranches: Bool) async {
        guard !loading, !reachedEnd else { return }
        await load(reset: false, allBranches: allBranches)
    }

    private func load(reset: Bool, allBranches: Bool) async {
        guard let repo else { return }
        generation += 1
        let gen = generation
        loading = true
        defer { if gen == generation { loading = false } }
        let skip = reset ? 0 : commits.count
        let limit = reset ? max(Self.pageSize, commits.count) : Self.pageSize
        let upstream = repo.status?.branch.upstream
        guard let page = try? await repo.client.log(skip: skip, limit: limit, allRefs: allBranches, upstream: upstream),
              gen == generation else { return }
        if reset {
            layout = GraphLayout()
            commits = []
            rows = []
            maxWidth = 1
        }
        let newRows = layout.add(page)
        commits += page
        rows += newRows
        maxWidth = max(maxWidth, newRows.map(\.width).max() ?? 1)
        reachedEnd = page.count < limit
    }
}
