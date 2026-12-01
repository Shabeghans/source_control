import AppKit
import GitDeckCore

enum CommitMode {
    case standard, staged, all, amend, signoff, andPush, andSync
}

/// User-facing commands: these may ask questions, then run git through `perform`.
extension Repository {
    /// The window this repo belongs to. If it closed mid-command, dialogs go to a detached stand-in and never show.
    private var ui: AppState { app ?? AppState(state: WorkspaceState(id: "detached"), model: AppModel.shared) }
    private var isUnborn: Bool { status?.branch.isUnborn ?? false }

    // MARK: Stage / unstage / discard

    func stage(_ changes: [FileChange]) async {
        let paths = Array(Set(changes.filter { $0.group != .staged }.map(\.path))).sorted()
        guard !paths.isEmpty else { return }
        await perform("Stage") { try await $0.stage(paths) }
    }

    func stageAll(_ group: ChangeGroup? = nil) async {
        if let group {
            await stage(status?.changes(in: group) ?? [])
        } else {
            await perform("Stage All") { try await $0.stageAll() }
        }
    }

    func unstage(_ changes: [FileChange]) async {
        var paths = Set<String>()
        for c in changes where c.group == .staged {
            paths.insert(c.path)
            if let orig = c.origPath { paths.insert(orig) }
        }
        guard !paths.isEmpty else { return }
        let unborn = isUnborn
        let list = paths.sorted()
        await perform("Unstage") { try await $0.unstage(list, unborn: unborn) }
    }

    func unstageAll() async {
        let unborn = isUnborn
        await perform("Unstage All") { try await $0.unstageAll(unborn: unborn) }
    }

    func discard(_ changes: [FileChange]) async {
        let targets = changes.filter { $0.group == .unstaged || $0.group == .untracked }
        guard !targets.isEmpty else { return }
        let untracked = targets.filter { $0.group == .untracked }
        let tracked = targets.filter { $0.group == .unstaged }
        let what = targets.count == 1 ? "\"\(targets[0].fileName)\"" : "\(targets.count) files"
        let folders = untracked.filter { $0.path.hasSuffix("/") }.map(\.path)
        var detail = untracked.isEmpty ? "This can't be undone." : "Untracked files are moved to the Trash."
        if !folders.isEmpty { detail += "\n\nThis includes whole folders (possibly nested repositories): " + folders.joined(separator: ", ") }
        guard await ui.confirm("Discard changes in \(what)?", detail, "Discard", destructive: true) else { return }
        let trackedPaths = tracked.map(\.path)
        let urls = untracked.map { fileURL($0.path) }
        await perform("Discard") { client in
            try await client.discardTracked(trackedPaths)
            for url in urls { try FileManager.default.trashItem(at: url, resultingItemURL: nil) }
        }
    }

    func discardAll() async {
        guard let status else { return }
        await discard(status.changes(in: .unstaged) + status.changes(in: .untracked))
    }

    /// Stage, unstage or discard some lines of a diff.
    func applyLines(_ diff: FileDiff, lines: Set<DiffLineID>, action: LineAction) async {
        guard let patch = PatchBuilder.patch(for: diff, selecting: lines, reverse: action != .stage) else { return }
        if action == .discard {
            guard await ui.confirm("Discard the selected changes?", "This can't be undone.", "Discard", destructive: true) else { return }
        }
        let label = switch action {
        case .stage: "Stage Lines"
        case .unstage: "Unstage Lines"
        case .discard: "Discard Lines"
        }
        await perform(label) { client in
            switch action {
            case .stage: try await client.apply(patch: patch, cached: true, reverse: false)
            case .unstage: try await client.apply(patch: patch, cached: true, reverse: true)
            case .discard: try await client.apply(patch: patch, cached: false, reverse: true)
            }
        }
    }

    // MARK: Conflicts

    func resolve(_ changes: [FileChange], using side: ConflictSide) async {
        let paths = changes.map(\.path)
        await perform(side == .ours ? "Accept Ours" : side == .theirs ? "Accept Theirs" : "Mark Resolved") { client in
            if side != .marked {
                try await client.run(["checkout", side == .ours ? "--ours" : "--theirs", "--"] + paths)
            }
            try await client.run(["add", "--"] + paths)
        }
    }

