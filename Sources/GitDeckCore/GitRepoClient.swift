import Foundation

public struct RepoLocation: Sendable, Equatable {
    public let toplevel: String
    public let gitDir: String
    public let commonDir: String
    public var isLinkedWorktree: Bool { gitDir != commonDir }
}

public enum PushMode: Sendable { case normal, forceWithLease, force }

/// Git commands for one repository. Stateless; safe to call from any task.
public struct GitRepoClient: Sendable {
    public let git: Git
    public let path: String

    public init(git: Git, path: String) {
        self.git = git
        self.path = path
    }

    @discardableResult
    public func run(_ args: [String], readOnly: Bool = false, input: Data? = nil,
                    extraEnvironment: [String: String] = [:], allowedExitCodes: Set<Int32> = [0]) async throws -> GitResult {
        try await git.run(args, in: path, readOnly: readOnly, input: input, extraEnvironment: extraEnvironment,
                          allowedExitCodes: allowedExitCodes)
    }

    // MARK: Reading

    public func locate() async throws -> RepoLocation {
        let r = try await run(["rev-parse", "--path-format=absolute", "--show-toplevel", "--git-dir", "--git-common-dir"],
                              readOnly: true)
        let lines = r.stdout.split(separator: "\n").map(String.init)
        guard lines.count >= 3 else { throw GitError(args: ["rev-parse"], exitCode: 1, stderr: "Not a git repository", stdout: "") }
        return RepoLocation(toplevel: lines[0], gitDir: Self.normalize(lines[1]), commonDir: Self.normalize(lines[2]))
    }

    static func normalize(_ p: String) -> String {
        // Not NSString.standardizingPath: it strips "/private", but FSEvents reports real paths.
        var s = p
        while s.count > 1 && s.hasSuffix("/") { s.removeLast() }
        return s
    }

    @concurrent
    public func status() async throws -> RepoStatus {
        let r = try await run(["status", "--porcelain=v2", "--branch", "--show-stash", "-z", "--untracked-files=all"],
                              readOnly: true)
        return StatusParser.parse(r.stdoutData)
    }

    public static func inProgressOperation(gitDir: String) -> InProgressOperation? {
        let fm = FileManager.default
        func exists(_ name: String) -> Bool { fm.fileExists(atPath: gitDir + "/" + name) }
        if exists("rebase-merge") || exists("rebase-apply") { return .rebase }
        if exists("MERGE_HEAD") { return .merge }
        if exists("CHERRY_PICK_HEAD") { return .cherryPick }
        if exists("REVERT_HEAD") { return .revert }
        return nil
    }

    /// Diff for a working-tree change. Untracked files are diffed against /dev/null.
    @concurrent
    public func diff(for change: FileChange) async throws -> FileDiff? {
        let common = ["--no-color", "--no-ext-diff", "-M"]
        let result: GitResult
        switch change.group {
        case .untracked:
            result = try await run(["diff", "--no-index"] + common + ["--", "/dev/null", change.path],
                                   readOnly: true, allowedExitCodes: [0, 1])
        case .staged:
            var paths = [change.path]
            if let orig = change.origPath { paths.insert(orig, at: 0) }
            result = try await run(["diff", "--cached"] + common + ["--"] + paths, readOnly: true)
        case .unstaged, .conflicts:
            result = try await run(["diff"] + common + ["--", change.path], readOnly: true)
        }
        let files = DiffParser.parse(result.stdout)
        return files.first { $0.newPath == change.path || $0.oldPath == change.path } ?? files.first
    }

    @concurrent
    public func refs() async throws -> [GitRef] {
        let r = try await run(["for-each-ref", "--format=" + RefParser.format, "--sort=-committerdate",
                               "refs/heads", "refs/remotes", "refs/tags"], readOnly: true)
        return RefParser.parse(r.stdoutData)
    }

    public func remotes() async throws -> [Remote] {
        RemoteParser.parse(try await run(["remote", "-v"], readOnly: true).stdout)
    }

    public func worktrees() async throws -> [Worktree] {
        WorktreeParser.parse(try await run(["worktree", "list", "--porcelain", "-z"], readOnly: true).stdoutData)
    }

    public func stashes() async throws -> [Stash] {
        StashParser.parse(try await run(["stash", "list", "--format=" + StashParser.format], readOnly: true).stdout)
    }

    /// `refs` empty means HEAD plus its upstream (when it has one).
    @concurrent
    public func log(skip: Int, limit: Int, allRefs: Bool, upstream: String?) async throws -> [Commit] {
        var args = ["log", "--topo-order", "--decorate=full", "--format=" + LogParser.format,
                    "--skip=\(skip)", "-n", "\(limit)"]
        if allRefs {
            args += ["--branches", "--remotes", "--tags", "HEAD"]
        } else {
            args.append("HEAD")
            if let upstream { args.append(upstream) }
        }
        args.append("--")
        let r = try await run(args, readOnly: true, allowedExitCodes: [0, 128])
        if r.exitCode == 128 { return [] }   // no commits yet
        return LogParser.parse(r.stdoutData)
    }

