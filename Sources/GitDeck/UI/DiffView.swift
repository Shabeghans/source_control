import GitDeckCore
import SwiftUI

// MARK: - Display rows

struct DiffSide: Hashable {
    let id: DiffLineID
    let line: DiffLine
    let highlight: Range<Int>?   // changed characters within the line
}

enum DiffRow: Identifiable, Hashable {
    case hunk(index: Int, header: String)
    case inline(DiffSide)
    case pair(row: Int, left: DiffSide?, right: DiffSide?)

    var id: String {
        switch self {
        case .hunk(let i, _): "h\(i)"
        case .inline(let s): "l\(s.id.hunk)-\(s.id.line)"
        case .pair(let r, _, _): "p\(r)"
        }
    }

    /// Changed lines this row covers (what a click selects).
    var selectableIDs: [DiffLineID] {
        switch self {
        case .hunk: []
        case .inline(let s): s.line.kind == .added || s.line.kind == .removed ? [s.id] : []
        case .pair(_, let l, let r):
            [l, r].compactMap { $0 }.filter { $0.line.kind == .added || $0.line.kind == .removed }.map(\.id)
        }
    }
}

enum DiffRowBuilder {
    static func build(_ diff: FileDiff, sideBySide: Bool) -> [DiffRow] {
        var rows: [DiffRow] = []
        var pairRow = 0
        for (hi, hunk) in diff.hunks.enumerated() {
            rows.append(.hunk(index: hi, header: hunk.header))
            let highlights = intralineHighlights(hunk, hunkIndex: hi)
            func side(_ li: Int) -> DiffSide {
                let id = DiffLineID(hunk: hi, line: li)
                return DiffSide(id: id, line: hunk.lines[li], highlight: highlights[id])
            }
            if !sideBySide {
                for li in hunk.lines.indices where hunk.lines[li].kind != .noNewline {
                    rows.append(.inline(side(li)))
                }
                continue
            }
            var li = 0
            let lines = hunk.lines
            while li < lines.count {
                switch lines[li].kind {
                case .context:
                    rows.append(.pair(row: pairRow, left: side(li), right: side(li))); pairRow += 1
                    li += 1
                case .noNewline:
                    li += 1
                case .removed, .added:
                    var removed: [Int] = [], added: [Int] = []
                    while li < lines.count, lines[li].kind == .removed || lines[li].kind == .noNewline {
                        if lines[li].kind == .removed { removed.append(li) }
                        li += 1
                    }
                    while li < lines.count, lines[li].kind == .added || lines[li].kind == .noNewline {
                        if lines[li].kind == .added { added.append(li) }
                        li += 1
                    }
                    for k in 0..<max(removed.count, added.count) {
                        rows.append(.pair(row: pairRow,
                                          left: k < removed.count ? side(removed[k]) : nil,
                                          right: k < added.count ? side(added[k]) : nil))
                        pairRow += 1
                    }
                }
            }
        }
        return rows
    }

    /// Pairs the k-th removed line with the k-th added line in each change block and marks
    /// the span between their common prefix and suffix.
    static func intralineHighlights(_ hunk: DiffHunk, hunkIndex: Int) -> [DiffLineID: Range<Int>] {
        var result: [DiffLineID: Range<Int>] = [:]
        var i = 0
        let lines = hunk.lines
        while i < lines.count {
            guard lines[i].kind == .removed else { i += 1; continue }
            var removed: [Int] = [], added: [Int] = []
            while i < lines.count, lines[i].kind == .removed || lines[i].kind == .noNewline {
                if lines[i].kind == .removed { removed.append(i) }
                i += 1
            }
            while i < lines.count, lines[i].kind == .added || lines[i].kind == .noNewline {
                if lines[i].kind == .added { added.append(i) }
                i += 1
            }
            for k in 0..<min(removed.count, added.count) {
                let a = Array(lines[removed[k]].text), b = Array(lines[added[k]].text)
                guard a.count < 2000, b.count < 2000 else { continue }
                var prefix = 0
                while prefix < a.count, prefix < b.count, a[prefix] == b[prefix] { prefix += 1 }
                var suffix = 0
                while suffix < a.count - prefix, suffix < b.count - prefix, a[a.count - 1 - suffix] == b[b.count - 1 - suffix] { suffix += 1 }
                // Only worth highlighting when the lines are mostly the same.
                let common = prefix + suffix
                guard common > 0, Double(common) / Double(max(a.count, b.count)) > 0.3 else { continue }
                if a.count - suffix > prefix { result[DiffLineID(hunk: hunkIndex, line: removed[k])] = prefix..<(a.count - suffix) }
                if b.count - suffix > prefix { result[DiffLineID(hunk: hunkIndex, line: added[k])] = prefix..<(b.count - suffix) }
            }
        }
        return result
    }
}

