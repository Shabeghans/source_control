import Foundation

/// Apps launched from Finder/Dock don't inherit the user's shell PATH, so hooks (husky + nvm),
/// git-lfs, gpg and ssh-agent would break. Read the login shell's environment once at launch.
public enum ShellEnvironment {
    private static let marker = "__GITDECK_ENV_BEGIN__"

    public static func capture(timeout: TimeInterval = 6) -> [String: String] {
        var env = ProcessInfo.processInfo.environment
        let shell = env["SHELL"].flatMap { $0.isEmpty ? nil : $0 } ?? "/bin/zsh"

        let p = Process()
        p.executableURL = URL(fileURLWithPath: shell)
        p.arguments = ["-l", "-i", "-c", "printf '\\n\(marker)\\n'; /usr/bin/env -0"]
        let out = Pipe()
        p.standardOutput = out
        p.standardError = FileHandle.nullDevice
        p.standardInput = FileHandle.nullDevice
        if (try? p.run()) != nil {
            let deadline = DispatchTime.now() + timeout
            DispatchQueue.global().asyncAfter(deadline: deadline) { if p.isRunning { p.terminate() } }
            let data = out.fileHandleForReading.readDataToEndOfFile()
            p.waitUntilExit()
            let text = String(decoding: data, as: UTF8.self)
            if let range = text.range(of: marker + "\n") {
                for entry in text[range.upperBound...].split(separator: "\0") {
                    guard let eq = entry.firstIndex(of: "=") else { continue }
                    let key = String(entry[..<eq])
                    if key.isEmpty || key.contains("\n") { continue }
                    env[key] = String(entry[entry.index(after: eq)...])
                }
            }
        }
        // Shell-specific variables that make no sense for child processes.
        for key in ["SHLVL", "_", "OLDPWD", "PWD", "TERM_SESSION_ID"] { env.removeValue(forKey: key) }

        var path = (env["PATH"] ?? "").split(separator: ":").map(String.init)
        for extra in ["/opt/homebrew/bin", "/usr/local/bin", "/usr/bin", "/bin", "/usr/sbin", "/sbin"] where !path.contains(extra) {
            path.append(extra)
        }
        env["PATH"] = path.joined(separator: ":")
        return env
    }

    public static func findExecutable(_ name: String, in env: [String: String]) -> String? {
        for dir in (env["PATH"] ?? "").split(separator: ":") {
            let candidate = "\(dir)/\(name)"
            if FileManager.default.isExecutableFile(atPath: candidate) { return candidate }
        }
        return nil
    }
}
