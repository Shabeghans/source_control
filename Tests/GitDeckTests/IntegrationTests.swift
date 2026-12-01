import Foundation
import Testing
@testable import GitDeckCore

/// Runs real git against throwaway repositories.
struct TempRepo {
    let dir: String
    let client: GitRepoClient

    static func make() async throws -> TempRepo {
        let dir = FileManager.default.temporaryDirectory.appendingPathComponent("gitdeck-test-\(UUID().uuidString)")
            .resolvingSymlinksInPath().path
        try FileManager.default.createDirectory(atPath: dir, withIntermediateDirectories: true)
        let env = ProcessInfo.processInfo.environment
        let git = Git(executable: ShellEnvironment.findExecutable("git", in: env) ?? "/usr/bin/git", environment: env)
        let repo = TempRepo(dir: dir, client: GitRepoClient(git: git, path: dir))
        try await repo.git("init", "-q", "-b", "main")
        try await repo.git("config", "user.email", "t@example.com")
        try await repo.git("config", "user.name", "Test")
        try await repo.git("config", "commit.gpgsign", "false")
        return repo
    }

    @discardableResult
    func git(_ args: String...) async throws -> String {
        try await client.run(args).stdout
    }

    func write(_ name: String, _ content: String) throws {
        let url = URL(fileURLWithPath: dir).appendingPathComponent(name)
        try FileManager.default.createDirectory(at: url.deletingLastPathComponent(), withIntermediateDirectories: true)
        try content.write(to: url, atomically: true, encoding: .utf8)
    }

    func read(_ name: String) throws -> String {
        try String(contentsOfFile: dir + "/" + name, encoding: .utf8)
    }

    func cleanup() { try? FileManager.default.removeItem(atPath: dir) }
}

@Suite(.serialized) struct IntegrationTests {
    let original = (1...20).map { "line \($0)" }.joined(separator: "\n") + "\n"

    @Test func statusAndCommitFlow() async throws {
        let r = try await TempRepo.make()
        defer { r.cleanup() }
        var s = try await r.client.status()
        #expect(s.branch.isUnborn)
        try r.write("a.txt", original)
        try r.write("dir with space/b.txt", "b\n")
        s = try await r.client.status()
        #expect(s.changes(in: .untracked).count == 2)
        try await r.client.stage(["a.txt"])
        s = try await r.client.status()
        #expect(s.changes(in: .staged).map(\.path) == ["a.txt"])
        try await r.client.unstage(["a.txt"], unborn: true)
        s = try await r.client.status()
        #expect(s.changes(in: .staged).isEmpty)
        try await r.client.stageAll()
        try await r.client.commit(message: "first", amend: false, signoff: false)
        s = try await r.client.status()
        #expect(s.isClean && !s.branch.isUnborn)
        let message = try await r.client.undoLastCommit()
        #expect(message == "first")
        s = try await r.client.status()
        #expect(s.branch.isUnborn && s.changes(in: .staged).count == 2)
    }