// MARK: - Diff content

struct HunkAction: Identifiable {
    let id = UUID()
    let label: String
    let icon: String
    let action: (Int) -> Void
}

struct DiffContentView: View {
    let diff: FileDiff
    let sideBySide: Bool
    var selection: Binding<Set<DiffLineID>>?
    var hunkActions: [HunkAction] = []

    @State private var rows: [DiffRow] = []
    @State private var anchor: DiffLineID?

    private static let font = Font.system(size: 12, design: .monospaced)

    var body: some View {
        ScrollView([.vertical]) {
            LazyVStack(alignment: .leading, spacing: 0) {
                ForEach(rows) { row in
                    rowView(row)
                }
            }
            .padding(.bottom, 20)
        }
        .background(Color(nsColor: .textBackgroundColor))
        .task(id: BuildKey(diff: diff, sideBySide: sideBySide)) {
            rows = DiffRowBuilder.build(diff, sideBySide: sideBySide)
        }
    }

    private struct BuildKey: Hashable {
        let diff: FileDiff
        let sideBySide: Bool
    }

    @ViewBuilder
    private func rowView(_ row: DiffRow) -> some View {
        switch row {
        case .hunk(let index, let header):
            HStack(spacing: 8) {
                Text(header)
                    .font(Self.font)
                    .foregroundStyle(.secondary)
                    .lineLimit(1)
                    .truncationMode(.tail)
                Spacer()
                ForEach(hunkActions) { action in
                    Button {
                        action.action(index)
                    } label: {
                        Label(action.label, systemImage: action.icon).font(.caption)
                    }
                    .buttonStyle(.borderless)
                }
            }
            .padding(.horizontal, 8)
            .padding(.vertical, 4)
            .background(Color.accentColor.opacity(0.08))
            .padding(.top, index == 0 ? 0 : 6)
        case .inline(let side):
            let selected = isSelected(side.id)
            HStack(alignment: .top, spacing: 0) {
                lineNumber(side.line.oldNumber)
                lineNumber(side.line.newNumber)
                Text(sign(side.line.kind))
                    .font(Self.font)
                    .foregroundStyle(.secondary)
                    .frame(width: 14)
                codeText(side)
            }
            .background(background(side.line.kind))
            .overlay(alignment: .leading) { selectionMarker(selected) }
            .contentShape(Rectangle())
            .onTapGesture { click(row) }
        case .pair(_, let left, let right):
            let selected = row.selectableIDs.contains { isSelected($0) }
            HStack(alignment: .top, spacing: 0) {
                half(left, number: left?.line.oldNumber)
                Divider()
                half(right, number: right?.line.newNumber)
            }
            .overlay(alignment: .leading) { selectionMarker(selected) }
            .contentShape(Rectangle())
            .onTapGesture { click(row) }
        }
    }

    private func half(_ side: DiffSide?, number: Int?) -> some View {
        HStack(alignment: .top, spacing: 0) {
            lineNumber(number)
            if let side {
                codeText(side)
            } else {
                Color.clear.frame(maxWidth: .infinity, minHeight: 16)
            }
        }
        .frame(maxWidth: .infinity, alignment: .leading)
        .background(side.map { background($0.line.kind) } ?? Color.secondary.opacity(0.06))
    }

