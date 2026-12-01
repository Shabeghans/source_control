import AppKit
import GitDeckCore
import Observation
import SwiftUI

enum DetailTab: String, CaseIterable, Identifiable {
    case changes, graph, branches, stashes, worktrees
    var id: String { rawValue }
    var title: String {
        switch self {
        case .changes: "Changes"
        case .graph: "Graph"
        case .branches: "Branches"
        case .stashes: "Stashes"
        case .worktrees: "Worktrees"
        }
    }
}

struct SidebarItem: Identifiable {
    let repo: Repository
    let isChild: Bool
    var id: String { repo.id }
}

struct SidebarSection: Identifiable {
    let id: String
    let title: String
    let subtitle: String
    let items: [SidebarItem]
}

/// One window's workspace: its folders, the repos found in them, selection, dialogs and file watching.
@MainActor @Observable
final class AppState {
    let id: String
    @ObservationIgnored let model: AppModel

    // Folder and repo choices save immediately, so a force quit right after choosing doesn't lose them.
    var roots: [String] = [] { didSet { if !loading { saveNow() } } }
    var closedRepos: Set<String> = [] { didSet { if !loading { saveNow() } } }

    /// Preferences are shared by all windows.
    var prefs: Prefs {
        get { model.prefs }
        set { model.prefs = newValue }
    }
    var drafts: [String: String] { model.drafts }
    var messageHistory: [String] { model.messageHistory }
    var output: OutputLog { model.output }

    private(set) var repos: [String: Repository] = [:]
    var selectedID: String? {
        didSet {
            guard selectedID != oldValue else { return }
            if !loading { saveNow() }
            if let repo = selectedRepo { Task { await repo.loadDetails() } }
        }
    }
    var detailTab: DetailTab = .changes
    var filterText = ""
    var focusFilterToken = 0
    var scanning = false
    var ready = false
    var showClosed = false
    /// A window-level operation in progress (e.g. initializing a repository).
    var busyLabel: String?

    // Modals
    var confirmRequest: ConfirmRequest?
    var promptRequest: PromptRequest?
    var refPickerRequest: RefPickerRequest?

    @ObservationIgnored private(set) var git: Git?
    @ObservationIgnored private var watcher: FSWatcher?
    @ObservationIgnored private var router = PathRouter(repos: [])
    @ObservationIgnored private var pendingRefresh = Set<String>()
    @ObservationIgnored private var flushScheduled = false
    @ObservationIgnored private var rescanScheduled = false
    @ObservationIgnored private var autoFetchTask: Task<Void, Never>?
    @ObservationIgnored private var lastFocusRefresh = Date.distantPast
    @ObservationIgnored private var activeObserver: NSObjectProtocol?
    @ObservationIgnored private var started = false
    @ObservationIgnored private var loading = true
    /// Debug script only: answers for the next prompts, so flows can be tested without clicking.
    @ObservationIgnored var debugAnswers: [[String]] = []

    init(state: WorkspaceState, model: AppModel) {
        id = state.id
        self.model = model
        roots = state.roots
        closedRepos = Set(state.closedRepos)
        selectedID = state.selectedRepo
        loading = false
    }

    var persistedState: WorkspaceState {
        var s = WorkspaceState(id: id)
        s.roots = roots
        s.closedRepos = closedRepos.sorted()
        s.selectedRepo = selectedID
        return s
    }

    /// Window title: the opened folder(s).
    var title: String {
        switch roots.count {
        case 0: "Source Control"
        case 1: (roots[0] as NSString).lastPathComponent
        default: (roots[0] as NSString).lastPathComponent + " + \(roots.count - 1) more"
        }
    }

    // MARK: Startup

    func start() async {
        guard !started else { return }
        started = true
        NSApp.appearance = prefs.appearance.nsAppearance
        git = await model.gitRunner()
        watcher = FSWatcher { [weak self] batch in
            Task { @MainActor in self?.handle(batch) }
        }
        ready = true
        activeObserver = NotificationCenter.default.addObserver(forName: NSApplication.didBecomeActiveNotification, object: nil,
                                                                queue: .main) { [weak self] _ in
            Task { @MainActor in self?.appBecameActive() }
        }
        await rescan()
        restartAutoFetch()
        if !model.debugScriptClaimed {
            model.debugScriptClaimed = true
            await applyDebugScript()
        }
    }

