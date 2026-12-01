import GitDeckCore
import SwiftUI

struct SidebarView: View {
    @Environment(AppState.self) private var app
    @FocusState private var filterFocused: Bool

    var body: some View {
        @Bindable var app = app
        VStack(spacing: 0) {
            HStack(spacing: 6) {
                Image(systemName: "line.3.horizontal.decrease").foregroundStyle(.secondary)
                TextField("Filter (⌘K)", text: $app.filterText)
                    .textFieldStyle(.plain)
                    .focused($filterFocused)
                    .onSubmit {
                        if let first = app.visibleRepoIDs.first { app.selectedID = first }
                    }
                    .onKeyPress(.escape) {
                        app.filterText = ""
                        filterFocused = false
                        return .handled
                    }
                if !app.filterText.isEmpty {
                    Button { app.filterText = "" } label: { Image(systemName: "xmark.circle.fill") }
                        .buttonStyle(.plain)
                        .foregroundStyle(.secondary)
                }
                Menu {
                    Picker("Sort", selection: $app.prefs.sortMode) {
                        ForEach(SortMode.allCases, id: \.self) { Text($0.title).tag($0) }
                    }
                    .pickerStyle(.inline)
                } label: {
                    Image(systemName: "arrow.up.arrow.down")
                }
                .menuStyle(.borderlessButton)
                .menuIndicator(.hidden)
                .fixedSize()
                .help("Sort repositories")
            }
            .padding(.horizontal, 10)
            .padding(.vertical, 7)
            Divider()

            List(selection: $app.selectedID) {
                ForEach(app.sidebarSections) { section in
                    Section {
                        if section.items.isEmpty && app.filterText.isEmpty && !app.scanning {
                            HStack {
                                Text("No repositories").foregroundStyle(.secondary)
                                Spacer()
                                Button("Initialize…") { Task { await app.initializeRepository(startIn: section.id) } }
                                    .buttonStyle(.borderless)
                                    .font(.caption)
                            }
                        }
                        ForEach(section.items) { item in
                            RepoRow(repo: item.repo, isChild: item.isChild)
                                .tag(item.repo.id)
                                .contextMenu { repoMenu(item.repo) }
                        }
                    } header: {
                        HStack {
                            Text(section.title)
                            Spacer()
                            Text("\(section.items.count)").foregroundStyle(.tertiary)
                        }
                        .help(section.subtitle)
                        .contextMenu {
                            Button("Reveal in Finder") {
                                NSWorkspace.shared.activateFileViewerSelecting([URL(fileURLWithPath: section.id)])
                            }
                            Button("Copy Full Path") { copyToClipboard(section.id) }
                            Button("Initialize Repository…") { Task { await app.initializeRepository(startIn: section.id) } }
                            Button("Remove Folder") { app.removeRoot(section.id) }
                        }
                    }
                }
                let closed = app.closedList
                if !closed.isEmpty && app.filterText.isEmpty {
                    Section(isExpanded: $app.showClosed) {
                        ForEach(closed) { repo in
                            HStack {
                                Image(systemName: "eye.slash").foregroundStyle(.tertiary)
                                Text(repo.displayName).foregroundStyle(.secondary).lineLimit(1)
                                Spacer()
                                Button("Open") { app.reopen(repo.id) }
                                    .buttonStyle(.borderless)
                                    .font(.caption)
                            }
                            .help(repo.path)
                            .contextMenu {
                                Button("Reopen") { app.reopen(repo.id) }
                                Button("Copy Full Path") { copyToClipboard(repo.path) }
                                Button("Reveal in Finder") { repo.reveal() }
                            }
                        }
                    } header: {
                        Text("Closed (\(closed.count))")
                    }
                }
            }
            .listStyle(.sidebar)

            Divider()
            HStack(spacing: 10) {
                Menu {
                    Button("Open Folder…") { app.chooseFolder(replace: true) }
                    Button("Add Folder…") { app.chooseFolder(replace: false) }
                    Divider()
                    Button("Initialize Repository…") { Task { await app.initializeRepository() } }
                } label: {
                    Image(systemName: "plus")
                }
                .menuStyle(.borderlessButton)
                .menuIndicator(.hidden)
                .fixedSize()
                .help("Open or add a folder")
                Button { Task { await app.rescan() } } label: { Image(systemName: "arrow.clockwise") }
                    .buttonStyle(.borderless)
                    .help("Rescan folders for repositories (⇧⌘R)")
                    .disabled(app.scanning)
                if let busy = app.busyLabel {
                    ProgressView().controlSize(.small)
                    Text(busy).font(.caption).foregroundStyle(.secondary).lineLimit(1)
                } else if app.scanning {
                    ProgressView().controlSize(.small)
                    Text("Scanning…").font(.caption).foregroundStyle(.secondary)
                }
                Spacer()
                Text("\(app.openRepos.count) repos").font(.caption).foregroundStyle(.secondary)
            }
            .padding(.horizontal, 10)
            .padding(.vertical, 6)
        }
        .onChange(of: app.focusFilterToken) { filterFocused = true }
    }

