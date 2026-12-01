import Foundation
import Testing
@testable import GitDeckCore

@Suite struct StatusParserTests {
    @Test func branchHeadersAndEntries() {
        let raw = [
            "# branch.oid 1234567890abcdef",
            "# branch.head main",
            "# branch.upstream origin/main",
            "# branch.ab +2 -3",
            "# stash 4",
            "1 M. N... 100644 100644 100644 aaa bbb src/a file.swift",
            "1 .M N... 100644 100644 100644 aaa bbb src/b.swift",
            "1 MM N... 100644 100644 100644 aaa bbb both.txt",
            "2 R. N... 100644 100644 100644 aaa bbb R100 new name.txt", "old name.txt",
            "u UU N... 100644 100644 100644 100644 h1 h2 h3 conflict.txt",
            "? untracked/ünï.txt",
            "",
        ].joined(separator: "\0")
        let s = StatusParser.parse(Data(raw.utf8))
        #expect(s.branch.head == "main")
        #expect(s.branch.upstream == "origin/main")
        #expect(s.branch.ahead == 2 && s.branch.behind == 3)
        #expect(s.stashCount == 4)
        #expect(s.changes(in: .staged).map(\.path) == ["both.txt", "new name.txt", "src/a file.swift"])
        #expect(s.changes(in: .unstaged).map(\.path) == ["both.txt", "src/b.swift"])
        let renamed = s.changes(in: .staged).first { $0.path == "new name.txt" }
        #expect(renamed?.origPath == "old name.txt")
        #expect(renamed?.kind == .renamed)
        #expect(s.changes(in: .conflicts).first?.kind == .conflicted("UU"))
        #expect(s.changes(in: .untracked).first?.path == "untracked/ünï.txt")
        #expect(s.changedPathCount == 6)
    }

    @Test func detachedAndUnborn() {
        let detached = StatusParser.parse(Data("# branch.oid abc\0# branch.head (detached)\0".utf8))
        #expect(detached.branch.isDetached)
        let unborn = StatusParser.parse(Data("# branch.oid (initial)\0# branch.head main\0".utf8))
        #expect(unborn.branch.isUnborn)
        #expect(unborn.branch.head == "main")
    }
}

@Suite struct DiffParserTests {
    @Test func parsesHunksAndNumbers() {
        let text = """
        diff --git a/f.txt b/f.txt
        index 111..222 100644
        --- a/f.txt
        +++ b/f.txt
        @@ -1,3 +1,4 @@ func x()
         a
        -b
        +B
        +B2
         c
        @@ -10 +11 @@
        -z
        \\ No newline at end of file
        +Z
        \\ No newline at end of file

        """
        let files = DiffParser.parse(text)
        #expect(files.count == 1)
        let f = files[0]
        #expect(f.headerLines.count == 4)
        #expect(f.oldPath == "f.txt" && f.newPath == "f.txt")
        #expect(f.hunks.count == 2)
        #expect(f.hunks[0].section == "func x()")
        #expect(f.hunks[0].lines.map(\.kind) == [.context, .removed, .added, .added, .context])
        #expect(f.hunks[0].lines[4].oldNumber == 3 && f.hunks[0].lines[4].newNumber == 4)
        #expect(f.hunks[1].oldCount == 1 && f.hunks[1].newStart == 11)
        #expect(f.hunks[1].lines.map(\.kind) == [.removed, .noNewline, .added, .noNewline])
        #expect(f.additions == 3 && f.deletions == 2)
    }

    @Test func binaryAndNewFile() {
        let text = """
        diff --git a/img.png b/img.png
        new file mode 100644
        index 0000000..abc
        Binary files /dev/null and b/img.png differ
        """
        let f = DiffParser.parse(text)[0]
        #expect(f.isBinary && f.isNewFile)
        #expect(f.hunks.isEmpty)
    }
}

