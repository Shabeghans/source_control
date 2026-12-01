import Foundation

private func splitNUL(_ data: Data) -> [Substring] {
    String(decoding: data, as: UTF8.self).split(separator: "\0", omittingEmptySubsequences: false)
}

// MARK: - Status

/// Parses `git status --porcelain=v2 --branch --show-stash -z`.
public enum StatusParser {
    public static func parse(_ data: Data) -> RepoStatus {
        let tokens = splitNUL(data)
        var status = RepoStatus()
        var changes: [FileChange] = []
        var i = 0
        while i < tokens.count {
            let t = tokens[i]
            i += 1
            guard let first = t.first else { continue }
            switch first {
            case "#":
                let parts = t.split(separator: " ", maxSplits: 2, omittingEmptySubsequences: false)
                guard parts.count == 3 else { continue }
                let value = String(parts[2])
                switch parts[1] {
                case "branch.oid": status.branch.oid = value == "(initial)" ? nil : value
                case "branch.head": status.branch.head = value == "(detached)" ? nil : value
                case "branch.upstream": status.branch.upstream = value
                case "branch.ab":
                    let ab = value.split(separator: " ")
                    if ab.count == 2 {
                        status.branch.ahead = Int(ab[0].dropFirst()) ?? 0
                        status.branch.behind = Int(ab[1].dropFirst()) ?? 0
                    }
                case "stash": status.stashCount = Int(value) ?? 0
                default: break
                }
            case "1", "2":
                let fieldCount = first == "1" ? 9 : 10
                let f = t.split(separator: " ", maxSplits: fieldCount - 1, omittingEmptySubsequences: false)
                guard f.count == fieldCount else { continue }
                let xy = Array(f[1])
                let path = String(f[fieldCount - 1])
                var orig: String?
                if first == "2", i < tokens.count {
                    orig = String(tokens[i])
                    i += 1
                }
                guard xy.count == 2 else { continue }
                if let kind = ChangeKind.from(xy[0]) {
                    changes.append(FileChange(path: path, origPath: kind == .renamed || kind == .copied ? orig : nil,
                                              kind: kind, group: .staged))
                }
                if let kind = ChangeKind.from(xy[1]) {
                    changes.append(FileChange(path: path, origPath: kind == .renamed || kind == .copied ? orig : nil,
                                              kind: kind, group: .unstaged))
                }
            case "u":
                let f = t.split(separator: " ", maxSplits: 10, omittingEmptySubsequences: false)
                guard f.count == 11 else { continue }
                changes.append(FileChange(path: String(f[10]), kind: .conflicted(String(f[1])), group: .conflicts))
            case "?":
                changes.append(FileChange(path: String(t.dropFirst(2)), kind: .untracked, group: .untracked))
            default:
                break
            }
        }
        status.changes = changes.sorted { ($0.group.sortIndex, $0.path) < ($1.group.sortIndex, $1.path) }
        return status
    }
}

extension ChangeGroup {
    var sortIndex: Int { ChangeGroup.allCases.firstIndex(of: self) ?? 0 }
}

// MARK: - Diff

