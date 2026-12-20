import Foundation

public enum PluginKind: String, CaseIterable, Sendable {
    case quickLook, spotlight, preferencePane, screenSaver, service, inputMethod, audio, internet

    public var title: String {
        switch self {
        case .quickLook: return L("快速查看外掛")
        case .spotlight: return L("Spotlight 外掛")
        case .preferencePane: return L("系統設定面板")
        case .screenSaver: return L("螢幕保護程式")
        case .service: return L("服務與快速動作")
        case .inputMethod: return L("輸入方式")
        case .audio: return L("音訊外掛")
        case .internet: return L("網際網路外掛")
        }
    }

    /// Folders below a Library folder, and the bundle types that count as plug-ins there.
    var locations: [(folder: String, extensions: Set<String>)] {
        switch self {
        case .quickLook: return [("QuickLook", ["qlgenerator"])]
        case .spotlight: return [("Spotlight", ["mdimporter"])]
        case .preferencePane: return [("PreferencePanes", ["prefpane"])]
        case .screenSaver: return [("Screen Savers", ["saver", "qtz"])]
        case .service: return [("Services", ["workflow", "service"])]
        case .inputMethod: return [("Input Methods", ["app", "inputmethod"])]
        case .audio:
            return [("Audio/Plug-Ins/Components", ["component"]), ("Audio/Plug-Ins/VST", ["vst"]), ("Audio/Plug-Ins/VST3", ["vst3"])]
        case .internet: return [("Internet Plug-Ins", ["plugin", "webplugin"])]
        }
    }
}

public struct PluginItem: Identifiable, Sendable {
    public var id: String { url.path }
    public let url: URL
    public let kind: PluginKind
    public let size: Int64
    /// In /Library, shared by every user. Listed for reference, but not removable here.
    public let isSystem: Bool

    public var name: String { url.deletingPathExtension().lastPathComponent }
}

public enum PluginScanner {
    /// Third-party plug-ins for this user and, when `systemRoot` is given, for all users.
    public static func scan(home: URL, systemRoot: URL?) -> [PluginItem] {
        var roots = [(url: home.appendingPathComponent("Library"), isSystem: false)]
        if let systemRoot { roots.append((systemRoot, true)) }
        var items: [PluginItem] = []
        for root in roots {
            for kind in PluginKind.allCases {
                for location in kind.locations {
                    let folder = root.url.appendingPathComponent(location.folder)
                    let children = (try? FileManager.default.contentsOfDirectory(at: folder, includingPropertiesForKeys: nil)) ?? []
                    for url in children where location.extensions.contains(url.pathExtension.lowercased()) {
                        if Bundle(url: url)?.bundleIdentifier?.lowercased().hasPrefix("com.apple.") == true { continue }
                        items.append(PluginItem(url: url, kind: kind, size: FileWalker.allocatedSize(of: url), isSystem: root.isSystem))
                    }
                }
            }
        }
        return items.sorted { $0.name.localizedStandardCompare($1.name) == .orderedAscending }
    }
}
