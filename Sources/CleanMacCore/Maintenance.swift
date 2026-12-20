import Foundation

public enum MaintenanceOutcome: Equatable, Sendable {
    case done, cancelled
    /// The check finished, but found something the user should know about.
    case foundIssues
    case failed(String)
}

/// Built-in macOS repair commands. Every command is fixed text, so nothing from outside reaches a shell.
public enum MaintenanceTask: String, CaseIterable, Identifiable, Sendable {
    case verifyDisk, flushDNS, reindexSpotlight, rebuildLaunchServices, resetQuickLook, restartFinder, clearPrintQueue

    public var id: String { rawValue }

    public var title: String {
        switch self {
        case .verifyDisk: return L("檢查磁碟")
        case .flushDNS: return L("清除 DNS 快取")
        case .reindexSpotlight: return L("重建 Spotlight 索引")
        case .rebuildLaunchServices: return L("更新「打開檔案的應用程式」清單")
        case .resetQuickLook: return L("重置快速查看快取")
        case .restartFinder: return L("重新啟動 Finder 和 Dock")
        case .clearPrintQueue: return L("清除列印佇列")
        }
    }

    public var detail: String {
        switch self {
        case .verifyDisk: return L("檢查檔案系統是否有錯誤。macOS 可能會順便嘗試修復小問題，期間 Mac 可能短暫變慢。")
        case .flushDNS: return L("網站打不開或剛換網域時使用。")
        case .reindexSpotlight: return L("搜尋找不到檔案時使用。重建可能需要數小時，期間搜尋結果不完整，也會比較耗電。")
        case .rebuildLaunchServices: return L("重新登錄已安裝的 App，用於「打開檔案的應用程式」選單缺少 App 時。")
        case .resetQuickLook: return L("檔案預覽或縮圖顯示錯誤時使用。")
        case .restartFinder: return L("Finder 或 Dock 沒有回應時使用。正在進行的檔案拷貝會中斷。")
        case .clearPrintQueue: return L("取消你所有等待中的列印工作，無法復原。")
        }
    }

    public var needsAdmin: Bool { self == .flushDNS || self == .reindexSpotlight }

    static let launchServicesTool = "/System/Library/Frameworks/CoreServices.framework/Frameworks/LaunchServices.framework/Support/lsregister"

    /// Run in order, stopping at the first failure.
    var commands: [[String]] {
        switch self {
        case .verifyDisk: return [["/usr/sbin/diskutil", "verifyVolume", "/System/Volumes/Data"]]
        case .flushDNS: return [["/usr/bin/dscacheutil", "-flushcache"], ["/usr/bin/killall", "-HUP", "mDNSResponder"]]
        case .reindexSpotlight: return [["/usr/bin/mdutil", "-E", "/"]]
        case .rebuildLaunchServices: return [[Self.launchServicesTool, "-r", "-f", "-apps", "system,local,user"]]
        case .resetQuickLook: return [["/usr/bin/qlmanage", "-r", "cache"], ["/usr/bin/qlmanage", "-r"]]
        case .restartFinder: return [["/usr/bin/killall", "Finder"], ["/usr/bin/killall", "Dock"]]
        case .clearPrintQueue: return [["/usr/bin/cancel", "-a"]]
        }
    }

    public func run(
        asUser: (String, [String]) -> Shell.Output = { Shell.run($0, $1, timeout: 1800) },
        asAdmin: (String) -> Shell.Output = Shell.runAsAdmin
    ) -> MaintenanceOutcome {
        if needsAdmin {
            return outcome(asAdmin(commands.map { $0.joined(separator: " ") }.joined(separator: " && ")))
        }
        for command in commands {
            let result = outcome(asUser(command[0], Array(command.dropFirst())))
            if result != .done { return result }
        }
        return .done
    }

    private func outcome(_ output: Shell.Output) -> MaintenanceOutcome {
        if output.ok {
            // diskutil exits with 0 even when fsck reports problems, so its text has to be read.
            let text = (output.out + output.err).lowercased()
            let hasIssues = self == .verifyDisk && ["can be repaired", "repair action", "unable to perform"].contains { text.contains($0) }
            return hasIssues ? .foundIssues : .done
        }
        if needsAdmin, output.err.contains("-128") { return .cancelled }
        let message = (output.err.isEmpty ? output.out : output.err).trimmingCharacters(in: .whitespacesAndNewlines)
        return .failed(message.isEmpty ? L("結束代碼 %@", output.status) : String(message.suffix(400)))
    }
}
