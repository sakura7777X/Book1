import XCTest

/// 像真人一样点一遍，并在关键画面留下截图。
final class ReaderFlowTests: XCTestCase {
    private var app: XCUIApplication!

    override func setUp() {
        continueAfterFailure = false
        app = XCUIApplication()
        app.launchEnvironment["LUMINA_RESET"] = "1"
    }

    private func fixture(_ name: String) throws -> String {
        let parts = name.split(separator: ".")
        return try XCTUnwrap(Bundle(for: Self.self).path(forResource: String(parts[0]), ofType: String(parts[1])), name)
    }

    private var txt: String { get throws { try fixture("《山海旅人》作者：林一.txt") } }
    private var epub: String { get throws { try fixture("远山来信.epub") } }

    private func launch(importing files: [String], theme: String? = nil) {
        app.launchEnvironment["LUMINA_IMPORT"] = files.joined(separator: "|")
        if let theme { app.launchEnvironment["LUMINA_THEME"] = theme }
        app.launch()
    }

    private func shot(_ name: String) {
        let attachment = XCTAttachment(screenshot: XCUIScreen.main.screenshot())
        attachment.name = name
        attachment.lifetime = .keepAlways
        add(attachment)
    }

    private func element(_ id: String) -> XCUIElement { app.descendants(matching: .any).matching(identifier: id).firstMatch }

    private func tap(x: CGFloat, y: CGFloat = 0.5) {
        app.coordinate(withNormalizedOffset: CGVector(dx: x, dy: y)).tap()
    }

    private func open(_ title: String, page: String) {
        let book = element("book.\(title)")
        XCTAssertTrue(book.waitForExistence(timeout: 30), "书架上没有《\(title)》")
        sleep(1)
        book.tap()
        // 网页进程第一次启动时很忙，这时去查界面元素会一起卡住，先等一等。
        if page == "epub.page" { sleep(15) }
        XCTAssertTrue(element(page).waitForExistence(timeout: 20), "阅读页没有出现")
        sleep(2)
    }

    func testEmptyShelf() {
        app.launch()
        XCTAssertTrue(element("empty.import").waitForExistence(timeout: 60))
        shot("01-空书架")
    }

    func testTXTFlow() throws {
        launch(importing: [try txt, try epub])
        XCTAssertTrue(element("book.山海旅人").waitForExistence(timeout: 30))
        XCTAssertTrue(element("book.远山来信").waitForExistence(timeout: 30))
        sleep(3)
        shot("02-书架")

        open("山海旅人", page: "txt.page")
        shot("03-TXT-第一页")
        let first = element("txt.page").label
        tap(x: 0.9)
        sleep(1)
        XCTAssertNotEqual(element("txt.page").label, first, "点右侧没有翻页")
        shot("04-TXT-章节扉页")
        app.swipeLeft()
        sleep(1)
        shot("05-TXT-正文")
        let reading = element("txt.page").label

        tap(x: 0.5)
        XCTAssertTrue(element("hud.toc").waitForExistence(timeout: 5))
        sleep(1)
        shot("06-TXT-玻璃菜单")
        element("hud.bookmark").tap()
        sleep(1)
        shot("07-TXT-已加书签")

        element("hud.appearance").tap()
        XCTAssertTrue(element("theme.pineSoot").waitForExistence(timeout: 5))
        sleep(1)
        shot("08-TXT-外观面板")
        for theme in ["parchment", "pineSoot", "inkNight", "softPaper"] {
            element("theme.\(theme)").tap()
            sleep(1)
            shot("09-TXT-外观面板-\(theme)")
        }
        tap(x: 0.5, y: 0.12)
        sleep(1)

        tap(x: 0.5)
        element("hud.toc").tap()
        XCTAssertTrue(element("toc.table").waitForExistence(timeout: 5))
        sleep(1)
        shot("10-TXT-目录抽屉")
        app.staticTexts["第五章 靠岸"].firstMatch.tap()
        sleep(2)
        shot("11-TXT-跳到第五章")
        XCTAssertNotEqual(element("txt.page").label, reading)
        let position = element("txt.page").label

        // 返回书架，彻底重启，再打开：仍在同一页。
        tap(x: 0.5)
        element("hud.back").tap()
        XCTAssertTrue(element("book.山海旅人").waitForExistence(timeout: 10))
        sleep(2)
        shot("12-返回书架")
        app.terminate()
        app.launchEnvironment["LUMINA_RESET"] = "0"
        app.launchEnvironment["LUMINA_IMPORT"] = ""
        app.launch()
        open("山海旅人", page: "txt.page")
        XCTAssertEqual(element("txt.page").label, position, "重启后没有回到原来的位置")
    }