    /// The window closed: stop watching and fetching.
    func shutdown() {
        watcher?.stop()
        autoFetchTask?.cancel()
        if let activeObserver { NotificationCenter.default.removeObserver(activeObserver) }
        activeObserver = nil
    }

    /// For screenshot-driven testing: GITDECK_DEBUG="repo=history;tab=graph;change=first;commit=first;side=1"
    private func applyDebugScript() async {
        guard let script = ProcessInfo.processInfo.environment["GITDECK_DEBUG"] else { return }
        for part in script.split(separator: ";") {
            let kv = part.split(separator: "=", maxSplits: 1).map(String.init)
            guard kv.count == 2 else { continue }
            try? await Task.sleep(for: .milliseconds(600))
            switch kv[0] {
            case "repo": selectedID = repos.keys.filter { $0.hasSuffix("/" + kv[1]) }.min()
            case "tab": detailTab = DetailTab(rawValue: kv[1]) ?? detailTab
            case "side": prefs.diffSideBySide = kv[1] == "1"
            case "tree": prefs.changesAsTree = kv[1] == "1"
            case "change":
                if let repo = selectedRepo, let c = repo.status?.changes.first(where: { kv[1] == "first" || $0.path == kv[1] }) {
                    repo.selectedChangeIDs = [c.id]
                }
            case "commit":
                if let repo = selectedRepo {
                    await repo.graph.reloadIfNeeded(allBranches: prefs.graphAllBranches)
                    repo.selectedCommitHash = repo.graph.commits.first(where: { kv[1] == "first" || $0.subject.contains(kv[1]) })?.hash
                }
            case "filter": filterText = kv[1]
            case "answer": debugAnswers.append(kv[1].components(separatedBy: "|"))
            case "init": await initializeRepository(folder: kv[1] == "root" ? roots.first : kv[1])
            case "close": for r in openRepos where r.id.contains(kv[1]) { close(r) }
            case "all": prefs.graphAllBranches = kv[1] == "1"
            case "stash": if let repo = selectedRepo { repo.selectedStashHash = repo.stashes.first?.hash }
            case "ref": if let repo = selectedRepo { repo.selectedRefID = repo.refs.first { $0.name == kv[1] }?.id }
            default: break
            }
        }
    }

    // MARK: Roots

    func chooseFolder(replace: Bool) {
        let panel = NSOpenPanel()
        panel.canChooseDirectories = true
        panel.canChooseFiles = false
        panel.allowsMultipleSelection = !replace
        panel.prompt = replace ? "Open" : "Add"
        panel.message = "Choose a folder to scan for git repositories"
        guard panel.runModal() == .OK else { return }
        let paths = panel.urls.map { canonicalPath($0.path) }
        if replace {
            roots = paths
        } else {
            for p in paths where !roots.contains(p) { roots.append(p) }
        }
        Task { await rescan() }
    }

    func removeRoot(_ root: String) {
        roots.removeAll { $0 == root }
        Task { await rescan() }
    }

    // MARK: Scanning

    func rescan() async {
        guard let git, !scanning else { return }
        scanning = true
        defer { scanning = false }

        let options = ScanOptions(depth: max(1, prefs.scanDepth), skipFolders: Set(prefs.skipFolders), skipHidden: true)
        let roots = self.roots
        let found: [(path: String, root: String)] = await Task.detached {
            roots.flatMap { root in RepoScanner.scan(root: root, options: options).map { (path: $0, root: root) } }
        }.value

        // Ask git where each repo really is (toplevel, git dir, common dir).
        let located = await locate(found, git: git)
        var next: [String: Repository] = [:]
        for (loc, root) in located where next[loc.toplevel] == nil {
            next[loc.toplevel] = repos[loc.toplevel] ?? Repository(location: loc, rootPath: root, git: git, app: self)
        }

        // Linked worktrees that live outside the scanned folders still belong under their main repo.
        let mains = next.values.filter { !$0.location.isLinkedWorktree }.map { ($0.client, $0.rootPath) }
        let extra: [(String, String)] = await withTaskGroup(of: [(String, String)].self) { group in
            for (client, root) in mains {
                group.addTask {
                    let wts = (try? await client.worktrees()) ?? []
                    return wts.filter { !$0.isMain && !$0.isBare && !$0.isPrunable }.map { ($0.path, root) }
                }
            }
            var all: [(String, String)] = []
            for await items in group { all += items }
            return all
        }
        let missing = extra.filter { next[canonicalPath($0.0)] == nil && FileManager.default.fileExists(atPath: $0.0) }
        for (loc, root) in await locate(missing.map { (path: $0.0, root: $0.1) }, git: git) where next[loc.toplevel] == nil {
            next[loc.toplevel] = repos[loc.toplevel] ?? Repository(location: loc, rootPath: root, git: git, app: self)
        }

        repos = next
        if let sel = selectedID, repos[sel] == nil { selectedID = nil }
        if selectedID == nil { selectedID = sidebarSections.first?.items.first?.repo.id }
        updateWatcher()
        for repo in openRepos { repo.refresh() }
    }

