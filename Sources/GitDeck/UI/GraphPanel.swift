import GitDeckCore
import SwiftUI

let graphPalette: [Color] = [
    Color(red: 0.25, green: 0.55, blue: 0.95), Color(red: 0.95, green: 0.55, blue: 0.15), Color(red: 0.30, green: 0.75, blue: 0.40),
    Color(red: 0.85, green: 0.30, blue: 0.55), Color(red: 0.60, green: 0.45, blue: 0.90), Color(red: 0.15, green: 0.70, blue: 0.75),
    Color(red: 0.90, green: 0.75, blue: 0.20), Color(red: 0.90, green: 0.35, blue: 0.30),
]

struct GraphPanel: View {
    @Environment(AppState.self) private var app
    let repo: Repository

    var body: some View {
        @Bindable var app = app
        let graph = repo.graph
        VStack(spacing: 0) {
            HStack {
                Picker("", selection: $app.prefs.graphAllBranches) {
                    Text("Current Branch").tag(false)
                    Text("All Branches").tag(true)
                }
                .pickerStyle(.segmented)
                .labelsHidden()
                .fixedSize()
                .help("Current Branch shows HEAD and its upstream, like VS Code's default")
                Spacer()
                if graph.loading { ProgressView().controlSize(.small) }
                Text("\(graph.commits.count)\(graph.reachedEnd ? "" : "+") commits").font(.caption).foregroundStyle(.secondary)
            }
            .padding(.horizontal, 10)
            .padding(.vertical, 6)
            Divider()
            if graph.commits.isEmpty && !graph.loading {
                ContentUnavailableView("No commits yet", systemImage: "point.3.connected.trianglepath.dotted")
            } else {
                ScrollView {
                    LazyVStack(alignment: .leading, spacing: 0) {
                        ForEach(Array(zip(graph.commits.indices, graph.commits)), id: \.1.hash) { idx, commit in
                            GraphRowView(repo: repo, commit: commit, row: graph.rows[idx], lanes: min(graph.maxWidth, 14),
                                         selected: repo.selectedCommitHash == commit.hash)
                                .onTapGesture { repo.selectedCommitHash = commit.hash }
                                .contextMenu { commitMenu(commit) }
                                .onAppear {
                                    if idx >= graph.commits.count - 20 {
                                        Task { await graph.loadMore(allBranches: app.prefs.graphAllBranches) }
                                    }
                                }
                        }
                    }
                }
            }
        }
        .task(id: "\(repo.historySignature)|\(app.prefs.graphAllBranches)") {
            await graph.reloadIfNeeded(allBranches: app.prefs.graphAllBranches)
        }
    }

    @ViewBuilder
    private func commitMenu(_ commit: Commit) -> some View {
        Button("Checkout (Detached)") { Task { await repo.checkoutDetached(commit.hash) } }
        Button("Create Branch Here…") { Task { await repo.createBranchPrompt(from: commit.hash, startLabel: commit.shortHash) } }
        Button("Create Tag Here…") { Task { await repo.createTagPrompt(at: commit.hash, label: commit.shortHash) } }
        Divider()
        Button("Cherry-pick") { Task { await repo.cherryPick(commit) } }
        Button("Revert") { Task { await repo.revert(commit) } }
        Button("Reset Current Branch to Here…") { Task { await repo.reset(to: commit) } }
        Divider()
        Button("Copy Commit Hash") { copy(commit.hash) }
        Button("Copy Commit Message") {
            Task { copy((try? await repo.client.commitMessage(commit.hash)) ?? commit.subject) }
        }
    }

    private func copy(_ s: String) {
        NSPasteboard.general.clearContents()
        NSPasteboard.general.setString(s, forType: .string)
    }
}

struct GraphRowView: View {
    let repo: Repository
    let commit: Commit
    let row: GraphRow
    let lanes: Int
    let selected: Bool

    static let laneWidth: CGFloat = 12
    static let height: CGFloat = 24

