import AppKit
import GitDeckCore
import SwiftUI

@main
struct GitDeckApp: App {
    @NSApplicationDelegateAdaptor(AppDelegate.self) private var delegate
    @State private var model = AppModel.shared

    var body: some Scene {
        // One window per workspace; each has its own folders. The value is the workspace id.
        WindowGroup("Source Control", id: "workspace", for: String.self) { $workspaceID in
            WorkspaceWindow(workspaceID: $workspaceID)
                .environment(model)
        }
        .defaultSize(width: 1400, height: 860)
        .commands { GitDeckCommands() }

        Window("Git Output", id: "output") {
            OutputLogView().environment(model)
        }
        .defaultSize(width: 900, height: 420)
        .keyboardShortcut("u", modifiers: [.command, .shift])

        Settings {
            SettingsView().environment(model)
        }
    }
}

/// Hosts one workspace. A window opened without an id (first launch, ⌘N) gets one here; at launch the
/// first window also reopens the other windows that were open when the app last quit.
struct WorkspaceWindow: View {
    @Binding var workspaceID: String?
    @Environment(\.openWindow) private var openWindow
    @State private var workspace: AppState?

    var body: some View {
        Group {
            if let workspace {
                RootView()
                    .environment(workspace)
                    .focusedSceneValue(\.workspace, workspace)
                    .navigationTitle(workspace.title)
                    .navigationSubtitle(workspace.selectedRepo?.displayName ?? "")
                    .task { await workspace.start() }
            } else {
                Color.clear
            }
        }
        .frame(minWidth: 960, minHeight: 560)
        .onAppear(perform: attach)
        .onDisappear {
            if let workspaceID { AppModel.shared.windowClosed(workspaceID) }
        }
    }

    private func attach() {
        guard workspace == nil else { return }
        let model = AppModel.shared
        if workspaceID == nil {
            let claim = model.claimWindow()
            workspaceID = claim.id
            for other in claim.othersToOpen { openWindow(id: "workspace", value: other) }
        }
        if let workspaceID { workspace = model.workspace(for: workspaceID) }
    }
}

final class AppDelegate: NSObject, NSApplicationDelegate {
    func applicationWillFinishLaunching(_ notification: Notification) {
        // A git process that exits before reading its stdin must not kill the app.
        signal(SIGPIPE, SIG_IGN)
        // Show button tooltips after 150 ms instead of macOS's default of about a second (this app only).
        UserDefaults.standard.set(150, forKey: "NSInitialToolTipDelay")
        // Separate windows, never merged into tabs.
        NSWindow.allowsAutomaticWindowTabbing = false
    }

    func applicationDidFinishLaunching(_ notification: Notification) {
        NSApp.setActivationPolicy(.regular)
        NSApp.activate()
    }

    func applicationShouldTerminateAfterLastWindowClosed(_ sender: NSApplication) -> Bool { true }

    func applicationShouldTerminate(_ sender: NSApplication) -> NSApplication.TerminateReply {
        // Windows close during quit; they must stay remembered for the next launch.
        MainActor.assumeIsolated {
            AppModel.shared.isTerminating = true
            AppModel.shared.saveNow()
        }
        return .terminateNow
    }

    func applicationWillTerminate(_ notification: Notification) {
        MainActor.assumeIsolated { AppModel.shared.saveNow() }
    }
}

struct GitDeckCommands: Commands {
    @FocusedValue(\.workspace) private var app: AppState?

    private var repo: Repository? { app?.selectedRepo }

    private func run(_ action: @escaping @MainActor (Repository) async -> Void) {
        guard let repo else { return }
        Task { await action(repo) }
    }

