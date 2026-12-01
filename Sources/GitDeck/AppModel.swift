import AppKit
import GitDeckCore
import Observation
import SwiftUI

/// State shared by every window: the git runner, preferences, commit message drafts and history,
/// the output log, and the list of open windows (workspaces).
@MainActor @Observable
final class AppModel {
    static let shared = AppModel()

    var prefs = Prefs() {
        didSet {
            guard prefs != oldValue else { return }
            scheduleSave()
            if prefs.appearance != oldValue.appearance { NSApp.appearance = prefs.appearance.nsAppearance }
            if prefs.autoFetch != oldValue.autoFetch || prefs.autoFetchMinutes != oldValue.autoFetchMinutes {
                for ws in liveWorkspaces { ws.restartAutoFetch() }
            }
        }
    }
    let output = OutputLog()
    @ObservationIgnored private(set) var drafts: [String: String] = [:]
    @ObservationIgnored private(set) var messageHistory: [String] = []

    /// Open windows by workspace id, plus the order they opened in (for saving).
    @ObservationIgnored private var workspaces: [String: AppState] = [:]
    @ObservationIgnored private var order: [String] = []
    /// Windows saved at the last quit that haven't been reopened yet.
    @ObservationIgnored private var pending: [WorkspaceState] = []
    @ObservationIgnored private var restoredAtLaunch = false
    @ObservationIgnored var isTerminating = false
    @ObservationIgnored var debugScriptClaimed = false
    @ObservationIgnored private var gitTask: Task<Git, Never>?
    @ObservationIgnored private var saveScheduled = false
    @ObservationIgnored private var loading = true

    private init() {
        let state = StateStore.load()
        prefs = state.prefs
        drafts = state.drafts
        messageHistory = state.messageHistory
        pending = state.workspaces
        loading = false
    }

    // MARK: Git

    /// The shared git runner. Reads the login shell's environment once, on first use.
    func gitRunner() async -> Git {
        if let gitTask { return await gitTask.value }
        let output = self.output
        let task = Task<Git, Never> {
            let env = await Task.detached { ShellEnvironment.capture() }.value
            let executable = ShellEnvironment.findExecutable("git", in: env) ?? "/usr/bin/git"
            return Git(executable: executable, environment: env, maxConcurrent: 6) { entry in
                Task { @MainActor in output.append(entry) }
            }
        }
        gitTask = task
        return await task.value
    }

    // MARK: Windows

    var liveWorkspaces: [AppState] { order.compactMap { workspaces[$0] } }

    /// The workspace for a window, reopening its saved state when there is one.
    func workspace(for id: String) -> AppState {
        if let ws = workspaces[id] { return ws }
        let state: WorkspaceState
        if let idx = pending.firstIndex(where: { $0.id == id }) {
            state = pending.remove(at: idx)
        } else {
            state = WorkspaceState(id: id)
        }
        let ws = AppState(state: state, model: self)
        workspaces[id] = ws
        order.append(id)
        saveNow()
        return ws
    }

    /// For a window opened without a workspace id. The first one at launch takes the first saved
    /// window; the others saved windows are returned so the caller can open them too.
    func claimWindow() -> (id: String, othersToOpen: [String]) {
        if !restoredAtLaunch {
            restoredAtLaunch = true
            let waiting = pending.map(\.id).filter { workspaces[$0] == nil }
            if let first = waiting.first { return (first, Array(waiting.dropFirst())) }
        }
        return (UUID().uuidString, [])
    }

    /// A window closed. It's forgotten unless it was the last one (then the app quits and it reopens next launch).
    func windowClosed(_ id: String) {
        guard !isTerminating, let ws = workspaces[id] else { return }
        guard workspaces.count > 1 else { return }
        ws.shutdown()
        workspaces.removeValue(forKey: id)
        order.removeAll { $0 == id }
        saveNow()
    }

    func rescanAll() {
        for ws in liveWorkspaces { Task { await ws.rescan() } }
    }

    // MARK: Drafts, history

    func saveDraft(_ repoID: String, _ message: String) {
        if message.isEmpty { drafts.removeValue(forKey: repoID) } else { drafts[repoID] = message }
        scheduleSave()
    }

    func remember(message: String) {
        let trimmed = message.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { return }
        messageHistory.removeAll { $0 == trimmed }
        messageHistory.insert(trimmed, at: 0)
        if messageHistory.count > 50 { messageHistory.removeLast(messageHistory.count - 50) }
        scheduleSave()
    }

    // MARK: Saving

    func scheduleSave() {
        guard !loading, !saveScheduled else { return }
        saveScheduled = true
        Task {
            try? await Task.sleep(for: .milliseconds(800))
            saveScheduled = false
            saveNow()
        }
    }

    func saveNow() {
        guard !loading else { return }
        var state = PersistedState()
        // Saved windows not reopened yet are kept, so a slow launch can't drop them.
        state.workspaces = liveWorkspaces.map(\.persistedState) + pending
        state.drafts = drafts
        state.messageHistory = messageHistory
        state.prefs = prefs
        StateStore.save(state)
    }
}

// MARK: - Output log

@MainActor @Observable
final class OutputLog {
    private(set) var entries: [GitCommandLogEntry] = []
    private let limit = 3000

    func append(_ entry: GitCommandLogEntry) {
        entries.append(entry)
        if entries.count > limit { entries.removeFirst(entries.count - limit) }
    }

    func clear() { entries.removeAll() }
}

// MARK: - Focused window

struct FocusedWorkspaceKey: FocusedValueKey {
    typealias Value = AppState
}

extension FocusedValues {
    var workspace: AppState? {
        get { self[FocusedWorkspaceKey.self] }
        set { self[FocusedWorkspaceKey.self] = newValue }
    }
}