    private func lineNumber(_ n: Int?) -> some View {
        Text(n.map(String.init) ?? "")
            .font(Self.font)
            .foregroundStyle(.tertiary)
            .frame(width: 42, alignment: .trailing)
            .padding(.trailing, 6)
    }

    private func codeText(_ side: DiffSide) -> some View {
        Text(attributed(side))
            .font(Self.font)
            .frame(maxWidth: .infinity, alignment: .leading)
            .fixedSize(horizontal: false, vertical: true)
            .padding(.vertical, 1)
            .padding(.trailing, 6)
    }

    private func attributed(_ side: DiffSide) -> AttributedString {
        let text = side.line.text.replacingOccurrences(of: "\t", with: "    ")
        guard let range = side.highlight, side.line.text.firstIndex(of: "\t") == nil else {
            return AttributedString(text.isEmpty ? " " : text)
        }
        var attr = AttributedString(text)
        let chars = attr.characters
        guard range.upperBound <= chars.count else { return attr }
        let start = chars.index(chars.startIndex, offsetBy: range.lowerBound)
        let end = chars.index(chars.startIndex, offsetBy: range.upperBound)
        attr[start..<end].backgroundColor = side.line.kind == .added ? Color.green.opacity(0.35) : Color.red.opacity(0.35)
        return attr
    }

    private func sign(_ kind: DiffLine.Kind) -> String {
        switch kind {
        case .added: "+"
        case .removed: "−"
        default: " "
        }
    }

    private func background(_ kind: DiffLine.Kind) -> Color {
        switch kind {
        case .added: Color.green.opacity(0.13)
        case .removed: Color.red.opacity(0.13)
        default: Color.clear
        }
    }

    @ViewBuilder
    private func selectionMarker(_ selected: Bool) -> some View {
        if selected {
            Rectangle().fill(Color.accentColor).frame(width: 3)
                .frame(maxHeight: .infinity)
                .allowsHitTesting(false)
                .overlay(Rectangle().fill(Color.accentColor.opacity(0.12)).frame(width: 5000).allowsHitTesting(false), alignment: .leading)
        }
    }

    // MARK: Selection

    private func isSelected(_ id: DiffLineID) -> Bool { selection?.wrappedValue.contains(id) ?? false }

    private func click(_ row: DiffRow) {
        guard let selection else { return }
        let ids = row.selectableIDs
        guard !ids.isEmpty else {
            selection.wrappedValue = []
            return
        }
        let flags = NSEvent.modifierFlags
        if flags.contains(.shift), let anchor {
            let all = rows.flatMap(\.selectableIDs)
            guard let a = all.firstIndex(of: anchor), let b = all.firstIndex(of: ids.last!) else { return }
            selection.wrappedValue = Set(all[min(a, b)...max(a, b)])
        } else if flags.contains(.command) {
            var current = selection.wrappedValue
            if ids.allSatisfy({ current.contains($0) }) { ids.forEach { current.remove($0) } } else { ids.forEach { current.insert($0) } }
            selection.wrappedValue = current
            anchor = ids.first
        } else {
            selection.wrappedValue = Set(ids)
            anchor = ids.first
        }
    }
}

// MARK: - Working tree diff

struct WorkingDiffView: View {
    @Environment(AppState.self) private var app
    let repo: Repository
    let change: FileChange

    @State private var diff: FileDiff?
    @State private var loading = true
    @State private var loadError: String?
    @State private var selection: Set<DiffLineID> = []
    @State private var showAnyway = false

    private struct LoadKey: Hashable {
        let change: FileChange
        let version: Int
    }

    var body: some View {
        @Bindable var app = app
        VStack(spacing: 0) {
            toolbar(sideBySide: $app.prefs.diffSideBySide)
            Divider()
            content
        }
        .task(id: LoadKey(change: change, version: repo.statusVersion)) {
            await load()
        }
    }

