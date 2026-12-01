import Foundation

/// Builds a patch containing only some of a diff's changed lines, for `git apply`.
///
/// - Forward (stage): the patch is applied to the diff's old side (the index).
///   Unselected removed lines become context; unselected added lines are dropped.
/// - Reverse (unstage / discard): the patch is applied with `-R` to the diff's new side
///   (the index for unstage, the working tree for discard).
///   Unselected added lines become context; unselected removed lines are dropped.
public enum PatchBuilder {
    public static func patch(for diff: FileDiff, selecting selected: Set<DiffLineID>, reverse: Bool) -> String? {
        guard !diff.isBinary, !diff.isCombined, !diff.headerLines.isEmpty else { return nil }
        var body: [String] = []
        var delta = 0   // (new - old) line count of the hunks emitted so far

        for (hi, hunk) in diff.hunks.enumerated() {
            var lines: [String] = []
            var oldCount = 0, newCount = 0
            var hasChange = false
            var lastKept = true
            for (li, line) in hunk.lines.enumerated() {
                let isSelected = selected.contains(DiffLineID(hunk: hi, line: li))
                switch line.kind {
                case .context:
                    lines.append(" " + line.text); oldCount += 1; newCount += 1; lastKept = true
                case .removed:
                    if isSelected {
                        lines.append("-" + line.text); oldCount += 1; hasChange = true; lastKept = true
                    } else if !reverse {
                        lines.append(" " + line.text); oldCount += 1; newCount += 1; lastKept = true
                    } else {
                        lastKept = false
                    }
                case .added:
                    if isSelected {
                        lines.append("+" + line.text); newCount += 1; hasChange = true; lastKept = true
                    } else if reverse {
                        lines.append(" " + line.text); oldCount += 1; newCount += 1; lastKept = true
                    } else {
                        lastKept = false
                    }
                case .noNewline:
                    if lastKept { lines.append("\\" + line.text) }
                }
            }
            guard hasChange else { continue }

            let oldStart: Int, newStart: Int
            if reverse {
                // The new side is untouched, so its numbering is the original's.
                newStart = hunk.newStart
                let newFirst = newCount == 0 ? newStart + 1 : newStart
                let oldFirst = newFirst - delta
                oldStart = oldCount == 0 ? oldFirst - 1 : oldFirst
            } else {
                oldStart = hunk.oldStart
                let oldFirst = oldCount == 0 ? oldStart + 1 : oldStart
                let newFirst = oldFirst + delta
                newStart = newCount == 0 ? newFirst - 1 : newFirst
            }
            delta += newCount - oldCount
            body.append("@@ -\(oldStart),\(oldCount) +\(newStart),\(newCount) @@")
            body.append(contentsOf: lines)
        }
        guard !body.isEmpty else { return nil }
        return (diff.headerLines + body).joined(separator: "\n") + "\n"
    }

    /// All changed line ids in one hunk.
    public static func lines(inHunk index: Int, of diff: FileDiff) -> Set<DiffLineID> {
        guard diff.hunks.indices.contains(index) else { return [] }
        var ids = Set<DiffLineID>()
        for (li, line) in diff.hunks[index].lines.enumerated() where line.kind == .added || line.kind == .removed {
            ids.insert(DiffLineID(hunk: index, line: li))
        }
        return ids
    }
}