public enum DiffParser {
    /// Parses unified diff output for one or more files.
    public static func parse(_ text: String, maxLines: Int = 60_000) -> [FileDiff] {
        var files: [FileDiff] = []
        var current: FileDiff?
        var hunk: DiffHunk?
        var oldLine = 0, newLine = 0
        var inHeader = false
        var totalLines = 0

        func flushHunk() {
            if let h = hunk { current?.hunks.append(h) }
            hunk = nil
        }
        func flushFile() {
            flushHunk()
            if let c = current { files.append(c) }
            current = nil
        }

        var lines = text.split(separator: "\n", omittingEmptySubsequences: false)
        if lines.last == "" { lines.removeLast() }

        for raw in lines {
            let line = String(raw)
            if line.hasPrefix("diff --git ") || line.hasPrefix("diff --cc ") || line.hasPrefix("diff --combined ") {
                flushFile()
                var f = FileDiff()
                f.headerLines = [line]
                f.isCombined = !line.hasPrefix("diff --git ")
                current = f
                inHeader = true
                continue
            }
            guard current != nil else { continue }
            if current!.isCombined {
                current!.rawText += line + "\n"
                continue
            }
            if inHeader {
                if line.hasPrefix("@@") {
                    inHeader = false
                } else {
                    current!.headerLines.append(line)
                    if line.hasPrefix("--- ") {
                        current!.oldPath = stripPathPrefix(String(line.dropFirst(4)))
                    } else if line.hasPrefix("+++ ") {
                        current!.newPath = stripPathPrefix(String(line.dropFirst(4)))
                    } else if line.hasPrefix("new file mode ") {
                        current!.isNewFile = true
                        current!.newMode = String(line.dropFirst(14))
                    } else if line.hasPrefix("deleted file mode ") {
                        current!.isDeletedFile = true
                        current!.oldMode = String(line.dropFirst(18))
                    } else if line.hasPrefix("old mode ") {
                        current!.oldMode = String(line.dropFirst(9))
                    } else if line.hasPrefix("new mode ") {
                        current!.newMode = String(line.dropFirst(9))
                    } else if line.hasPrefix("Binary files ") || line == "GIT binary patch" {
                        current!.isBinary = true
                    } else if line.hasPrefix("rename from ") {
                        current!.oldPath = String(line.dropFirst(12))
                    } else if line.hasPrefix("rename to ") {
                        current!.newPath = String(line.dropFirst(10))
                    }
                    continue
                }
            }
            if line.hasPrefix("@@") {
                flushHunk()
                guard let h = parseHunkHeader(line) else { continue }
                hunk = h
                oldLine = h.oldStart
                newLine = h.newStart
                continue
            }
            guard hunk != nil else { continue }
            totalLines += 1
            if totalLines > maxLines { continue }
            let body = String(line.dropFirst())
            switch line.first {
            case "+":
                hunk!.lines.append(DiffLine(kind: .added, text: body, oldNumber: nil, newNumber: newLine))
                newLine += 1
            case "-":
                hunk!.lines.append(DiffLine(kind: .removed, text: body, oldNumber: oldLine, newNumber: nil))
                oldLine += 1
            case "\\":
                hunk!.lines.append(DiffLine(kind: .noNewline, text: body, oldNumber: nil, newNumber: nil))
            default:
                // " " context line (or an empty line in a malformed diff).
                hunk!.lines.append(DiffLine(kind: .context, text: body, oldNumber: oldLine, newNumber: newLine))
                oldLine += 1
                newLine += 1
            }
        }
        flushFile()
        return files
    }

    static func parseHunkHeader(_ line: String) -> DiffHunk? {
        // @@ -a[,b] +c[,d] @@ section
        let scanner = Scanner(string: line)
        scanner.charactersToBeSkipped = nil
        guard scanner.scanString("@@ -") != nil, let a = scanner.scanInt() else { return nil }
        var b = 1
        if scanner.scanString(",") != nil { b = scanner.scanInt() ?? 1 }
        guard scanner.scanString(" +") != nil, let c = scanner.scanInt() else { return nil }
        var d = 1
        if scanner.scanString(",") != nil { d = scanner.scanInt() ?? 1 }
        guard scanner.scanString(" @@") != nil else { return nil }
        let rest = String(line[scanner.currentIndex...]).trimmingCharacters(in: .whitespaces)
        return DiffHunk(oldStart: a, oldCount: b, newStart: c, newCount: d, section: rest, lines: [])
    }

