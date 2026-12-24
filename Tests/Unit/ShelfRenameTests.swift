import UIKit
import XCTest
@testable import LuminaReader

/// 从书架改名：输入框要弹出、能打字、键盘出来时界面不能卡住，保存后书名和封面都换掉。
/// 在 App 里面直接测，不经过界面测试工具，所以量到的就是 App 自己的反应。
@MainActor
final class ShelfRenameTests: XCTestCase {
    /// 另开一条线程每隔 20 毫秒敲一下主线程，记下最久多长时间没人应。
    private final class StallMeter: @unchecked Sendable {
        private let lock = NSLock()
        private var last = CACurrentMediaTime()
        private var longest = 0.0
        private var running = true

        func start() {
            Thread.detachNewThread { [self] in
                while true {
                    Thread.sleep(forTimeInterval: 0.02)
                    DispatchQueue.main.async { [self] in
                        lock.lock()
                        last = CACurrentMediaTime()
                        lock.unlock()
                    }
                    lock.lock()
                    longest = max(longest, CACurrentMediaTime() - last)
                    let goOn = running
                    lock.unlock()
                    if !goOn { return }
                }
            }
        }

        func stop() -> Double {
            lock.lock()
            defer { lock.unlock() }
            running = false
            return longest
        }
    }

    private func wait(_ what: String, _ condition: () -> Bool) async throws {
        for _ in 0 ..< 600 {
            if condition() { return }
            try await Task.sleep(nanoseconds: 50_000_000)
        }
        XCTFail("等待超时：\(what)")
    }

    func testRenameFromShelf() async throws {
        let directory = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        let defaults = try XCTUnwrap(UserDefaults(suiteName: "lumina.tests.\(UUID().uuidString)"))
        let container = AppContainer(
            database: try AppDatabase.open(at: directory.appendingPathComponent("shelf.sqlite")),
            themeStore: ThemeStore(defaults: defaults),
            fontRegistry: FontRegistry(directory: directory.appendingPathComponent("Fonts"), bundledDirectory: nil)
        )
        let file = directory.appendingPathComponent("旧名字.txt")
        try Data("第一章 开头\n　　改名测试用的正文。\n".utf8).write(to: file)
        let book = try await container.importer.importBook(at: file)
        let shelf = BookshelfViewController(container: container)
        let window = UIWindow(windowScene: try XCTUnwrap(UIApplication.shared.connectedScenes.first as? UIWindowScene))
        window.rootViewController = UINavigationController(rootViewController: shelf)
        window.makeKeyAndVisible()
        await shelf.reloadNow()
        try await wait("书架上的封面") { shelf.coverView(for: book.id) != nil }
        let cover = try Data(contentsOf: XCTUnwrap(book.coverURL))

        let meter = StallMeter()
        meter.start()
        let begin = CACurrentMediaTime()
        shelf.rename(book)
        let alert = try XCTUnwrap(shelf.presentedViewController as? UIAlertController)
        let field = try XCTUnwrap(alert.textFields?.first)
        try await wait("输入框获得焦点") { field.isFirstResponder }
        let focused = CACurrentMediaTime() - begin
        XCTAssertEqual(field.text, "旧名字")
        field.selectAll(nil)
        field.insertText("新名字")
        XCTAssertEqual(field.text, "新名字")
        try await Task.sleep(nanoseconds: 3_000_000_000)
        let stall = meter.stop()
        print(String(format: "LUMINA_METRIC rename focus=%.0fms maxMainStall=%.0fms", focused * 1000, stall * 1000))

        await withCheckedContinuation { done in alert.dismiss(animated: true) { done.resume() } }
        await shelf.commitRename(book, title: "新名字")
        let renamed = try XCTUnwrap(try container.repository.books().first)
        XCTAssertEqual(renamed.title, "新名字")
        XCTAssertNotEqual(try Data(contentsOf: XCTUnwrap(renamed.coverURL)), cover, "封面上印着书名，应当重画")

        try container.importer.delete(renamed)
        window.isHidden = true
        try? FileManager.default.removeItem(at: directory)
    }

    /// 页面还没装载就要求刷新时，应当先装载，不能闪退。
    func testReloadBeforeViewLoads() async throws {
        let directory = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        let defaults = try XCTUnwrap(UserDefaults(suiteName: "lumina.tests.\(UUID().uuidString)"))
        let container = AppContainer(
            database: try AppDatabase.open(at: directory.appendingPathComponent("shelf.sqlite")),
            themeStore: ThemeStore(defaults: defaults),
            fontRegistry: FontRegistry(directory: directory.appendingPathComponent("Fonts"), bundledDirectory: nil)
        )
        let shelf = BookshelfViewController(container: container)
        XCTAssertFalse(shelf.isViewLoaded)
        await shelf.reloadNow()
        XCTAssertTrue(shelf.isViewLoaded)
    }
}
