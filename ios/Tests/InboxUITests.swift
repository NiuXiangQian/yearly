#if YEARLY_INBOX_TESTS && targetEnvironment(simulator)
import XCTest

final class InboxUITests: XCTestCase {
    private let app = XCUIApplication()
    private var updates: XCUIElement { app.buttons["app-tab-1"] }

    private func launch(background: Bool) {
        continueAfterFailure = false
        app.launchArguments = ["-AppleLanguages", "(zh-Hans)", "-AppleLocale", "zh_CN"]
        if background { app.launchArguments.append("--background-inbox") }
        app.launch()
        XCTAssertTrue(updates.waitForExistence(timeout: 12))
        XCTAssertEqual(updates.value as? String, "0 项未读")
    }

    private func tap(_ name: String, file: StaticString = #filePath, line: UInt = #line) {
        let button = app.buttons[name]
        XCTAssertTrue(button.waitForExistence(timeout: 6), name, file: file, line: line)
        button.tap()
    }

    func testForegroundArrivalAndReadPosition() {
        launch(background: false)
        let notice = app.buttons["家人有 3 项新上传，点按查看"]
        XCTAssertTrue(notice.waitForExistence(timeout: 45))
        XCTAssertLessThanOrEqual(notice.frame.maxY, updates.frame.minY)
        notice.tap()
        tap("看未读 3")
        tap("下一项")
        tap("media-close")
        XCTAssertTrue(app.buttons["看未读 1"].waitForExistence(timeout: 6))
        XCTAssertEqual(updates.value as? String, "1 项未读")
        XCTAssertEqual(app.buttons["updates-item-1"].value as? String, "已读")
        XCTAssertEqual(app.buttons["updates-item-2"].value as? String, "已读")
        XCTAssertEqual(app.buttons["updates-item-3"].value as? String, "未读")
        tap("看未读 1")
        tap("media-close")
        tap("未读 0")
        XCTAssertTrue(app.staticTexts["动态都看完了"].waitForExistence(timeout: 6))
        tap("查看全部动态")
        XCTAssertTrue(app.buttons["updates-item-1"].waitForExistence(timeout: 6))
        XCTAssertEqual(updates.value as? String, "0 项未读")
    }

    func testBackgroundBannerOpensInbox() {
        launch(background: true)
        let springboard = XCUIApplication(bundleIdentifier: "com.apple.springboard")
        updates.tap()
        tap("updates-settings")
        setNotifications(true, springboard: springboard)
        tap("完成")
        tap("app-tab-0")
        XCTAssertTrue(app.buttons["timeline-recent"].waitForExistence(timeout: 6))
        XCUIDevice.shared.press(.home)
        let banner = springboard.descendants(matching: .any).matching(NSPredicate(
            format: "label CONTAINS '家庭相册有新上传' OR label CONTAINS '家人有新上传'"
        )).firstMatch
        XCTAssertTrue(banner.waitForExistence(timeout: 10))
        banner.tap()
        XCTAssertTrue(app.wait(for: .runningForeground, timeout: 8))
        XCTAssertTrue(app.buttons["updates-item-1"].waitForExistence(timeout: 6))
        XCTAssertEqual(updates.value as? String, "3 项未读")
        tap("看未读 3")
        tap("media-close")
        XCTAssertTrue(app.buttons["看未读 2"].waitForExistence(timeout: 6))
        tap("updates-settings")
        setNotifications(false, springboard: springboard)
        tap("完成")
    }

    private func setNotifications(_ enabled: Bool, springboard: XCUIApplication) {
        let toggle = app.switches["系统通知"].firstMatch
        XCTAssertTrue(toggle.waitForExistence(timeout: 5))
        let target = enabled ? "1" : "0"
        if toggle.value as? String != target {
            toggle.coordinate(withNormalizedOffset: CGVector(dx: 0.9, dy: 0.5)).tap()
            let prompt = springboard.alerts.firstMatch
            if enabled && prompt.waitForExistence(timeout: 3) {
                let text = prompt.label + prompt.staticTexts.allElementsBoundByIndex.map(\.label).joined()
                guard text.contains("通知") || text.lowercased().contains("notifications") else {
                    XCTFail("Unexpected permission prompt")
                    return
                }
                let allow = prompt.buttons.matching(NSPredicate(format: "label == '允许' OR label == 'Allow'")).firstMatch
                XCTAssertTrue(allow.waitForExistence(timeout: 4))
                allow.tap()
            }
        }
        let changed = XCTNSPredicateExpectation(predicate: NSPredicate(format: "value == %@", target), object: toggle)
        wait(for: [changed], timeout: 5)
    }
}

final class SharePreviewUITests: XCTestCase {
    private let app = XCUIApplication()

    private func open(_ flags: [String] = []) {
        continueAfterFailure = false
        app.launchArguments = ["--share-review", "-AppleLanguages", "(zh-Hans)", "-AppleLocale", "zh_CN"] + flags
        app.launch()
        tap("预览访客能看到的内容")
        XCTAssertTrue(app.buttons["share-preview-item-1"].waitForExistence(timeout: 8))
    }

    private func tap(_ name: String, file: StaticString = #filePath, line: UInt = #line) {
        let button = app.buttons[name]
        XCTAssertTrue(button.waitForExistence(timeout: 8), name, file: file, line: line)
        XCTAssertTrue(button.isEnabled, name, file: file, line: line)
        button.tap()
    }

