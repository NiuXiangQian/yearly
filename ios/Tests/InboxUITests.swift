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
#endif