    private func locate(_ items: [(path: String, root: String)], git: Git) async -> [(RepoLocation, String)] {
        await withTaskGroup(of: (RepoLocation, String)?.self) { group in
            for item in items {
                group.addTask {
                    guard let loc = try? await GitRepoClient(git: git, path: item.path).locate() else { return nil }
                    return (loc, item.root)
                }
            }
            var result: [(RepoLocation, String)] = []
            for await r in group { if let r { result.append(r) } }
            return result.sorted { $0.0.toplevel < $1.0.toplevel }
        }
    }

    /// Adds one repository (e.g. a newly created worktree) without a full rescan.
    func addRepository(path: String, root: String) async -> Repository? {
        guard let git else { return nil }
        guard let loc = try? await GitRepoClient(git: git, path: path).locate() else { return nil }
        if let existing = repos[loc.toplevel] { return existing }
        let repo = Repository(location: loc, rootPath: root, git: git, app: self)
        repos[loc.toplevel] = repo
        updateWatcher()
        repo.refresh()
        return repo
    }

    // MARK: Open / closed repos

    var openRepos: [Repository] { repos.values.filter { !closedRepos.contains($0.id) } }
    var selectedRepo: Repository? { selectedID.flatMap { repos[$0] } }
    func isOpen(_ repo: Repository) -> Bool { !closedRepos.contains(repo.id) }

    func close(_ repo: Repository) {
        let visible = sidebarSections.flatMap(\.items).map(\.repo.id)
        closedRepos.insert(repo.id)
        if selectedID == repo.id {
            let idx = visible.firstIndex(of: repo.id) ?? 0
            let remaining = visible.filter { $0 != repo.id }
            selectedID = remaining.isEmpty ? nil : remaining[min(idx, remaining.count - 1)]
        }
        updateWatcher()
    }

    func closeOthers(_ repo: Repository) {
        for r in openRepos where r.id != repo.id { closedRepos.insert(r.id) }
        selectedID = repo.id
        updateWatcher()
    }

    func reopen(_ id: String) {
        closedRepos.remove(id)
        updateWatcher()
        repos[id]?.refresh()
        selectedID = id
    }

    var closedList: [Repository] {
        repos.values.filter { closedRepos.contains($0.id) }.sorted { $0.displayName.localizedStandardCompare($1.displayName) == .orderedAscending }
    }

    // MARK: Sidebar model

    var sidebarSections: [SidebarSection] {
        let open = openRepos
        let filter = filterText.trimmingCharacters(in: .whitespaces).lowercased()
        let byCommonDir = Dictionary(grouping: open.filter { !$0.location.isLinkedWorktree }, by: { $0.location.commonDir })

        func sorted(_ list: [Repository]) -> [Repository] {
            list.sorted { a, b in
                if prefs.sortMode == .changesFirst {
                    let ca = a.changeCount > 0, cb = b.changeCount > 0
                    if ca != cb { return ca }
                }
                return a.displayName.localizedStandardCompare(b.displayName) == .orderedAscending
            }
        }

        var sections: [SidebarSection] = []
        for root in roots {
            let inRoot = open.filter { $0.rootPath == root }
            var items: [SidebarItem] = []
            if !filter.isEmpty {
                let matches = inRoot.filter {
                    $0.displayName.lowercased().contains(filter) || ($0.status?.branch.head?.lowercased().contains(filter) ?? false)
                }
                items = sorted(matches).map { SidebarItem(repo: $0, isChild: false) }
            } else {
                // Linked worktrees appear under their main repo when it's open; otherwise at top level.
                let tops = inRoot.filter { !$0.location.isLinkedWorktree || byCommonDir[$0.location.commonDir] == nil }
                for repo in sorted(tops) {
                    items.append(SidebarItem(repo: repo, isChild: false))
                    if !repo.location.isLinkedWorktree {
                        let children = open.filter { $0.location.isLinkedWorktree && $0.location.commonDir == repo.location.commonDir }
                        items += sorted(children).map { SidebarItem(repo: $0, isChild: true) }
                    }
                }
            }
            if items.isEmpty && !filter.isEmpty { continue }
            sections.append(SidebarSection(id: root, title: (root as NSString).lastPathComponent,
                                           subtitle: (root as NSString).abbreviatingWithTildeInPath, items: items))
        }
        return sections
    }