    private func drag(_ from: (CGFloat, CGFloat), _ to: (CGFloat, CGFloat)) {
        app.coordinate(withNormalizedOffset: CGVector(dx: from.0, dy: from.1)).press(
            forDuration: 0.05, thenDragTo: app.coordinate(withNormalizedOffset: CGVector(dx: to.0, dy: to.1)),
            withVelocity: .slow, thenHoldForDuration: 0.3
        )
        sleep(2)
    }

    /// EPUB：在设置页选好方式，打开书确认真的生效，再用手指拖、在外观面板里换。
    func testEPUBPageTurnStyles() throws {
        launch(importing: [try epub])
        XCTAssertTrue(element("book.远山来信").waitForExistence(timeout: 30))
        element("more").tap()
        app.buttons["设置"].tap()
        let picker = app.buttons.matching(NSPredicate(format: "label BEGINSWITH '翻页方式'")).firstMatch
        XCTAssertTrue(picker.waitForExistence(timeout: 10))
        picker.tap()
        app.buttons["覆盖"].firstMatch.tap()
        sleep(1)
        app.navigationBars.buttons.firstMatch.tap()

        open("远山来信", page: "epub.page")
        sleep(3)
        for _ in 0 ..< 2 {
            tap(x: 0.9)
            sleep(3)
        }
        for name in ["覆盖", "仿真", "滑动"] {
            tap(x: 0.5, y: 0.6)
            XCTAssertTrue(element("hud.appearance").waitForExistence(timeout: 15))
            element("hud.appearance").tap()
            let choice = app.segmentedControls.buttons[name]
            XCTAssertTrue(choice.waitForExistence(timeout: 15))
            if name == "覆盖" { XCTAssertTrue(choice.isSelected, "设置页里选的“覆盖”没有带进书里") }
            choice.tap()
            sleep(1)
            tap(x: 0.5, y: 0.12)
            sleep(3)

            let before = element("epub.footer").label
            drag((0.92, 0.8), (0.75, 0.78))
            sleep(2)
            XCTAssertEqual(element("epub.footer").label, before, "\(name)：拖一点就松手应当退回")
            drag((0.92, 0.8), (0.2, 0.7))
            sleep(2)
            XCTAssertNotEqual(element("epub.footer").label, before, "\(name)：拖过去应当翻页")
            drag((0.08, 0.8), (0.8, 0.78))
            sleep(2)
            XCTAssertEqual(element("epub.footer").label, before, "\(name)：往回拖应当回到上一页")
            shot("29-EPUB-拖动后-\(name)")
        }
    }

    /// 用手指真的拖一遍：翻过去、退回来，并在外观面板里切换三种方式。
    func testPageTurnStyles() throws {
        launch(importing: [try txt])
        open("山海旅人", page: "txt.page")
        for (index, name) in ["仿真", "覆盖", "滑动"].enumerated() {
            tap(x: 0.5)
            XCTAssertTrue(element("hud.appearance").waitForExistence(timeout: 10))
            element("hud.appearance").tap()
            let choice = app.segmentedControls.buttons[name]
            XCTAssertTrue(choice.waitForExistence(timeout: 10), "外观面板里没有“\(name)”")
            choice.tap()
            sleep(1)
            if index == 0 { shot("17-TXT-三种翻页的选择") }
            XCTAssertTrue(choice.isSelected)
            tap(x: 0.5, y: 0.12)
            sleep(2)

            let before = element("txt.page").label
            drag((0.92, 0.8), (0.75, 0.78))
            XCTAssertEqual(element("txt.page").label, before, "\(name)：拖一点就松手应当退回")
            drag((0.92, 0.8), (0.2, 0.7))
            let after = element("txt.page").label
            XCTAssertNotEqual(after, before, "\(name)：拖过去应当翻页")
            drag((0.08, 0.8), (0.8, 0.78))
            XCTAssertEqual(element("txt.page").label, before, "\(name)：往回拖应当回到上一页")
        }
        shot("18-TXT-拖动翻页后")
    }

