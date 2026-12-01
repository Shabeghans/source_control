import AppKit
import Foundation
import GitDeckCore

enum SortMode: String, Codable, CaseIterable {
    case name, changesFirst
    var title: String { self == .name ? "Name" : "Changes First" }
}

enum AppearanceMode: String, Codable, CaseIterable {
    case dark, light, system
    var title: String { self == .system ? "Match System" : rawValue.capitalized }
    var nsAppearance: NSAppearance? {
        switch self {
        case .dark: NSAppearance(named: .darkAqua)
        case .light: NSAppearance(named: .aqua)
        case .system: nil
        }
    }
}

/// User preferences. Every field decodes with a default so older state files keep loading.
struct Prefs: Codable, Equatable {
    var scanDepth = 3
    var skipFolders = ScanOptions.defaultSkipFolders.sorted()
    var autoFetch = true
    var autoFetchMinutes = 3
    var smartCommit: Bool? = nil        // nil = ask
    var changesAsTree = false
    var diffSideBySide = false
    var graphAllBranches = false
    var sortMode = SortMode.name
    var confirmSync = false
    var appearance = AppearanceMode.dark

    init() {}

    init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        let d = Prefs()
        scanDepth = try c.decodeIfPresent(Int.self, forKey: .scanDepth) ?? d.scanDepth
        skipFolders = try c.decodeIfPresent([String].self, forKey: .skipFolders) ?? d.skipFolders
        autoFetch = try c.decodeIfPresent(Bool.self, forKey: .autoFetch) ?? d.autoFetch
        autoFetchMinutes = try c.decodeIfPresent(Int.self, forKey: .autoFetchMinutes) ?? d.autoFetchMinutes
        smartCommit = try c.decodeIfPresent(Bool.self, forKey: .smartCommit)
        changesAsTree = try c.decodeIfPresent(Bool.self, forKey: .changesAsTree) ?? d.changesAsTree
        diffSideBySide = try c.decodeIfPresent(Bool.self, forKey: .diffSideBySide) ?? d.diffSideBySide
        graphAllBranches = try c.decodeIfPresent(Bool.self, forKey: .graphAllBranches) ?? d.graphAllBranches
        sortMode = try c.decodeIfPresent(SortMode.self, forKey: .sortMode) ?? d.sortMode
        confirmSync = try c.decodeIfPresent(Bool.self, forKey: .confirmSync) ?? d.confirmSync
        appearance = try c.decodeIfPresent(AppearanceMode.self, forKey: .appearance) ?? d.appearance
    }
}

/// One window: its folders, hidden repos and selection.
struct WorkspaceState: Codable, Equatable {
    var id: String
    var roots: [String] = []
    var closedRepos: [String] = []
    var selectedRepo: String?

    init(id: String = UUID().uuidString) { self.id = id }

    init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        id = try c.decodeIfPresent(String.self, forKey: .id) ?? UUID().uuidString
        roots = try c.decodeIfPresent([String].self, forKey: .roots) ?? []
        closedRepos = try c.decodeIfPresent([String].self, forKey: .closedRepos) ?? []
        selectedRepo = try c.decodeIfPresent(String.self, forKey: .selectedRepo)
    }
}

struct PersistedState: Codable {
    /// Open windows, in the order they were opened.
    var workspaces: [WorkspaceState] = []
    // Single-window fields from earlier versions; migrated into `workspaces` on load.
    var roots: [String] = []
    var closedRepos: [String] = []
    var selectedRepo: String?
    var drafts: [String: String] = [:]
    var messageHistory: [String] = []
    var prefs = Prefs()

    init() {}

    init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        workspaces = try c.decodeIfPresent([WorkspaceState].self, forKey: .workspaces) ?? []
        roots = try c.decodeIfPresent([String].self, forKey: .roots) ?? []
        closedRepos = try c.decodeIfPresent([String].self, forKey: .closedRepos) ?? []
        selectedRepo = try c.decodeIfPresent(String.self, forKey: .selectedRepo)
        drafts = try c.decodeIfPresent([String: String].self, forKey: .drafts) ?? [:]
        messageHistory = try c.decodeIfPresent([String].self, forKey: .messageHistory) ?? []
        prefs = (try? c.decodeIfPresent(Prefs.self, forKey: .prefs)) ?? Prefs()
        if workspaces.isEmpty && !roots.isEmpty {
            var ws = WorkspaceState()
            ws.roots = roots
            ws.closedRepos = closedRepos
            ws.selectedRepo = selectedRepo
            workspaces = [ws]
        }
        roots = []
        closedRepos = []
        selectedRepo = nil
    }
}

enum StateStore {
    static var url: URL {
        // Tests and fixture runs point this elsewhere so they don't touch the real state.
        if let override = ProcessInfo.processInfo.environment["GITDECK_STATE_FILE"], !override.isEmpty {
            return URL(fileURLWithPath: override)
        }
        let base = FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask)[0]
        let url = base.appendingPathComponent("Source Control/state.json")
        // Carry over state saved under the app's earlier name.
        let old = base.appendingPathComponent("GitDeck/state.json")
        if !FileManager.default.fileExists(atPath: url.path), FileManager.default.fileExists(atPath: old.path) {
            try? FileManager.default.createDirectory(at: url.deletingLastPathComponent(), withIntermediateDirectories: true)
            try? FileManager.default.copyItem(at: old, to: url)
        }
        return url
    }

    static func load() -> PersistedState {
        guard let data = try? Data(contentsOf: url),
              let state = try? JSONDecoder().decode(PersistedState.self, from: data) else { return PersistedState() }
        return state
    }

    static func save(_ state: PersistedState) {
        do {
            try FileManager.default.createDirectory(at: url.deletingLastPathComponent(), withIntermediateDirectories: true)
            let encoder = JSONEncoder()
            encoder.outputFormatting = [.prettyPrinted, .sortedKeys]
            try encoder.encode(state).write(to: url, options: .atomic)
        } catch {
            NSLog("Source Control: failed to save state: \(error)")
        }
    }
}