    var body: some View {
        HStack(spacing: 6) {
            GraphCell(row: row, lanes: lanes)
                .frame(width: CGFloat(max(lanes, 1)) * Self.laneWidth + 4, height: Self.height)
            ForEach(commit.refs, id: \.self) { ref in
                RefBadge(ref: ref)
            }
            Text(commit.subject)
                .lineLimit(1)
                .fontWeight(commit.refs.contains { $0.kind == .head } ? .semibold : .regular)
            Spacer(minLength: 8)
            Text(commit.author)
                .font(.caption)
                .foregroundStyle(.secondary)
                .lineLimit(1)
                .frame(maxWidth: 110, alignment: .trailing)
            Text(commit.date, format: .relative(presentation: .numeric, unitsStyle: .abbreviated))
                .font(.caption.monospacedDigit())
                .foregroundStyle(.secondary)
                .frame(width: 64, alignment: .trailing)
        }
        .padding(.trailing, 8)
        .frame(height: Self.height)
        .background(selected ? Color.accentColor.opacity(0.22) : Color.clear)
        .contentShape(Rectangle())
        .help("\(commit.shortHash) · \(commit.author) <\(commit.email)>\n\(commit.date.formatted(date: .abbreviated, time: .shortened))")
    }
}

struct GraphCell: View {
    let row: GraphRow
    let lanes: Int

    var body: some View {
        Canvas { ctx, size in
            let w = GraphRowView.laneWidth
            let mid = size.height / 2
            func x(_ col: Int) -> CGFloat { CGFloat(min(col, lanes - 1)) * w + w / 2 + 2 }
            for seg in row.segments {
                var path = Path()
                let x1 = x(seg.from), x2 = x(seg.to)
                if seg.top {
                    path.move(to: CGPoint(x: x1, y: 0))
                    if x1 == x2 {
                        path.addLine(to: CGPoint(x: x2, y: mid))
                    } else {
                        path.addCurve(to: CGPoint(x: x2, y: mid), control1: CGPoint(x: x1, y: mid * 0.9), control2: CGPoint(x: x2, y: mid * 0.3))
                    }
                } else {
                    path.move(to: CGPoint(x: x1, y: mid))
                    if x1 == x2 {
                        path.addLine(to: CGPoint(x: x2, y: size.height))
                    } else {
                        path.addCurve(to: CGPoint(x: x2, y: size.height),
                                      control1: CGPoint(x: x1, y: mid + mid * 0.7), control2: CGPoint(x: x2, y: mid + mid * 0.1))
                    }
                }
                ctx.stroke(path, with: .color(graphPalette[seg.color % graphPalette.count]), lineWidth: 1.6)
            }
            let center = CGPoint(x: x(row.column), y: mid)
            let color = graphPalette[row.color % graphPalette.count]
            let r: CGFloat = row.isMerge ? 3.5 : 4
            let dot = Path(ellipseIn: CGRect(x: center.x - r, y: center.y - r, width: r * 2, height: r * 2))
            if row.isMerge {
                ctx.fill(dot, with: .color(Color(nsColor: .textBackgroundColor)))
                ctx.stroke(dot, with: .color(color), lineWidth: 1.8)
            } else {
                ctx.fill(dot, with: .color(color))
            }
        }
    }
}

struct RefBadge: View {
    let ref: RefLabel

    var body: some View {
        HStack(spacing: 3) {
            Image(systemName: icon).font(.system(size: 9))
            Text(ref.name).lineLimit(1)
        }
        .font(.caption2.weight(ref.kind == .head ? .bold : .medium))
        .padding(.horizontal, 5)
        .padding(.vertical, 1)
        .background(RoundedRectangle(cornerRadius: 4).fill(color.opacity(0.18)))
        .overlay(RoundedRectangle(cornerRadius: 4).stroke(color.opacity(0.6), lineWidth: 0.5))
        .foregroundStyle(color)
        .fixedSize()
    }

    private var icon: String {
        switch ref.kind {
        case .head: "checkmark.circle.fill"
        case .branch: "arrow.triangle.branch"
        case .remote: "cloud"
        case .tag: "tag"
        case .detachedHead: "point.topleft.down.to.point.bottomright.curvepath"
        case .stash: "archivebox"
        }
    }

    private var color: Color {
        switch ref.kind {
        case .head: .accentColor
        case .branch: .blue
        case .remote: .purple
        case .tag: .orange
        case .detachedHead: .red
        case .stash: .gray
        }
    }
}
