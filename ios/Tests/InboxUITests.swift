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

    func testPrivateDiaryDraftSurvivesReopening() {
        continueAfterFailure = false
        app.launchArguments = ["-AppleLanguages", "(zh-Hans)", "-AppleLocale", "zh_CN", "--diary-draft"]
        app.launch()
        tap("新建日记")
        let title = app.textFields["diary-title"]
        XCTAssertTrue(title.waitForExistence(timeout: 6))
        title.tap()
        title.typeText("Park")
        let toggle = app.switches["diary-visibility"].firstMatch
        toggle.coordinate(withNormalizedOffset: CGVector(dx: 0.93, dy: 0.5)).tap()
        XCTAssertTrue(app.staticTexts["仅管理员可见。正式保存后你也无法查看。"].waitForExistence(timeout: 4))
        tap("保存到本机草稿")
        tap("新建日记")
        XCTAssertTrue(title.waitForExistence(timeout: 6))
        XCTAssertEqual(title.value as? String, "Park")
        XCTAssertEqual(toggle.value as? String, "0")
        tap("保存")
        XCTAssertTrue(app.staticTexts["已提交仅管理员可见"].waitForExistence(timeout: 6))
        tap("新建日记")
        XCTAssertTrue(toggle.waitForExistence(timeout: 6))
        XCTAssertEqual(toggle.value as? String, "1")
        XCTAssertFalse(app.buttons["保存"].isEnabled)
    }

    func testTextOnlyDiaryRequiresVisibilityBeforeSaving() {
        continueAfterFailure = false
        app.launchArguments = ["-AppleLanguages", "(zh-Hans)", "-AppleLocale", "zh_CN", "--diary-draft", "--text-only"]
        app.launch()
        tap("新建日记")
        XCTAssertTrue(app.staticTexts["草稿未记录可见范围，请在保存前选择。"].waitForExistence(timeout: 6))
        XCTAssertFalse(app.buttons["保存"].isEnabled)
        tap("仅管理员可见")
        tap("保存")
        XCTAssertTrue(app.staticTexts["已提交仅管理员可见"].waitForExistence(timeout: 6))
    }

    func testSameNameUploadReceiptsOpenOnlyTheirOwnPhotos() {
        continueAfterFailure = false
        app.launchArguments = ["--upload-receipts", "-AppleLanguages", "(zh-Hans)", "-AppleLocale", "zh_CN"]
        app.launch()
        tap("upload-stage-transfers")
        tap("查看第 2 批 · 1 项")
        XCTAssertTrue(app.buttons["album-item-media-103"].waitForExistence(timeout: 8))
        XCTAssertFalse(app.buttons["album-item-media-101"].exists)
        XCTAssertFalse(app.buttons["album-item-media-102"].exists)
        app.navigationBars.buttons.firstMatch.tap()
        tap("查看第 1 批 · 2 项")
        XCTAssertTrue(app.buttons["album-item-media-101"].waitForExistence(timeout: 8))
        XCTAssertTrue(app.buttons["album-item-media-102"].exists)
        XCTAssertFalse(app.buttons["album-item-media-103"].exists)
    }

    func testForegroundArrivalAndReadPosition() {
        launch(background: false)
        let notice = app.buttons["糖果的爸爸上传了 3 张照片，点按查看"]
        XCTAssertTrue(notice.waitForExistence(timeout: 45))
        XCTAssertLessThanOrEqual(notice.frame.maxY, updates.frame.minY)
        notice.tap()
        XCTAssertTrue(app.buttons["updates-all"].waitForExistence(timeout: 6))
        XCTAssertTrue(app.staticTexts["糖果的爸爸上传了 3 张照片"].waitForExistence(timeout: 6))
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
        tap("updates-all")
        tap("未读 0")
        XCTAssertTrue(app.staticTexts["动态都看完了"].waitForExistence(timeout: 6))
        tap("查看全部动态")
        XCTAssertTrue(app.buttons["updates-item-1"].waitForExistence(timeout: 6))
        XCTAssertEqual(updates.value as? String, "0 项未读")
    }

    func testFailedPreviewStaysUnreadUntilSuccessfulRetry() {
        continueAfterFailure = false
        app.launchArguments = ["--retry-preview", "-AppleLanguages", "(zh-Hans)", "-AppleLocale", "zh_CN"]
        app.launch()
        tap("app-tab-1")
        tap("看未读 3")
        XCTAssertTrue(app.buttons["重试预览"].waitForExistence(timeout: 6))
        tap("media-close")
        XCTAssertTrue(app.buttons["看未读 3"].waitForExistence(timeout: 6))
        XCTAssertEqual(updates.value as? String, "3 项未读")
        tap("看未读 3")
        tap("重试预览")
        XCTAssertTrue(app.buttons["重试预览"].waitForNonExistence(timeout: 6))
        XCTAssertTrue(app.images["影像预览"].firstMatch.waitForExistence(timeout: 6))
        tap("media-close")
        XCTAssertTrue(app.buttons["看未读 2"].waitForExistence(timeout: 6))
        XCTAssertEqual(app.buttons["updates-item-1"].value as? String, "已读")
        XCTAssertEqual(app.buttons["updates-item-2"].value as? String, "未读")
        tap("未读 2")
        XCTAssertTrue(app.staticTexts["糖果的爸爸 上传了 3 项"].waitForExistence(timeout: 6))
        XCTAssertFalse(app.buttons["updates-item-1"].exists)
    }

    func testBackgroundBannerOpensInbox() {
        launch(background: true)
        let springboard = XCUIApplication(bundleIdentifier: "com.apple.springboard")
        let prompt = springboard.alerts.firstMatch
        if prompt.waitForExistence(timeout: 3) {
            let text = prompt.label + prompt.staticTexts.allElementsBoundByIndex.map(\.label).joined()
            XCTAssertTrue(text.contains("通知") || text.lowercased().contains("notifications"))
            let allow = prompt.buttons.matching(NSPredicate(format: "label == '允许' OR label == 'Allow'")).firstMatch
            XCTAssertTrue(allow.waitForExistence(timeout: 4))
            allow.tap()
        }
        updates.tap()
        tap("updates-settings")
        checkNotifications(true)
        tap("完成")
        tap("app-tab-0")
        XCTAssertTrue(app.buttons["timeline-recent"].waitForExistence(timeout: 6))
        XCUIDevice.shared.press(.home)
        let banner = springboard.descendants(matching: .any).matching(NSPredicate(
            format: "label CONTAINS '糖果的爸爸上传了 3 张照片'"
        )).firstMatch
        XCTAssertTrue(banner.waitForExistence(timeout: 10))
        banner.tap()
        XCTAssertTrue(app.wait(for: .runningForeground, timeout: 8))
        XCTAssertTrue(app.buttons["updates-item-1"].waitForExistence(timeout: 6))
        XCTAssertTrue(app.buttons["updates-all"].exists)
        XCTAssertEqual(updates.value as? String, "3 项未读")
        tap("看未读 3")
        tap("media-close")
        XCTAssertTrue(app.buttons["看未读 2"].waitForExistence(timeout: 6))
        tap("updates-settings")
        app.switches["系统通知"].firstMatch.coordinate(withNormalizedOffset: CGVector(dx: 0.9, dy: 0.5)).tap()
        checkNotifications(false)
        tap("完成")
    }

    private func checkNotifications(_ enabled: Bool) {
        let toggle = app.switches["系统通知"].firstMatch
        XCTAssertTrue(toggle.waitForExistence(timeout: 5))
        let target = enabled ? "1" : "0"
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

    func testFilteredShareRequiresConsentAndPreservesProfileAndDates() {
        continueAfterFailure = false
        app.launchArguments = ["--share-review", "--profile-detail", "--filtered-share",
                               "-AppleLanguages", "(zh-Hans)", "-AppleLocale", "zh_CN"]
        app.launch()
        let toggle = app.switches["share-confirm-scope"].firstMatch
        XCTAssertTrue(toggle.waitForExistence(timeout: 8))
        XCTAssertTrue(app.staticTexts["日期链接不会沿用这些筛选条件 · 媒体类型"].exists)
        XCTAssertFalse(app.buttons["预览访客能看到的内容"].isEnabled)
        if !toggle.isHittable { app.swipeUp() }
        toggle.coordinate(withNormalizedOffset: CGVector(dx: 0.94, dy: 0.5)).tap()
        tap("预览访客能看到的内容")
        XCTAssertTrue(app.buttons["share-preview-item-1"].waitForExistence(timeout: 8))
    }

    func testGuestPhotoCanEnterAndExitFullScreen() {
        open()
        tap("share-preview-item-1")
        tap("media-fullscreen")
        XCTAssertFalse(app.buttons["share-preview-close"].isHittable)
        tap("media-exit-fullscreen")
        tap("share-preview-close")
        XCTAssertTrue(app.buttons["share-preview-item-1"].waitForExistence(timeout: 5))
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

final class FamilyDetailUITests: XCTestCase {
    private let app = XCUIApplication()
    private var timeline: XCUIElement { app.buttons["profile-timeline"] }
    private var age: XCUIElement { app.buttons["profile-age"] }
    private var edit: XCUIElement { app.buttons["profile-edit"] }

    private func open(_ id: Int = 1, flags: [String] = []) {
        continueAfterFailure = false
        app.launchArguments = ["--profile-detail", "-AppleLanguages", "(zh-Hans)", "-AppleLocale", "zh_CN"] + flags
        app.launch()
        let family = app.buttons["app-tab-3"]
        XCTAssertTrue(family.waitForExistence(timeout: 10))
        family.tap()
        let link = app.buttons["family-info-\(id)"]
        XCTAssertTrue(link.waitForExistence(timeout: 8))
        link.tap()
        XCTAssertTrue(timeline.waitForExistence(timeout: 6))
    }

    private func checkActions() {
        XCTAssertGreaterThanOrEqual(timeline.frame.width, app.frame.width - 44)
        XCTAssertEqual(timeline.frame.width, age.frame.width, accuracy: 1)
        XCTAssertGreaterThanOrEqual(age.frame.minY - timeline.frame.maxY, 8)
        for action in [timeline, age] {
            XCTAssertGreaterThanOrEqual(action.frame.height, 44)
            XCTAssertLessThanOrEqual(action.frame.height, 50)
            XCTAssertTrue(action.isHittable)
        }
    }

    private func capture(_ name: String) {
        let image = XCTAttachment(screenshot: XCUIScreen.main.screenshot())
        image.name = name
        image.lifetime = .keepAlways
        add(image)
    }

    func testChildActionsAndReturn() {
        open()
        checkActions()
        capture("profile-normal")
        edit.tap()
        XCTAssertTrue(app.navigationBars["编辑家人资料"].waitForExistence(timeout: 5))
        app.buttons["取消"].tap()
        app.buttons["profile-history"].tap()
        XCTAssertTrue(app.navigationBars["修改日志"].waitForExistence(timeout: 5))
        app.buttons["完成"].tap()
        age.tap()
        XCTAssertTrue(app.navigationBars["按年龄看"].waitForExistence(timeout: 5))
        app.buttons["关闭"].tap()
        timeline.tap()
        XCTAssertTrue(app.navigationBars["禾禾的相册"].waitForExistence(timeout: 6))
        app.navigationBars.buttons.firstMatch.tap()
        XCTAssertTrue(age.waitForExistence(timeout: 5))
        checkActions()

        app.navigationBars.buttons.firstMatch.tap()
        let directAlbum = app.buttons["family-album-1"]
        XCTAssertTrue(directAlbum.waitForExistence(timeout: 5))
        directAlbum.tap()
        XCTAssertTrue(app.navigationBars["禾禾的相册"].waitForExistence(timeout: 6))
        app.navigationBars.buttons.firstMatch.tap()
        XCTAssertTrue(directAlbum.waitForExistence(timeout: 5))
    }

    func testViewerAndPetDoNotShowUnavailableActions() {
        open(2, flags: ["--viewer"])
        XCTAssertFalse(edit.exists)
        XCTAssertFalse(age.exists)
        XCTAssertTrue(timeline.isHittable)
        XCTAssertGreaterThanOrEqual(timeline.frame.width, app.frame.width - 44)
    }

    func testLandscapeShowsBothActionsAndReturnsToSameProfile() {
        open(flags: ["--viewer"])
        XCTAssertFalse(edit.exists)
        XCUIDevice.shared.orientation = .landscapeLeft
        defer { XCUIDevice.shared.orientation = .portrait }
        XCTAssertTrue(app.frame.width > app.frame.height)
        XCTAssertTrue(timeline.isHittable)
        XCTAssertTrue(age.isHittable)
        XCTAssertEqual(timeline.frame.width, age.frame.width, accuracy: 1)
        XCTAssertGreaterThanOrEqual(timeline.frame.width, 260)
        XCTAssertGreaterThanOrEqual(age.frame.minY - timeline.frame.maxY, 8)
        capture("profile-landscape")
        app.buttons["profile-history"].tap()
        XCTAssertTrue(app.navigationBars["修改日志"].waitForExistence(timeout: 5))
        app.buttons["完成"].tap()
        timeline.tap()
        XCTAssertTrue(app.navigationBars["禾禾的相册"].waitForExistence(timeout: 6))
        app.navigationBars.buttons.firstMatch.tap()
        XCTAssertTrue(age.waitForExistence(timeout: 5))
        app.navigationBars.buttons.firstMatch.tap()
        XCTAssertTrue(app.buttons["family-info-1"].waitForExistence(timeout: 5))
    }

    func testLargestTextKeepsAgePhrasesTogether() {
        open(flags: ["-UIPreferredContentSizeCategoryName", "UICTContentSizeCategoryAccessibilityXXXL"])
        XCTAssertEqual(age.frame.width, timeline.frame.width, accuracy: 1)
        XCTAssertGreaterThanOrEqual(age.frame.minY - timeline.frame.maxY, 8)
        XCTAssertGreaterThan(age.frame.height, 60)
        XCTAssertLessThanOrEqual(age.frame.height, 166)
        if !age.isHittable { app.swipeUp() }
        XCTAssertTrue(age.isHittable)
        capture("profile-largest")
        age.tap()
        XCTAssertTrue(app.navigationBars["按年龄看"].waitForExistence(timeout: 5))
    }
}

final class TimelineAgeUITests: XCTestCase {
    private let app = XCUIApplication()

    private func header(_ day: String) -> XCUIElement {
        app.descendants(matching: .any)["album-day-" + day]
    }

    private func launch(_ flags: [String] = []) {
        continueAfterFailure = false
        app.launchArguments = ["--date-rail", "--day-ages", "-AppleLanguages", "(zh-Hans)", "-AppleLocale", "zh_CN"] + flags
        app.launch()
        XCTAssertTrue(header("2026-12-24").waitForExistence(timeout: 10))
    }

    func testAgesBelongToTheDayAndLeaveTheGridIntact() {
        launch()
        let first = header("2026-12-24")
        let second = header("2026-10-06")
        XCTAssertEqual(first.label.components(separatedBy: "禾禾 8个月12天").count, 2)
        XCTAssertFalse(first.label.contains("豆豆"))
        XCTAssertTrue(second.waitForExistence(timeout: 5))
        XCTAssertTrue(second.label.contains("禾禾 5个月24天"))
        XCTAssertTrue(second.label.contains("小满 3岁2个月"))
        let photo = app.buttons["album-item-media-1"]
        XCTAssertEqual(photo.frame.minY, app.buttons["album-item-media-3"].frame.minY, accuracy: 1)
        XCTAssertLessThanOrEqual(first.frame.maxY, photo.frame.minY)
        let originalFrame = photo.frame
        app.buttons["timeline-rail-toggle"].tap()
        let pin = app.buttons["timeline-rail-pin"]
        XCTAssertTrue(pin.waitForExistence(timeout: 3))
        pin.tap()
        XCTAssertLessThan(first.frame.maxX, app.descendants(matching: .any)["timeline-rail"].frame.minX)
        XCTAssertEqual(photo.frame.minY, originalFrame.minY, accuracy: 1)
        XCTAssertTrue(first.label.contains("禾禾 8个月12天"))
        XCTAssertLessThanOrEqual(second.frame.maxY, app.buttons["album-item-media-7"].frame.minY)
        app.buttons["timeline-rail-toggle"].tap()
        app.swipeUp()
        let third = header("2026-08-18")
        XCTAssertTrue(third.waitForExistence(timeout: 5))
        XCTAssertFalse(third.label.contains("豆豆") || third.label.contains("岁") || third.label.contains("个月"))
    }

    func testLargeTextKeepsAgeAboveFirstPhoto() {
        launch(["-UIPreferredContentSizeCategoryName", "UICTContentSizeCategoryAccessibilityL"])
        let first = header("2026-12-24")
        let photo = app.buttons["album-item-media-1"]
        XCTAssertTrue(photo.waitForExistence(timeout: 5))
        XCTAssertTrue(first.label.contains("禾禾 8个月12天"))
        XCTAssertLessThanOrEqual(first.frame.maxY, photo.frame.minY)
        XCTAssertTrue(photo.isHittable)
        XCTAssertTrue(app.buttons["当天操作"].firstMatch.isHittable)
        XCTAssertTrue(app.buttons["timeline-select"].isHittable)
    }
}

final class TimelineRailUITests: XCTestCase {
    private let app = XCUIApplication()
    private var rail: XCUIElement { app.descendants(matching: .any)["timeline-rail"] }
    private var toggle: XCUIElement { app.buttons["timeline-rail-toggle"] }
    private var first: XCUIElement { app.buttons["album-item-media-1"] }
    private var pin: XCUIElement { app.buttons["timeline-rail-pin"] }

    private func launch(flags: [String] = []) {
        continueAfterFailure = false
        app.launchArguments = ["--date-rail", "-AppleLanguages", "(zh-Hans)", "-AppleLocale", "zh_CN"] + flags
        app.launch()
        XCTAssertTrue(first.waitForExistence(timeout: 10))
        XCTAssertFalse(rail.exists)
    }

    private func openMediaActions(_ photo: XCUIElement) {
        photo.tap()
        let actions = app.buttons["影像操作"]
        XCTAssertTrue(actions.waitForExistence(timeout: 6))
        actions.tap()
    }

    func testMemberOnlySeesUnavailableWhenTryingToDeleteAnotherUpload() {
        launch(flags: ["--member-album"])
        XCTAssertFalse(app.descendants(matching: .any)["已锁定"].exists)
        openMediaActions(first)
        XCTAssertFalse(app.alerts["暂时无法操作"].exists)
        app.buttons["移到回收站"].tap()
        let unavailable = app.alerts["暂时无法操作"]
        XCTAssertTrue(unavailable.waitForExistence(timeout: 5))
        XCTAssertFalse(app.alerts["移到回收站？"].exists)
        unavailable.buttons["好"].tap()
        XCTAssertEqual(app.buttons["media-info"].label, "影像信息")
        app.buttons["media-close"].tap()
        XCTAssertTrue(first.waitForExistence(timeout: 5))
        openMediaActions(app.buttons["album-item-media-2"])
        app.buttons["移到回收站"].tap()
        let confirmation = app.alerts["移到回收站？"]
        XCTAssertTrue(confirmation.waitForExistence(timeout: 5))
        confirmation.buttons["取消"].tap()
        XCTAssertEqual(app.buttons["media-info"].label, "编辑影像")
    }

    func testAdminStillConfirmsBeforeDeletingAnotherUpload() {
        launch()
        openMediaActions(first)
        app.buttons["移到回收站"].tap()
        XCTAssertTrue(app.alerts["移到回收站？"].waitForExistence(timeout: 5))
        app.alerts["移到回收站？"].buttons["取消"].tap()
    }

    func testViewerHasNoMediaDeleteAction() {
        launch(flags: ["--viewer"])
        openMediaActions(first)
        XCTAssertFalse(app.buttons["移到回收站"].exists)
    }

    func testFavoritePinMovesItemAboveItsDayAndBack() {
        launch()
        app.buttons["timeline-favorites"].tap()
        let one = app.buttons["album-item-media-1"]
        let two = app.buttons["album-item-media-2"]
        let action = app.buttons["media-favorite-pin"]
        XCTAssertTrue(two.waitForExistence(timeout: 6))
        XCTAssertFalse(app.buttons["置顶"].exists)
        XCTAssertFalse(app.buttons["favorite-pin-2"].exists)
        XCTAssertEqual(two.frame.midY, one.frame.midY, accuracy: 1)
        two.tap()
        XCTAssertTrue(action.waitForExistence(timeout: 6))
        XCTAssertEqual(action.label, "置顶")
        action.tap()
        XCTAssertTrue(action.wait(for: \.label, toEqual: "取消置顶", timeout: 6))
        app.buttons["media-close"].tap()
        XCTAssertTrue(two.waitForExistence(timeout: 6))
        XCTAssertFalse(app.buttons["取消置顶"].exists)
        XCTAssertFalse(app.buttons["置顶"].exists)
        XCTAssertLessThan(two.frame.midY, one.frame.midY)
        two.tap()
        XCTAssertTrue(action.waitForExistence(timeout: 6))
        XCTAssertEqual(action.label, "取消置顶")
        action.tap()
        XCTAssertTrue(action.wait(for: \.label, toEqual: "置顶", timeout: 6))
        app.buttons["media-close"].tap()
        XCTAssertTrue(two.waitForExistence(timeout: 6))
        XCTAssertEqual(two.frame.midY, one.frame.midY, accuracy: 1)
    }

    func testPhotoFullScreenRotatesAndReturnsToDetails() {
        XCUIDevice.shared.orientation = .portrait
        addTeardownBlock { XCUIDevice.shared.orientation = .portrait }
        launch()
        first.tap()
        let enter = app.buttons["media-fullscreen"]
        let exit = app.buttons["media-exit-fullscreen"]
        XCTAssertTrue(enter.waitForExistence(timeout: 6))
        enter.tap()
        XCTAssertTrue(exit.waitForExistence(timeout: 5))
        XCTAssertFalse(app.buttons["media-close"].isHittable)
        XCUIDevice.shared.orientation = .landscapeLeft
        XCTAssertGreaterThan(app.frame.width, app.frame.height)
        XCTAssertTrue(exit.wait(for: \.isHittable, toEqual: true, timeout: 5))
        exit.tap()
        XCTAssertTrue(app.buttons["media-close"].waitForExistence(timeout: 5))
    }

    func testClearFiltersStaysVisibleWhileScrolling() {
        launch()
        let clear = app.buttons["timeline-clear-filters"]
        XCTAssertFalse(clear.exists)
        app.buttons["timeline-year"].tap()
        app.buttons["2026年"].tap()
        XCTAssertTrue(clear.waitForExistence(timeout: 4))
        XCTAssertEqual(clear.label, "清空筛选")
        let position = clear.frame
        XCTAssertGreaterThanOrEqual(position.height, 44)
        app.swipeUp()
        XCTAssertFalse(first.exists && first.isHittable)
        XCTAssertEqual(clear.frame, position)
        clear.tap()
        XCTAssertFalse(clear.exists)
        XCTAssertEqual(app.buttons["timeline-year"].label, "全部年份")
    }

    func testClearFromSheetRestoresEmptyResultsInOneTap() {
        launch()
        let filters = app.buttons["timeline-filters"]
        let sheetClear = app.buttons["filter-sheet-clear"]
        filters.tap()
        XCTAssertFalse(sheetClear.isEnabled)
        app.buttons["照片"].tap()
        sheetClear.tap()
        XCTAssertFalse(sheetClear.isEnabled)
        app.buttons["视频"].tap()
        app.buttons["应用筛选"].tap()
        XCTAssertTrue(app.staticTexts["没有符合条件的影像"].waitForExistence(timeout: 5))
        XCTAssertTrue(app.buttons["timeline-clear-filters"].isHittable)
        filters.tap()
        sheetClear.tap()
        XCTAssertTrue(first.waitForExistence(timeout: 5))
        XCTAssertFalse(sheetClear.exists)
        XCTAssertFalse(app.buttons["timeline-clear-filters"].exists)
    }

    func testClearingInMapAndSearchLeavesAlbumFiltered() {
        launch()
        app.buttons["timeline-filters"].tap()
        app.buttons["照片"].tap()
        app.buttons["应用筛选"].tap()
        let albumClear = app.buttons["timeline-clear-filters"]
        XCTAssertTrue(albumClear.waitForExistence(timeout: 4))
        app.buttons["timeline-photo-map"].tap()
        let mapClear = app.buttons["photo-map-clear-filters"]
        XCTAssertTrue(mapClear.waitForExistence(timeout: 5))
        mapClear.tap()
        XCTAssertFalse(mapClear.exists)
        app.navigationBars.buttons.firstMatch.tap()
        XCTAssertTrue(albumClear.waitForExistence(timeout: 4))
        app.buttons["timeline-search"].tap()
        XCTAssertTrue(app.buttons["search-clear-filters"].waitForExistence(timeout: 4))
        app.buttons["搜索筛选"].tap()
        app.buttons["filter-sheet-clear"].tap()
        XCTAssertFalse(app.buttons["search-clear-filters"].exists)
        app.navigationBars.buttons.firstMatch.tap()
        XCTAssertTrue(albumClear.waitForExistence(timeout: 4))
    }

    func testFloatingRailAndReturn() {
        launch()
        let before = first.frame
        toggle.tap()
        XCTAssertTrue(pin.waitForExistence(timeout: 3))
        pin.tap()
        XCTAssertTrue(rail.exists)
        XCTAssertEqual(rail.frame.maxX, app.frame.maxX, accuracy: 1)
        XCTAssertEqual(rail.frame.width, 44, accuracy: 1)
        XCTAssertGreaterThan(rail.frame.minX, app.buttons["album-item-media-3"].frame.midX)
        XCTAssertEqual(first.frame, before)
        let start = rail.coordinate(withNormalizedOffset: CGVector(dx: 0.78, dy: 0.04))
        let end = rail.coordinate(withNormalizedOffset: CGVector(dx: 0.78, dy: 0.62))
        start.press(forDuration: 0.2, thenDragTo: end, withVelocity: .slow, thenHoldForDuration: 0.45)
        let undo = app.buttons["timeline-rail-undo"]
        XCTAssertTrue(undo.waitForExistence(timeout: 4))
        let target = app.buttons["album-item-media-109"]
        XCTAssertTrue(target.waitForExistence(timeout: 4))
        XCTAssertTrue(target.isHittable)
        XCTAssertEqual(rail.value as? String, "2023-12-24")
        XCTAssertTrue(rail.exists)
        undo.tap()
        XCTAssertTrue(first.waitForExistence(timeout: 6))
        XCTAssertTrue(first.isHittable)
        XCTAssertEqual(first.frame.minX, before.minX, accuracy: 1)
        XCTAssertEqual(first.frame.minY, before.minY, accuracy: 1)
        XCTAssertEqual(first.frame.width, before.width, accuracy: 1)
        app.buttons["timeline-rail-close"].tap()
        XCTAssertFalse(rail.exists)
        XCTAssertFalse(pin.exists)
    }

    // The fixture has five years of six dates each. The January edge is the
    // last of those six dates in the default newest-first order.
    private func tapYear(_ year: Int) {
        let index = (2026 - year) * 6 + 5
        let height = rail.frame.height
        let y = (11 + CGFloat(index) / 29 * (height - 22)) / height
        rail.coordinate(withNormalizedOffset: CGVector(dx: 0.35, dy: y)).tap()
    }

    func testYearSkipsAnUnloadedDiaryDay() {
        launch(flags: ["--diary-year-start"])
        toggle.tap()
        pin.tap()
        tapYear(2024)
        XCTAssertTrue(app.buttons["album-item-media-97"].waitForExistence(timeout: 5))
        XCTAssertTrue(app.buttons["album-item-media-97"].isHittable)
        XCTAssertEqual(rail.value as? String, "2024-04-14")
    }

    func testYearWithNewYearsDayLandsOnJanuaryFirst() {
        launch()
        toggle.tap()
        pin.tap()
        tapYear(2025)
        XCTAssertTrue(app.buttons["album-item-media-67"].waitForExistence(timeout: 5))
        XCTAssertEqual(rail.value as? String, "2025-01-01")
    }

    func testUndoRestoresPartiallyScrolledRow() {
        launch()
        let cell = app.buttons["album-item-media-9"]
        let initial = cell.frame.minY
        let start = app.coordinate(withNormalizedOffset: CGVector(dx: 0.83, dy: 0.74))
        let end = app.coordinate(withNormalizedOffset: CGVector(dx: 0.83, dy: 0.50))
        start.press(forDuration: 0.15, thenDragTo: end, withVelocity: .slow, thenHoldForDuration: 0.45)
        let before = cell.frame
        XCTAssertLessThan(before.minY, initial - 50)
        XCTAssertFalse(rail.exists)
        toggle.tap()
        pin.tap()
        XCTAssertEqual(cell.frame.minY, before.minY, accuracy: 1)
        tapYear(2024)
        let undo = app.buttons["timeline-rail-undo"]
        XCTAssertTrue(undo.waitForExistence(timeout: 5))
        XCTAssertTrue(app.buttons["album-item-media-103"].isHittable)
        undo.tap()
        XCTAssertTrue(cell.waitForExistence(timeout: 5))
        XCTAssertEqual(cell.frame.minY, before.minY, accuracy: 1)
        XCTAssertEqual(cell.frame.minX, before.minX, accuracy: 1)
    }

    func testRailDoesNotBlockPhotosOrSelection() {
        launch()
        toggle.tap()
        XCTAssertTrue(rail.waitForExistence(timeout: 3))
        XCTAssertTrue(rail.waitForNonExistence(timeout: 5))
        toggle.tap()
        pin.tap()
        // Tap the middle of the last column at the same height as the rail.
        let photo = app.buttons["album-item-media-6"]
        XCTAssertGreaterThan(photo.frame.midY, rail.frame.minY)
        XCTAssertLessThan(photo.frame.midY, rail.frame.maxY)
        XCTAssertLessThan(photo.frame.midX, rail.frame.minX)
        photo.coordinate(withNormalizedOffset: CGVector(dx: 0.5, dy: 0.5)).tap()
        XCTAssertTrue(app.buttons["media-close"].waitForExistence(timeout: 6))
        app.buttons["media-close"].tap()
        app.buttons["timeline-select"].tap()
        XCTAssertFalse(rail.exists)
        XCTAssertFalse(pin.exists)
    }

    func testRightRailKeepsVideoAndDayMenuReachable() {
        launch(flags: ["--rail-badges"])
        let video = app.buttons["album-item-media-6"]
        let before = video.frame
        toggle.tap()
        pin.tap()
        XCTAssertEqual(video.frame, before)
        XCTAssertTrue((video.value as? String)?.contains("0:12") == true)
        XCTAssertTrue(video.isHittable)
        let actions = app.buttons.matching(identifier: "当天操作").element(boundBy: 1)
        XCTAssertLessThan(actions.frame.maxX, rail.frame.minX)
        XCTAssertGreaterThan(actions.frame.midY, rail.frame.minY)
        XCTAssertLessThan(actions.frame.midY, rail.frame.maxY)
        actions.tap()
        XCTAssertTrue(app.buttons["当天设置"].waitForExistence(timeout: 3))
        XCTAssertFalse(app.buttons["timeline-rail-undo"].exists)
    }

    func testLeftSidePersistsButRailStartsHidden() {
        launch()
        app.buttons["更多时间线操作"].tap()
        app.buttons.matching(NSPredicate(format: "label BEGINSWITH %@", "日期轴位置")).firstMatch.tap()
        app.buttons["左侧"].tap()
        // Menu dismissal already waited for the transition. Inspect before the idle timer folds it.
        XCTAssertTrue(rail.exists)
        XCTAssertEqual(rail.frame.minX, app.frame.minX, accuracy: 1)
        launch(flags: ["--keep-rail-side"])
        toggle.tap()
        XCTAssertTrue(rail.waitForExistence(timeout: 3))
        XCTAssertEqual(rail.frame.minX, app.frame.minX, accuracy: 1)
        XCTAssertLessThan(rail.frame.maxX, app.buttons["album-item-media-4"].frame.midX)
        toggle.tap()
        XCTAssertFalse(rail.exists)
    }

    private func scrollQuickly() {
        let start = app.coordinate(withNormalizedOffset: CGVector(dx: 0.83, dy: 0.74))
        let end = app.coordinate(withNormalizedOffset: CGVector(dx: 0.83, dy: 0.48))
        start.press(forDuration: 0.1, thenDragTo: end, withVelocity: .fast, thenHoldForDuration: 0.1)
        XCTAssertTrue(rail.exists)
        XCTAssertGreaterThan(rail.frame.height, 200)
        XCTAssertEqual(rail.frame.maxX, app.frame.maxX, accuracy: 1)
    }

    func testFastScrollImmediatelyOffersFullRailAndPin() {
        launch()
        scrollQuickly()
        XCTAssertTrue(pin.isHittable)
        pin.tap()
        XCTAssertTrue(rail.exists)
        pin.tap()
        XCTAssertTrue(rail.waitForNonExistence(timeout: 5))
    }

    func testSlowJumpCanBeCancelledWithoutMovingPhotos() {
        launch(flags: ["--slow-jump"])
        let cell = app.buttons["album-item-media-9"]
        let start = app.coordinate(withNormalizedOffset: CGVector(dx: 0.83, dy: 0.74))
        let end = app.coordinate(withNormalizedOffset: CGVector(dx: 0.83, dy: 0.50))
        start.press(forDuration: 0.15, thenDragTo: end, withVelocity: .slow, thenHoldForDuration: 0.45)
        let before = cell.frame
        toggle.tap()
        pin.tap()
        tapYear(2024)
        XCTAssertTrue(app.staticTexts["正在定位 2024-02-03"].waitForExistence(timeout: 1.5))
        XCTAssertEqual(cell.frame.minY, before.minY, accuracy: 1)
        app.buttons["timeline-rail-cancel"].tap()
        XCTAssertFalse(app.buttons["timeline-rail-cancel"].exists)
        XCTAssertFalse(app.buttons["album-item-media-103"].waitForExistence(timeout: 3))
        XCTAssertEqual(cell.frame.minY, before.minY, accuracy: 1)
        XCTAssertFalse(app.buttons["timeline-rail-undo"].exists)
    }

    func testTapYearRetriesTheSameWindow() {
        launch(flags: ["--fail-jump"])
        let before = first.frame
        toggle.tap()
        pin.tap()
        tapYear(2024)
        let retry = app.buttons["重新加载"]
        XCTAssertTrue(retry.waitForExistence(timeout: 5))
        XCTAssertTrue(app.staticTexts["未能定位到 2024-02-03"].exists)
        XCTAssertEqual(first.frame, before)
        XCTAssertFalse(app.staticTexts["已定位到 2024-02-03"].exists)
        XCTAssertFalse(app.buttons["timeline-rail-undo"].exists)
        retry.tap()
        let target = app.buttons["album-item-media-103"]
        XCTAssertTrue(target.waitForExistence(timeout: 5))
        XCTAssertTrue(target.isHittable)
        XCTAssertEqual(rail.value as? String, "2024-02-03")
        XCTAssertTrue(app.buttons["timeline-rail-undo"].waitForExistence(timeout: 3))
        app.buttons["timeline-rail-close"].tap()
        XCTAssertFalse(rail.exists)
    }

    func testRemovedDayStillAllowsUndo() {
        launch(flags: ["--removed-day"])
        toggle.tap()
        pin.tap()
        tapYear(2024)
        XCTAssertTrue(app.staticTexts["2024-02-03 当天暂无影像"].waitForExistence(timeout: 5))
        let back = app.buttons["timeline-rail-undo"]
        XCTAssertTrue(back.waitForExistence(timeout: 3))
        back.tap()
        XCTAssertTrue(first.waitForExistence(timeout: 5))
        XCTAssertTrue(first.isHittable)
        XCTAssertEqual(rail.value as? String, "2026-12-24")
    }

    func testFirstTapAfterFastScrollJumpsToYear() {
        launch()
        scrollQuickly()
        tapYear(2024)
        XCTAssertTrue(app.buttons["album-item-media-103"].waitForExistence(timeout: 4))
        XCTAssertTrue(app.buttons["album-item-media-103"].isHittable)
        XCTAssertTrue(app.buttons["timeline-rail-undo"].exists)
        XCTAssertTrue(rail.waitForNonExistence(timeout: 5))
    }

    func testTouchKeepsAutoShownScaleOpenUntilDragEnds() {
        launch()
        scrollQuickly()
        let from = rail.coordinate(withNormalizedOffset: CGVector(dx: 0.78, dy: 0.25))
        let to = rail.coordinate(withNormalizedOffset: CGVector(dx: 0.78, dy: 0.75))
        from.press(forDuration: 2.8, thenDragTo: to, withVelocity: .slow, thenHoldForDuration: 0.35)
        XCTAssertTrue(app.buttons["timeline-rail-undo"].waitForExistence(timeout: 4))
        XCTAssertTrue(rail.exists)
        XCTAssertTrue((rail.value as? String)?.hasPrefix("2023-") == true)
    }
}

final class SmartOrganizeUITests: XCTestCase {
    private let app = XCUIApplication()

    private func launch(_ flags: [String] = []) {
        continueAfterFailure = false
        app.launchArguments = ["--smart-organize", "-AppleLanguages", "(zh-Hans)", "-AppleLocale", "zh_CN"] + flags
        app.launch()
        tap("timeline-organize")
        XCTAssertTrue(app.buttons["smart-confirm-group"].waitForExistence(timeout: 12))
    }

    private func tap(_ id: String, file: StaticString = #filePath, line: UInt = #line) {
        let button = app.buttons[id]
        XCTAssertTrue(button.waitForExistence(timeout: 10), "Missing \(id)", file: file, line: line)
        if !button.isHittable { app.swipeUp() }
        button.tap()
    }

    func testReviewAndCorrect() {
        launch()
        let choice = app.buttons["smart-toggle-face-1006"]
        XCTAssertGreaterThanOrEqual(choice.frame.size.width.rounded(), 44)
        XCTAssertGreaterThanOrEqual(choice.frame.size.height.rounded(), 44)
        tap("smart-toggle-face-1006")
        XCTAssertTrue(app.buttons["smart-confirm-group"].label.contains("5"))
        tap("smart-open-face-1005")
        tap("smart-back")
        XCTAssertTrue(app.buttons["smart-confirm-group"].label.contains("5"))
        tap("smart-change-profile")
        tap("smart-profile-2")
        tap("smart-history")
        tap("smart-pending")
        XCTAssertTrue(app.buttons["smart-confirm-group"].label.contains("5"))
        XCTAssertTrue(app.buttons["smart-confirm-group"].label.contains("小满"))
        tap("smart-confirm-group")
        XCTAssertTrue(app.staticTexts["已确认 5 份影像。"].waitForExistence(timeout: 10))
        XCTAssertTrue(app.buttons["smart-single-face-1006"].exists)
        XCTAssertFalse(app.buttons["smart-single-face-1005"].exists)
        tap("smart-single-face-1008")
        tap("smart-candidate-2")
        XCTAssertTrue(app.buttons["smart-confirm-one"].label.contains("小满"))
        tap("smart-confirm-one")
        XCTAssertTrue(app.staticTexts["smart-next-notice"].waitForExistence(timeout: 8))
        XCTAssertTrue(app.buttons["smart-confirm-one"].label.contains("禾禾"))
        tap("smart-back")
        XCTAssertTrue(app.staticTexts["已确认 1 份影像。"].waitForExistence(timeout: 8))
    }

    func testDeferAndResume() {
        launch(["--smart-dark"])
        tap("smart-later")
        tap("smart-check-singles")
        tap("smart-uncertain")
        tap("smart-uncertain")
        tap("smart-resume")
        XCTAssertTrue(app.buttons["smart-confirm-group"].label.contains("6"))
        XCTAssertTrue(app.buttons["smart-pending"].label.contains("8"))
    }

    func testCompareInLandscapeAndReturn() {
        launch()
        tap("smart-highlights")
        tap("smart-story-1001")
        XCTAssertTrue(app.buttons["smart-shot-1086"].waitForExistence(timeout: 7))
        XCTAssertLessThanOrEqual(app.buttons["smart-shot-1086"].frame.maxY, app.buttons["smart-save"].frame.minY)
        tap("smart-shot-1003")
        XCUIDevice.shared.orientation = .landscapeLeft
        defer { XCUIDevice.shared.orientation = .portrait }
        XCTAssertTrue(app.buttons["smart-choose"].waitForExistence(timeout: 5))
        XCTAssertTrue(app.buttons["smart-choose"].isHittable)
        tap("smart-choose")
        XCUIDevice.shared.orientation = .portrait
        tap("smart-back-to-stories")
        XCTAssertTrue(app.buttons["smart-story-1001"].waitForExistence(timeout: 6))
    }

    func testLargeTextAndRole() {
        launch(["-UIPreferredContentSizeCategoryName", "UICTContentSizeCategoryAccessibilityL"])
        XCTAssertTrue(app.buttons["smart-highlights"].isHittable)
        XCTAssertTrue(app.buttons["smart-history"].isHittable)
        tap("smart-history")
        XCTAssertTrue(app.staticTexts["精选日记"].waitForExistence(timeout: 6))
        app.terminate()
        app.launchArguments = ["-AppleLanguages", "(zh-Hans)", "-AppleLocale", "zh_CN"]
        app.launch()
        XCTAssertTrue(app.buttons["timeline-search"].waitForExistence(timeout: 10))
        XCTAssertFalse(app.buttons["timeline-organize"].exists)
    }

    func testCompareAndSave() {
        launch(["--fail-smart-save"])
        tap("smart-highlights")
        tap("smart-story-1001")
        XCTAssertTrue(app.staticTexts["其余 74 张仍在相册里"].waitForExistence(timeout: 8))
        tap("smart-shot-1003")
        XCTAssertTrue(app.buttons["smart-recommend"].label.contains("3"))
        tap("smart-strip-0")
        tap("smart-choose")
        XCTAssertTrue(app.buttons["smart-shot-1001"].waitForExistence(timeout: 6))
        XCTAssertFalse(app.buttons["smart-shot-1003"].exists)
        app.segmentedControls.buttons.element(boundBy: 1).tap()
        tap("smart-shot-1005")
        tap("smart-strip-3")
        tap("smart-choose")
        XCTAssertTrue(app.staticTexts["其余 74 张仍在相册里"].waitForExistence(timeout: 5))
        XCTAssertTrue(app.buttons["smart-pick-1004"].isSelected)
        XCTAssertFalse(app.buttons["smart-pick-1001"].isSelected)
        tap("smart-pick-1002")
        app.segmentedControls.buttons.element(boundBy: 0).tap()
        XCTAssertTrue(app.staticTexts["其余 73 张仍在相册里"].waitForExistence(timeout: 5))
        tap("smart-save")
        tap("smart-save-confirm")
        XCTAssertTrue(app.staticTexts["smart-save-error"].waitForExistence(timeout: 8))
        XCTAssertTrue(app.staticTexts.containing(NSPredicate(format: "label CONTAINS %@", "12月24日 · 13 项")).firstMatch.exists)
        XCTAssertTrue(app.buttons["smart-save-confirm"].isEnabled)
        tap("smart-save-confirm")
        XCTAssertTrue(app.buttons["smart-saved-901"].waitForExistence(timeout: 8))
        let entry = app.buttons["smart-saved-901"]
        XCTAssertTrue(entry.label.contains("13 项") && entry.label.contains("仅管理员"))
        entry.tap()
        XCTAssertTrue(app.staticTexts.containing(NSPredicate(format: "label CONTAINS %@", "海边的一天")).firstMatch.waitForExistence(timeout: 6))
        tap("编辑日记")
        let title = app.textFields["diary-title"]
        XCTAssertTrue(title.waitForExistence(timeout: 6))
        XCTAssertEqual(title.value as? String, "海边的一天")
        title.tap()
        title.typeText(" 2026")
        tap("保存")
        XCTAssertTrue(app.staticTexts.containing(NSPredicate(format: "label CONTAINS %@", "精选 · 海边的一天 2026")).firstMatch.waitForExistence(timeout: 8))
    }
}
final class SearchFeedUITests: XCTestCase {
    private let app = XCUIApplication()
    private var field: XCUIElement { app.textFields["memory-search-input"] }

    private func launch(_ extra: [String] = []) {
        continueAfterFailure = false
        app.launchArguments = ["--search-feed", "-AppleLanguages", "(zh-Hans)", "-AppleLocale", "zh_CN"] + extra
        app.launch()
        tap("timeline-search")
        XCTAssertTrue(field.waitForExistence(timeout: 8))
    }

    private func tap(_ id: String, file: StaticString = #filePath, line: UInt = #line) {
        let button = app.buttons[id]
        XCTAssertTrue(button.waitForExistence(timeout: 8), id, file: file, line: line)
        button.tap()
    }

    private func recordScreen(_ title: String) {
        let capture = XCTAttachment(screenshot: app.screenshot())
        capture.name = title
        capture.lifetime = .keepAlways
        add(capture)
    }

    private func search() {
        field.tap()
        field.typeText("shore\n")
        XCTAssertTrue(app.buttons["scene-result-1002"].waitForExistence(timeout: 5))
        XCTAssertTrue(app.buttons["停止"].exists)
    }

    func testNoticeableProgressAndPreview() {
        launch()
        search()
        XCTAssertEqual(app.buttons.matching(identifier: "scene-result-1001").count, 1)
        XCTAssertTrue(app.buttons["search-diary-1001"].waitForExistence(timeout: 3))
        let first = app.buttons["scene-result-1002"]
        let frame = first.frame
        XCTAssertLessThan(frame.width, app.frame.width / 3 + 1)
        first.tap()
        tap("media-close")
        XCTAssertTrue(app.buttons["scene-result-1009"].waitForExistence(timeout: 10))
        XCTAssertEqual(first.frame.minY, frame.minY, accuracy: 2)
        recordScreen("Search grid")
        XCTAssertTrue(app.buttons["scene-result-1003"].exists)
        for _ in 0..<5 where !app.buttons["scene-result-1039"].isHittable { app.swipeUp() }
        XCTAssertTrue(app.buttons["scene-result-1039"].waitForExistence(timeout: 6))
    }

    func testNewSearchCancelsOldResults() {
        launch()
        search()
        field.tap()
        field.typeText("s\n")
        XCTAssertTrue(app.buttons["scene-result-1066"].waitForExistence(timeout: 6))
        XCTAssertFalse(app.buttons["scene-result-1002"].exists)
        XCTAssertFalse(app.buttons["search-diary-1001"].exists)
    }

    func testOverlappingPagesStillLoadAndWithdrawnItemStaysHidden() {
        launch()
        field.tap()
        field.typeText("overlap\n")
        // The second page is entirely covered by text hits. A third page
        // must load without waiting for a new tile to scroll into view.
        XCTAssertTrue(app.buttons["scene-result-1012"].waitForExistence(timeout: 8))
        XCTAssertFalse(app.buttons["scene-result-1003"].exists)
        XCTAssertEqual(app.buttons.matching(identifier: "scene-result-1004").count, 1)
    }

    func testStopAndContinue() {
        launch()
        search()
        tap("停止")
        XCTAssertTrue(app.buttons["scene-result-1002"].exists)
        tap("search-resume")
        XCTAssertTrue(app.buttons["scene-result-1009"].waitForExistence(timeout: 12))
    }

    func testRetryOnlyFailedSource() {
        launch()
        field.tap()
        field.typeText("retry\n")
        XCTAssertTrue(app.buttons["search-resume"].waitForExistence(timeout: 8))
        let first = app.buttons["scene-result-1013"]
        XCTAssertTrue(first.waitForExistence(timeout: 5))
        XCTAssertTrue(app.buttons["scene-result-1014"].exists)
        XCTAssertTrue(app.staticTexts["search-progress"].label.contains("未完成"))
        let y = first.frame.minY
        tap("search-resume")
        XCTAssertTrue(app.buttons["scene-result-1066"].waitForExistence(timeout: 6))
        XCTAssertEqual(first.frame.minY, y, accuracy: 2)
        XCTAssertFalse(app.buttons["scene-result-1014"].exists)
    }

    func testDynamicTypeAndVideoFilter() {
        launch(["-UIPreferredContentSizeCategoryName", "UICTContentSizeCategoryAccessibilityL"])
        XCTAssertTrue(app.buttons["search-person-1"].waitForExistence(timeout: 6))
        tap("search-person-1")
        let first = app.buttons["scene-result-1005"]
        XCTAssertTrue(first.waitForExistence(timeout: 5))
        XCTAssertGreaterThan(first.frame.width, app.frame.width / 3)
        recordScreen("Large type")
        tap("视频")
        XCTAssertTrue(app.buttons["scene-result-1011"].waitForExistence(timeout: 4))
        XCTAssertFalse(first.exists)
    }

    func testClearFiltersKeepsSearchText() {
        launch()
        tap("search-person-1")
        XCTAssertTrue(app.buttons["scene-result-1005"].waitForExistence(timeout: 6))
        field.tap()
        field.typeText("shore")
        tap("search-clear-filters")
        XCTAssertEqual(field.value as? String, "shore")
        XCTAssertFalse(app.buttons["移除筛选 禾禾"].exists)
        XCTAssertTrue(app.buttons["scene-result-1002"].waitForExistence(timeout: 5))
    }

    func testPersonShortcutAndFilters() {
        launch(["--smart-dark"])
        XCTAssertTrue(app.buttons["search-person-1"].waitForExistence(timeout: 4))
        recordScreen("Search home")
        tap("search-person-1")
        XCTAssertTrue(app.buttons["scene-result-1005"].waitForExistence(timeout: 6))
        XCTAssertFalse(app.buttons["scene-result-1001"].exists)
        tap("移除筛选 禾禾")
        XCTAssertTrue(app.buttons["search-person-1"].waitForExistence(timeout: 6))
    }
}
#endif
