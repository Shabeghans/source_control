# Source Control

A native macOS app (Apple Silicon) that does one thing: source control for many git repositories at once.
It covers what VS Code's Source Control view does, and is built to stay fast and correct with dozens of repos.

## Build

Requires Xcode (Swift 6), macOS 14+.

```sh
./scripts/build.sh            # builds "build/Source Control.app" (arm64, release)
./scripts/build.sh --install  # also installs to /Applications
swift test                    # parser, patch, scanner and live-git tests
```

## Using it

- **File > New Window (⌘N)** opens another window with its own folders. Every open window, and what it had open, comes back at the next launch.
- **File > Initialize Repository…** (or the button shown for a folder with no repos) runs `git init`, can commit everything as "Initial commit", and can create a **private or public GitHub repository** with the GitHub CLI (`gh`), using the account you're logged in to. It warns before committing files that look like secrets (`.env`, keys, credentials). **Publish to GitHub…** does the same for an existing repo without a remote.
- **File > Open Folder (⌘O)** scans a folder for repos, 3 levels deep by default (Settings to change it). **Add Folder (⇧⌘O)** adds another root.
- The sidebar shows every repo: branch, ↓↑ against upstream, change count, MERGE/REBASE state. Linked worktrees sit under their repo.
- **Close Repository (⌘⌫ or right-click)** hides a repo. It stays hidden through rescans; reopen it from **Closed** at the bottom of the sidebar.
- **Changes**: stage/unstage/discard files (hover buttons, right-click, Space, or double-click to open). Click a file for its diff. In the diff, click lines (⇧/⌘-click to extend) and **Stage Lines / Unstage Lines / Discard Lines**, or use the per-hunk buttons.
- **Commit** with ⌘↩. The arrow menu has Commit Staged/All, Amend, Signed Off, Commit & Push, Commit & Sync, Undo Last Commit. ↑ in an empty message box recalls earlier messages.
- **Graph**: current branch (HEAD + upstream) or all branches. Right-click a commit to checkout, branch, tag, cherry-pick, revert or reset.
- **Branches, Stashes, Worktrees** tabs, plus the **⋯** menu in the header for everything else (pull rebase, force push, fetch prune, merge, rebase, tags, remotes).
- **Settings (⌘,)**: theme (Dark by default, Light, or Match System), scan depth, skipped folders, background fetch.
- **Window > Git Output (⇧⌘U)** shows every git command the app ran, with output and exit codes.

### Shortcuts

| | |
|---|---|
| ⌘K | Filter repositories |
| ⌘1…9, ⌥⌘↑/↓ | Jump to repository |
| ⌥⌘1…5 | Changes / Graph / Branches / Stashes / Worktrees |
| ⌘↩, ⇧⌘↩ | Commit, Commit All |
| ⇧⌘F / ⇧⌘L / ⇧⌘P / ⇧⌘Y | Fetch / Pull / Push / Sync |
| ⌘B, ⇧⌘B | Checkout branch, Create branch |
| ⌘R, ⌥⌘R, ⇧⌘R | Refresh, Refresh all, Rescan folders |

## How it stays fast and consistent with many repos

- Runs the `git` CLI, like VS Code, with the PATH from your login shell, so hooks (husky/nvm), git-lfs, gpg and ssh-agent work.
- At most 6 git processes run at once across all repos.
- Each repo has a serial queue for commands that change it, so the app's own commands never collide on `index.lock`.
- Status refreshes are coalesced (one running, one queued), and the UI only updates when the parsed result changed.
- Read-only commands use `GIT_OPTIONAL_LOCKS=0`, so refreshing never writes to `.git` and never triggers its own file events.
- One FSEvents stream covers all folders. Changes are routed to the owning repo (nested repos and worktrees included). `.git/objects`, `logs`, lock files and `node_modules` are ignored. Updates appear within about half a second.
- Only the selected repo loads branches, stashes, worktrees and history. Every other repo costs one `git status` per change.
- Background fetch runs every 3 minutes for repos with an upstream (Settings). It uses ssh BatchMode so it never prompts.
- `GIT_TERMINAL_PROMPT=0` makes a missing credential fail with an error instead of hanging.

## Not in v1

- A 3-way merge editor. Conflicts offer Accept Ours / Accept Theirs / Mark Resolved / Open in your editor.
- Syntax highlighting in diffs.
- Untracked files inside a stash aren't listed in the stash view.

## Layout

- `Sources/GitDeckCore/`: git runner, parsers, patch builder, graph lanes, scanner, FSEvents watcher (no UI; unit tested)
- `Sources/GitDeck/`: SwiftUI app, with state in `AppState.swift`/`Repository.swift` and commands in `RepositoryCommands.swift`
- `scripts/make_fixtures.sh <dir>`: builds ~40 test repos (dirty files, branches, merges, worktrees, a bare remote, a conflict)

App state lives in `~/Library/Application Support/Source Control/state.json`. For testing, `GITDECK_STATE_FILE=<path>` points it elsewhere and `GITDECK_DEBUG="repo=app-2;tab=graph;commit=first"` drives the selection at launch.
