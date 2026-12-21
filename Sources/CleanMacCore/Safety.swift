import Foundation

public enum SafetyError: LocalizedError, Equatable {
    case protectedPath(String)

    public var errorDescription: String? {
        switch self {
        case .protectedPath(let path): return L("受保護的路徑，已拒絕處理：%@", path)
        }
    }
}

/// The single gate every delete goes through. It allow-lists where deletion may
/// happen, then refuses folders whose removal would damage the account.
public struct PathGuard: Sendable {
    public let home: String
    private let systemRoot: URL

    /// Folders in /Library whose direct children may be removed with an administrator password.
    static let launchFolders = ["LaunchAgents", "LaunchDaemons"]
    static let systemFolders = ["Application Support", "Caches", "Logs", "Preferences", "PrivilegedHelperTools"] + launchFolders

    /// Crash and diagnostic reports: only the report files, never the folders macOS keeps beside them.
    static let reportFolder = "Logs/DiagnosticReports"

    /// The folder itself may not be removed, though items inside it may.
    private static let keepFolder = [
        "Applications", "Desktop", "Documents", "Downloads", "Library", "Movies", "Music", "Pictures", "Public",
        ".Trash", "Library/Application Support", "Library/Caches", "Library/CloudStorage", "Library/Containers",
        "Library/Group Containers", "Library/LaunchAgents", "Library/Logs", "Library/Mobile Documents",
        "Library/Preferences", "Library/Developer",
    ]

    /// Neither the folder nor anything inside it may be removed.
    private static let neverTouch = [
        ".ssh", ".gnupg", "Library/Keychains", "Library/Mail", "Library/Messages", "Library/Accounts",
    ]

    public init(
        home: URL = FileManager.default.homeDirectoryForCurrentUser,
        systemRoot: URL = URL(fileURLWithPath: "/Library")
    ) {
        self.home = Self.canonical(home)
        self.systemRoot = systemRoot
    }

    /// Kept apart from `check` so only items marked as system items, which need a password, reach these paths.
    /// Allows direct children of `systemFolders` and report files only, and nothing in Apple's namespace.
    public func checkSystemItem(_ url: URL) throws {
        let reject = SafetyError.protectedPath(url.path)
        if url.path.split(separator: "/").contains("..") { throw reject }
        let name = url.lastPathComponent.lowercased()
        if name.hasPrefix("com.apple.") { throw reject }
        let parent = Self.canonical(url.deletingLastPathComponent()).lowercased()
        if Self.canonical(systemRoot.appendingPathComponent(Self.reportFolder)).lowercased() == parent, !url.pathExtension.isEmpty { return }
        guard let folder = Self.systemFolders.first(where: {
            Self.canonical(systemRoot.appendingPathComponent($0)).lowercased() == parent
        }) else { throw reject }
        if Self.launchFolders.contains(folder), !name.hasSuffix(".plist") { throw reject }
    }

    public func check(_ url: URL) throws {
        // The OS resolves "link/.." through the link, unlike a lexical cleanup, so the path
        // checked here could differ from the one acted on. No scan produces "..", so refuse it.
        if url.path.split(separator: "/").contains("..") { throw SafetyError.protectedPath(url.path) }
        let path = Self.canonical(url)
        let lower = path.lowercased()
        let reject = SafetyError.protectedPath(url.path)
        let homeLower = home.lowercased()

        if lower.hasPrefix(homeLower + "/") {
            for rel in Self.neverTouch {
                let protected = homeLower + "/" + rel.lowercased()
                if lower == protected || lower.hasPrefix(protected + "/") { throw reject }
            }
            // Rejecting an ancestor of a protected folder also covers e.g. ~/Library/Developer's parents.
            for rel in Self.keepFolder + Self.neverTouch {
                let protected = homeLower + "/" + rel.lowercased()
                if lower == protected || protected.hasPrefix(lower + "/") { throw reject }
            }
            return
        }

        // Outside home only three narrow shapes are allowed.
        if lower.hasPrefix("/applications/"), lower.hasSuffix(".app") { return }
        if lower.hasPrefix("/library/launchagents/") || lower.hasPrefix("/library/launchdaemons/"),
           lower.hasSuffix(".plist") { return }
        let parts = lower.split(separator: "/")
        if parts.first == "volumes", parts.count >= 3 { return }
        throw reject
    }