    @ViewBuilder
    private func repoMenu(_ repo: Repository) -> some View {
        Button("Fetch") { Task { await repo.fetch() } }
        Button("Pull") { Task { await repo.pull() } }
        Button("Push") { Task { await repo.push() } }
        Divider()
        Button("Reveal in Finder") { repo.reveal() }
        Button("Copy Full Path") { copyToClipboard(repo.path) }
        Divider()
        Button("Close Repository") { app.close(repo) }
        Button("Close Other Repositories") { app.closeOthers(repo) }
    }
}

struct RepoRow: View {
    let repo: Repository
    let isChild: Bool

    var body: some View {
        HStack(spacing: 6) {
            if isChild {
                Image(systemName: "arrow.turn.down.right")
                    .font(.caption)
                    .foregroundStyle(.tertiary)
                    .padding(.leading, 4)
            }
            VStack(alignment: .leading, spacing: 1) {
                HStack(spacing: 4) {
                    Text(isChild ? repo.name : repo.displayName)
                        .fontWeight(repo.changeCount > 0 ? .semibold : .regular)
                        .lineLimit(1)
                        .truncationMode(.middle)
                    if repo.location.isLinkedWorktree && !isChild {
                        Text("worktree").font(.caption2).foregroundStyle(.secondary)
                    }
                }
                HStack(spacing: 4) {
                    Image(systemName: repo.status?.branch.isDetached == true ? "point.topleft.down.to.point.bottomright.curvepath" : "arrow.triangle.branch")
                        .font(.caption2)
                    Text(repo.status?.branch.displayName ?? "…")
                        .lineLimit(1)
                        .truncationMode(.middle)
                    if let op = repo.operation {
                        Text(op.title.uppercased())
                            .font(.caption2.bold())
                            .foregroundStyle(.orange)
                    }
                }
                .font(.caption)
                .foregroundStyle(.secondary)
            }
            Spacer(minLength: 4)
            if repo.isBusy {
                ProgressView().controlSize(.mini)
            }
            if repo.loadError != nil || repo.errorMessage != nil {
                Image(systemName: "exclamationmark.triangle.fill")
                    .foregroundStyle(.yellow)
                    .help(repo.loadError ?? repo.errorMessage ?? "")
            }
            if let b = repo.status?.branch, b.upstream != nil, b.ahead > 0 || b.behind > 0 {
                HStack(spacing: 2) {
                    if b.behind > 0 { Text("\(b.behind)↓") }
                    if b.ahead > 0 { Text("\(b.ahead)↑") }
                }
                .font(.caption.monospacedDigit())
                .foregroundStyle(.secondary)
            }
            if repo.changeCount > 0 {
                Text("\(repo.changeCount)")
                    .font(.caption.monospacedDigit().weight(.medium))
                    .padding(.horizontal, 6)
                    .padding(.vertical, 1)
                    .background(Capsule().fill(repo.status?.hasConflicts == true ? Color.red.opacity(0.8) : Color.secondary.opacity(0.25)))
            }
        }
        .padding(.vertical, 2)
    }
}
