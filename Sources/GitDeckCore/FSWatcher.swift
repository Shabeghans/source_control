import CoreServices
import Foundation

/// Watches a set of folders (recursively) with FSEvents and reports changed file paths in batches.
public final class FSWatcher: @unchecked Sendable {
    public struct Batch: Sendable {
        public let paths: [String]
        /// FSEvents dropped events or a root changed; every repo should refresh.
        public let mustRescan: Bool
    }

    private let queue = DispatchQueue(label: "gitdeck.fsevents", qos: .utility)
    private var stream: FSEventStreamRef?
    private var watched: [String] = []
    private let handler: @Sendable (Batch) -> Void
    private let latency: CFTimeInterval

    public init(latency: CFTimeInterval = 0.15, handler: @escaping @Sendable (Batch) -> Void) {
        self.latency = latency
        self.handler = handler
    }

    deinit { stopStream() }

    /// Replaces the watched folders. Does nothing if the set is unchanged.
    public func watch(_ paths: [String]) {
        let sorted = Array(Set(paths)).sorted()
        queue.sync {
            guard sorted != watched else { return }
            stopStream()
            watched = sorted
            guard !sorted.isEmpty else { return }
            startStream(sorted)
        }
    }

    public func stop() {
        queue.sync {
            stopStream()
            watched = []
        }
    }

    private func startStream(_ paths: [String]) {
        var context = FSEventStreamContext(version: 0, info: Unmanaged.passUnretained(self).toOpaque(),
                                           retain: nil, release: nil, copyDescription: nil)
        let callback: FSEventStreamCallback = { _, info, count, eventPaths, eventFlags, _ in
            guard let info else { return }
            let watcher = Unmanaged<FSWatcher>.fromOpaque(info).takeUnretainedValue()
            let cfPaths = unsafeBitCast(eventPaths, to: NSArray.self)
            var paths: [String] = []
            paths.reserveCapacity(count)
            var rescan = false
            for i in 0..<count {
                if let p = cfPaths[i] as? String { paths.append(p) }
                let flags = Int(eventFlags[i])
                if flags & (kFSEventStreamEventFlagMustScanSubDirs | kFSEventStreamEventFlagRootChanged
                            | kFSEventStreamEventFlagUserDropped | kFSEventStreamEventFlagKernelDropped) != 0 {
                    rescan = true
                }
            }
            watcher.handler(Batch(paths: paths, mustRescan: rescan))
        }
        let flags = UInt32(kFSEventStreamCreateFlagUseCFTypes | kFSEventStreamCreateFlagFileEvents
                           | kFSEventStreamCreateFlagNoDefer | kFSEventStreamCreateFlagWatchRoot)
        guard let s = FSEventStreamCreate(kCFAllocatorDefault, callback, &context, paths as CFArray,
                                          FSEventStreamEventId(kFSEventStreamEventIdSinceNow), latency, flags) else { return }
        FSEventStreamSetDispatchQueue(s, queue)
        FSEventStreamStart(s)
        stream = s
    }

    private func stopStream() {
        guard let s = stream else { return }
        FSEventStreamStop(s)
        FSEventStreamInvalidate(s)
        FSEventStreamRelease(s)
        stream = nil
    }
}

/// Decides which repository a changed path belongs to, and whether the change matters.
public struct PathRouter: Sendable {
    private struct Entry: Sendable {
        let prefix: String   // ends with "/"
        let repoID: String
        let isGitDir: Bool
    }
    private let entries: [Entry]

    /// Folders under a working tree whose churn never affects `git status` in practice.
    public static let ignoredWorkTreeComponents: Set<String> = [
        "node_modules", ".build", "DerivedData", "__pycache__", ".venv", "venv", ".pytest_cache", ".mypy_cache",
        ".next", ".turbo", ".gradle", ".DS_Store",
    ]

    /// - Parameter repos: (id, working tree path, git dir) for every open repository.
    public init(repos: [(id: String, workTree: String, gitDir: String)]) {
        var e: [Entry] = []
        for r in repos {
            e.append(Entry(prefix: r.workTree.hasSuffix("/") ? r.workTree : r.workTree + "/", repoID: r.id, isGitDir: false))
            if !r.gitDir.isEmpty {
                e.append(Entry(prefix: r.gitDir.hasSuffix("/") ? r.gitDir : r.gitDir + "/", repoID: r.id, isGitDir: true))
            }
        }
        // Longest prefix first, so nested repos and git dirs win over their containing working tree.
        entries = e.sorted { $0.prefix.count > $1.prefix.count }
    }

    /// Returns the id of the repo that should refresh because of a change at `path`, or nil.
    public func route(_ path: String) -> String? {
        let p = path.hasSuffix("/") ? path : path + "/"
        guard let entry = entries.first(where: { p.hasPrefix($0.prefix) || p == $0.prefix }) else { return nil }
        let relative = String(path.dropFirst(entry.prefix.count))
        if entry.isGitDir {
            return Self.gitDirChangeMatters(relative) ? entry.repoID : nil
        }
        let components = relative.split(separator: "/")
        if components.first == ".git" { return nil }   // a .git file (linked worktree) or unrouted git dir
        if components.contains(where: { Self.ignoredWorkTreeComponents.contains(String($0)) }) { return nil }
        return entry.repoID
    }

    static func gitDirChangeMatters(_ relative: String) -> Bool {
        if relative.isEmpty { return true }
        if relative.hasSuffix(".lock") { return false }
        for prefix in ["objects/", "logs/", "hooks/", "info/", "worktrees/", "modules/", "lfs/", "fsmonitor", "gk/"]
            where relative.hasPrefix(prefix) { return false }
        if relative == "objects" || relative == "logs" || relative == "COMMIT_EDITMSG" || relative == "description" { return false }
        return true
    }
}