    static func stripPathPrefix(_ p: String) -> String? {
        var s = p
        if s.hasSuffix("\t") { s.removeLast() }
        if s == "/dev/null" { return nil }
        if s.hasPrefix("\""), s.hasSuffix("\""), s.count >= 2 { s = String(s.dropFirst().dropLast()) }
        if s.hasPrefix("a/") || s.hasPrefix("b/") { s = String(s.dropFirst(2)) }
        return s
    }
}

// MARK: - Log

public enum LogParser {
    /// Format string to pass as `--format=` together with `--decorate=full`.
    public static let format = "%H%x1f%P%x1f%an%x1f%ae%x1f%at%x1f%D%x1f%s%x1e"

    public static func parse(_ data: Data) -> [Commit] {
        let text = String(decoding: data, as: UTF8.self)
        var commits: [Commit] = []
        for record in text.split(separator: "\u{1e}") {
            let rec = record.drop { $0 == "\n" }
            let f = rec.split(separator: "\u{1f}", omittingEmptySubsequences: false)
            guard f.count >= 7 else { continue }
            commits.append(Commit(
                hash: String(f[0]),
                parents: f[1].split(separator: " ").map(String.init),
                author: String(f[2]),
                email: String(f[3]),
                date: Date(timeIntervalSince1970: TimeInterval(f[4]) ?? 0),
                refs: parseDecorations(String(f[5])),
                subject: String(f[6])))
        }
        return commits
    }

    static func parseDecorations(_ d: String) -> [RefLabel] {
        guard !d.isEmpty else { return [] }
        var labels: [RefLabel] = []
        for part in d.components(separatedBy: ", ") {
            if part.hasPrefix("HEAD -> ") {
                labels.append(RefLabel(name: short(String(part.dropFirst(8))), kind: .head))
            } else if part == "HEAD" {
                labels.append(RefLabel(name: "HEAD", kind: .detachedHead))
            } else if part.hasPrefix("tag: ") {
                labels.append(RefLabel(name: short(String(part.dropFirst(5))), kind: .tag))
            } else if part.hasPrefix("refs/remotes/") {
                if part.hasSuffix("/HEAD") { continue }
                labels.append(RefLabel(name: String(part.dropFirst(13)), kind: .remote))
            } else if part.hasPrefix("refs/heads/") {
                labels.append(RefLabel(name: String(part.dropFirst(11)), kind: .branch))
            } else if part == "refs/stash" {
                labels.append(RefLabel(name: "stash", kind: .stash))
            } else {
                labels.append(RefLabel(name: short(part), kind: .branch))
            }
        }
        return labels
    }

    private static func short(_ ref: String) -> String {
        for prefix in ["refs/heads/", "refs/tags/", "refs/remotes/"] where ref.hasPrefix(prefix) {
            return String(ref.dropFirst(prefix.count))
        }
        return ref
    }
}

// MARK: - Refs, remotes, worktrees, stashes, name-status

public enum RefParser {
    public static let format =
        "%(refname)%00%(objectname)%00%(upstream:short)%00%(upstream:track,nobracket)%00%(HEAD)%00%(committerdate:unix)%00%(contents:subject)"

    public static func parse(_ data: Data) -> [GitRef] {
        let text = String(decoding: data, as: UTF8.self)
        var refs: [GitRef] = []
        for line in text.split(separator: "\n") {
            let f = line.split(separator: "\0", omittingEmptySubsequences: false)
            guard f.count >= 7 else { continue }
            let full = String(f[0])
            let kind: GitRef.Kind
            let name: String
            if full.hasPrefix("refs/heads/") {
                kind = .local; name = String(full.dropFirst(11))
            } else if full.hasPrefix("refs/remotes/") {
                if full.hasSuffix("/HEAD") { continue }
                kind = .remote; name = String(full.dropFirst(13))
            } else if full.hasPrefix("refs/tags/") {
                kind = .tag; name = String(full.dropFirst(10))
            } else { continue }
            let upstream = f[2].isEmpty ? nil : String(f[2])
            refs.append(GitRef(fullName: full, name: name, kind: kind, hash: String(f[1]), upstream: upstream,
                               track: String(f[3]), isHead: f[4] == "*",
                               date: TimeInterval(f[5]).map { Date(timeIntervalSince1970: $0) },
                               subject: String(f[6])))
        }
        return refs
    }
}

