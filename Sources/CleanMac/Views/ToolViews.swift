import CleanMacCore
import SwiftUI

// MARK: - Privacy

struct PrivacyView: View {
    @Bindable var model: PrivacyModel
    @State private var confirm = false

    var body: some View {
        VStack(spacing: 0) {
            PageHeader(title: L("隱私清理"), subtitle: L("清除瀏覽器留下的痕跡。書籤、密碼和自動填寫資料不會列入，也不會預先勾選任何項目。")) {
                ScanButton(model: model) { model.scan() }
            }
            Divider()
            if model.isBusy {
                ScanProgress(status: model.status)
            } else if !model.hasScanned {
                ContentUnavailableView(L("尚未掃瞄"), systemImage: "hand.raised", description: Text(L("Firefox 的瀏覽記錄和書籤存在同一個檔案，請在 Firefox 中清除。")))
                    .frame(maxWidth: .infinity, maxHeight: .infinity)
            } else if model.items.isEmpty {
                ContentUnavailableView(L("沒有找到瀏覽器資料"), systemImage: "checkmark.circle")
                    .frame(maxWidth: .infinity, maxHeight: .infinity)
            } else {
                List(model.browsers, id: \.bundleID) { browser in
                    Section {
                        ForEach(browser.items) { row($0) }
                    } header: {
                        HStack {
                            Text(browser.name)
                            if model.isRunning(browser.bundleID) {
                                Text(L("執行中，請先結束")).foregroundStyle(.orange)
                            }
                        }
                    }
                }
            }
            SelectionFooter(count: model.selectedItems.count, size: model.selectedSize, isBusy: model.isBusy, action: { confirm = true }) {
                Button(L("全部取消")) { model.selected = [] }
                    .disabled(model.selected.isEmpty)
            }
        }
        .trashConfirmation(isPresented: $confirm, count: model.selectedItems.count, size: model.selectedSize,
                           detail: L("資料會先移到垃圾桶，清空垃圾桶後才會真正消失。清除 Cookie 會登出大部分網站。")) { model.clean() }
    }

    private func row(_ item: PrivacyItem) -> some View {
        Toggle(isOn: Binding(
            get: { model.selected.contains(item.id) },
            set: { if $0 { model.selected.insert(item.id) } else { model.selected.remove(item.id) } }
        )) {
            HStack {
                VStack(alignment: .leading, spacing: 1) {
                    Text(item.profile.isEmpty ? item.kind.title : "\(item.kind.title) · \(item.profile)").lineLimit(1)
                    Text(item.kind.detail).font(.caption).foregroundStyle(.secondary)
                }
                Spacer(minLength: 12)
                Text(formatBytes(item.size)).monospacedDigit()
            }
        }
        .toggleStyle(.checkbox)
        .padding(.vertical, 2)
        .contextMenu {
            if let file = item.files.first { Button(L("在 Finder 中顯示")) { revealInFinder(file.url) } }
        }
    }
}

// MARK: - Plug-ins

struct PluginsView: View {
    @Bindable var model: PluginsModel
    @State private var pending: PluginItem?

    var body: some View {
        VStack(spacing: 0) {
            PageHeader(title: L("擴充功能"), subtitle: L("其他軟體安裝的外掛、服務與螢幕保護程式。瀏覽器擴充功能請在瀏覽器中管理。")) {
                Button(L("系統設定")) { openSettings("x-apple.systempreferences:com.apple.LoginItems-Settings.extension") }
                Button(L("重新整理")) { model.scan() }.disabled(model.isScanning)
            }
            Divider()
            if model.isScanning {
                ScanProgress(status: model.status)
            } else if model.items.isEmpty {
                ContentUnavailableView(L("沒有第三方擴充功能"), systemImage: "checkmark.circle")
                    .frame(maxWidth: .infinity, maxHeight: .infinity)
            } else {
                List {
                    ForEach(PluginKind.allCases, id: \.self) { kind in
                        let items = model.items.filter { $0.kind == kind }
                        if !items.isEmpty {
                            Section(kind.title) { ForEach(items) { row($0) } }
                        }
                    }
                }
            }
        }
        .task { if !model.hasScanned { model.scan() } }
        .trashConfirmation(isPresented: Binding(get: { pending != nil }, set: { if !$0 { pending = nil } }),
                           count: 1, size: pending?.size ?? 0) { [pending] in // dismissing may clear the state first
            if let pending { model.remove(pending) }
        }
    }

    private func row(_ item: PluginItem) -> some View {
        HStack(spacing: 10) {
            FileIcon(url: item.url)
            VStack(alignment: .leading, spacing: 1) {
                Text(item.name).lineLimit(1)
                Text(displayPath(item.url)).font(.caption).foregroundStyle(.secondary).lineLimit(1).truncationMode(.middle)
            }
            Spacer(minLength: 12)
            Text(formatBytes(item.size)).monospacedDigit().foregroundStyle(.secondary)
            if item.isSystem {
                Button(L("在 Finder 中顯示")) { revealInFinder(item.url) }
                    .controlSize(.small)
                    .help(L("所有使用者共用的項目，請用原廠的解除安裝程式或在 Finder 中移除。"))
            } else {
                Button(L("移除")) { pending = item }.controlSize(.small)
            }
        }
        .padding(.vertical, 2)
        .contextMenu { Button(L("在 Finder 中顯示")) { revealInFinder(item.url) } }
    }
}

// MARK: - Maintenance

struct MaintenanceView: View {
    @Bindable var model: MaintenanceModel
    @State private var pending: MaintenanceTask?

    var body: some View {
        VStack(spacing: 0) {
            PageHeader(title: L("系統維護"), subtitle: L("macOS 內建的修復指令。遇到對應的問題時再執行，不需要定期做。")) { EmptyView() }
            Divider()
            List(MaintenanceTask.allCases) { task in
                HStack(spacing: 12) {
                    VStack(alignment: .leading, spacing: 2) {
                        HStack(spacing: 6) {
                            Text(task.title)
                            if task.needsAdmin {
                                Image(systemName: "lock.fill").font(.caption).foregroundStyle(.secondary)
                                    .help(L("需要管理者密碼"))
                                    .accessibilityLabel(L("需要管理者密碼"))
                            }
                        }
                        Text(task.detail).font(.caption).foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
                    }
                    Spacer(minLength: 12)
                    if model.running == task {
                        ProgressView().controlSize(.small)
                    } else if model.finished.contains(task) {
                        Image(systemName: "checkmark.circle.fill").foregroundStyle(.green).accessibilityLabel(L("已完成"))
                    }
                    Button(L("執行")) { pending = task }.disabled(model.running != nil)
                }
                .padding(.vertical, 4)
            }
        }
        .alert(L("要執行「%@」嗎？", pending?.title ?? ""), isPresented: Binding(
            get: { pending != nil }, set: { if !$0 { pending = nil } }
        ), presenting: pending) { task in
            Button(L("執行")) { model.run(task) }
            Button(L("取消"), role: .cancel) {}
        } message: { task in
            Text(task.detail)
        }
    }
}
