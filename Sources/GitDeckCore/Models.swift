import Foundation

// MARK: - Status

public enum ChangeGroup: String, Sendable, Hashable, CaseIterable, Codable {
    case conflicts, staged, unstaged, untracked

    public var title: String {
        switch self {
        case .conflicts: "Merge Changes"
        case .staged: "Staged Changes"
        case .unstaged: "Changes"
        case .untracked: "Untracked"
        }
    }
}

public enum ChangeKind: Sendable, Hashable {
    case modified, added, deleted, renamed, copied, typeChanged, untracked
    case conflicted(String)   // two-letter porcelain code, e.g. "UU"

    public var letter: String {
        switch self {
        case .modified: "M"
        case .added: "A"
        case .deleted: "D"
        case .renamed: "R"
        case .copied: "C"
        case .typeChanged: "T"
        case .untracked: "U"
        case .conflicted: "!"
        }
    }

    public var label: String {
        switch self {
        case .modified: "Modified"
        case .added: "Added"
        case .deleted: "Deleted"
        case .renamed: "Renamed"
        case .copied: "Copied"
        case .typeChanged: "Type changed"
        case .untracked: "Untracked"
        case .conflicted(let code):
            switch code {
            case "DD": "Both deleted"
            case "AU": "Added by us"
            case "UD": "Deleted by them"
            case "UA": "Added by them"
            case "DU": "Deleted by us"
            case "AA": "Both added"
            default: "Both modified"
            }
        }
    }

    static func from(_ c: Character) -> ChangeKind? {
        switch c {
        case "M": .modified
        case "A": .added
        case "D": .deleted
        case "R": .renamed
        case "C": .copied
        case "T": .typeChanged
        default: nil
        }
    }
}

public struct FileChange: Sendable, Hashable, Identifiable {
    public let path: String
    public let origPath: String?
    public let kind: ChangeKind
    public let group: ChangeGroup

    public init(path: String, origPath: String? = nil, kind: ChangeKind, group: ChangeGroup) {
        self.path = path
        self.origPath = origPath
        self.kind = kind
        self.group = group
    }

    public var id: String { group.rawValue + "\u{1}" + path }
    public var fileName: String { (path as NSString).lastPathComponent }
    public var directory: String { (path as NSString).deletingLastPathComponent }
}

public struct BranchStatus: Sendable, Equatable {
    public var oid: String?          // nil before the first commit
    public var head: String?         // nil when detached
    public var upstream: String?
    public var ahead = 0
    public var behind = 0

    public init(oid: String? = nil, head: String? = nil, upstream: String? = nil, ahead: Int = 0, behind: Int = 0) {
        self.oid = oid; self.head = head; self.upstream = upstream; self.ahead = ahead; self.behind = behind
    }

    public var isUnborn: Bool { oid == nil }
    public var isDetached: Bool { head == nil }
    public var displayName: String {
        if let head { return head }
        if let oid { return String(oid.prefix(8)) + " (detached)" }
        return "(no branch)"
    }
}

public struct RepoStatus: Sendable, Equatable {
    public var branch = BranchStatus()
    public var changes: [FileChange] = []
    public var stashCount = 0

    public init(branch: BranchStatus = BranchStatus(), changes: [FileChange] = [], stashCount: Int = 0) {
        self.branch = branch; self.changes = changes; self.stashCount = stashCount
    }

    public func changes(in group: ChangeGroup) -> [FileChange] { changes.filter { $0.group == group } }
    public var hasStaged: Bool { changes.contains { $0.group == .staged } }
    public var hasConflicts: Bool { changes.contains { $0.group == .conflicts } }
    /// Number of distinct paths with any change (what the sidebar badge shows).
    public var changedPathCount: Int { Set(changes.map(\.path)).count }
    public var isClean: Bool { changes.isEmpty }
}

public enum InProgressOperation: String, Sendable, Equatable {
    case merge, rebase, cherryPick, revert

    public var title: String {
        switch self {
        case .merge: "Merge"
        case .rebase: "Rebase"
        case .cherryPick: "Cherry-pick"
        case .revert: "Revert"
        }
    }
}

// MARK: - Diff

