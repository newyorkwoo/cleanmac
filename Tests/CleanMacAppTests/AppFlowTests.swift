import AppKit
import CoreServices
@testable import CleanMacCore
import SwiftUI
import XCTest
@testable import CleanMac

/// Drives the real view models against a throwaway home folder and renders every page.
/// Set CLEANMAC_SNAPSHOT_DIR to save the rendered pages as PNG files.
@MainActor
final class AppFlowTests: XCTestCase {
    var sandbox: URL!
    var home: URL!
    var app: AppModel!

    override func setUp() async throws {
        sandbox = FileManager.default.temporaryDirectory.appendingPathComponent("cleanmac-flow-\(UUID().uuidString)")
        home = sandbox.appendingPathComponent("home")
        try FileManager.default.createDirectory(at: home, withIntermediateDirectories: true)
        app = AppModel(home: home, systemRoot: nil)
        app.hasFullDiskAccess = true
        _ = NSApplication.shared
    }

    override func tearDown() async throws {
        // Whatever the flows moved to the real Trash goes away with the sandbox.
        for url in app.lastResult?.trashedURLs ?? [] { try? FileManager.default.removeItem(at: url) }
        try? FileManager.default.removeItem(at: sandbox)
    }

    private func openEvent(launchKind: OSType?) -> NSAppleEventDescriptor {
        let event = NSAppleEventDescriptor.appleEvent(
            withEventClass: AEEventClass(kCoreEventClass), eventID: AEEventID(kAEOpenApplication),
            targetDescriptor: nil, returnID: AEReturnID(kAutoGenerateReturnID), transactionID: AETransactionID(kAnyTransactionID)
        )
        if let launchKind {
            event.setParam(NSAppleEventDescriptor(enumCode: launchKind), forKeyword: AEKeyword(keyAEPropData))
        }
        return event
    }

    func testOnlyLoginItemLaunchCountsAsHidden() {
        XCTAssertTrue(isLoginItemLaunch(openEvent(launchKind: OSType(keyAELaunchedAsLogInItem))))
        XCTAssertFalse(isLoginItemLaunch(openEvent(launchKind: nil)))
        XCTAssertFalse(isLoginItemLaunch(openEvent(launchKind: OSType(keyAELaunchedAsServiceItem))))
        XCTAssertFalse(isLoginItemLaunch(nil))
    }

    @discardableResult
    private func write(_ relative: String, data: Data) throws -> URL {
        let url = home.appendingPathComponent(relative)
        try FileManager.default.createDirectory(at: url.deletingLastPathComponent(), withIntermediateDirectories: true)
        try data.write(to: url)
        return url
    }

    private func random(_ count: Int) -> Data {
        var data = Data(count: count)
        data.withUnsafeMutableBytes { arc4random_buf($0.baseAddress, count) }
        return data
    }

    private func render(_ page: Page, file: StaticString = #filePath, line: UInt = #line) throws {
        app.page = page
        let root = RootView().environment(app).frame(width: 1160, height: 740)
        let host = NSHostingView(rootView: root)
        host.frame = NSRect(x: 0, y: 0, width: 1160, height: 740)
        let window = NSWindow(contentRect: host.frame, styleMask: [.borderless], backing: .buffered, defer: false)
        window.contentView = host
        host.layoutSubtreeIfNeeded()
        RunLoop.main.run(until: Date().addingTimeInterval(0.4))
        host.layoutSubtreeIfNeeded()
        let rep = try XCTUnwrap(host.bitmapImageRepForCachingDisplay(in: host.bounds), file: file, line: line)
        host.cacheDisplay(in: host.bounds, to: rep)
        XCTAssertGreaterThan(rep.pixelsWide, 0, file: file, line: line)
        if let folder = ProcessInfo.processInfo.environment["CLEANMAC_SNAPSHOT_DIR"] {
            let data = try XCTUnwrap(rep.representation(using: .png, properties: [:]))
            try data.write(to: URL(fileURLWithPath: folder).appendingPathComponent(page.rawValue + ".png"))
        }
    }

    func testSettingsRenderAndThresholdIsClamped() throws {
        XCTAssertEqual(clampedThreshold(0), 1)
        XCTAssertEqual(clampedThreshold(5000), 1024)
        XCTAssertEqual(clampedThreshold(32), 32)
        let host = NSHostingView(rootView: SettingsView(language: .traditionalChinese).background(Color.white))
        host.appearance = NSAppearance(named: .aqua)
        host.frame = NSRect(x: 0, y: 0, width: 560, height: 620)
        let window = NSWindow(contentRect: host.frame, styleMask: [.borderless], backing: .buffered, defer: false)
        window.contentView = host
        host.layoutSubtreeIfNeeded()
        RunLoop.main.run(until: Date().addingTimeInterval(0.4))
        let rep = try XCTUnwrap(host.bitmapImageRepForCachingDisplay(in: host.bounds))
        host.cacheDisplay(in: host.bounds, to: rep)
        XCTAssertGreaterThan(rep.pixelsWide, 0)
        if let folder = ProcessInfo.processInfo.environment["CLEANMAC_SNAPSHOT_DIR"] {
            try XCTUnwrap(rep.representation(using: .png, properties: [:]))
                .write(to: URL(fileURLWithPath: folder).appendingPathComponent("settings.png"))
        }
    }

