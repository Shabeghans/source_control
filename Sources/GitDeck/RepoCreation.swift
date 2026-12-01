import AppKit
import GitDeckCore

private let visibilityChoices = ["Private GitHub repository", "Public GitHub repository", "Local only (no GitHub)"]

extension AppState {
    /// Like VS Code's "Initialize Repository" + "Publish to GitHub": git init, an optional first commit,
    /// and optionally a private or public GitHub repository created with the logged-in `gh` account.
    func initializeRepository(folder suggested: String? = nil, startIn: String? = nil) async {
        let git: Git
        if let existing = self.git { git = existing } else { git = await model.gitRunner() }

        var folder: String
        if let suggested {
            folder = suggested
        } else {
            let panel = NSOpenPanel()
            panel.canChooseDirectories = true
            panel.canChooseFiles = false
            panel.canCreateDirectories = true
            panel.prompt = "Choose"
            panel.message = "Choose the folder to turn into a git repository"
            if let start = startIn ?? roots.first { panel.directoryURL = URL(fileURLWithPath: start) }
            guard panel.runModal() == .OK, let url = panel.url else { return }
            folder = url.path
        }
        folder = canonicalPath(folder)
        let folderName = (folder as NSString).lastPathComponent

        if FileManager.default.fileExists(atPath: folder + "/.git") {
            await showMessage("\(folderName) is already a git repository.", "")
            return
        }
        // Inside another repository? Allowed (nested repo), but worth confirming.
        if let parent = try? await GitRepoClient(git: git, path: folder).run(["rev-parse", "--show-toplevel"], readOnly: true).stdout
            .trimmingCharacters(in: .whitespacesAndNewlines), !parent.isEmpty {
            guard await confirm("\(folderName) is inside the repository \((parent as NSString).lastPathComponent).",
                                "Create a separate repository inside it anyway? The outer repository will see it as an untracked folder.",
                                "Create Nested Repository") else { return }
        }

        guard let values = await prompt("Initialize Repository",
                                        "Creates a git repository in \((folder as NSString).abbreviatingWithTildeInPath). "
                                            + "GitHub repositories are created with the GitHub CLI using the account you're logged in to.",
                                        fields: [
                                            PromptField(label: "Publish", initial: visibilityChoices[0], kind: .choice(visibilityChoices)),
                                            PromptField(label: "GitHub name", placeholder: "repo or owner/repo", initial: GitHub.sanitize(folderName)),
                                            PromptField(label: "Description", placeholder: "Optional"),
                                            PromptField(label: "Commit all files as \"Initial commit\"", initial: "true", kind: .toggle),
                                        ], confirm: "Create") else { return }
        let publish = values[0] != visibilityChoices[2]
        let isPrivate = values[0] == visibilityChoices[0]
        let name = values[1].trimmingCharacters(in: .whitespaces)
        let description = values[2].trimmingCharacters(in: .whitespacesAndNewlines)
        let makeCommit = values[3] == "true"
        if publish && name.isEmpty {
            await showMessage("Enter a name for the GitHub repository.", "")
            return
        }

        busyLabel = "Initializing \(folderName)…"
        defer { busyLabel = nil }
        let client = GitRepoClient(git: git, path: folder)
        do {
            // Check GitHub first so a missing login doesn't leave a half-finished setup.
            if publish { _ = try await GitHub.ready(git, in: folder) }
            try await client.run(["init"])
            var committed = false
            if makeCommit {
                try await client.run(["add", "-A"])
                let staged = try await client.run(["diff", "--cached", "--name-only", "-z"], readOnly: true).stdout
                    .split(separator: "\0").map(String.init)
                let risky = staged.filter(looksLikeSecret)
                var proceed = true
                if !risky.isEmpty {
                    let list = risky.prefix(12).joined(separator: "\n") + (risky.count > 12 ? "\n…and \(risky.count - 12) more" : "")
                    proceed = await confirm("Some files look like secrets",
                                            "\(list)\n\nThey'll be committed\(publish ? " and pushed to GitHub" : ""). "
                                                + "To leave them out, cancel, add them to .gitignore, and commit from the Changes tab.",
                                            publish ? "Commit and Push Anyway" : "Commit Anyway", destructive: true)
                }
                if proceed {
                    try await client.run(["commit", "-m", "Initial commit"] + (staged.isEmpty ? ["--allow-empty"] : []))
                    committed = true
                } else {
                    await addInitializedRepository(folder)
                    await showMessage("Repository initialized, nothing committed.",
                                      "Your files are staged. \(publish ? "It wasn't published to GitHub. " : "")"
                                          + "Unstage the secret files, add them to .gitignore, then commit\(publish ? " and use Publish to GitHub" : "").")
                    return
                }
            }
            if publish {
                try await GitHub.createRepository(git, folder: folder, name: name, isPrivate: isPrivate, description: description,
                                                  push: committed)
            }
            await addInitializedRepository(folder)
        } catch {
            await addInitializedRepository(folder)
            await showMessage("Couldn't finish setting up \(folderName).", error.localizedDescription)
        }
    }

    /// Shows the new repository in this window, adding its folder as a root if it's outside the open ones.
    private func addInitializedRepository(_ folder: String) async {
        guard FileManager.default.fileExists(atPath: folder + "/.git") else { return }
        if let root = roots.first(where: { folder == $0 || folder.hasPrefix($0 + "/") }) {
            if let repo = await addRepository(path: folder, root: root) {
                closedRepos.remove(repo.id)
                selectedID = repo.id
            }
        } else {
            roots.append(folder)
            await rescan()
            selectedID = repos[folder]?.id ?? selectedID
        }
        detailTab = .changes
    }
}

extension Repository {
    /// Creates a GitHub repository for this one (private or public), adds it as `origin`, and pushes.
    func publishToGitHub() async {
        guard let ui = app else { return }
        if remotes.isEmpty { await loadDetails() }
        if remotes.contains(where: { $0.name == "origin" }) {
            await ui.showMessage("This repository already has a remote named origin.", "Use Push or Publish Branch instead.")
            return
        }
        guard let values = await ui.prompt("Publish to GitHub",
                                           "Creates a GitHub repository with the GitHub CLI, using the account you're logged in to, "
                                               + "and pushes \(currentBranch ?? "the current branch").",
                                           fields: [
                                               PromptField(label: "Visibility", initial: "Private", kind: .choice(["Private", "Public"])),
                                               PromptField(label: "Name", placeholder: "repo or owner/repo", initial: GitHub.sanitize(name)),
                                               PromptField(label: "Description", placeholder: "Optional"),
                                           ], confirm: "Publish") else { return }
        let repoName = values[1].trimmingCharacters(in: .whitespaces)
        guard !repoName.isEmpty else { return }
        let isPrivate = values[0] == "Private"
        let description = values[2].trimmingCharacters(in: .whitespacesAndNewlines)
        let hasCommits = !(status?.branch.isUnborn ?? true)
        let folder = path
        await perform("Publish to GitHub") { client in
            try await GitHub.createRepository(client.git, folder: folder, name: repoName, isPrivate: isPrivate,
                                              description: description, push: hasCommits)
        }
        await loadDetails()
    }
}