    /// Resolves symlinks in the parent only: a symlink being removed is the link, not its target.
    static func canonical(_ url: URL) -> String {
        let standard = url.standardizedFileURL
        guard standard.path != "/" else { return "/" }
        // An unknown location gets a path that no rule allows and that never equals another one.
        let resolved = resolvingLinks(standard.deletingLastPathComponent().path) ?? "/unresolvable/\(UUID().uuidString)"
        let parent = URL(fileURLWithPath: resolved, isDirectory: true)
        let joined = parent.appendingPathComponent(standard.lastPathComponent).path
        return joined.hasSuffix("/") && joined != "/" ? String(joined.dropLast()) : joined
    }

    /// Follows every symlink, one component at a time. Foundation's `resolvingSymlinksInPath` resolves nothing
    /// at all when any part of the path is missing, which would let "/Volumes/<boot drive>/…" pass as an
    /// external disk. Returns nil when a component can't be examined or the links loop.
    static func resolvingLinks(_ path: String) -> String? {
        var pending = Array(path.split(separator: "/").map(String.init).reversed())
        var resolved: [String] = []
        var linksLeft = 40
        while let part = pending.popLast() {
            if part == "." { continue }
            if part == ".." { _ = resolved.popLast(); continue }
            let candidate = "/" + (resolved + [part]).joined(separator: "/")
            var info = stat()
            guard lstat(candidate, &info) == 0 else {
                guard errno == ENOENT || errno == ENOTDIR else { return nil }
                resolved.append(part) // missing, so it can't be a link
                continue
            }
            guard info.st_mode & S_IFMT == S_IFLNK else { resolved.append(part); continue }
            linksLeft -= 1
            guard linksLeft >= 0, let target = try? FileManager.default.destinationOfSymbolicLink(atPath: candidate) else { return nil }
            if target.hasPrefix("/") { resolved = [] }
            pending += target.split(separator: "/").map(String.init).reversed()
        }
        // Same short form as Foundation: /var, /tmp and /etc are links into /private.
        if resolved.count > 1, resolved[0] == "private", ["var", "tmp", "etc"].contains(resolved[1]) { resolved.removeFirst() }
        return "/" + resolved.joined(separator: "/")
    }
}

public struct CleanResult: Sendable {
    public var count = 0
    public var bytes: Int64 = 0
    public var trashedURLs: [URL] = []
    /// Original paths of everything that is gone now, so other result lists can drop them.
    public var removedPaths: [String] = []
    public var failures: [Failure] = []

    public struct Failure: Sendable, Identifiable {
        public var id: String { path }
        public let path: String
        public let message: String
    }

    public init() {}

    public mutating func merge(_ other: CleanResult) {
        count += other.count
        bytes += other.bytes
        trashedURLs += other.trashedURLs
        removedPaths += other.removedPaths
        failures += other.failures
    }
}

public struct Cleaner: Sendable {
    public let pathGuard: PathGuard
    public let home: URL
    /// Where root parks items on their way to the Trash. Only root can write to it or its parents,
    /// so nothing can be swapped in while an item passes through.
    let stagingFolder: URL

    public init(
        home: URL = FileManager.default.homeDirectoryForCurrentUser,
        systemRoot: URL = URL(fileURLWithPath: "/Library")
    ) {
        self.home = home
        self.pathGuard = PathGuard(home: home, systemRoot: systemRoot)
        stagingFolder = systemRoot.appendingPathComponent("Application Support/CleanMac/Staging")
    }

    /// The physical path with every symlink resolved, as `pwd -P` prints it. nil when it doesn't exist.
    static func physicalPath(_ path: String) -> String? {
        guard let resolved = realpath(path, nil) else { return nil }
        defer { free(resolved) }
        return String(cString: resolved)
    }

    /// Items root may move: system leftovers, and app bundles under /Applications that the user can't
    /// remove alone. Nothing in the home folder, whose folders the user's own processes could swap.
    func isAllowedAsAdmin(_ url: URL) -> Bool {
        if (try? pathGuard.checkSystemItem(url)) != nil { return true }
        let path = PathGuard.canonical(url).lowercased()
        return path.hasPrefix("/applications/") && path.hasSuffix(".app") && (try? pathGuard.check(url)) != nil
    }