    func testJunkFlowHonorsDefaultsAndCleansOnlySelection() async throws {
        let cache = try write("Library/Caches/com.acme.app/blob", data: random(4_000_000))
        try write("Library/Logs/acme.log", data: random(200_000))
        let devCache = try write("Library/Caches/Homebrew/pkg.tar.gz", data: random(1_000_000))
        try write(".Trash/old.bin", data: random(50_000))

        app.junk.scan()
        await app.junk.waitUntilDone()
        XCTAssertEqual(Set(app.junk.categories.map(\.id)), ["user-cache", "logs", "dev-cache", "trash"])
        XCTAssertEqual(Set(app.junk.selectedItems.map(\.name)), ["com.acme.app", "acme.log"], "risky categories start unchecked")
        try render(.junk)

        await app.junk.clean().value
        XCTAssertFalse(FileManager.default.fileExists(atPath: cache.path))
        XCTAssertTrue(FileManager.default.fileExists(atPath: devCache.path), "unselected items stay")
        XCTAssertTrue(FileManager.default.fileExists(atPath: home.appendingPathComponent(".Trash/old.bin").path))
        XCTAssertEqual(app.lastResult?.count, 2)
        XCTAssertEqual(app.banner?.offerEmptyTrash, true)
        XCTAssertEqual(Set(app.junk.categories.map(\.id)), ["dev-cache", "trash"])
    }

    func testDuplicateFlowAlwaysKeepsOneCopy() async throws {
        let payload = random(1_500_000)
        let keep = try write("Documents/report.pdf", data: payload)
        let older = Date(timeIntervalSinceNow: -86_400)
        try FileManager.default.setAttributes([.modificationDate: older], ofItemAtPath: keep.path)
        let copy = try write("Downloads/report copy.pdf", data: payload)

        app.duplicates.scan()
        await app.duplicates.waitUntilDone()
        let group = try XCTUnwrap(app.duplicates.groups.first)
        app.duplicates.autoSelect()
        XCTAssertEqual(app.duplicates.selectedFiles.map(\.url.lastPathComponent), ["report copy.pdf"], "oldest is kept")
        let keeper = try XCTUnwrap(group.files.first { !app.duplicates.selected.contains($0.id) })
        XCTAssertFalse(app.duplicates.canSelect(keeper, in: group), "the last copy cannot be checked")
        try render(.duplicates)

        await app.duplicates.clean().value
        XCTAssertTrue(FileManager.default.fileExists(atPath: keep.path))
        XCTAssertFalse(FileManager.default.fileExists(atPath: copy.path))
        XCTAssertTrue(app.duplicates.groups.isEmpty)
    }

    /// Files copied straight out of a Time Machine backup keep its "everyone deny delete" ACL.
    func testDuplicatesCopiedFromTimeMachineCanBeRemoved() async throws {
        let payload = random(1_500_000)
        let keep = try write("Documents/restored/a/data.bin", data: payload)
        try FileManager.default.setAttributes([.modificationDate: Date(timeIntervalSinceNow: -86_400)], ofItemAtPath: keep.path)
        let copy = try write("Documents/restored/b/data.bin", data: payload)
        let folder = copy.deletingLastPathComponent()
        func chmod(_ args: String...) { XCTAssertTrue(Shell.run("/bin/chmod", args).ok) }
        func acl(_ url: URL) -> String { Shell.run("/bin/ls", ["-lde", url.path]).out }
        let fileRule = "everyone deny write,delete,append,writeattr,writeextattr,chown"
        let folderRule = "everyone deny add_file,delete,add_subdirectory,delete_child,writeattr,writeextattr,chown"
        for url in [keep, copy] { chmod("+a", fileRule, url.path) }
        chmod("+a", folderRule, folder.path)
        defer { _ = Shell.run("/bin/chmod", ["-RN", home.path]) }
        let folderBefore = acl(folder).split(separator: "\n").dropFirst()

        app.duplicates.scan()
        await app.duplicates.waitUntilDone()
        app.duplicates.autoSelect()
        await app.duplicates.clean().value

        XCTAssertEqual(app.lastResult?.failures.map(\.message), [])
        XCTAssertFalse(FileManager.default.fileExists(atPath: copy.path))
        XCTAssertTrue(acl(keep).contains("deny"), "the kept copy is untouched")
        XCTAssertEqual(acl(folder).split(separator: "\n").dropFirst(), folderBefore, "the folder gets its ACL back")
        let trashed = try XCTUnwrap(app.lastResult?.trashedURLs.first)
        XCTAssertFalse(acl(trashed).contains("deny"), "otherwise the Trash could not be emptied")
    }