    func continueOperation() async {
        guard let op = operation else { return }
        await perform("Continue \(op.title)") { client in
            switch op {
            case .merge: try await client.run(["commit", "--no-edit"])
            case .rebase: try await client.run(["rebase", "--continue"])
            case .cherryPick: try await client.run(["cherry-pick", "--continue"])
            case .revert: try await client.run(["revert", "--continue"])
            }
        }
    }

    func abortOperation() async {
        guard let op = operation else { return }
        guard await ui.confirm("Abort the \(op.title.lowercased())?", "Your working tree goes back to how it was before it started.",
                               "Abort", destructive: true) else { return }
        await perform("Abort \(op.title)") { client in
            switch op {
            case .merge: try await client.run(["merge", "--abort"])
            case .rebase: try await client.run(["rebase", "--abort"])
            case .cherryPick: try await client.run(["cherry-pick", "--abort"])
            case .revert: try await client.run(["revert", "--abort"])
            }
        }
    }

    func skipOperation() async {
        guard let op = operation, op == .rebase || op == .cherryPick || op == .revert else { return }
        let cmd = op == .rebase ? "rebase" : op == .cherryPick ? "cherry-pick" : "revert"
        await perform("Skip") { try await $0.run([cmd, "--skip"]) }
    }

    // MARK: Commit

    func commit(_ mode: CommitMode) async {
        guard let status else { return }
        var message = commitMessage
        let amend = mode == .amend
        var stageEverything = mode == .all

        if mode == .staged && !status.hasStaged {
            errorMessage = "There are no staged changes to commit."
            return
        }
        if !amend && !stageEverything && !status.hasStaged {
            let unstagedCount = status.changes(in: .unstaged).count + status.changes(in: .untracked).count
            guard unstagedCount > 0 else {
                errorMessage = "There are no changes to commit."
                return
            }
            switch ui.prefs.smartCommit {
            case .some(true): stageEverything = true
            case .some(false):
                errorMessage = "There are no staged changes to commit."
                return
            case .none:
                let choice = await ui.choose("There are no staged changes to commit.",
                                             "Stage all your changes and commit them directly?",
                                             buttons: [ConfirmButton(label: "Yes"), ConfirmButton(label: "Always"), ConfirmButton(label: "Never")])
                switch choice {
                case 0: stageEverything = true
                case 1: stageEverything = true; ui.prefs.smartCommit = true
                case 2: ui.prefs.smartCommit = false; return
                default: return
                }
            }
        }
        if message.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty && !amend {
            guard let typed = await ui.promptText("Commit message", label: "Message", placeholder: "Describe your changes",
                                                  confirm: "Commit") else { return }
            message = typed
        }

        let signoff = mode == .signoff
        let finalMessage = message
        let stageFirst = stageEverything
        let ok = await perform(amend ? "Amend" : "Commit") { client in
            if stageFirst { try await client.stageAll() }
            try await client.commit(message: finalMessage, amend: amend, signoff: signoff)
        }
        guard ok else { return }
        ui.remember(message: finalMessage)
        if commitMessage == message || commitMessage == finalMessage { commitMessage = "" }
        historyCursor = -1
        switch mode {
        case .andPush: await push()
        case .andSync: await sync()
        default: break
        }
    }

    func undoLastCommit() async {
        guard let status, !status.branch.isUnborn else { return }
        guard let message = try? await performValue("Undo Last Commit", { try await $0.undoLastCommit() }) else { return }
        if commitMessage.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty { commitMessage = message }
    }

    /// ↑/↓ in an empty (or recalled) commit box cycles through earlier messages.
    func recallMessage(older: Bool) -> Bool {
        let history = ui.messageHistory
        guard !history.isEmpty else { return false }
        let recalled = historyCursor >= 0 && history.indices.contains(historyCursor) && history[historyCursor] == commitMessage
        guard commitMessage.isEmpty || recalled else { return false }
        let next = older ? historyCursor + 1 : historyCursor - 1
        if next < 0 {
            historyCursor = -1
            commitMessage = ""
            return true
        }
        guard history.indices.contains(next) else { return false }
        historyCursor = next
        commitMessage = history[next]
        return true
    }

    // MARK: Sync

    func fetch(prune: Bool = false, all: Bool = false) async {
        await perform(all ? "Fetch All" : "Fetch") { try await $0.fetch(all: all, prune: prune) }
    }