    private func load() async {
        guard change.group != .conflicts else { loading = false; return }
        do {
            let d = try await repo.client.diff(for: change)
            if d != diff {
                diff = d
                selection = selection.filter { id in
                    d?.hunks.indices.contains(id.hunk) == true && d!.hunks[id.hunk].lines.indices.contains(id.line)
                }
            }
            loadError = nil
        } catch {
            loadError = error.localizedDescription
        }
        loading = false
    }

    @ViewBuilder
    private var content: some View {
        if change.group == .conflicts {
            ConflictFileView(repo: repo, change: change)
        } else if let loadError {
            ContentUnavailableView("Couldn't load diff", systemImage: "exclamationmark.triangle", description: Text(loadError))
        } else if let diff {
            if diff.isBinary {
                ContentUnavailableView("Binary file", systemImage: "doc.zipper",
                                       description: Text(diff.isNewFile ? "New binary file" : diff.isDeletedFile ? "Deleted binary file" : "Binary file changed"))
            } else if diff.hunks.isEmpty {
                ContentUnavailableView(modeChangeText(diff) ?? "No content changes", systemImage: "doc")
            } else if diff.lineCount > 20_000 && !showAnyway {
                ContentUnavailableView {
                    Label("Large diff (\(diff.lineCount) lines)", systemImage: "doc.text")
                } actions: {
                    Button("Show Anyway") { showAnyway = true }
                }
            } else {
                DiffContentView(diff: diff, sideBySide: app.prefs.diffSideBySide, selection: $selection, hunkActions: hunkActions(diff))
            }
        } else if loading {
            ProgressView().frame(maxWidth: .infinity, maxHeight: .infinity)
        } else {
            ContentUnavailableView("No changes", systemImage: "doc")
        }
    }

    private func modeChangeText(_ d: FileDiff) -> String? {
        guard let o = d.oldMode, let n = d.newMode else { return nil }
        return "File mode changed \(o) → \(n)"
    }

    private func hunkActions(_ diff: FileDiff) -> [HunkAction] {
        switch change.group {
        case .unstaged:
            return [
                HunkAction(label: "Discard", icon: "arrow.uturn.backward") { idx in
                    Task { await repo.applyLines(diff, lines: PatchBuilder.lines(inHunk: idx, of: diff), action: .discard) }
                },
                HunkAction(label: "Stage", icon: "plus") { idx in
                    Task { await repo.applyLines(diff, lines: PatchBuilder.lines(inHunk: idx, of: diff), action: .stage) }
                },
            ]
        case .staged:
            return [HunkAction(label: "Unstage", icon: "minus") { idx in
                Task { await repo.applyLines(diff, lines: PatchBuilder.lines(inHunk: idx, of: diff), action: .unstage) }
            }]
        default:
            return []
        }
    }

    private func toolbar(sideBySide: Binding<Bool>) -> some View {
        HStack(spacing: 8) {
            Image(systemName: "doc.text").foregroundStyle(.secondary)
            VStack(alignment: .leading, spacing: 0) {
                Text(change.fileName).fontWeight(.medium).lineLimit(1)
                Text(change.origPath.map { "\($0) → \(change.path)" } ?? change.path)
                    .font(.caption).foregroundStyle(.secondary).lineLimit(1).truncationMode(.head)
            }
            Text(change.group == .staged ? "Staged" : change.group == .untracked ? "Untracked" : "Working Tree")
                .font(.caption2)
                .padding(.horizontal, 5).padding(.vertical, 1)
                .background(Capsule().fill(Color.secondary.opacity(0.15)))
            if let diff, !diff.isBinary {
                Text("+\(diff.additions)").foregroundStyle(.green).font(.caption.monospacedDigit())
                Text("−\(diff.deletions)").foregroundStyle(.red).font(.caption.monospacedDigit())
            }
            Spacer()
            if !selection.isEmpty, let diff {
                Text("\(selection.count) lines").font(.caption).foregroundStyle(.secondary)
                switch change.group {
                case .unstaged:
                    Button("Discard Lines") { Task { await repo.applyLines(diff, lines: selection, action: .discard); selection = [] } }
                    Button("Stage Lines") { Task { await repo.applyLines(diff, lines: selection, action: .stage); selection = [] } }
                        .buttonStyle(.borderedProminent)
                case .staged:
                    Button("Unstage Lines") { Task { await repo.applyLines(diff, lines: selection, action: .unstage); selection = [] } }
                        .buttonStyle(.borderedProminent)
                default: EmptyView()
                }
            } else {
                switch change.group {
                case .unstaged, .untracked:
                    Button { Task { await repo.discard([change]) } } label: { Image(systemName: "arrow.uturn.backward") }
                        .help("Discard all changes in this file")
                    Button { Task { await repo.stage([change]) } } label: { Label("Stage File", systemImage: "plus") }
                case .staged:
                    Button { Task { await repo.unstage([change]) } } label: { Label("Unstage File", systemImage: "minus") }
                case .conflicts:
                    EmptyView()
                }
            }
            Picker("", selection: sideBySide) {
                Image(systemName: "rectangle.split.1x2").tag(false).help("Inline")
                Image(systemName: "rectangle.split.2x1").tag(true).help("Side by side")
            }
            .pickerStyle(.segmented)
            .labelsHidden()
            .fixedSize()
            if change.kind != .deleted {
                Button { repo.open(change.path) } label: { Image(systemName: "arrow.up.forward.square") }
                    .help("Open file")
            }
        }
        .padding(.horizontal, 10)
        .padding(.vertical, 6)
    }
}