    func testTXTSelection() throws {
        launch(importing: [try txt])
        open("山海旅人", page: "txt.page")
        tap(x: 0.9)
        sleep(1)
        tap(x: 0.9)
        sleep(1)
        app.coordinate(withNormalizedOffset: CGVector(dx: 0.45, dy: 0.42)).press(forDuration: 0.9)
        XCTAssertTrue(element("bubble.高亮").waitForExistence(timeout: 5))
        sleep(1)
        shot("13-TXT-划词气泡")
        element("bubble.高亮").tap()
        sleep(1)
        shot("14-TXT-高亮")
        app.coordinate(withNormalizedOffset: CGVector(dx: 0.45, dy: 0.42)).tap()
        XCTAssertTrue(element("bubble.删除").waitForExistence(timeout: 5))
        element("bubble.批注").tap()
        let note = element("note.text")
        XCTAssertTrue(note.waitForExistence(timeout: 5))
        // 面板滑上来后键盘应自动弹出，不用再点一下。
        if !app.keyboards.firstMatch.waitForExistence(timeout: 20) {
            shot("15-没有键盘")
            let focused = note.value(forKey: "hasKeyboardFocus") as? Bool ?? false
            XCTFail("写批注时键盘没有自动弹出，输入框\(focused ? "已" : "没有")获得焦点")
        }
        sleep(1)
        note.typeText("nice")
        shot("15-写批注")
        element("note.save").tap()
        sleep(1)
        shot("16-TXT-带批注")
    }

    /// 盖着旧版安装之后：书、封面、进度都还在。只在升级检查里跑，见 `scripts/check_upgrade.sh`。
    func testKeepsBooksAfterUpgrade() throws {
        try XCTSkipUnless(ProcessInfo.processInfo.environment["LUMINA_UPGRADE"] == "1", "只在升级检查里跑")
        app.launchEnvironment["LUMINA_RESET"] = "0"
        app.launch()
        let book = element("book.山海旅人")
        XCTAssertTrue(book.waitForExistence(timeout: 60), "升级后书不见了")
        XCTAssertTrue(element("book.远山来信").exists)
        XCTAssertTrue(book.label.contains("已读"), "升级后进度不见了：\(book.label)")
        sleep(1)
        shot("80-升级后-书架")
        open("山海旅人", page: "txt.page")
        shot("81-升级后-接着读")
        let page = element("txt.page").label
        tap(x: 0.9)
        sleep(2)
        XCTAssertNotEqual(element("txt.page").label, page)
    }

    /// 同上，这次看 EPUB：旧版停在第四章，新版要从那里接着读，仿真翻页也能用。
    func testKeepsEPUBAfterUpgrade() throws {
        try XCTSkipUnless(ProcessInfo.processInfo.environment["LUMINA_UPGRADE"] == "1", "只在升级检查里跑")
        app.launchEnvironment["LUMINA_RESET"] = "0"
        app.launch()
        let book = element("book.远山来信")
        XCTAssertTrue(book.waitForExistence(timeout: 60), "升级后书不见了")
        XCTAssertTrue(book.label.contains("已读"), "升级后进度不见了：\(book.label)")
        open("远山来信", page: "epub.page")
        sleep(3)
        shot("82-升级后-EPUB接着读")
        XCTAssertTrue(app.webViews.staticTexts["第四章 钟声"].firstMatch.waitForExistence(timeout: 20), "没有回到第四章")
        let footer = element("epub.footer").label
        drag((0.92, 0.8), (0.2, 0.7))
        sleep(2)
        XCTAssertNotEqual(element("epub.footer").label, footer)
        shot("83-升级后-EPUB翻页后")
    }