@Suite struct LogAndRefParserTests {
    @Test func log() {
        let raw = "abc\u{1f}p1 p2\u{1f}Ann\u{1f}a@x\u{1f}1700000000\u{1f}HEAD -> refs/heads/main, refs/remotes/origin/main, refs/remotes/origin/HEAD, tag: refs/tags/v1\u{1f}Merge x\u{1e}\n"
            + "p1\u{1f}\u{1f}Bob\u{1f}b@x\u{1f}1690000000\u{1f}\u{1f}root\u{1e}\n"
        let commits = LogParser.parse(Data(raw.utf8))
        #expect(commits.count == 2)
        #expect(commits[0].parents == ["p1", "p2"])
        #expect(commits[0].refs.map(\.name) == ["main", "origin/main", "v1"])
        #expect(commits[0].refs.map(\.kind) == [.head, .remote, .tag])
        #expect(commits[1].parents.isEmpty)
    }

    @Test func worktrees() {
        let raw = "worktree /a\0HEAD 111\0branch refs/heads/main\0\0worktree /b c\0HEAD 222\0detached\0locked\0\0"
        let w = WorktreeParser.parse(Data(raw.utf8))
        #expect(w.count == 2)
        #expect(w[0].isMain && w[0].branch == "main")
        #expect(w[1].path == "/b c" && w[1].isDetached && w[1].isLocked && !w[1].isMain)
    }

    @Test func remotes() {
        let r = RemoteParser.parse("origin\tgit@x:a.git (fetch)\norigin\tgit@x:a.git (push)\nup\thttps://y (fetch)\nup\thttps://z (push)\n")
        #expect(r.map(\.name) == ["origin", "up"])
        #expect(r[1].pushURL == "https://z")
    }

    @Test func nameStatus() {
        let raw = "M\0a.txt\0R087\0old.txt\0new.txt\0A\0dir/b c.txt\0"
        let f = NameStatusParser.parse(Data(raw.utf8))
        #expect(f.map(\.path) == ["a.txt", "new.txt", "dir/b c.txt"])
        #expect(f[1].origPath == "old.txt" && f[1].kind == .renamed)
    }
}

@Suite struct GraphLayoutTests {
    func c(_ h: String, _ p: [String]) -> Commit {
        Commit(hash: h, parents: p, author: "", email: "", date: Date(), refs: [], subject: h)
    }

    @Test func linearHistoryStaysInOneLane() {
        var g = GraphLayout()
        let rows = g.add([c("c", ["b"]), c("b", ["a"]), c("a", [])])
        #expect(rows.map(\.column) == [0, 0, 0])
        #expect(rows.allSatisfy { $0.width == 1 })
    }

    @Test func branchAndMerge() {
        // m merges f into b; f and b both come from a.
        var g = GraphLayout()
        let rows = g.add([c("m", ["b", "f"]), c("f", ["a"]), c("b", ["a"]), c("a", [])])
        #expect(rows[0].column == 0 && rows[0].isMerge)
        #expect(rows[1].column == 1)   // feature commit on a second lane
        #expect(rows[2].column == 0)
        #expect(rows[3].column == 0)
        // The second lane converges into a's node.
        #expect(rows[3].segments.contains { $0.top && $0.from == 1 && $0.to == 0 } || rows[2].segments.contains { !$0.top && $0.to == 0 })
    }
}

@Suite struct RepoCreationTests {
    @Test func secretDetection() {
        for p in [".env", "config/.env.local", "keys/server.pem", "id_rsa", "deploy/service-account-prod.json", "app.p12", ".npmrc"] {
            #expect(looksLikeSecret(p), "\(p) should be flagged")
        }
        for p in [".env.example", ".env.sample", "README.md", "src/env.ts", "keyboard.swift", "package.json"] {
            #expect(!looksLikeSecret(p), "\(p) should not be flagged")
        }
    }

    @Test func githubNames() {
        #expect(GitHub.sanitize("my project") == "my-project")
        #expect(GitHub.sanitize("café_app.v2") == "caf-_app.v2")
        #expect(GitHub.sanitize("-x-") == "x")
    }
}