    var body: some Commands {
        CommandGroup(replacing: .newItem) {
            NewWindowButton()
            Divider()
            Button("Open Folder…") { app?.chooseFolder(replace: true) }
                .keyboardShortcut("o")
            Button("Add Folder…") { app?.chooseFolder(replace: false) }
                .keyboardShortcut("o", modifiers: [.command, .shift])
            Divider()
            Button("Initialize Repository…") { Task { await app?.initializeRepository() } }
                .disabled(app == nil)
            Button("Rescan Folders") { Task { await app?.rescan() } }
                .keyboardShortcut("r", modifiers: [.command, .shift])
        }

        CommandGroup(after: .sidebar) {
            Button("Filter Repositories") { app?.focusFilterToken += 1 }
                .keyboardShortcut("k")
            Divider()
            ForEach(Array(DetailTab.allCases.enumerated()), id: \.element) { idx, tab in
                Button(tab.title) { app?.detailTab = tab }
                    .keyboardShortcut(KeyEquivalent(Character("\(idx + 1)")), modifiers: [.command, .option])
            }
            Divider()
        }

        CommandMenu("Repository") {
            Button("Commit") { run { await $0.commit(.standard) } }
                .keyboardShortcut(.return)
            Button("Commit All") { run { await $0.commit(.all) } }
                .keyboardShortcut(.return, modifiers: [.command, .shift])
            Button("Undo Last Commit") { run { await $0.undoLastCommit() } }
            Divider()
            Button("Refresh") { repo?.refresh() }
                .keyboardShortcut("r")
            Button("Refresh All") { app?.refreshAll() }
                .keyboardShortcut("r", modifiers: [.command, .option])
            Divider()
            Button("Fetch") { run { await $0.fetch() } }
                .keyboardShortcut("f", modifiers: [.command, .shift])
            Button("Pull") { run { await $0.pull() } }
                .keyboardShortcut("l", modifiers: [.command, .shift])
            Button("Pull (Rebase)") { run { await $0.pull(rebase: true) } }
            Button("Push") { run { await $0.push() } }
                .keyboardShortcut("p", modifiers: [.command, .shift])
            Button("Sync") { run { await $0.sync() } }
                .keyboardShortcut("y", modifiers: [.command, .shift])
            Button("Publish to GitHub…") { run { await $0.publishToGitHub() } }
            Divider()
            Button("Checkout Branch…") { run { await $0.checkoutPicker() } }
                .keyboardShortcut("b")
            Button("Create Branch…") { run { await $0.createBranchPrompt() } }
                .keyboardShortcut("b", modifiers: [.command, .shift])
            Button("Merge Branch…") { run { await $0.mergePicker() } }
            Button("Rebase Branch…") { run { await $0.rebasePicker() } }
            Divider()
            Button("Stash…") { run { await $0.stash(includeUntracked: true) } }
            Divider()
            Button("Next Repository") { app?.selectAdjacent(1) }
                .keyboardShortcut(.downArrow, modifiers: [.command, .option])
            Button("Previous Repository") { app?.selectAdjacent(-1) }
                .keyboardShortcut(.upArrow, modifiers: [.command, .option])
            Menu("Go to Repository") {
                ForEach(1...9, id: \.self) { n in
                    Button("Repository \(n)") { app?.selectRepo(at: n - 1) }
                        .keyboardShortcut(KeyEquivalent(Character("\(n)")))
                }
            }
            Divider()
            Button("Copy Repository Path") { if let repo { copyToClipboard(repo.path) } }
                .keyboardShortcut("c", modifiers: [.command, .option])
            Button("Reveal in Finder") { repo?.reveal() }
            Button("Close Repository") { if let repo { app?.close(repo) } }
                .keyboardShortcut(.delete, modifiers: [.command])
        }

        CommandGroup(before: .windowList) {
            OpenOutputButton()
            Divider()
        }
    }
}

private struct NewWindowButton: View {
    @Environment(\.openWindow) private var openWindow
    var body: some View {
        Button("New Window") { openWindow(id: "workspace") }
            .keyboardShortcut("n")
    }
}

private struct OpenOutputButton: View {
    @Environment(\.openWindow) private var openWindow
    var body: some View {
        Button("Git Output") { openWindow(id: "output") }
    }
}