    func pull(rebase: Bool = false) async {
        guard status?.branch.upstream != nil else {
            await pullFrom()
            return
        }
        await perform(rebase ? "Pull (Rebase)" : "Pull") { try await $0.pull(rebase: rebase) }
    }

    func pullFrom() async {
        if remotes.isEmpty { await loadDetails() }
        guard let pick = await ui.pickRef("Pull from…", refs: remoteBranches) else { return }
        guard case .ref(let ref) = pick, let remote = ref.remoteName else { return }
        let branch = ref.nameWithoutRemote
        await perform("Pull") { try await $0.run(["pull", remote, branch]) }
    }

    func push(mode: PushMode = .normal) async {
        guard let status else { return }
        if status.branch.isDetached {
            errorMessage = "Can't push: HEAD is detached. Create a branch first."
            return
        }
        if status.branch.upstream == nil {
            await publish()
            return
        }
        if mode != .normal {
            guard await ui.confirm("Force push \(status.branch.displayName)?",
                                   mode == .forceWithLease
                                       ? "Uses --force-with-lease: refuses if the remote has commits you haven't fetched."
                                       : "Overwrites the remote branch, discarding any commits that aren't in your branch.",
                                   "Force Push", destructive: true) else { return }
        }
        await perform(mode == .normal ? "Push" : "Force Push") { try await $0.push(mode: mode) }
    }

    func publish() async {
        guard let branch = status?.branch.head else { return }
        if remotes.isEmpty { await loadDetails() }
        var remote: String
        switch remotes.count {
        case 0:
            await publishToGitHub()
            return
        case 1:
            remote = remotes[0].name
        default:
            let names = remotes.map(\.name)
            guard let values = await ui.prompt("Publish Branch", "Choose a remote to publish \"\(branch)\" to.",
                                               fields: [PromptField(label: "Remote", initial: names.contains("origin") ? "origin" : names[0],
                                                                    kind: .choice(names))], confirm: "Publish") else { return }
            remote = values[0]
        }
        let target = remote
        await perform("Publish Branch") { try await $0.push(mode: .normal, remote: target, branch: branch, setUpstream: true) }
    }

    /// Pull, then push if there's anything to push (like VS Code's Sync).
    func sync() async {
        guard let status else { return }
        if status.branch.upstream == nil {
            await publish()
            return
        }
        if ui.prefs.confirmSync {
            guard await ui.confirm("Sync \(status.branch.displayName)?",
                                   "Pulls from and then pushes to \(status.branch.upstream ?? "the upstream").", "Sync") else { return }
        }
        let ok = await perform("Sync") { client in
            try await client.pull(rebase: false)
            let s = try await client.status()
            if s.branch.ahead > 0 { try await client.push(mode: .normal) }
        }
        _ = ok
    }

    // MARK: Branches

    func checkoutPicker() async {
        await loadDetails()
        let candidates = localBranches.filter { !$0.isHead } + remoteBranches + tags
        guard let pick = await ui.pickRef("Checkout branch or tag", refs: candidates, allowCreate: true) else { return }
        switch pick {
        case .create(let name): await createBranch(named: name, from: nil)
        case .ref(let ref): await checkout(ref)
        }
    }

    func checkout(_ ref: GitRef) async {
        switch ref.kind {
        case .local:
            let name = ref.name
            await perform("Checkout") { try await $0.run(["checkout", name]) }
        case .remote:
            let local = ref.nameWithoutRemote
            let full = ref.name
            if localBranches.contains(where: { $0.name == local }) {
                let choice = await ui.choose("A local branch \"\(local)\" already exists.",
                                             "Check out the existing local branch, or the remote commit (detached)?",
                                             buttons: [ConfirmButton(label: "Checkout \(local)"), ConfirmButton(label: "Checkout Detached")])
                switch choice {
                case 0: await perform("Checkout") { try await $0.run(["checkout", local]) }
                case 1: await perform("Checkout") { try await $0.run(["checkout", "--detach", full]) }
                default: return
                }
            } else {
                await perform("Checkout") { try await $0.run(["checkout", "--track", full]) }
            }
        case .tag:
            let name = ref.name
            await perform("Checkout") { try await $0.run(["checkout", "--detach", "refs/tags/" + name]) }
        }
    }