    public func commitMessage(_ hash: String) async throws -> String {
        try await run(["log", "-1", "--format=%B", hash], readOnly: true).stdout
            .trimmingCharacters(in: .whitespacesAndNewlines)
    }

    /// Files changed by a commit, compared to its first parent (or the empty tree for a root commit).
    @concurrent
    public func changedFiles(commit: String, parent: String?) async throws -> [CommitFileChange] {
        let r: GitResult
        if let parent {
            r = try await run(["diff", "--no-color", "--no-ext-diff", "-M", "--name-status", "-z", parent, commit, "--"], readOnly: true)
        } else {
            r = try await run(["diff-tree", "--root", "-r", "-M", "--no-commit-id", "--name-status", "-z", commit], readOnly: true)
        }
        return NameStatusParser.parse(r.stdoutData)
    }

    @concurrent
    public func diff(commit: String, parent: String?, file: CommitFileChange) async throws -> FileDiff? {
        var paths = [file.path]
        if let orig = file.origPath { paths.insert(orig, at: 0) }
        let r: GitResult
        if let parent {
            r = try await run(["diff", "--no-color", "--no-ext-diff", "-M", parent, commit, "--"] + paths, readOnly: true)
        } else {
            r = try await run(["diff-tree", "--root", "-p", "-M", "--no-color", "--no-ext-diff", "--no-commit-id", commit, "--"] + paths,
                              readOnly: true)
        }
        return DiffParser.parse(r.stdout).first
    }

    // MARK: Index / working tree

    public func stage(_ paths: [String]) async throws {
        guard !paths.isEmpty else { return }
        try await run(["add", "-A", "--"] + paths)
    }

    public func stageAll() async throws {
        try await run(["add", "-A"])
    }

    public func unstage(_ paths: [String], unborn: Bool) async throws {
        guard !paths.isEmpty else { return }
        if unborn {
            try await run(["rm", "--cached", "-r", "-q", "--"] + paths)
        } else {
            try await run(["restore", "--staged", "--"] + paths)
        }
    }

    public func unstageAll(unborn: Bool) async throws {
        if unborn {
            try await run(["rm", "--cached", "-r", "-q", "."])
        } else {
            try await run(["reset", "-q"])
        }
    }

    /// Restores tracked files in the working tree from the index.
    public func discardTracked(_ paths: [String]) async throws {
        guard !paths.isEmpty else { return }
        try await run(["restore", "--worktree", "--"] + paths)
    }

    public func apply(patch: String, cached: Bool, reverse: Bool) async throws {
        var args = ["apply", "--whitespace=nowarn"]
        if cached { args.append("--cached") }
        if reverse { args.append("-R") }
        args.append("-")
        try await run(args, input: Data(patch.utf8))
    }

    // MARK: Commit

    public func commit(message: String, amend: Bool, signoff: Bool, allowEmpty: Bool = false) async throws {
        var args = ["commit"]
        if amend { args.append("--amend") }
        if signoff { args.append("--signoff") }
        if allowEmpty { args.append("--allow-empty") }
        if message.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
            guard amend else { throw GitError(args: args, exitCode: 1, stderr: "Please enter a commit message.", stdout: "") }
            args.append("--no-edit")
            try await run(args)
        } else {
            args += ["-F", "-"]
            try await run(args, input: Data(message.utf8))
        }
    }

    /// Undoes the last commit, keeping its changes staged. Returns its message.
    public func undoLastCommit() async throws -> String {
        let message = try await commitMessage("HEAD")
        let hasParent = (try? await run(["rev-parse", "--verify", "-q", "HEAD~1"], readOnly: true)) != nil
        if hasParent {
            try await run(["reset", "--soft", "HEAD~1"])
        } else {
            try await run(["update-ref", "-d", "HEAD"])
        }
        return message
    }

    // MARK: Remote operations

    public func fetch(remote: String? = nil, all: Bool = false, prune: Bool = false, background: Bool = false) async throws {
        var args = ["fetch"]
        if all { args.append("--all") }
        if prune { args.append("--prune") }
        if let remote, !all { args.append(remote) }
        // Background fetches must never block on ssh prompts.
        let env = background ? ["GIT_SSH_COMMAND": "ssh -o BatchMode=yes"] : [:]
        try await run(args, extraEnvironment: env)
    }

    public func pull(rebase: Bool) async throws {
        try await run(rebase ? ["pull", "--rebase"] : ["pull"])
    }

    public func push(mode: PushMode, remote: String? = nil, branch: String? = nil, setUpstream: Bool = false) async throws {
        var args = ["push"]
        switch mode {
        case .normal: break
        case .forceWithLease: args.append("--force-with-lease")
        case .force: args.append("--force")
        }
        if setUpstream { args.append("-u") }
        if let remote { args.append(remote) }
        if let branch { args.append(branch) }
        try await run(args)
    }
}
