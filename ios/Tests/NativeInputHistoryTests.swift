import Foundation

@main struct NativeInputHistoryTests {
    @MainActor static func main() {
        let suite = "YearlyInputHistoryTests.\(UUID().uuidString)"
        let defaults = UserDefaults(suiteName: suite)!
        defer { defaults.removePersistentDomain(forName: suite) }

        let history = NativeInputHistory(defaults: defaults)
        let site = "https://example.com/yearly/"
        let scene: NativeInputHistory.Key = .account(.sceneSearch, scope: "\(site)|7")
        let batch: NativeInputHistory.Key = .account(.batchName, scope: "\(site)|7")
        let otherAccount: NativeInputHistory.Key = .account(.sceneSearch, scope: "\(site)|8")
        let otherSite: NativeInputHistory.Key = .account(.sceneSearch, scope: "https://example.com/another/|7")
        let signedOut: NativeInputHistory.Key = .account(.sceneSearch, scope: nil)

        history.record(" \n ", for: scene)
        history.record("一段历史", for: signedOut)
        precondition(history.entries(for: scene).isEmpty)
        precondition(history.entries(for: signedOut).isEmpty)

        for index in 1...6 { history.record("搜索 \(index)", for: scene) }
        history.record("  搜索 3\n", for: scene)
        history.record("搜索 3", for: scene)
        history.record("周末出游", for: batch)
        history.record(site, for: .siteAddress)

        let restored = NativeInputHistory(defaults: defaults)
        precondition(restored.entries(for: scene) == ["搜索 3", "搜索 6", "搜索 5", "搜索 4", "搜索 2"])
        precondition(restored.entries(for: batch) == ["周末出游"])
        precondition(restored.entries(for: otherAccount).isEmpty)
        precondition(restored.entries(for: otherSite).isEmpty)
        precondition(restored.entries(for: .siteAddress) == [site])

        restored.clear(scene)
        let afterClear = NativeInputHistory(defaults: defaults)
        precondition(afterClear.entries(for: scene).isEmpty)
        precondition(afterClear.entries(for: batch) == ["周末出游"])
        precondition(afterClear.entries(for: .siteAddress) == [site])
        print("Input history persistence, recency and account isolation checks passed.")
    }
}