    func checkoutDetached(_ hash: String) async {
        await perform("Checkout") { try await $0.run(["checkout", "--detach", hash]) }
    }

    func createBranchPrompt(from startPoint: String? = nil, startLabel: String? = nil) async {
        let message = startLabel.map { "The new branch starts at \($0)." } ?? "The new branch starts at the current HEAD."
        guard let values = await ui.prompt("Create Branch", message, fields: [
            PromptField(label: "Name", placeholder: "feature/my-change"),
            PromptField(label: "Check out after creating", initial: "true", kind: .toggle),
        ], confirm: "Create") else { return }
        let name = values[0].trimmingCharacters(in: .whitespaces).replacingOccurrences(of: " ", with: "-")
        guard !name.isEmpty else { return }
        await createBranch(named: name, from: startPoint, checkout: values[1] == "true")
    }

    func createBranchFromPicker() async {
        await loadDetails()
        guard let pick = await ui.pickRef("Create branch from…", refs: refs) else { return }
        guard case .ref(let ref) = pick else { return }
        await createBranchPrompt(from: ref.kind == .tag ? "refs/tags/" + ref.name : ref.name, startLabel: ref.name)
    }

    func createBranch(named name: String, from startPoint: String?, checkout: Bool = true) async {
        var args = checkout ? ["checkout", "-b", name] : ["branch", name]
        if let startPoint { args.append(startPoint) }
        if checkout && startPoint != nil && remoteBranches.contains(where: { $0.name == startPoint }) {
            args.insert("--no-track", at: 1)
        }
        let finalArgs = args
        await perform("Create Branch") { try await $0.run(finalArgs) }
    }

    func renameBranch(_ ref: GitRef) async {
        guard let newName = await ui.promptText("Rename Branch", label: "New name", initial: ref.name, confirm: "Rename") else { return }
        let old = ref.name
        await perform("Rename Branch") { try await $0.run(["branch", "-m", old, newName]) }
    }

    func deleteBranch(_ ref: GitRef) async {
        if ref.kind == .remote {
            guard let remote = ref.remoteName else { return }
            let branch = ref.nameWithoutRemote
            guard await ui.confirm("Delete remote branch \(ref.name)?", "This deletes \"\(branch)\" on \(remote) for everyone.",
                                   "Delete", destructive: true) else { return }
            await perform("Delete Remote Branch") { try await $0.run(["push", remote, "--delete", branch]) }
            return
        }
        guard await ui.confirm("Delete branch \(ref.name)?", "", "Delete", destructive: true) else { return }
        let name = ref.name
        let ok = await perform("Delete Branch", silent: true) { try await $0.run(["branch", "-d", name]) }
        if !ok {
            guard await ui.confirm("\"\(name)\" is not fully merged.", "Delete it anyway? Its unmerged commits may be lost.",
                                   "Force Delete", destructive: true) else { return }
            await perform("Delete Branch") { try await $0.run(["branch", "-D", name]) }
        }
    }

    func mergePicker() async {
        await loadDetails()
        let candidates = refs.filter { !$0.isHead }
        guard let pick = await ui.pickRef("Merge into \(currentBranch ?? "HEAD")…", refs: candidates),
              case .ref(let ref) = pick else { return }
        await merge(ref.name)
    }

    func merge(_ refName: String) async {
        await perform("Merge") { try await $0.run(["merge", refName]) }
    }

    func rebasePicker() async {
        await loadDetails()
        let candidates = refs.filter { !$0.isHead && $0.kind != .tag }
        guard let pick = await ui.pickRef("Rebase \(currentBranch ?? "HEAD") onto…", refs: candidates),
              case .ref(let ref) = pick else { return }
        await rebase(onto: ref.name)
    }

    func rebase(onto refName: String) async {
        guard await ui.confirm("Rebase \(currentBranch ?? "HEAD") onto \(refName)?",
                               "Rewrites this branch's commits on top of \(refName).", "Rebase") else { return }
        await perform("Rebase") { try await $0.run(["rebase", refName]) }
    }

    // MARK: Tags