    @Test func stageAndUnstageSelectedLinesRoundTrip() async throws {
        let r = try await TempRepo.make()
        defer { r.cleanup() }
        try r.write("f.txt", original)
        try await r.client.stageAll()
        try await r.client.commit(message: "base", amend: false, signoff: false)

        // Two separate hunks: change line 2 (and add a line after it) and change line 18.
        var lines = original.split(separator: "\n").map(String.init)
        lines[1] = "LINE 2"
        lines.insert("inserted", at: 2)
        lines[18] = "LINE 18"
        let modified = lines.joined(separator: "\n") + "\n"
        try r.write("f.txt", modified)

        var status = try await r.client.status()
        let change = try #require(status.changes(in: .unstaged).first)
        let diff = try #require(try await r.client.diff(for: change))
        #expect(diff.hunks.count == 2)

        // Stage only the second hunk.
        let secondHunk = PatchBuilder.lines(inHunk: 1, of: diff)
        let patch = try #require(PatchBuilder.patch(for: diff, selecting: secondHunk, reverse: false))
        try await r.client.apply(patch: patch, cached: true, reverse: false)
        let cached = try await r.git("diff", "--cached")
        #expect(cached.contains("+LINE 18") && !cached.contains("+LINE 2"))

        // Then stage only the "inserted" line from the first hunk (not the LINE 2 edit).
        status = try await r.client.status()
        let change2 = try #require(status.changes(in: .unstaged).first)
        let diff2 = try #require(try await r.client.diff(for: change2))
        let insertedID = try #require(diff2.hunks[0].lines.firstIndex { $0.text == "inserted" })
        let patch2 = try #require(PatchBuilder.patch(for: diff2, selecting: [DiffLineID(hunk: 0, line: insertedID)], reverse: false))
        try await r.client.apply(patch: patch2, cached: true, reverse: false)
        let cached2 = try await r.git("diff", "--cached")
        #expect(cached2.contains("+inserted") && !cached2.contains("+LINE 2"))

        // Unstage the LINE 18 change via a reverse patch on the staged diff.
        status = try await r.client.status()
        let staged = try #require(status.changes(in: .staged).first)
        let stagedDiff = try #require(try await r.client.diff(for: staged))
        var ids = Set<DiffLineID>()
        for (hi, h) in stagedDiff.hunks.enumerated() {
            for (li, l) in h.lines.enumerated() where l.text.contains("18") && l.kind != .context { ids.insert(DiffLineID(hunk: hi, line: li)) }
        }
        let unstagePatch = try #require(PatchBuilder.patch(for: stagedDiff, selecting: ids, reverse: true))
        try await r.client.apply(patch: unstagePatch, cached: true, reverse: true)
        let cached3 = try await r.git("diff", "--cached")
        #expect(cached3.contains("+inserted") && !cached3.contains("LINE 18"))

        // The working tree is untouched throughout.
        #expect(try r.read("f.txt") == modified)
    }

    @Test func discardSelectedLines() async throws {
        let r = try await TempRepo.make()
        defer { r.cleanup() }
        try r.write("f.txt", original)
        try await r.client.stageAll()
        try await r.client.commit(message: "base", amend: false, signoff: false)
        var lines = original.split(separator: "\n").map(String.init)
        lines[0] = "ONE"
        lines[19] = "TWENTY"
        try r.write("f.txt", lines.joined(separator: "\n") + "\n")

        let status = try await r.client.status()
        let unstagedChange = try #require(status.changes(in: .unstaged).first)
        let diff = try #require(try await r.client.diff(for: unstagedChange))
        let patch = try #require(PatchBuilder.patch(for: diff, selecting: PatchBuilder.lines(inHunk: 0, of: diff), reverse: true))
        try await r.client.apply(patch: patch, cached: false, reverse: true)
        let content = try r.read("f.txt")
        #expect(content.hasPrefix("line 1\n"))
        #expect(content.contains("TWENTY"))
    }

    @Test func noNewlineAtEndOfFile() async throws {
        let r = try await TempRepo.make()
        defer { r.cleanup() }
        try r.write("f.txt", "a\nb\nc")
        try await r.client.stageAll()
        try await r.client.commit(message: "base", amend: false, signoff: false)
        try r.write("f.txt", "a\nb\nC\nd")
        let status = try await r.client.status()
        let unstagedChange = try #require(status.changes(in: .unstaged).first)
        let diff = try #require(try await r.client.diff(for: unstagedChange))
        let all = PatchBuilder.lines(inHunk: 0, of: diff)
        let patch = try #require(PatchBuilder.patch(for: diff, selecting: all, reverse: false))
        try await r.client.apply(patch: patch, cached: true, reverse: false)
        let after = try await r.client.status()
        #expect(after.changes(in: .unstaged).isEmpty)
    }