    var visibleRepoIDs: [String] { sidebarSections.flatMap(\.items).map(\.repo.id) }

    func selectRepo(at index: Int) {
        let ids = visibleRepoIDs
        if ids.indices.contains(index) { selectedID = ids[index] }
    }

    func selectAdjacent(_ offset: Int) {
        let ids = visibleRepoIDs
        guard !ids.isEmpty else { return }
        let current = selectedID.flatMap { ids.firstIndex(of: $0) } ?? -1
        selectedID = ids[max(0, min(ids.count - 1, current + offset))]
    }

    // MARK: Live refresh

    private func updateWatcher() {
        let open = openRepos
        router = PathRouter(repos: open.map { (id: $0.id, workTree: $0.path, gitDir: $0.location.gitDir) })
        var paths = Set(roots)
        func covered(_ p: String) -> Bool { roots.contains { p == $0 || p.hasPrefix($0 + "/") } }
        for repo in open {
            if !covered(repo.path) { paths.insert(repo.path) }
            if !covered(repo.location.gitDir) { paths.insert(repo.location.gitDir) }
        }
        watcher?.watch(Array(paths))
    }

    private func handle(_ batch: FSWatcher.Batch) {
        if batch.mustRescan {
            for repo in openRepos { pendingRefresh.insert(repo.id) }
        }
        for path in batch.paths {
            if let id = router.route(path) {
                pendingRefresh.insert(id)
            } else if path.hasSuffix("/.git") || path.hasSuffix("/.git/HEAD") {
                // A repository appeared or disappeared somewhere under a root.
                if !path.contains("/.git/worktrees/") && !path.contains("/.git/modules/") { scheduleRescan() }
            }
        }
        guard !pendingRefresh.isEmpty, !flushScheduled else { return }
        flushScheduled = true
        Task {
            try? await Task.sleep(for: .milliseconds(250))
            flushScheduled = false
            let ids = pendingRefresh
            pendingRefresh.removeAll()
            for id in ids where !closedRepos.contains(id) { repos[id]?.refresh() }
        }
    }

    private func scheduleRescan() {
        guard !rescanScheduled else { return }
        rescanScheduled = true
        Task {
            try? await Task.sleep(for: .seconds(2))
            rescanScheduled = false
            await rescan()
        }
    }

    private func appBecameActive() {
        guard ready, Date().timeIntervalSince(lastFocusRefresh) > 2 else { return }
        lastFocusRefresh = Date()
        for repo in openRepos { repo.refresh() }
    }

    func refreshAll() {
        for repo in openRepos { repo.refresh() }
    }

    func restartAutoFetch() {
        autoFetchTask?.cancel()
        guard prefs.autoFetch, started else { return }
        let minutes = max(1, prefs.autoFetchMinutes)
        autoFetchTask = Task { [weak self] in
            while !Task.isCancelled {
                try? await Task.sleep(for: .seconds(minutes * 60))
                guard !Task.isCancelled, let self else { return }
                for repo in self.openRepos where repo.status?.branch.upstream != nil {
                    repo.backgroundFetch()
                }
            }
        }
    }

    // MARK: Persistence

    func saveDraft(_ repoID: String, _ message: String) { model.saveDraft(repoID, message) }
    func remember(message: String) { model.remember(message: message) }
    func saveNow() { model.saveNow() }
}