    /// Any other deny rule was set on purpose, so it still blocks removal.
    func testOtherDenyRulesAreRespected() throws {
        let file = try write("Documents/locked.bin", data: random(1000))
        XCTAssertTrue(Shell.run("/bin/chmod", ["+a", "everyone deny delete", file.path]).ok)
        defer { _ = Shell.run("/bin/chmod", ["-N", file.path]) }
        let result = Cleaner(home: home).moveToTrash([(file, 1000)])
        XCTAssertEqual(result.failures.count, 1)
        XCTAssertTrue(FileManager.default.fileExists(atPath: file.path))
        XCTAssertTrue(Shell.run("/bin/ls", ["-le", file.path]).out.contains("deny delete"))
    }

    func testPrivacyFlowKeepsBookmarksAndPasswords() async throws {
        let chrome = "Library/Application Support/Google/Chrome/Default/"
        let firefox = "Library/Application Support/Firefox/Profiles/abc.default/"
        let removed = try ["History", "History-journal", "Network/Cookies", "Sessions/Tabs_1"].map { try write(chrome + $0, data: random(5000)) }
        let kept = try ["Bookmarks", "Login Data", "Web Data", "Preferences"].map { try write(chrome + $0, data: random(5000)) }
            + [try write(firefox + "places.sqlite", data: random(5000)), try write("Library/Safari/Bookmarks.plist", data: random(5000))]
        let safari = try write("Library/Safari/History.db", data: random(5000))
        try write(firefox + "cookies.sqlite", data: random(5000))

        app.privacy.isRunning = { _ in false }
        app.privacy.scan()
        await app.privacy.waitUntilDone()
        XCTAssertTrue(app.privacy.selected.isEmpty, "nothing starts checked")
        XCTAssertEqual(app.privacy.browsers.map(\.name), ["Safari", "Google Chrome", "Firefox"])
        let listed = Set(app.privacy.items.flatMap(\.files).map(\.url.lastPathComponent))
        XCTAssertTrue(listed.isDisjoint(with: kept.map(\.lastPathComponent)), "\(listed)")
        try render(.privacy)

        app.privacy.selected = Set(app.privacy.items.filter { $0.bundleID == "com.google.Chrome" }.map(\.id))
        app.privacy.isRunning = { $0 == "com.google.Chrome" }
        await app.privacy.clean().value
        XCTAssertEqual(app.banner?.isError, true)
        for url in removed { XCTAssertTrue(FileManager.default.fileExists(atPath: url.path), "an open browser is left alone") }

        app.privacy.isRunning = { _ in false }
        await app.privacy.clean().value
        XCTAssertEqual(app.lastResult?.failures.map(\.message), [])
        for url in removed { XCTAssertFalse(FileManager.default.fileExists(atPath: url.path), url.path) }
        for url in kept + [safari] { XCTAssertTrue(FileManager.default.fileExists(atPath: url.path), url.path) }
        XCTAssertEqual(app.privacy.browsers.map(\.name), ["Safari", "Firefox"])
        XCTAssertTrue(app.privacy.selected.isEmpty)
    }

    func testPrivacyIgnoresLinkedProfiles() throws {
        try write("elsewhere/History", data: random(100))
        let chrome = home.appendingPathComponent("Library/Application Support/Google/Chrome")
        try FileManager.default.createDirectory(at: chrome, withIntermediateDirectories: true)
        try FileManager.default.createSymbolicLink(
            at: chrome.appendingPathComponent("Profile 1"), withDestinationURL: home.appendingPathComponent("elsewhere"))
        XCTAssertTrue(PrivacyScanner.scan(home: home).isEmpty)
    }

    func testPluginsListThirdPartyAndRemoveOnlyUserItems() async throws {
        func bundle(_ path: String, id: String) throws -> URL {
            try write(path + "/Contents/Info.plist", data: try PropertyListSerialization.data(
                fromPropertyList: ["CFBundleIdentifier": id], format: .xml, options: 0)).deletingLastPathComponent().deletingLastPathComponent()
        }
        let mine = try bundle("Library/QuickLook/Mine.qlgenerator", id: "com.example.mine")
        _ = try bundle("Library/Screen Savers/Apple.saver", id: "com.apple.saver")
        try write("Library/Services/notes.txt", data: random(10))
        let shared = try bundle("system/PreferencePanes/Shared.prefPane", id: "com.example.shared")

        let items = PluginScanner.scan(home: home, systemRoot: home.appendingPathComponent("system"))
        XCTAssertEqual(items.map(\.name), ["Mine", "Shared"])
        XCTAssertEqual(items.map(\.isSystem), [false, true])
        app.plugins.items = items
        app.plugins.hasScanned = true
        try render(.plugins)
        for item in items { await app.plugins.remove(item).value }
        XCTAssertFalse(FileManager.default.fileExists(atPath: mine.path))
        XCTAssertTrue(FileManager.default.fileExists(atPath: shared.path))
        XCTAssertEqual(app.plugins.items.map(\.name), ["Shared"])
    }