public enum RemoteParser {
    /// Parses `git remote -v`.
    public static func parse(_ text: String) -> [Remote] {
        var remotes: [String: Remote] = [:]
        var order: [String] = []
        for line in text.split(separator: "\n") {
            let parts = line.split(separator: "\t", maxSplits: 1)
            guard parts.count == 2 else { continue }
            let name = String(parts[0])
            var rest = String(parts[1])
            var isPush = false
            if rest.hasSuffix(" (push)") { isPush = true; rest.removeLast(7) } else if rest.hasSuffix(" (fetch)") { rest.removeLast(8) }
            if remotes[name] == nil {
                remotes[name] = Remote(name: name, fetchURL: rest, pushURL: rest)
                order.append(name)
            }
            if isPush { remotes[name]!.pushURL = rest } else { remotes[name]!.fetchURL = rest }
        }
        return order.compactMap { remotes[$0] }
    }
}

public enum WorktreeParser {
    /// Parses `git worktree list --porcelain -z`.
    public static func parse(_ data: Data) -> [Worktree] {
        var result: [Worktree] = []
        var fields: [String: String] = [:]
        var flags: Set<String> = []
        func flush() {
            if let path = fields["worktree"] {
                let branch = fields["branch"].map { $0.hasPrefix("refs/heads/") ? String($0.dropFirst(11)) : $0 }
                result.append(Worktree(path: path, head: fields["HEAD"], branch: branch, isBare: flags.contains("bare"),
                                       isDetached: flags.contains("detached"), isLocked: flags.contains("locked"),
                                       isPrunable: flags.contains("prunable"), isMain: result.isEmpty))
            }
            fields = [:]
            flags = []
        }
        for token in splitNUL(data) {
            if token.isEmpty { flush(); continue }
            if let space = token.firstIndex(of: " ") {
                let key = String(token[..<space])
                fields[key] = String(token[token.index(after: space)...])
                if key == "locked" || key == "prunable" { flags.insert(key) }
            } else {
                flags.insert(String(token))
            }
        }
        flush()
        return result
    }
}

public enum StashParser {
    public static let format = "%gd%x1f%H%x1f%at%x1f%gs"

    public static func parse(_ text: String) -> [Stash] {
        text.split(separator: "\n").enumerated().compactMap { idx, line in
            let f = line.split(separator: "\u{1f}", omittingEmptySubsequences: false)
            guard f.count >= 4 else { return nil }
            return Stash(index: idx, ref: String(f[0]), hash: String(f[1]),
                         date: Date(timeIntervalSince1970: TimeInterval(f[2]) ?? 0), message: String(f[3]))
        }
    }
}

public enum NameStatusParser {
    /// Parses `--name-status -z` output (as from `git diff` or `git diff-tree`).
    public static func parse(_ data: Data) -> [CommitFileChange] {
        let tokens = splitNUL(data).filter { !$0.isEmpty }
        var result: [CommitFileChange] = []
        var i = 0
        while i < tokens.count {
            let code = tokens[i]
            i += 1
            guard let c = code.first, c.isLetter else { continue }
            if c == "R" || c == "C" {
                guard i + 1 < tokens.count else { break }
                let orig = String(tokens[i]), path = String(tokens[i + 1])
                i += 2
                result.append(CommitFileChange(path: path, origPath: orig, kind: c == "R" ? .renamed : .copied))
            } else {
                guard i < tokens.count else { break }
                let path = String(tokens[i])
                i += 1
                result.append(CommitFileChange(path: path, origPath: nil, kind: ChangeKind.from(c) ?? .modified))
            }
        }
        return result
    }
}