    func createTagPrompt(at target: String? = nil, label: String? = nil) async {
        guard let values = await ui.prompt("Create Tag", "Tags \(label ?? "the current HEAD").", fields: [
            PromptField(label: "Name", placeholder: "v1.0.0"),
            PromptField(label: "Message", placeholder: "Optional; makes an annotated tag"),
        ], confirm: "Create") else { return }
        let name = values[0].trimmingCharacters(in: .whitespaces)
        guard !name.isEmpty else { return }
        let message = values[1].trimmingCharacters(in: .whitespacesAndNewlines)
        var args = ["tag"]
        if !message.isEmpty { args += ["-a", "-m", message] }
        args.append(name)
        if let target { args.append(target) }
        let finalArgs = args
        await perform("Create Tag") { try await $0.run(finalArgs) }
    }

    func deleteTag(_ name: String) async {
        guard await ui.confirm("Delete tag \(name)?", "Deletes the local tag only.", "Delete", destructive: true) else { return }
        await perform("Delete Tag") { try await $0.run(["tag", "-d", name]) }
    }

    func pushTag(_ name: String) async {
        guard let remote = await chooseRemote(purpose: "Push tag \(name) to") else { return }
        await perform("Push Tag") { try await $0.run(["push", remote, "refs/tags/" + name]) }
    }

    func pushAllTags() async {
        guard let remote = await chooseRemote(purpose: "Push all tags to") else { return }
        await perform("Push Tags") { try await $0.run(["push", remote, "--tags"]) }
    }

    private func chooseRemote(purpose: String) async -> String? {
        if remotes.isEmpty { await loadDetails() }
        let names = remotes.map(\.name)
        if names.isEmpty { errorMessage = "This repository has no remotes."; return nil }
        if names.count == 1 { return names[0] }
        let values = await ui.prompt(purpose + "…", fields: [PromptField(label: "Remote", initial: names.contains("origin") ? "origin" : names[0],
                                                                          kind: .choice(names))])
        return values?[0]
    }

    // MARK: Remotes

    func addRemotePrompt() async {
        guard let values = await ui.prompt("Add Remote", fields: [
            PromptField(label: "Name", placeholder: "origin", initial: remotes.isEmpty ? "origin" : ""),
            PromptField(label: "URL", placeholder: "git@github.com:you/repo.git"),
            PromptField(label: "Fetch after adding", initial: "true", kind: .toggle),
        ], confirm: "Add") else { return }
        let name = values[0].trimmingCharacters(in: .whitespaces)
        let url = values[1].trimmingCharacters(in: .whitespaces)
        guard !name.isEmpty, !url.isEmpty else { return }
        let fetch = values[2] == "true"
        await perform("Add Remote") { client in
            try await client.run(["remote", "add", name, url])
            if fetch { try await client.fetch(remote: name) }
        }
    }

    func removeRemote(_ name: String) async {
        guard await ui.confirm("Remove remote \(name)?", "Its remote-tracking branches are deleted too.", "Remove", destructive: true) else { return }
        await perform("Remove Remote") { try await $0.run(["remote", "remove", name]) }
    }

    // MARK: Stash

    func stash(includeUntracked: Bool = false, stagedOnly: Bool = false) async {
        guard let message = await ui.prompt(stagedOnly ? "Stash Staged Changes" : "Stash",
                                             fields: [PromptField(label: "Message", placeholder: "Optional")], confirm: "Stash") else { return }
        var args = ["stash", "push"]
        if includeUntracked { args.append("--include-untracked") }
        if stagedOnly { args.append("--staged") }
        let m = message[0].trimmingCharacters(in: .whitespacesAndNewlines)
        if !m.isEmpty { args += ["-m", m] }
        let finalArgs = args
        await perform("Stash") { try await $0.run(finalArgs) }
    }

    func applyStash(_ stash: Stash, pop: Bool) async {
        let ref = stash.ref
        await perform(pop ? "Pop Stash" : "Apply Stash") { try await $0.run(["stash", pop ? "pop" : "apply", "--index", ref]) }
    }

    func dropStash(_ stash: Stash) async {
        guard await ui.confirm("Drop \(stash.ref)?", stash.message, "Drop", destructive: true) else { return }
        let ref = stash.ref
        await perform("Drop Stash") { try await $0.run(["stash", "drop", ref]) }
    }

    // MARK: Worktrees