    func testMaintenanceCommandsAndOutcomes() async throws {
        for task in MaintenanceTask.allCases {
            for command in task.commands {
                XCTAssertTrue(FileManager.default.isExecutableFile(atPath: command[0]), command[0])
            }
            var ran: [String] = []
            let outcome = task.run(
                asUser: { ran.append(([$0] + $1).joined(separator: " ")); return .init(status: 0, out: "", err: "") },
                asAdmin: { ran.append($0); return .init(status: 0, out: "", err: "") })
            XCTAssertEqual(outcome, .done)
            XCTAssertEqual(ran.count, task.needsAdmin ? 1 : task.commands.count)
        }
        XCTAssertEqual(MaintenanceTask.flushDNS.run(asAdmin: { _ in .init(status: 1, out: "", err: "canceled (-128)") }), .cancelled)
        XCTAssertEqual(MaintenanceTask.verifyDisk.run(asUser: { _, _ in
            .init(status: 0, out: "The volume was found to have minor issues that can be repaired.", err: "")
        }), .foundIssues, "diskutil succeeds even when it finds problems")
        var attempts = 0
        XCTAssertEqual(MaintenanceTask.restartFinder.run(asUser: { _, _ in
            attempts += 1
            return .init(status: 1, out: "", err: "no\n")
        }), .failed("no"))
        XCTAssertEqual(attempts, 1, "stops at the first failure")

        app.maintenance.perform = { $0 == .verifyDisk ? .done : .failed("boom") }
        await app.maintenance.run(.verifyDisk).value
        XCTAssertEqual(app.maintenance.finished, [.verifyDisk])
        try render(.maintenance)
        await app.maintenance.run(.flushDNS).value
        XCTAssertEqual(app.banner?.isError, true)
        XCTAssertNil(app.maintenance.running)
    }

    func testLargeFileFlow() async throws {
        let big = try write("Movies/film.mov", data: random(3_000_000))
        app.large.minimumMB = 1
        app.large.scan()
        await app.large.waitUntilDone()
        XCTAssertEqual(app.large.files.map(\.url.lastPathComponent), ["film.mov"])
        XCTAssertTrue(app.large.selected.isEmpty, "nothing is preselected")
        try render(.large)
        app.large.selected = Set(app.large.files.map(\.id))
        await app.large.clean().value
        XCTAssertFalse(FileManager.default.fileExists(atPath: big.path))
    }

    func testDiskMapFlowRendersAndDrillsDown() async throws {
        try write("Movies/film.mov", data: random(5_000_000))
        try write("Documents/a.bin", data: random(2_000_000))
        app.diskMap.scan()
        await app.diskMap.waitUntilDone()
        XCTAssertEqual(Set(try XCTUnwrap(app.diskMap.current).children.map(\.name)), ["Movies", "Documents"])
        try render(.diskMap)
    }

    func testShredderFlowDeletesForGood() async throws {
        let secret = try write("private/secret.txt", data: random(10_000))
        app.shredder.add([secret])
        app.shredder.add([secret])
        XCTAssertEqual(app.shredder.queue.count, 1, "no duplicates in the queue")
        try render(.shredder)
        app.shredder.shred()
        await app.shredder.waitUntilDone()
        XCTAssertFalse(FileManager.default.fileExists(atPath: secret.path))
        XCTAssertTrue(app.shredder.queue.isEmpty)
        XCTAssertEqual(app.banner?.offerEmptyTrash, false)
    }

