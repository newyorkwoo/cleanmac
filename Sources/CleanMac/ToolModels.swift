import AppKit
import CleanMacCore
import Observation

// MARK: - Privacy

@Observable @MainActor
final class PrivacyModel: ScanModel {
    var items: [PrivacyItem] = []
    var selected: Set<String> = []
    @ObservationIgnored var isRunning: (String) -> Bool = {
        !NSRunningApplication.runningApplications(withBundleIdentifier: $0).isEmpty
    }

    var browsers: [(name: String, bundleID: String, items: [PrivacyItem])] {
        var order: [String] = []
        for item in items where !order.contains(item.bundleID) { order.append(item.bundleID) }
        return order.map { id in
            let own = items.filter { $0.bundleID == id }
            return (own[0].browser, id, own)
        }
    }
    var selectedItems: [PrivacyItem] { items.filter { selected.contains($0.id) } }
    var selectedSize: Int64 { selectedItems.reduce(0) { $0 + $1.size } }

    func scan() {
        let home = app.home
        launch { [self] in
            items = await offMain { PrivacyScanner.scan(home: home) }
            selected = []
        }
    }

    func prune(_ isGone: (URL) -> Bool) {
        items = items.compactMap { item in
            let kept = item.files.filter { !isGone($0.url) }
            guard kept.count != item.files.count else { return item }
            return kept.isEmpty ? nil : PrivacyItem(
                browser: item.browser, bundleID: item.bundleID, profile: item.profile, kind: item.kind, files: kept)
        }
        selected = selected.intersection(items.map(\.id))
    }

    /// An open browser writes its data back and can corrupt it, so nothing is touched while a chosen one runs.
    @discardableResult func clean() -> Task<Void, Never> {
        let chosen = selectedItems
        let open = Set(chosen.filter { isRunning($0.bundleID) }.map(\.browser)).sorted()
        guard open.isEmpty else {
            app.reportError(L("請先結束 %@，再清除它的資料。", open.joined(separator: ", ")))
            return Task {}
        }
        let targets = chosen.flatMap(\.files).map { (url: $0.url, size: $0.size) }
        let cleaner = Cleaner(home: app.home)
        return launchCleaning { [self, progress] in
            let result = await offMain { cleaner.moveToTrash(targets, progress: progress) }
            app.report(result) // also prunes this page
        }
    }
}

// MARK: - Plug-ins

@Observable @MainActor
final class PluginsModel: ScanModel {
    var items: [PluginItem] = []

    func scan() {
        let home = app.home, systemRoot = app.systemRoot
        launch { [self] in items = await offMain { PluginScanner.scan(home: home, systemRoot: systemRoot) } }
    }

    func prune(_ isGone: (URL) -> Bool) { items.removeAll { isGone($0.url) } }

    @discardableResult func remove(_ item: PluginItem) -> Task<Void, Never> {
        let cleaner = Cleaner(home: app.home)
        return Task {
            guard !item.isSystem else { return }
            let result = await offMain { cleaner.moveToTrash([(url: item.url, size: item.size)]) }
            app.report(result)
        }
    }
}

// MARK: - Maintenance

@Observable @MainActor
final class MaintenanceModel {
    @ObservationIgnored unowned let app: AppModel
    var running: MaintenanceTask?
    var finished: Set<MaintenanceTask> = []
    @ObservationIgnored var perform: @Sendable (MaintenanceTask) -> MaintenanceOutcome = { $0.run() }

    init(app: AppModel) { self.app = app }

    @discardableResult func run(_ task: MaintenanceTask) -> Task<Void, Never> {
        guard running == nil else { return Task {} }
        running = task
        finished.remove(task)
        let perform = perform
        return Task {
            let outcome = await offMain { perform(task) }
            running = nil
            switch outcome {
            case .done:
                finished.insert(task)
                app.banner = ResultBanner(message: L("已完成：%@", task.title))
            case .foundIssues:
                app.reportError(L("磁碟檢查發現小問題。請備份後，用「磁碟工具程式」的「修理」檢查整個容器。"))
            case .cancelled:
                break
            case .failed(let message):
                app.reportError(L("「%@」失敗：%@", task.title, message))
            }
        }
    }
}