    /// Removes an app and its chosen leftovers. Everything needing a password goes first, so
    /// cancelling the prompt returns nil with nothing removed.
    public func uninstall(
        app: (url: URL, size: Int64),
        leftovers: [LeftoverItem],
        runAsAdmin: (String) -> Shell.Output = Shell.runAsAdmin
    ) -> CleanResult? {
        var adminItems = leftovers.filter(\.isSystem).map { (url: $0.url, size: $0.size) }
        var userItems = leftovers.filter { !$0.isSystem }.map { (url: $0.url, size: $0.size) }
        // Installer packages can leave an app owned by root.
        if FileManager.default.isWritableFile(atPath: app.url.path) {
            userItems.insert(app, at: 0)
        } else {
            adminItems.insert(app, at: 0)
        }

        var result = CleanResult()
        if !adminItems.isEmpty {
            guard let moved = moveToTrashAsAdmin(adminItems, run: runAsAdmin) else { return nil }
            result.merge(moved)
        }
        stopUserJobs(userItems.map(\.url))
        result.merge(moveToTrash(userItems))
        return result
    }

    /// One command, so there is one password prompt. Items stay owned by root in the Trash so
    /// they still work if put back. Returns nil when the prompt is cancelled.
    ///
    /// Root never follows a path the user could change while the prompt is open. It enters each source
    /// folder with `cd -P` and checks the physical path it landed in, then moves the item by its bare name
    /// into a root-only staging folder. It then enters the Trash the same way, checks that it is this
    /// user's, and moves the item in with `mv -n -h`, which neither overwrites nor follows a link planted
    /// under the destination name.
    public func moveToTrashAsAdmin(_ items: [(url: URL, size: Int64)], run: (String) -> Shell.Output) -> CleanResult? {
        let trash = home.appendingPathComponent(".Trash")
        try? FileManager.default.createDirectory(at: trash, withIntermediateDirectories: true)
        let q = Self.shellQuoted

        var result = CleanResult()
        guard let trashPath = Self.physicalPath(trash.path) else {
            for item in items { result.failures.append(.init(path: item.url.path, message: L("無法移到垃圾桶。"))) }
            return result
        }
        let staging = stagingFolder.path
        let stagingParent = stagingFolder.deletingLastPathComponent().path
        // Created by root inside a folder only root can write, then checked: no links, owned by whoever runs this.
        var commands = [
            "umask 022",
            "/bin/mkdir -p \(q(staging)) && [ ! -L \(q(stagingParent)) ] && [ ! -L \(q(staging)) ]"
                + " && [ \"$(/usr/bin/stat -f %u \(q(stagingParent)))\" = \"$(/usr/bin/id -u)\" ]"
                + " && [ \"$(/usr/bin/stat -f %u \(q(staging)))\" = \"$(/usr/bin/id -u)\" ]"
                + " && /bin/chmod 755 \(q(stagingParent)) && /bin/chmod 700 \(q(staging)) || exit 1",
        ]
        var planned: [(url: URL, size: Int64, destination: URL, parked: String)] = []
        var usedNames: Set<String> = []
        for item in items {
            guard isAllowedAsAdmin(item.url), let parent = Self.physicalPath(item.url.deletingLastPathComponent().path) else {
                result.failures.append(.init(path: item.url.path, message: SafetyError.protectedPath(item.url.path).localizedDescription))
                continue
            }
            if let stop = stopCommand(for: item.url) { commands.append(stop) }
            var name = item.url.lastPathComponent
            if usedNames.contains(name) || FileManager.default.fileExists(atPath: trash.appendingPathComponent(name).path) {
                name += " " + UUID().uuidString.prefix(8)
            }
            usedNames.insert(name)
            let parked = staging + "/" + UUID().uuidString
            commands.append(
                "( cd -P -- \(q(item.url.deletingLastPathComponent().path)) && [ \"$(/bin/pwd -P)\" = \(q(parent)) ]"
                + " && /bin/mv -n -h -- \(q(item.url.lastPathComponent)) \(q(parked)) )"
                + " && ( cd -P -- \(q(trash.path)) && [ \"$(/bin/pwd -P)\" = \(q(trashPath)) ]"
                + " && [ \"$(/usr/bin/stat -f %u .)\" = '\(getuid())' ] && /bin/mv -n -h -- \(q(parked)) \(q("./" + name)) ) 2>&1"
                // Only root can look inside the staging folder, so root reports what is still there.
                + "; if [ -e \(q(parked)) ] || [ -L \(q(parked)) ]; then echo \(q(Self.stagedMarker + parked)); fi"
            )
            planned.append((item.url, item.size, trash.appendingPathComponent(name), parked))
        }
        guard !planned.isEmpty else { return result }

        // The final true keeps one failed item from reading as a failure of the whole command.
        let output = run((commands + ["true"]).joined(separator: "; "))
        if !output.ok, output.err.contains("-128") { return nil }

        // The filesystem is the record of what moved, since the command's status covers no single item.
        func exists(_ path: String) -> Bool {
            var info = stat()
            return lstat(path, &info) == 0
        }
        let staged = Set(output.out.split(separator: "\n").filter { $0.hasPrefix(Self.stagedMarker) }
            .map { String($0.dropFirst(Self.stagedMarker.count)) })
        let details = (output.err + output.out).split(separator: "\n").filter { !$0.hasPrefix(Self.stagedMarker) }
            .joined(separator: "\n").trimmingCharacters(in: .whitespacesAndNewlines)
        for item in planned {
            if exists(item.url.path) {
                result.failures.append(.init(path: item.url.path, message: details.isEmpty ? L("無法移到垃圾桶。") : details))
            } else if staged.contains(item.parked) {
                // It left its place but didn't reach the Trash, so it waits in the staging folder.
                result.removedPaths.append(item.url.path)
                result.failures.append(.init(path: item.url.path, message: L("無法移到垃圾桶，項目暫存在：%@", item.parked)))
            } else {
                result.count += 1
                result.bytes += item.size
                result.removedPaths.append(item.url.path)
                result.trashedURLs.append(item.destination)
            }
        }
        return result
    }