    func testUninstallMovesAppAndOnlySelectedLeftovers() async throws {
        let bundle = try write("Applications/E2E.app/Contents/Info.plist", data: try PropertyListSerialization.data(
            fromPropertyList: ["CFBundleIdentifier": "com.e2e.flow", "CFBundleName": "E2E"], format: .xml, options: 0))
            .deletingLastPathComponent().deletingLastPathComponent()
        let cache = try write("Library/Caches/com.e2e.flow/blob", data: random(10_000))
        let prefs = try write("Library/Preferences/com.e2e.flow.plist", data: random(1000))
        let other = try write("Library/Caches/com.e2e.flowers/blob", data: random(1000))

        let info = try XCTUnwrap(AppInventory.scan(home: home, roots: [home.appendingPathComponent("Applications")]).first)
        app.apps.apps = [info]
        XCTAssertFalse(app.apps.isRunning(info))
        app.apps.choose(info)
        while app.apps.isLoadingLeftovers { try await Task.sleep(for: .milliseconds(20)) }
        XCTAssertEqual(Set(app.apps.leftovers.map(\.url.lastPathComponent)), ["com.e2e.flow", "com.e2e.flow.plist"])
        XCTAssertEqual(app.apps.selectedLeftovers.count, 2, "leftovers start selected")
        app.apps.selectedLeftovers.remove(try XCTUnwrap(app.apps.leftovers.first { $0.url.lastPathComponent.hasSuffix("plist") }).id)

        await app.apps.uninstall(info).value
        XCTAssertFalse(FileManager.default.fileExists(atPath: bundle.path))
        XCTAssertFalse(FileManager.default.fileExists(atPath: cache.path))
        XCTAssertTrue(FileManager.default.fileExists(atPath: prefs.path), "an unchecked leftover stays")
        XCTAssertTrue(FileManager.default.fileExists(atPath: other.path), "another app's data stays")
        XCTAssertTrue(app.apps.apps.isEmpty)
        XCTAssertNil(app.apps.chosen)
    }

    func testChoosingAnAppLeavesOutDataOfOtherListedApps() async throws {
        func info(_ name: String, _ id: String) -> AppInfo {
            AppInfo(url: home.appendingPathComponent("Applications/\(name).app"), name: name, bundleID: id, version: "", size: 0, lastUsed: nil)
        }
        try write("Library/Preferences/com.e2e.flow.plist", data: random(100))
        try write("Library/Preferences/com.e2e.flow.beta.plist", data: random(100))
        let main = info("E2E", "com.e2e.flow")
        app.apps.apps = [main, info("E2E Beta", "com.e2e.flow.beta")]
        app.apps.choose(main)
        while app.apps.isLoadingLeftovers { try await Task.sleep(for: .milliseconds(20)) }
        XCTAssertEqual(app.apps.leftovers.map(\.url.lastPathComponent), ["com.e2e.flow.plist"])
    }

    func testConfirmationSaysWhatCannotBeUndone() throws {
        let saved = AppLanguage.current
        AppLanguage.current = .english
        defer { AppLanguage.current = saved }
        let snapshot = JunkItem(url: URL(fileURLWithPath: "/snapshot"), name: "s", size: 0, inUse: false, isSystem: true, snapshot: "2026-01-31-120000")
        let cache = JunkItem(url: home.appendingPathComponent("cache"), name: "c", size: 10, inUse: false)
        app.junk.categories = [
            JunkCategory(id: "snapshots", title: "", detail: "", symbol: "clock", defaultSelected: false, permanent: true, items: [snapshot]),
            JunkCategory(id: "user-cache", title: "", detail: "", symbol: "trash", defaultSelected: true, permanent: false, items: [cache]),
        ]
        app.junk.hasScanned = true
        app.junk.selected = [snapshot.id]
        XCTAssertFalse(app.junk.selectionIncludesTrash)
        XCTAssertEqual(app.junk.selectedSystemCount, 0, "a snapshot can't be put back, so it isn't counted with items that can")
        XCTAssertTrue(junkConfirmationText(for: app.junk).contains("permanently"))
        XCTAssertFalse(junkConfirmationText(for: app.junk).contains("restore them"), "nothing here can be restored")
        app.junk.selected = [snapshot.id, cache.id]
        XCTAssertTrue(junkConfirmationText(for: app.junk).contains("restore them"))
        try render(.junk)

        var moved = CleanResult(), deleted = CleanResult()
        moved.count = 1
        deleted.count = 2
        moved.merge(deleted)
        app.report(moved, deleted: deleted)
        XCTAssertTrue(try XCTUnwrap(app.banner).message.contains("Moved 1 items"))
        XCTAssertTrue(try XCTUnwrap(app.banner).message.contains("Permanently deleted 2 items"))
    }

    func testRunningAppDataAndRiskyCategoriesStartUnchecked() throws {
        let scanner = JunkScanner(home: home, runningBundleIDs: ["com.running.app"]) { _ in true }
        try write("Library/Caches/com.running.app/x", data: random(1000))
        try write("Library/Caches/com.idle.app/x", data: random(1000))
        try write("Library/Caches/Homebrew/x", data: random(1000))
        let selected = JunkModel.defaultSelection(for: scanner.scan())
        XCTAssertEqual(selected.map { URL(fileURLWithPath: $0).lastPathComponent }, ["com.idle.app"])
    }

    func testRunningAppIsRecognized() {
        // The uninstall button is disabled for running apps. Finder is always running.
        let finder = AppInfo(url: URL(fileURLWithPath: "/System/Library/CoreServices/Finder.app"), name: "Finder",
                             bundleID: "com.apple.finder", version: "", size: 0, lastUsed: nil)
        XCTAssertTrue(app.apps.isRunning(finder))
    }

