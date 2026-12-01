import Foundation

public struct ScanOptions: Sendable {
    public var depth: Int
    public var skipFolders: Set<String>
    public var skipHidden: Bool

    public init(depth: Int = 3, skipFolders: Set<String> = ScanOptions.defaultSkipFolders, skipHidden: Bool = true) {
        self.depth = depth
        self.skipFolders = skipFolders
        self.skipHidden = skipHidden
    }

    public static let defaultSkipFolders: Set<String> = [
        "node_modules", ".build", "Pods", "venv", ".venv", "DerivedData", "target", "dist", "build",
        "__pycache__", "vendor", "Carthage",
    ]
}

/// Breadth-first search for git repositories under a folder.
public enum RepoScanner {
    /// Returns the paths of folders containing a `.git` directory or file. The root is level 0;
    /// folders down to `depth` levels below it are checked.
    public static func scan(root: String, options: ScanOptions) -> [String] {
        let root = canonicalPath(root)
        let fm = FileManager.default
        var found: [String] = []
        var queue: [(String, Int)] = [(root, 0)]
        var head = 0
        let keys: [URLResourceKey] = [.isDirectoryKey, .isSymbolicLinkKey]

        while head < queue.count {
            let (dir, level) = queue[head]
            head += 1
            if fm.fileExists(atPath: dir + "/.git") { found.append(dir) }
            guard level < options.depth else { continue }
            guard let children = try? fm.contentsOfDirectory(at: URL(fileURLWithPath: dir), includingPropertiesForKeys: keys,
                                                             options: []) else { continue }
            for child in children.sorted(by: { $0.lastPathComponent.localizedStandardCompare($1.lastPathComponent) == .orderedAscending }) {
                let name = child.lastPathComponent
                if name == ".git" { continue }
                if options.skipHidden && name.hasPrefix(".") { continue }
                if options.skipFolders.contains(name) { continue }
                guard let values = try? child.resourceValues(forKeys: Set(keys)),
                      values.isDirectory == true, values.isSymbolicLink != true else { continue }
                if name.hasSuffix(".app") || name.hasSuffix(".xcassets") || name.hasSuffix(".bundle") { continue }
                queue.append((child.path, level + 1))
            }
        }
        return found
    }
}

/// Canonical path via realpath(3): resolves symlinks including /var → /private/var, which matches
/// what git (`--show-toplevel`), FSEvents and directory listings report.
public func canonicalPath(_ path: String) -> String {
    guard let resolved = realpath(path, nil) else { return (path as NSString).standardizingPath }
    defer { free(resolved) }
    return String(cString: resolved)
}