    @Test func logRefsWorktreesStashes() async throws {
        let r = try await TempRepo.make()
        defer { r.cleanup() }
        try r.write("a.txt", "1\n")
        try await r.client.stageAll()
        try await r.client.commit(message: "one", amend: false, signoff: false)
        try await r.git("checkout", "-q", "-b", "feature")
        try r.write("a.txt", "2\n")
        try await r.git("commit", "-qam", "two")
        try await r.git("tag", "v1")

        let log = try await r.client.log(skip: 0, limit: 50, allRefs: true, upstream: nil)
        #expect(log.map(\.subject) == ["two", "one"])
        #expect(log[0].refs.contains { $0.kind == .head && $0.name == "feature" })
        #expect(log[0].refs.contains { $0.kind == .tag && $0.name == "v1" })

        let files = try await r.client.changedFiles(commit: log[0].hash, parent: log[0].parents.first)
        #expect(files.map(\.path) == ["a.txt"])
        let rootFiles = try await r.client.changedFiles(commit: log[1].hash, parent: nil)
        #expect(rootFiles.map(\.path) == ["a.txt"])
        let rootDiff = try await r.client.diff(commit: log[1].hash, parent: nil, file: rootFiles[0])
        #expect(rootDiff?.hunks.first?.lines.first?.text == "1")

        let refs = try await r.client.refs()
        #expect(Set(refs.filter { $0.kind == .local }.map(\.name)) == ["main", "feature"])
        #expect(refs.first { $0.isHead }?.name == "feature")

        let wtPath = r.dir + "-wt"
        try await r.git("worktree", "add", "-q", "-b", "wt-branch", wtPath)
        defer { try? FileManager.default.removeItem(atPath: wtPath) }
        let wts = try await r.client.worktrees()
        #expect(wts.count == 2 && wts[1].branch == "wt-branch")
        let wtClient = GitRepoClient(git: r.client.git, path: wtPath)
        let loc = try await wtClient.locate()
        #expect(loc.isLinkedWorktree)

        try r.write("a.txt", "dirty\n")
        try await r.git("stash", "push", "-m", "wip")
        let stashes = try await r.client.stashes()
        #expect(stashes.count == 1 && stashes[0].message.contains("wip"))
    }

    @Test func scannerRespectsDepthAndSkips() throws {
        let base = FileManager.default.temporaryDirectory.appendingPathComponent("gitdeck-scan-\(UUID().uuidString)").path
        defer { try? FileManager.default.removeItem(atPath: base) }
        for p in ["a/.git", "b/c/.git", "b/c/d/e/.git", "node_modules/x/.git", ".hidden/y/.git", "f/g/h/.git"] {
            try FileManager.default.createDirectory(atPath: base + "/" + p, withIntermediateDirectories: true)
        }
        let resolved = canonicalPath(base)
        let found = RepoScanner.scan(root: base, options: ScanOptions(depth: 3)).map { String($0.dropFirst(resolved.count + 1)) }
        #expect(Set(found) == ["a", "b/c", "f/g/h"])
        let shallow = RepoScanner.scan(root: base, options: ScanOptions(depth: 1)).map { String($0.dropFirst(resolved.count + 1)) }
        #expect(shallow == ["a"])
    }

    @Test func pathRouter() {
        let router = PathRouter(repos: [
            (id: "outer", workTree: "/r", gitDir: "/r/.git"),
            (id: "inner", workTree: "/r/sub", gitDir: "/r/sub/.git"),
            (id: "wt", workTree: "/w", gitDir: "/r/.git/worktrees/w"),
        ])
        #expect(router.route("/r/file.txt") == "outer")
        #expect(router.route("/r/sub/x.swift") == "inner")
        #expect(router.route("/r/.git/index") == "outer")
        #expect(router.route("/r/.git/index.lock") == nil)
        #expect(router.route("/r/.git/objects/ab/cdef") == nil)
        #expect(router.route("/r/.git/refs/heads/main") == "outer")
        #expect(router.route("/r/.git/worktrees/w/HEAD") == "wt")
        #expect(router.route("/r/node_modules/x/y.js") == nil)
        #expect(router.route("/elsewhere/file") == nil)
    }
}

@Suite struct LocationTests {
    @Test func gitDirKeepsRealPath() async throws {
        let r = try await TempRepo.make()
        defer { r.cleanup() }
        let loc = try await r.client.locate()
        // FSEvents reports /private/var/...; the git dir must use the same spelling or index changes are missed.
        #expect(loc.gitDir == canonicalPath(r.dir) + "/.git")
        #expect(loc.gitDir.hasPrefix(loc.toplevel))
    }

    @Test func serialQueueKeepsConcurrentWritesFromColliding() async throws {
        let r = try await TempRepo.make()
        defer { r.cleanup() }
        for i in 0..<12 { try r.write("f\(i).txt", "\(i)\n") }
        let queue = SerialQueue()
        let client = r.client
        // Without serialization, concurrent `git add` calls fail on index.lock.
        try await withThrowingTaskGroup(of: Void.self) { group in
            for i in 0..<12 {
                group.addTask { try await queue.enqueue { try await client.stage(["f\(i).txt"]) } }
            }
            try await group.waitForAll()
        }
        let status = try await client.status()
        #expect(status.changes(in: .staged).count == 12)
    }
}