    func testPhotoFlowKeepsTheBestInEveryGroup() async throws {
        func group(_ id: Int) -> PhotoGroup {
            PhotoGroup(id: "g\(id)", photos: (0..<Int.random(in: 2...6)).map {
                PhotoRecord(url: home.appendingPathComponent("p\(id)-\($0).jpg"), size: 1000, pixelWidth: 10, pixelHeight: 10, modified: nil)
            })
        }
        app.photos.groups = (0..<20).map(group)
        for _ in 0..<5000 {
            let g = app.photos.groups.randomElement()!
            app.photos.toggle(g.photos.randomElement()!, in: g)
            XCTAssertTrue(g.photos.contains { !app.photos.selected.contains($0.id) }, "every photo in a group got selected")
        }
        app.photos.autoSelect()
        for g in app.photos.groups {
            XCTAssertFalse(app.photos.selected.contains(g.photos[0].id), "the best photo is never auto-selected")
            XCTAssertEqual(g.photos.filter { app.photos.selected.contains($0.id) }.count, g.photos.count - 1)
        }
    }

    func testPressingDeleteAgainWhileCleaningChangesNothing() async throws {
        let photos = try (0..<60).map { i in
            let url = try write("Pictures/p\(i).jpg", data: random(1000))
            return PhotoRecord(url: url, size: 1000, pixelWidth: 10, pixelHeight: 10, modified: nil)
        }
        app.photos.groups = [PhotoGroup(id: "g", photos: photos)]
        app.photos.hasScanned = true
        app.photos.autoSelect()
        let first = app.photos.clean()
        XCTAssertTrue(app.photos.isCleaning, "the page shows progress right away")
        let second = app.photos.clean()
        app.photos.scan()
        XCTAssertFalse(app.photos.isScanning, "a scan can't start in the middle of a removal")
        await second.value
        await first.value
        XCTAssertFalse(app.photos.isCleaning)
        XCTAssertEqual(app.lastResult?.count, 59)
        XCTAssertEqual(app.banner?.failures.count, 0)
        XCTAssertEqual(app.banner?.isError, false)
        XCTAssertTrue(app.photos.groups.isEmpty)
        XCTAssertTrue(FileManager.default.fileExists(atPath: photos[0].url.path))
    }

    func testDuplicateKeepOneInvariantUnderRandomClicks() throws {
        func file(_ g: Int, _ i: Int) -> FileRecord { FileRecord(url: home.appendingPathComponent("d\(g)-\(i)"), size: 10, modified: Date(timeIntervalSince1970: TimeInterval(i))) }
        app.duplicates.groups = (0..<20).map { g in
            DuplicateGroup(id: "g\(g)", size: 10, files: (0..<Int.random(in: 2...6)).map { file(g, $0) })
        }
        for _ in 0..<5000 {
            let g = app.duplicates.groups.randomElement()!
            let f = g.files.randomElement()!
            // The same rule the checkbox applies: it is disabled when canSelect is false.
            if app.duplicates.canSelect(f, in: g) {
                if app.duplicates.selected.contains(f.id) { app.duplicates.selected.remove(f.id) } else { app.duplicates.selected.insert(f.id) }
            }
            XCTAssertTrue(g.files.contains { !app.duplicates.selected.contains($0.id) })
        }
        app.duplicates.autoSelect()
        for g in app.duplicates.groups {
            XCTAssertFalse(app.duplicates.selected.contains(g.suggestedKeeper!.id))
            XCTAssertEqual(g.suggestedKeeper?.url.lastPathComponent, g.files.first?.url.lastPathComponent, "oldest is kept")
        }
    }

    func testFailedCleanKeepsFailedItemsListedAndSelected() async throws {
        let good = try write("Movies/a.mov", data: random(2_000_000))
        let locked = try write("Movies/locked.mov", data: random(2_000_000))
        app.large.minimumMB = 1
        app.large.scan()
        await app.large.waitUntilDone()
        try FileManager.default.setAttributes([.immutable: true], ofItemAtPath: locked.path)
        defer { try? FileManager.default.setAttributes([.immutable: false], ofItemAtPath: locked.path) }
        app.large.selected = Set(app.large.files.map(\.id))
        await app.large.clean().value
        XCTAssertFalse(FileManager.default.fileExists(atPath: good.path))
        XCTAssertTrue(FileManager.default.fileExists(atPath: locked.path))
        XCTAssertEqual(app.large.files.map(\.url.lastPathComponent), ["locked.mov"])
        XCTAssertEqual(app.large.selected.count, 1)
        XCTAssertEqual(app.banner?.failures.count, 1)
        XCTAssertEqual(app.lastResult?.count, 1)
    }

