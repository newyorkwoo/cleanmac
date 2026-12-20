import Foundation

public enum PrivacyKind: String, CaseIterable, Sendable {
    case history, cookies, session

    public var title: String {
        switch self {
        case .history: return L("瀏覽記錄")
        case .cookies: return L("Cookie")
        case .session: return L("上次開啟的分頁")
        }
    }

    public var detail: String {
        switch self {
        case .history: return L("造訪過的網站與常用網站清單。若有開啟同步，記錄可能會再從雲端同步回來。")
        case .cookies: return L("清除後會登出大部分網站。")
        case .session: return L("清除後無法還原上次的視窗與分頁。")
        }
    }
}

/// One kind of trace in one browser profile. A database and its companion files stay together,
/// because a journal left behind could be applied to the next database.
public struct PrivacyItem: Identifiable, Sendable {
    public var id: String { "\(bundleID)|\(profile)|\(kind.rawValue)" }
    public let browser: String
    public let bundleID: String
    public let profile: String
    public let kind: PrivacyKind
    public let files: [FileRecord]

    public init(browser: String, bundleID: String, profile: String, kind: PrivacyKind, files: [FileRecord]) {
        self.browser = browser
        self.bundleID = bundleID
        self.profile = profile
        self.kind = kind
        self.files = files
    }

    public var size: Int64 { files.reduce(0) { $0 + $1.size } }
}

/// Finds browsing traces. Bookmarks, saved passwords, autofill and extensions are never listed.
public enum PrivacyScanner {
    private static let chromium: [(name: String, bundleID: String, folder: String)] = [
        ("Google Chrome", "com.google.Chrome", "Google/Chrome"),
        ("Microsoft Edge", "com.microsoft.edgemac", "Microsoft Edge"),
        ("Brave", "com.brave.Browser", "BraveSoftware/Brave-Browser"),
        ("Vivaldi", "com.vivaldi.Vivaldi", "Vivaldi"),
        ("Arc", "company.thebrowser.Browser", "Arc/User Data"),
        ("Chromium", "org.chromium.Chromium", "Chromium"),
    ]
    private static let chromiumNames: [PrivacyKind: [String]] = [
        .history: ["History", "Visited Links", "Top Sites", "Shortcuts", "Network Action Predictor"],
        .cookies: ["Cookies", "Network/Cookies"],
        .session: ["Sessions", "Sessions_Encrypted"],
    ]
    /// Firefox keeps history and bookmarks in one database, places.sqlite, so its history can't be removed here.
    private static let firefoxNames: [PrivacyKind: [String]] = [
        .cookies: ["cookies.sqlite"],
        .session: ["sessionstore.jsonlz4", "sessionstore-backups"],
    ]
    private static let safariNames: [PrivacyKind: [String]] = [
        .history: ["Library/Safari/History.db"],
        .cookies: [
            "Library/Safari/Cookies.binarycookies",
            "Library/Containers/com.apple.Safari/Data/Library/Cookies/Cookies.binarycookies",
        ],
        .session: ["Library/Safari/LastSession.plist", "Library/Safari/RecentlyClosedTabs.plist"],
    ]
    private static let companions = ["", "-journal", "-wal", "-shm", "-lock"]

    public static func scan(home: URL) -> [PrivacyItem] {
        let support = home.appendingPathComponent("Library/Application Support")
        var items = collect("Safari", "com.apple.Safari", profile: "", root: home, names: safariNames)
        for browser in chromium {
            for profile in folders(in: support.appendingPathComponent(browser.folder)) {
                let name = profile.lastPathComponent
                guard name == "Default" || name == "Guest Profile" || name.hasPrefix("Profile ") else { continue }
                items += collect(browser.name, browser.bundleID, profile: name, root: profile, names: chromiumNames)
            }
        }
        for profile in folders(in: support.appendingPathComponent("Firefox/Profiles")) {
            items += collect("Firefox", "org.mozilla.firefox", profile: profile.lastPathComponent, root: profile, names: firefoxNames)
        }
        return items
    }

    private static func collect(
        _ browser: String, _ bundleID: String, profile: String, root: URL, names: [PrivacyKind: [String]]
    ) -> [PrivacyItem] {
        PrivacyKind.allCases.compactMap { kind in
            let files = (names[kind] ?? []).flatMap { name in
                companions.compactMap { suffix -> FileRecord? in
                    let url = root.appendingPathComponent(name + suffix)
                    var info = stat()
                    guard lstat(url.path, &info) == 0 else { return nil }
                    return FileRecord(url: url, size: FileWalker.allocatedSize(of: url), modified: nil)
                }
            }
            guard !files.isEmpty else { return nil }
            return PrivacyItem(browser: browser, bundleID: bundleID, profile: profile, kind: kind, files: files)
        }
    }

    /// Real folders only, so a linked profile can't lead outside the browser's own data.
    private static func folders(in url: URL) -> [URL] {
        let keys: Set<URLResourceKey> = [.isDirectoryKey, .isSymbolicLinkKey]
        let children = (try? FileManager.default.contentsOfDirectory(at: url, includingPropertiesForKeys: Array(keys))) ?? []
        return children.filter {
            let values = try? $0.resourceValues(forKeys: keys)
            return values?.isDirectory == true && values?.isSymbolicLink != true
        }.sorted { $0.lastPathComponent < $1.lastPathComponent }
    }
}