public struct DiffLineID: Sendable, Hashable, Comparable {
    public let hunk: Int
    public let line: Int
    public init(hunk: Int, line: Int) { self.hunk = hunk; self.line = line }
    public static func < (a: DiffLineID, b: DiffLineID) -> Bool { (a.hunk, a.line) < (b.hunk, b.line) }
}

public struct DiffLine: Sendable, Hashable {
    public enum Kind: Sendable, Hashable { case context, added, removed, noNewline }
    public let kind: Kind
    public let text: String
    public let oldNumber: Int?
    public let newNumber: Int?
}

public struct DiffHunk: Sendable, Hashable {
    public let oldStart: Int
    public let oldCount: Int
    public let newStart: Int
    public let newCount: Int
    public let section: String
    public var lines: [DiffLine]

    public var header: String {
        "@@ -\(oldStart),\(oldCount) +\(newStart),\(newCount) @@" + (section.isEmpty ? "" : " " + section)
    }
}

public struct FileDiff: Sendable, Hashable {
    /// The `diff --git` line through the `+++` line, verbatim. Reused when building patches.
    public var headerLines: [String] = []
    public var oldPath: String?
    public var newPath: String?
    public var hunks: [DiffHunk] = []
    public var isBinary = false
    public var isNewFile = false
    public var isDeletedFile = false
    public var oldMode: String?
    public var newMode: String?
    public var isCombined = false   // `diff --cc` (conflicts); hunks are not parsed
    public var rawText = ""

    public init() {}

    public var lineCount: Int { hunks.reduce(0) { $0 + $1.lines.count } }
    public var additions: Int { hunks.reduce(0) { $0 + $1.lines.filter { $0.kind == .added }.count } }
    public var deletions: Int { hunks.reduce(0) { $0 + $1.lines.filter { $0.kind == .removed }.count } }
}

// MARK: - History, refs

public struct RefLabel: Sendable, Hashable {
    public enum Kind: Sendable, Hashable { case head, branch, remote, tag, detachedHead, stash }
    public let name: String
    public let kind: Kind
}

public struct Commit: Sendable, Hashable, Identifiable {
    public let hash: String
    public let parents: [String]
    public let author: String
    public let email: String
    public let date: Date
    public let refs: [RefLabel]
    public let subject: String

    public var id: String { hash }
    public var shortHash: String { String(hash.prefix(8)) }
}

public struct GitRef: Sendable, Hashable, Identifiable {
    public enum Kind: Sendable, Hashable { case local, remote, tag }
    public let fullName: String
    public let name: String         // short name, e.g. "main", "origin/main", "v1.0"
    public let kind: Kind
    public let hash: String
    public let upstream: String?
    public let track: String        // e.g. "ahead 1, behind 2" or "gone"
    public let isHead: Bool
    public let date: Date?
    public let subject: String

    public var id: String { fullName }
    public var remoteName: String? {
        guard kind == .remote, let slash = name.firstIndex(of: "/") else { return nil }
        return String(name[..<slash])
    }
    /// For a remote ref "origin/feature/x", returns "feature/x".
    public var nameWithoutRemote: String {
        guard kind == .remote, let slash = name.firstIndex(of: "/") else { return name }
        return String(name[name.index(after: slash)...])
    }
}

public struct Remote: Sendable, Hashable, Identifiable {
    public let name: String
    public var fetchURL: String
    public var pushURL: String
    public var id: String { name }
}

public struct Worktree: Sendable, Hashable, Identifiable {
    public let path: String
    public let head: String?
    public let branch: String?
    public let isBare: Bool
    public let isDetached: Bool
    public let isLocked: Bool
    public let isPrunable: Bool
    public let isMain: Bool
    public var id: String { path }
}

public struct Stash: Sendable, Hashable, Identifiable {
    public let index: Int
    public let ref: String
    public let hash: String
    public let date: Date
    public let message: String
    public var id: String { hash }
}

/// A file changed by a commit (or stash), from `--name-status`.
public struct CommitFileChange: Sendable, Hashable, Identifiable {
    public let path: String
    public let origPath: String?
    public let kind: ChangeKind
    public var id: String { path }
}