    func testPreviewGridAndReturn() {
        open()
        let first = app.buttons["share-preview-item-1"]
        let fourth = app.buttons["share-preview-item-4"]
        let fifth = app.buttons["share-preview-item-5"]
        let last = app.buttons["share-preview-item-20"]
        XCTAssertEqual(first.frame.minY, fourth.frame.minY, accuracy: 1)
        XCTAssertGreaterThan(fifth.frame.minY, first.frame.maxY)
        XCTAssertTrue(last.isHittable)
        XCTAssertLessThanOrEqual(last.frame.maxY, app.buttons["share-preview-pages"].frame.minY + 1)
        XCTAssertFalse(app.buttons["第一页"].isEnabled)
        tap("share-preview-item-8")
        XCTAssertTrue(app.staticTexts["今天第一次在沙滩上捡到了贝壳。"].waitForExistence(timeout: 5))
        tap("share-preview-close")
        tap("最后一页")
        XCTAssertTrue(app.buttons["share-preview-item-123"].waitForExistence(timeout: 5))
        XCTAssertFalse(app.buttons["下一页"].isEnabled)
        XCTAssertFalse(app.buttons["share-preview-item-124"].exists)
        tap("第一页")
        tap("下一页")
        tap("share-preview-item-40")
        XCTAssertTrue(app.staticTexts["海边的第 40 张"].waitForExistence(timeout: 5))
        tap("下一项")
        XCTAssertTrue(app.staticTexts["海边的第 41 张"].waitForExistence(timeout: 5))
        app.swipeRight()
        XCTAssertTrue(app.staticTexts["40 / 123"].waitForExistence(timeout: 5))
        app.swipeLeft()
        XCTAssertTrue(app.staticTexts["41 / 123"].waitForExistence(timeout: 5))
        tap("share-preview-close")
        XCTAssertTrue(app.buttons["share-preview-item-41"].waitForExistence(timeout: 5))
        tap("share-preview-pages")
        tap("第 81–100 项")
        XCTAssertTrue(app.buttons["share-preview-item-81"].waitForExistence(timeout: 5))
    }

    func testChangedScopeRequiresReview() {
        open(["--changed-scope"])
        tap("最后一页")
        XCTAssertTrue(app.staticTexts["内容已有变化，请重新预览。"].waitForExistence(timeout: 5))
        XCTAssertFalse(app.buttons["确认范围，生成卡片文案"].exists)
        tap("重新预览")
        XCTAssertTrue(app.buttons["share-preview-item-1"].waitForExistence(timeout: 5))
    }

    func testLargeTextKeepsPageControlsAvailable() {
        open(["-UIPreferredContentSizeCategoryName", "UICTContentSizeCategoryAccessibilityL"])
        let first = app.buttons["share-preview-item-1"]
        let fourth = app.buttons["share-preview-item-4"]
        XCTAssertGreaterThan(fourth.frame.minY, first.frame.maxY)
        XCTAssertTrue(app.buttons["share-preview-pages"].isHittable)
        XCTAssertTrue(app.buttons["确认范围，生成卡片文案"].isHittable)
        app.swipeUp()
        XCTAssertFalse(app.buttons["share-preview-close"].exists)
        tap("最后一页")
        XCTAssertTrue(app.buttons["share-preview-item-123"].waitForExistence(timeout: 5))
    }

    func testSwipeAndRetryPreserveTheCurrentPage() {
        open(["--fail-page"])
        app.buttons["share-preview-item-12"].swipeLeft()
        XCTAssertTrue(app.buttons["share-preview-item-21"].waitForExistence(timeout: 5))
        // The screen edge is reserved for iOS back navigation.
        app.buttons["share-preview-item-30"].swipeRight()
        XCTAssertTrue(app.buttons["share-preview-item-1"].waitForExistence(timeout: 5))
        tap("下一页")
        tap("下一页")
        XCTAssertTrue(app.buttons["重试加载"].waitForExistence(timeout: 5))
        XCTAssertTrue(app.buttons["share-preview-item-21"].exists)
        XCTAssertFalse(app.buttons["确认范围，生成卡片文案"].exists)
        tap("重试加载")
        XCTAssertTrue(app.buttons["share-preview-item-41"].waitForExistence(timeout: 5))
    }

    func testLargeShareRangeMenu() {
        open(["--large-share"])
        tap("share-preview-pages")
        tap("第 201–400 项")
        tap("第 301–320 项")
        XCTAssertTrue(app.buttons["share-preview-item-301"].waitForExistence(timeout: 5))
        tap("最后一页")
        XCTAssertTrue(app.buttons["share-preview-item-405"].waitForExistence(timeout: 5))
        XCTAssertFalse(app.buttons["下一页"].isEnabled)
    }

    func testCopyOfSmallSelectionHasNoPager() {
        continueAfterFailure = false
        app.launchArguments = ["--share-review", "-AppleLanguages", "(zh-Hans)", "-AppleLocale", "zh_CN"]
        app.launch()
        tap("分享记录")
        let previous = app.buttons.matching(NSPredicate(format: "label CONTAINS %@", "周末看海")).firstMatch
        XCTAssertTrue(previous.waitForExistence(timeout: 5))
        previous.tap()
        tap("按原范围创建新链接")
        tap("继续预览")
        XCTAssertTrue(app.buttons["share-preview-item-3"].waitForExistence(timeout: 5))
        XCTAssertFalse(app.buttons["share-preview-item-4"].exists)
        XCTAssertFalse(app.buttons["share-preview-pages"].exists)
        tap("share-preview-item-1")
        XCTAssertTrue(app.staticTexts["海边的第 1 张"].waitForExistence(timeout: 5))
        XCTAssertFalse(app.buttons["上一项"].isEnabled)
        tap("share-preview-close")
        XCTAssertTrue(app.buttons["确认范围，生成卡片文案"].waitForExistence(timeout: 5))
    }
}
#endif
