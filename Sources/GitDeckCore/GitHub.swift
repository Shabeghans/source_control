import Foundation

/// Creating GitHub repositories with the GitHub CLI (`gh`), using whatever account it's logged in to.
public enum GitHub {
    public static let notInstalled = "The GitHub CLI (gh) isn't installed. Install it with `brew install gh`, then run `gh auth login` in Terminal."
    public static let notLoggedIn = "The GitHub CLI isn't logged in. Run `gh auth login` in Terminal, then try again."

    /// Returns the path to `gh` once it's confirmed to be logged in.
    public static func ready(_ git: Git, in directory: String) async throws -> String {
        guard let gh = ShellEnvironment.findExecutable("gh", in: git.environment) else {
            throw GitError(args: ["gh"], exitCode: 1, stderr: notInstalled, stdout: "")
        }
        let status = try await git.runProgram(gh, ["auth", "status"], in: directory, extraEnvironment: env, allowedExitCodes: [0, 1])
        if status.exitCode != 0 { throw GitError(args: ["gh"], exitCode: 1, stderr: notLoggedIn, stdout: "") }
        return gh
    }

    /// Creates the GitHub repo, adds it as `origin`, and pushes when `push` is set (needs at least one commit).
    public static func createRepository(_ git: Git, folder: String, name: String, isPrivate: Bool, description: String,
                                 push: Bool) async throws {
        let gh = try await ready(git, in: folder)
        var args = ["repo", "create", name, isPrivate ? "--private" : "--public", "--source", folder, "--remote", "origin"]
        if !description.isEmpty { args += ["--description", description] }
        if push { args.append("--push") }
        try await git.runProgram(gh, args, in: folder, extraEnvironment: env)
    }

    private static let env = ["GH_PROMPT_DISABLED": "1", "NO_COLOR": "1", "GH_NO_UPDATE_NOTIFIER": "1"]

    /// Repository names GitHub accepts: letters, digits, '-', '_' and '.'.
    public static func sanitize(_ name: String) -> String {
        let allowed = CharacterSet.alphanumerics.union(CharacterSet(charactersIn: "-_."))
        let mapped = name.unicodeScalars.map { allowed.contains($0) && $0.isASCII ? Character($0) : "-" }
        return String(mapped).trimmingCharacters(in: CharacterSet(charactersIn: "-"))
    }
}

/// Files that are usually secrets and shouldn't be committed by accident.
public func looksLikeSecret(_ path: String) -> Bool {
    let name = (path as NSString).lastPathComponent.lowercased()
    if name == ".env" || (name.hasPrefix(".env.") && !["example", "sample", "template", "dist"].contains(where: { name.hasSuffix($0) })) {
        return true
    }
    if ["id_rsa", "id_ed25519", "id_ecdsa", "credentials.json", ".npmrc", ".pypirc", ".netrc", "secrets.json", "secrets.yml",
        "secrets.yaml"].contains(name) { return true }
    if name.hasPrefix("service-account") && name.hasSuffix(".json") { return true }
    return [".pem", ".key", ".p12", ".pfx", ".keystore", ".jks", ".ppk"].contains { name.hasSuffix($0) }
}