    func testDoubleLaunchAndCancelAreSafe() async throws {
        for i in 0..<200 { try write("many/\(i).bin", data: random(50_000)) }
        app.duplicates.minimumMB = 0
        app.duplicates.scan()
        app.duplicates.scan() // ignored while running
        XCTAssertTrue(app.duplicates.isScanning)
        app.duplicates.cancel()
        await app.duplicates.waitUntilDone()
        XCTAssertFalse(app.duplicates.isScanning)
        XCTAssertTrue(app.duplicates.groups.isEmpty, "random files have no duplicates, even after a cancel")
    }

    func testSmartScanRunsEverythingConcurrentlyAndFinishes() async throws {
        try write("Library/Caches/com.acme.app/blob", data: random(1_000_000))
        app.startSmartScan([.junk, .large, .duplicates, .photos, .startup])
        XCTAssertTrue(app.isSmartScanning)
        for item in SmartScanItem.allCases { await app.model(for: item).waitUntilDone() }
        XCTAssertFalse(app.isSmartScanning)
        XCTAssertEqual(app.junk.categories.map(\.id), ["user-cache"])
        XCTAssertTrue(FileManager.default.fileExists(atPath: home.appendingPathComponent("Library/Caches/com.acme.app/blob").path),
                      "a scan deletes nothing")
    }

    func testChangingLanguageUpdatesResultsAlreadyOnScreen() async throws {
        let saved = AppLanguage.current
        defer { AppLanguage.current = saved }
        try write("Library/Caches/com.acme.app/blob", data: random(1_000_000))
        app.junk.scan()
        await app.junk.waitUntilDone()
        AppLanguage.current = .english
        XCTAssertEqual(app.junk.categories.first?.title, "User caches")
        AppLanguage.current = .japanese
        XCTAssertEqual(app.junk.categories.first?.title, "ユーザキャッシュ")
    }

    func testEveryPageRendersInEveryLanguageWithResults() async throws {
        let saved = AppLanguage.current
        defer { AppLanguage.current = saved }
        let payload = random(1_500_000)
        try write("Documents/a.bin", data: payload)
        try write("Downloads/b.bin", data: payload)
        try write("Library/Caches/com.acme.app/blob", data: random(1_000_000))
        try write("Movies/film.mov", data: random(2_000_000))
        app.large.minimumMB = 1
        app.startSmartScan([.junk, .large, .duplicates, .startup])
        app.diskMap.scan()
        for item in SmartScanItem.allCases { await app.model(for: item).waitUntilDone() }
        await app.diskMap.waitUntilDone()
        await app.memory.refresh()
        app.banner = ResultBanner(message: L("垃圾桶已經是空的。"), failures: [.init(path: "/x", message: "y")], offerEmptyTrash: true)
        for language in AppLanguage.allCases {
            AppLanguage.current = language
            for page in Page.allCases where page != .apps && page != .security {
                app.page = page
                let host = NSHostingView(rootView: RootView().environment(app).frame(width: 1000, height: 640))
                host.frame = NSRect(x: 0, y: 0, width: 1000, height: 640)
                host.layoutSubtreeIfNeeded()
                let rep = try XCTUnwrap(host.bitmapImageRepForCachingDisplay(in: host.bounds))
                host.cacheDisplay(in: host.bounds, to: rep)
                XCTAssertEqual(rep.pixelsWide > 0, true, "\(language) \(page)")
                XCTAssertFalse(page.title.isEmpty)
            }
        }
    }

    func testRemovalOnOnePageUpdatesEveryOtherPage() async throws {
        let payload = random(2_000_000)
        let film = try write("Movies/film.mov", data: payload)
        let copy = try write("Downloads/film copy.mov", data: payload)
        let cache = try write("Library/Caches/com.acme.app/blob", data: random(3_000_000))
        let keep = try write("Movies/keep.mov", data: random(2_000_000))
        app.large.minimumMB = 1
        app.junk.scan()
        app.large.scan()
        app.duplicates.scan()
        app.diskMap.scan()
        for model: ScanModel in [app.junk, app.large, app.duplicates, app.diskMap] { await model.waitUntilDone() }
        let root = try XCTUnwrap(app.diskMap.tree)
        let totalBefore = root.size
        XCTAssertEqual(app.duplicates.groups.count, 1)

        // Remove one copy on the large files page: the duplicate group no longer has a pair.
        app.large.selected = Set(app.large.files.filter { $0.url.lastPathComponent == "film copy.mov" }.map(\.id))
        let revision = app.diskMap.revision
        await app.large.clean().value
        XCTAssertFalse(FileManager.default.fileExists(atPath: copy.path))
        XCTAssertTrue(app.duplicates.groups.isEmpty, "the duplicates page must not offer a removed file")
        XCTAssertNil(root.children.first { $0.name == "Downloads" }?.children.first { $0.url.lastPathComponent == "film copy.mov" })
        XCTAssertLessThan(root.size, totalBefore)
        XCTAssertGreaterThan(app.diskMap.revision, revision)
        for url in app.lastResult?.trashedURLs ?? [] { try? FileManager.default.removeItem(at: url) }

        // Remove a cache folder on the junk page while the disk map is showing a folder inside it.
        let library = try XCTUnwrap(root.children.first { $0.name == "Library" })
        let caches = try XCTUnwrap(library.children.first { $0.name == "Caches" })
        let acme = try XCTUnwrap(caches.children.first { $0.name == "com.acme.app" })
        app.diskMap.current = acme
        await app.junk.clean().value
        XCTAssertFalse(FileManager.default.fileExists(atPath: cache.path))
        XCTAssertTrue(app.diskMap.current === caches, "the view moves up when its folder is removed")
        XCTAssertFalse(caches.children.contains { $0 === acme })

        // Untouched files stay everywhere, and folder totals still add up.
        XCTAssertTrue(FileManager.default.fileExists(atPath: film.path))
        XCTAssertTrue(FileManager.default.fileExists(atPath: keep.path))
        XCTAssertEqual(Set(app.large.files.map(\.url.lastPathComponent)), ["film.mov", "keep.mov"])
        func verify(_ node: DiskNode) {
            guard node.isDirectory else { return }
            XCTAssertEqual(node.size, node.children.reduce(0) { $0 + $1.size }, node.name)
            node.children.forEach(verify)
        }
        verify(root)
    }