    /// Moves system items to the Trash and deletes Time Machine snapshots behind one password prompt.
    /// Returns nil when the prompt is cancelled, with nothing changed.
    public func cleanAsAdmin(
        _ items: [(url: URL, size: Int64)],
        snapshots: [String],
        run: (String) -> Shell.Output = Shell.runAsAdmin,
        listSnapshots: () -> [String]? = LocalSnapshots.list
    ) -> (moved: CleanResult, deleted: CleanResult)? {
        let deleteSnapshots = LocalSnapshots.deleteCommand(for: snapshots)
        var ran = false
        var moved = CleanResult()
        if !items.isEmpty {
            guard let result = moveToTrashAsAdmin(items, run: { command in
                ran = true
                return run(deleteSnapshots.map { $0 + "; " + command } ?? command)
            }) else { return nil }
            moved = result
        }
        var deleted = CleanResult()
        guard !snapshots.isEmpty else { return (moved, deleted) }
        if let deleteSnapshots, !ran {
            let output = run(deleteSnapshots + "; true")
            if !output.ok, output.err.contains("-128") { return nil }
        }

        // What is still listed is the record of what was deleted. Without a list, nothing is claimed.
        let remaining = listSnapshots().map(Set.init)
        for date in snapshots {
            let path = LocalSnapshots.path(for: date)
            if let remaining, LocalSnapshots.isDate(date), !remaining.contains(date) {
                deleted.count += 1
                deleted.removedPaths.append(path)
            } else {
                deleted.failures.append(.init(path: path, message: L("無法刪除本機快照。")))
            }
        }
        return (moved, deleted)
    }

    /// launchd keeps a job running after its plist is gone, so it has to be stopped first.
    private func stopCommand(for url: URL) -> String? {
        let folder = url.deletingLastPathComponent().lastPathComponent
        guard PathGuard.launchFolders.contains(folder), let job = LaunchJob(url: url), StartupManager.isSafeLabel(job.label) else { return nil }
        let domain = folder == "LaunchDaemons" ? "system" : "gui/\(getuid())"
        return "/bin/launchctl bootout \(domain)/\(job.label) >/dev/null 2>&1"
    }

    private func stopUserJobs(_ urls: [URL]) {
        let agents = PathGuard.canonical(home.appendingPathComponent("Library/LaunchAgents"))
        for url in urls where PathGuard.canonical(url.deletingLastPathComponent()) == agents {
            guard let job = LaunchJob(url: url), StartupManager.isSafeLabel(job.label) else { continue }
            _ = Shell.run("/bin/launchctl", ["bootout", "gui/\(getuid())/\(job.label)"])
        }
    }

