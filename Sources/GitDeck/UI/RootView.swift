import GitDeckCore
import SwiftUI

struct RootView: View {
    @Environment(AppState.self) private var app

    var body: some View {
        NavigationSplitView {
            SidebarView()
                .navigationSplitViewColumnWidth(min: 220, ideal: 280, max: 460)
        } detail: {
            if let repo = app.selectedRepo {
                RepoDetailView(repo: repo)
                    .id(repo.id)
            } else if app.roots.isEmpty {
                EmptyStateView()
            } else if app.repos.isEmpty && !app.scanning && app.ready {
                ContentUnavailableView {
                    Label("No git repositories", systemImage: "folder.badge.questionmark")
                } description: {
                    Text("Nothing in \(app.title) is a git repository yet (searched \(app.prefs.scanDepth) levels deep).")
                } actions: {
                    Button("Initialize Repository…") {
                        Task { await app.initializeRepository(folder: app.roots.count == 1 ? app.roots[0] : nil) }
                    }
                    Button("Choose a Subfolder…") { Task { await app.initializeRepository(startIn: app.roots.first) } }
                }
            } else {
                ContentUnavailableView(app.scanning ? "Scanning…" : "No repository selected",
                                       systemImage: "arrow.triangle.branch",
                                       description: Text(app.scanning ? "" : "Pick a repository from the sidebar."))
            }
        }
        .modifier(ModalPresenter())
    }
}

struct EmptyStateView: View {
    @Environment(AppState.self) private var app

    var body: some View {
        VStack(spacing: 16) {
            Image(systemName: "folder.badge.gearshape")
                .font(.system(size: 48))
                .foregroundStyle(.secondary)
            Text("Open a folder to find its git repositories")
                .font(.title3)
            Text("Source Control scans \(app.prefs.scanDepth) levels deep. You can change that in Settings.")
                .foregroundStyle(.secondary)
            Button("Open Folder…") { app.chooseFolder(replace: true) }
                .controlSize(.large)
                .keyboardShortcut(.defaultAction)
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity)
    }
}