    func testEPUBFlow() throws {
        launch(importing: [try epub])
        open("远山来信", page: "epub.page")
        sleep(3)
        shot("20-EPUB-封面")
        tap(x: 0.9)
        sleep(2)
        shot("21-EPUB-章节开头")
        tap(x: 0.9)
        sleep(2)
        shot("22-EPUB-正文")
        tap(x: 0.5, y: 0.6)
        XCTAssertTrue(element("hud.toc").waitForExistence(timeout: 5))
        sleep(1)
        shot("23-EPUB-玻璃菜单")
        element("hud.appearance").tap()
        XCTAssertTrue(element("theme.pineSoot").waitForExistence(timeout: 5))
        for theme in ["parchment", "pineSoot", "inkNight", "softPaper"] {
            element("theme.\(theme)").tap()
            sleep(2)
            shot("24-EPUB-外观-\(theme)")
        }
        tap(x: 0.5, y: 0.12)
        sleep(1)
        tap(x: 0.5, y: 0.6)
        element("hud.toc").tap()
        XCTAssertTrue(element("toc.table").waitForExistence(timeout: 5))
        sleep(1)
        shot("25-EPUB-目录")
        app.staticTexts["第四章 钟声"].firstMatch.tap()
        sleep(3)
        shot("26-EPUB-跳到第四章")
        let footer = element("epub.footer").label

        tap(x: 0.5, y: 0.6)
        element("hud.back").tap()
        XCTAssertTrue(element("book.远山来信").waitForExistence(timeout: 10))
        app.terminate()
        app.launchEnvironment["LUMINA_RESET"] = "0"
        app.launchEnvironment["LUMINA_IMPORT"] = ""
        app.launch()
        open("远山来信", page: "epub.page")
        sleep(3)
        XCTAssertEqual(element("epub.footer").label, footer, "重启后没有回到原来的位置")
        shot("27-EPUB-重启后")

        app.webViews.firstMatch.coordinate(withNormalizedOffset: CGVector(dx: 0.45, dy: 0.6)).press(forDuration: 1)
        sleep(2)
        shot("28-EPUB-划词")
    }

    func testDarkShelfAndSettings() throws {
        launch(importing: [try txt, try epub], theme: "pineSoot")
        XCTAssertTrue(element("book.远山来信").waitForExistence(timeout: 30))
        sleep(3)
        shot("30-夜间书架")
        element("book.山海旅人").press(forDuration: 2)
        XCTAssertTrue(app.buttons["重命名"].waitForExistence(timeout: 20), "长按书没有弹出菜单")
        sleep(1)
        shot("31-长按菜单")
        if #available(iOS 26, *) {
            // iOS 26 模拟器在慢机器上弹键盘时，系统会卡住整个 App 一分钟以上，测试工具读不到界面。
            // 改名这一步由 ShelfRenameTests 在 App 里直接测；这里只收起菜单。iOS 16 上照常点完全程。
            tap(x: 0.5, y: 0.93)
            sleep(2)
        } else {
            app.buttons["重命名"].tap()
            let field = app.textFields.firstMatch
            XCTAssertTrue(field.waitForExistence(timeout: 20))
            app.buttons["取消"].firstMatch.tap()
        }
        element("more").tap()
        sleep(1)
        shot("32-排序菜单")
        app.buttons["设置"].tap()
        sleep(1)
        shot("33-设置")
        app.swipeUp()
        element("settings.fonts").tap()
        XCTAssertTrue(element("fonts").waitForExistence(timeout: 5))
        sleep(1)
        shot("34-字体管理")
    }

    func testLandscape() throws {
        launch(importing: [try txt])
        open("山海旅人", page: "txt.page")
        tap(x: 0.9)
        sleep(1)
        XCUIDevice.shared.orientation = .landscapeLeft
        sleep(2)
        shot("40-横屏正文")
        tap(x: 0.5)
        sleep(1)
        shot("41-横屏菜单")
        XCUIDevice.shared.orientation = .portrait
        sleep(2)
        shot("42-转回竖屏")
    }
}