    func addWorktreePrompt() async {
        await loadDetails()
        let parent = (path as NSString).deletingLastPathComponent
        let branchNames = localBranches.map(\.name) + remoteBranches.map(\.name)
        guard let values = await ui.prompt("New Worktree", "Creates a separate working folder for another branch.", fields: [
            PromptField(label: "New branch", placeholder: "feature/x (leave empty to use an existing branch)"),
            PromptField(label: "Existing branch / start point", placeholder: currentBranch ?? "HEAD", initial: "",
                        kind: .text),
            PromptField(label: "Folder", placeholder: parent + "/\(name)-worktree", initial: "", kind: .path),
        ], confirm: "Create") else { return }
        let newBranch = values[0].trimmingCharacters(in: .whitespaces).replacingOccurrences(of: " ", with: "-")
        let base = values[1].trimmingCharacters(in: .whitespaces)
        if !base.isEmpty && !branchNames.contains(base) && newBranch.isEmpty {
            // Allow any commit-ish; git validates it.
        }
        var folder = values[2].trimmingCharacters(in: .whitespaces)
        if folder.isEmpty {
            let suffix = (newBranch.isEmpty ? (base.isEmpty ? "worktree" : base) : newBranch).replacingOccurrences(of: "/", with: "-")
            folder = parent + "/\(name)-\(suffix)"
        }
        folder = (folder as NSString).expandingTildeInPath
        var args = ["worktree", "add"]
        if !newBranch.isEmpty { args += ["-b", newBranch] }
        args.append(folder)
        if !base.isEmpty { args.append(base) }
        let finalArgs = args
        let ok = await perform("Add Worktree") { try await $0.run(finalArgs) }
        guard ok else { return }
        if let repo = await ui.addRepository(path: folder, root: rootPath) {
            ui.closedRepos.remove(repo.id)
        }
    }

    func removeWorktree(_ wt: Worktree) async {
        guard !wt.isMain else { return }
        let choice = await ui.choose("Remove worktree \((wt.path as NSString).lastPathComponent)?",
                                     "Deletes the folder \(wt.path). Its branch is kept.",
                                     buttons: [ConfirmButton(label: "Remove", destructive: true),
                                               ConfirmButton(label: "Force Remove (discard changes)", destructive: true)])
        guard let choice else { return }
        let path = wt.path
        await perform("Remove Worktree") { client in
            try await client.run(choice == 1 ? ["worktree", "remove", "--force", path] : ["worktree", "remove", path])
        }
        await ui.rescan()
    }

    func pruneWorktrees() async {
        await perform("Prune Worktrees") { try await $0.run(["worktree", "prune"]) }
    }

    // MARK: History actions

    func cherryPick(_ commit: Commit) async {
        guard await ui.confirm("Cherry-pick \(commit.shortHash)?", commit.subject, "Cherry-pick") else { return }
        let args = commit.parents.count > 1 ? ["cherry-pick", "-m", "1", commit.hash] : ["cherry-pick", commit.hash]
        await perform("Cherry-pick") { try await $0.run(args) }
    }

    func revert(_ commit: Commit) async {
        guard await ui.confirm("Revert \(commit.shortHash)?", "Creates a new commit that undoes \"\(commit.subject)\".", "Revert") else { return }
        let args = commit.parents.count > 1 ? ["revert", "--no-edit", "-m", "1", commit.hash] : ["revert", "--no-edit", commit.hash]
        await perform("Revert") { try await $0.run(args) }
    }

    func reset(to commit: Commit) async {
        let choice = await ui.choose("Reset \(currentBranch ?? "HEAD") to \(commit.shortHash)?",
                                     "Soft keeps changes staged, Mixed keeps them unstaged, Hard discards them.",
                                     buttons: [ConfirmButton(label: "Soft"), ConfirmButton(label: "Mixed"),
                                               ConfirmButton(label: "Hard (discard changes)", destructive: true)])
        guard let choice else { return }
        let mode = ["--soft", "--mixed", "--hard"][choice]
        if choice == 2 {
            guard await ui.confirm("Discard all uncommitted changes?", "A hard reset can't be undone.", "Reset Hard", destructive: true) else { return }
        }
        let hash = commit.hash
        await perform("Reset") { try await $0.run(["reset", mode, hash]) }
    }
}

enum LineAction { case stage, unstage, discard }
enum ConflictSide { case ours, theirs, marked }
