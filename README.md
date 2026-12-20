# CleanMac

[English](#english)

原生 macOS 清理與優化工具（SwiftUI）。所有處理都在本機進行，不會上傳任何資料。

## 安裝

需要 macOS 14 以上版本。Release 提供的安裝映像只支援 Apple Silicon（M 系列晶片）。

1. 到 [Releases](https://github.com/newyorkwoo/cleanmac/releases/latest) 下載 `CleanMac.dmg` 並開啟，把 CleanMac 拖到「應用程式」資料夾。
2. App 尚未經過 Apple 公證，第一次開啟時 macOS 會阻擋。到「系統設定 > 隱私權與安全性」選擇「強制打開」即可。
3. 建議到「系統設定 > 隱私權與安全性 > 完整磁碟取用權限」加入 CleanMac，否則垃圾桶和部分 App 資料無法掃瞄。

## 從原始碼建置

建置需要 Xcode 命令列工具。

```sh
scripts/package.sh --install   # 建置、產生 dist/CleanMac.dmg 並安裝（請先結束 App）
scripts/package.sh             # 只產生 .app 和 .dmg
scripts/package.sh --release   # 產生要公開發布的 .dmg（需先 commit 所有修改）
swift test                     # 執行測試（需要完整的 Xcode）
```

腳本會用這台 Mac 上的 Apple Development 憑證簽署，所以重新建置後不必重新授權；沒有憑證時會改用臨時簽署。
這個簽署只適合自己使用：App 未經 Apple 公證，分享給別人時 macOS 會阻擋。

公開發布請用 `--release`。開發憑證含有你的電子郵件，這個選項會改用臨時簽署，並顯示版本與 SHA-256。

## 語言

側邊欄左下角可切換繁體中文、简体中文、日本語、English、한국어、Latina，選擇會保留，第一次開啟時會跟隨系統語言。

- 翻譯在 `Sources/CleanMacCore/Translations.swift`，以繁體中文原文為鍵。新增介面文字請用 `L("...")` 並加入翻譯，漏掉時測試會失敗。
- App 選單列和系統對話框由 macOS 提供，重新開啟 App 後才會跟著切換。macOS 沒有拉丁文資源，所以選拉丁文時這些部分會顯示英文。

## 功能

| 功能 | 說明 |
| --- | --- |
| 智慧掃瞄 | 一次檢查勾選的項目，並顯示磁碟、記憶體與 CPU 狀態 |
| 垃圾檔案 | 快取、記錄檔、Xcode 與開發工具快取、舊安裝檔、iOS 備份，以及已移除軟體的深層殘留：`~/Library` 與 `/Library` 中的設定、支援檔案、容器、輔助工具，和指向已刪除程式的背景服務。同一開發者仍有安裝的軟體、命令列工具與 macOS 內建項目不會列入。也會列出不必要的系統資料：`/Library` 的快取、記錄檔與診斷報告、macOS 安裝程式、iPhone／iPad 韌體，以及 Time Machine 本機快照，預設都不勾選 |
| 大型檔案 | 依大小或日期列出個人檔案 |
| 重複檔案 | 以 SHA-256 比對內容，每組至少保留一份 |
| 相似照片 | 以裝置端 Vision 分析找出近乎相同的照片 |
| 隱私清理 | 清除 Safari、Chrome、Edge、Brave、Vivaldi、Arc、Chromium 和 Firefox 的瀏覽記錄、Cookie 與上次開啟的分頁。預設都不勾選，瀏覽器執行中不會處理 |
| 磁碟地圖 | 以方塊圖呈現空間用量，可逐層查看 |
| 記憶體 | 用量、記憶體壓力、占用最多的程序，以及執行 `purge` 釋放快取。可在設定（⌘,）中開啟自動清除：關閉大量使用記憶體的 App 時、可用記憶體低於閾值時、電腦喚醒後，每三分鐘最多一次 |
| 開機項目 | 停用或啟用 LaunchAgents／Daemons，管理登入項目 |
| 應用程式 | 依名稱、大小或上次使用排序。解除安裝時會深度清除相關資料，包含 `/Library` 中的系統項目、背景服務和輔助工具 |
| 擴充功能 | 列出第三方的快速查看、Spotlight、音訊外掛、系統設定面板、螢幕保護程式、服務與輸入方式，可移除自己帳號中的項目 |
| 系統維護 | 檢查磁碟、清除 DNS 快取、重建 Spotlight 索引、更新「打開檔案的應用程式」清單、重置快速查看、重新啟動 Finder 和 Dock、清除列印佇列 |
| 安全檢查 | SIP、Gatekeeper、FileVault、防火牆、軟體更新、App 簽章與可疑開機項目 |
| 檔案粉碎 | 以隨機資料覆寫後刪除 |
| 選單列 | 顯示記憶體用量（百分比或容量），隨時查看記憶體、CPU 與磁碟狀態 |

## 安全設計

- 掃瞄不會刪除檔案，清理前一定會先確認。
- 除了垃圾桶類別、Time Machine 本機快照和檔案粉碎，所有清理都是移到垃圾桶，可以救回。
- 所有刪除都經過 `PathGuard`，會拒絕系統路徑、家目錄主要資料夾、鑰匙圈和 `.ssh` 等位置。
- 不會跟隨符號連結，也不會讀取尚未下載的雲端檔案。
- 只有解除安裝和垃圾檔案會動到 `/Library`，不碰 Apple 的項目，並且需要管理者密碼。解除安裝只處理 bundle ID、完整 App 名稱或背景服務設定明確對應到該 App 的項目，屬於其他已安裝 App 的資料會保留。系統項目同樣移到垃圾桶，要放回時也需要密碼。

## 限制

- 安全檢查不是防毒軟體，沒有惡意程式資料庫，只比對已知廣告軟體名稱和可疑特徵。
- 第三方 App 的更新只檢查 Homebrew，不檢查其他來源。
- 檔案粉碎在 SSD／APFS 上無法保證物理抹除，敏感資料請搭配 FileVault。
- 刪除 Time Machine 本機快照後無法復原，也無法事先得知能釋放多少空間。
- `purge` 只清除檔案快取。macOS 本來就會自動管理記憶體，效果通常短暫。
- 自動清除記憶體會在 `/etc/sudoers.d/cleanmac-purge` 加入一條規則，只允許目前帳號不需密碼執行 `/usr/sbin/purge`。可在設定中按「移除授權」刪除；刪除 CleanMac 前也請先移除。
- 內建於 App 中的背景項目（SMAppService）無法在此列出，請到系統設定調整。
- Firefox 的瀏覽記錄和書籤存在同一個檔案，所以只能清除它的 Cookie 與分頁，瀏覽記錄請在 Firefox 中清除。
- `/Library` 中的擴充功能只會列出，不能在此移除。瀏覽器擴充功能不會列出。
- 深度解除安裝不會依安裝套件的檔案清單刪除，也不會移除安裝記錄（receipts），所以名稱對不上 App 的檔案可能會留下。

## English

A native macOS cleanup and optimization tool built with SwiftUI. Everything runs locally, and no data is uploaded.

### Installation

Requires macOS 14 or later. The disk image on the Releases page supports Apple Silicon (M-series chips) only.

1. Download `CleanMac.dmg` from [Releases](https://github.com/newyorkwoo/cleanmac/releases/latest), open it, and drag CleanMac to the Applications folder.
2. The app isn't notarized by Apple, so macOS blocks it the first time you open it. Go to System Settings > Privacy & Security and choose Open Anyway.
3. We recommend adding CleanMac under System Settings > Privacy & Security > Full Disk Access. Without it, the Trash and some app data can't be scanned.

### Language

Use the picker at the bottom left of the sidebar to switch between 繁體中文, 简体中文, 日本語, English, 한국어 and Latina. Your choice is saved, and the first launch follows the system language.

- Translations are in `Sources/CleanMacCore/Translations.swift`, keyed by the Traditional Chinese source text. Wrap new UI text in `L("...")` and add its translations. Tests fail if any are missing.
- The app's menu bar and system dialogs come from macOS, so they change language only after you reopen the app. macOS has no Latin resources, so these parts appear in English when Latin is selected.

### Features

| Feature | Description |
| --- | --- |
| Smart Scan | Checks all selected items at once and shows disk, memory and CPU status |
| Junk Files | Caches, logs, Xcode and developer tool caches, old installers, iOS backups, and deep leftovers of removed software: settings, support files, containers and helper tools in `~/Library` and `/Library`, plus background services pointing to deleted programs. Software whose developer still has something installed, command-line tools and macOS's own items are left alone. Also lists unneeded system data: caches, logs and diagnostic reports in `/Library`, macOS installers, iPhone and iPad firmware, and Time Machine local snapshots (deleted permanently). All of these start unchecked |
| Large Files | Lists personal files by size or date |
| Duplicate Files | Compares contents with SHA-256 and keeps at least one copy in each group |
| Similar Photos | Finds near-identical photos using on-device Vision analysis |
| Privacy | Clears browsing history, cookies and last open tabs in Safari, Chrome, Edge, Brave, Vivaldi, Arc, Chromium and Firefox. Nothing starts checked, and a running browser is never touched. Firefox history shares a file with bookmarks, so clear it in Firefox |
| Disk Map | Shows space usage as a treemap you can drill into |
| Memory | Usage, memory pressure, top processes, and running `purge` to free caches. Settings (⌘,) can free memory automatically when a memory-heavy app quits, when free memory drops below a threshold, or after waking, at most once every three minutes |
| Startup Items | Disables or enables LaunchAgents and LaunchDaemons, and manages login items |
| Applications | Sorts by name, size or last used. Uninstalling also removes related data, including system items, background services and helper tools in `/Library` |
| Extensions | Lists third-party Quick Look, Spotlight and audio plug-ins, System Settings panes, screen savers, services and input methods, and removes those in your own account. Items in `/Library` are listed only |
| Maintenance | Checks the disk, flushes the DNS cache, rebuilds the Spotlight index, refreshes the "Open With" list, resets Quick Look, restarts Finder and the Dock, and clears the print queue |
| Security Check | SIP, Gatekeeper, FileVault, firewall, software updates, app signatures, and suspicious startup items |
| File Shredder | Overwrites files with random data, then deletes them |
| Menu Bar | Shows memory usage (as a percentage or amount), plus memory, CPU and disk status at any time |