    func testPruningNeverLeavesAGroupFullySelected() {
        func file(_ name: String, _ age: Double) -> FileRecord {
            FileRecord(url: home.appendingPathComponent(name), size: 10, modified: Date(timeIntervalSince1970: age))
        }
        let keeper = file("keeper", 3), a = file("a", 1), b = file("b", 2)
        app.duplicates.groups = [DuplicateGroup(id: "g", size: 10, files: [keeper, a, b])]
        app.duplicates.selected = [a.id, b.id] // only "keeper" is unchecked
        app.prune(removedPaths: [keeper.url.path])
        let group = app.duplicates.groups[0]
        XCTAssertEqual(group.files.count, 2)
        XCTAssertTrue(group.files.contains { !app.duplicates.selected.contains($0.id) }, "both remaining copies were still checked")

        func photo(_ name: String) -> PhotoRecord {
            PhotoRecord(url: home.appendingPathComponent(name), size: 10, pixelWidth: 1, pixelHeight: 1, modified: nil)
        }
        let best = photo("best"), p1 = photo("p1"), p2 = photo("p2")
        app.photos.groups = [PhotoGroup(id: "p", photos: [best, p1, p2])]
        app.photos.selected = [p1.id, p2.id]
        app.prune(removedPaths: [best.url.path])
        XCTAssertTrue(app.photos.groups[0].photos.contains { !app.photos.selected.contains($0.id) })
    }

    func testPruningMatchesFoldersExactlyNotByNamePrefix() {
        let inside = FileRecord(url: home.appendingPathComponent("Movies/old/a.mov"), size: 1, modified: nil)
        let sibling = FileRecord(url: home.appendingPathComponent("Movies/older/b.mov"), size: 1, modified: nil)
        app.large.files = [inside, sibling]
        app.large.selected = [inside.id, sibling.id]
        app.prune(removedPaths: [home.appendingPathComponent("Movies/old").path])
        XCTAssertEqual(app.large.files.map(\.url.lastPathComponent), ["b.mov"], "Movies/older is not inside Movies/old")
        XCTAssertEqual(app.large.selected, [sibling.id])
    }

    func testFailedRemovalIsNotPruned() async throws {
        let locked = try write("Movies/locked.mov", data: random(2_000_000))
        app.large.minimumMB = 1
        app.large.scan()
        app.diskMap.scan()
        await app.large.waitUntilDone()
        await app.diskMap.waitUntilDone()
        try FileManager.default.setAttributes([.immutable: true], ofItemAtPath: locked.path)
        defer { try? FileManager.default.setAttributes([.immutable: false], ofItemAtPath: locked.path) }
        app.large.selected = Set(app.large.files.map(\.id))
        await app.large.clean().value
        XCTAssertEqual(app.large.files.count, 1)
        let movies = app.diskMap.tree?.children.first { $0.name == "Movies" }
        XCTAssertNotNil(movies, "a file that wasn't removed stays on the disk map")
    }

    func testVersionText() {
        XCTAssertEqual(versionText(["CFBundleShortVersionString": "1.2", "CFBundleVersion": "3"]), "1.2 (3)")
        XCTAssertEqual(versionText(["CFBundleShortVersionString": "1.2"]), "1.2")
        XCTAssertEqual(versionText([:]), "?", "swift run has no Info.plist")
    }

    func testRemainingPagesRender() async throws {
        await app.memory.refresh()
        XCTAssertFalse(app.memory.processes.isEmpty)
        for page in [Page.dashboard, .photos, .memory, .startup, .apps, .security] { try render(page) }
    }
}