    static let stagedMarker = "cleanmac-staged:"

    static func shellQuoted(_ text: String) -> String {
        "'" + text.replacingOccurrences(of: "'", with: "'\\''") + "'"
    }

    /// Moves items to the Trash so that anything removed here can be put back.
    public func moveToTrash(_ items: [(url: URL, size: Int64)], progress: ProgressHandler? = nil) -> CleanResult {
        var result = CleanResult()
        var lastReport = Date.distantPast
        for (index, item) in items.enumerated() {
            if let progress, Date().timeIntervalSince(lastReport) >= 0.1 {
                lastReport = Date()
                progress(L("正在移到垃圾桶 %@/%@", index + 1, items.count))
            }
            do {
                try pathGuard.check(item.url)
                let resulting = try trash(item.url)
                result.count += 1
                result.bytes += item.size
                result.removedPaths.append(item.url.path)
                if let url = resulting { result.trashedURLs.append(url) }
            } catch {
                result.failures.append(.init(path: item.url.path, message: error.localizedDescription))
            }
        }
        return result
    }

    private func trash(_ url: URL) throws -> URL? {
        func move() throws -> URL? {
            var resulting: NSURL?
            try FileManager.default.trashItem(at: url, resultingItemURL: &resulting)
            return resulting as URL?
        }
        do {
            return try move()
        } catch {
            // Only in the home folder: on other volumes the lock may be guarding a real backup.
            guard PathGuard.canonical(url).lowercased().hasPrefix(pathGuard.home.lowercased() + "/"),
                  let moved = try BackupLock.lifting(for: url, move) else { throw error }
            return moved
        }
    }

    /// Permanently removes direct children of the Trash folder. Not undoable.
    public func deleteFromTrash(_ items: [(url: URL, size: Int64)]) -> CleanResult {
        let trash = PathGuard.canonical(home.appendingPathComponent(".Trash"))
        var result = CleanResult()
        for item in items {
            do {
                try pathGuard.check(item.url)
                guard PathGuard.canonical(item.url.deletingLastPathComponent()) == trash else {
                    throw SafetyError.protectedPath(item.url.path)
                }
                try FileManager.default.removeItem(at: item.url)
                result.count += 1
                result.bytes += item.size
                result.removedPaths.append(item.url.path)
            } catch {
                result.failures.append(.init(path: item.url.path, message: error.localizedDescription))
            }
        }
        return result
    }

    public func trashContents() -> [(url: URL, size: Int64)] {
        let trash = home.appendingPathComponent(".Trash")
        let children = (try? FileManager.default.contentsOfDirectory(at: trash, includingPropertiesForKeys: nil)) ?? []
        return children
            .filter { $0.lastPathComponent != ".DS_Store" }
            .map { ($0, FileWalker.allocatedSize(of: $0)) }
    }
}

public enum EmptyTrashOutcome: Equatable, Sendable {
    case alreadyEmpty
    case emptied
    case cancelled
    case failed(String)
}

/// Empties the Trash through Finder, which works without Full Disk Access and covers every volume.
public enum TrashEmptier {
    static let countScript = "tell application \"Finder\" to get count of items of trash"
    /// Finder may show its own confirmation, so it comes to the front to keep that dialog
    /// from hiding behind this app. The long timeout leaves time to answer it.
    static let emptyScript = """
    tell application "Finder"
        activate
        with timeout of 3600 seconds
            empty trash
        end timeout
    end tell
    """

    public static func run(
        script: (String) -> Shell.Output = { Shell.run("/usr/bin/osascript", ["-e", $0], timeout: 3600) }
    ) -> EmptyTrashOutcome {
        func itemCount() -> Int? {
            let result = script(countScript)
            return result.ok ? Int(result.out.trimmingCharacters(in: .whitespacesAndNewlines)) : nil
        }

        if itemCount() == 0 { return .alreadyEmpty }
        let result = script(emptyScript)
        if result.ok { return .emptied }
        // -128 means the request was cancelled, usually in Finder's dialog. It is not a failure.
        if result.err.contains("-128") { return itemCount() == 0 ? .emptied : .cancelled }
        return .failed(result.err.trimmingCharacters(in: .whitespacesAndNewlines))
    }
}