// MARK: - Conflicts

struct ConflictFileView: View {
    let repo: Repository
    let change: FileChange
    @State private var lines: [String] = []
    @State private var regions: [Int] = []   // 0 none, 1 marker, 2 ours, 3 theirs

    var body: some View {
        VStack(spacing: 0) {
            HStack {
                Text(change.kind.label).foregroundStyle(.red)
                Spacer()
                Button("Accept Ours") { Task { await repo.resolve([change], using: .ours) } }
                    .help("Keep the current branch's version")
                Button("Accept Theirs") { Task { await repo.resolve([change], using: .theirs) } }
                Button("Mark Resolved") { Task { await repo.resolve([change], using: .marked) } }
                    .buttonStyle(.borderedProminent)
                Button("Open") { repo.open(change.path) }
            }
            .padding(8)
            Divider()
            ScrollView {
                LazyVStack(alignment: .leading, spacing: 0) {
                    ForEach(Array(lines.enumerated()), id: \.offset) { idx, line in
                        HStack(alignment: .top, spacing: 0) {
                            Text("\(idx + 1)")
                                .foregroundStyle(.tertiary)
                                .frame(width: 42, alignment: .trailing)
                                .padding(.trailing, 6)
                            Text(line.isEmpty ? " " : line.replacingOccurrences(of: "\t", with: "    "))
                                .frame(maxWidth: .infinity, alignment: .leading)
                                .fixedSize(horizontal: false, vertical: true)
                        }
                        .font(.system(size: 12, design: .monospaced))
                        .background(color(regions.indices.contains(idx) ? regions[idx] : 0))
                    }
                }
            }
            .background(Color(nsColor: .textBackgroundColor))
        }
        .task(id: repo.statusVersion) {
            let url = repo.fileURL(change.path)
            let text = await Task.detached { (try? String(contentsOf: url, encoding: .utf8)) ?? "(unable to read file)" }.value
            lines = text.components(separatedBy: "\n")
            var state = 0
            regions = lines.map { line in
                if line.hasPrefix("<<<<<<<") { state = 2; return 1 }
                if line.hasPrefix("|||||||") { state = 0; return 1 }
                if line.hasPrefix("=======") && state != 0 || line.hasPrefix("=======") && state == 0 { state = 3; return 1 }
                if line.hasPrefix(">>>>>>>") { state = 0; return 1 }
                return state
            }
        }
    }

    private func color(_ region: Int) -> Color {
        switch region {
        case 1: Color.orange.opacity(0.3)
        case 2: Color.green.opacity(0.12)
        case 3: Color.blue.opacity(0.14)
        default: .clear
        }
    }
}
