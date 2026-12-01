import Foundation

@main struct UploadPreferencesTests {
    static func main() throws {
        let suite = "yearly.synthetic.preferences.\(UUID().uuidString)"
        let defaults = UserDefaults(suiteName: suite)!
        defer { defaults.removePersistentDomain(forName: suite) }
        let site = SiteOrigin("https://family.invalid/yearly/")!
        let preferences = UploadPreferences(site: site, ownerID: 1, defaults: defaults)
        precondition(preferences.restoreProfiles(validIDs: [1, 2, 3]) == [])
        precondition(preferences.batchNameDraft == nil)
        preferences.batchNameDraft = "春游 + 原件"
        preferences.saveProfiles([1, 3])
        let restarted = UploadPreferences(site: SiteOrigin("https://family.invalid/yearly")!, ownerID: 1, defaults: UserDefaults(suiteName: suite)!)
        precondition(restarted.restoreProfiles(validIDs: [1, 2, 3]) == [1, 3])
        precondition(restarted.batchNameDraft == "春游 + 原件")
        restarted.saveProfiles([])
        precondition(preferences.restoreProfiles(validIDs: [1, 2, 3]) == [])
        preferences.saveProfiles([1, 3])
        precondition(preferences.restoreProfiles(validIDs: [1, 2]) == [1])
        precondition(preferences.restoreProfiles(validIDs: [1, 2, 3]) == [1])
        let otherUser = UploadPreferences(site: site, ownerID: 2, defaults: defaults)
        precondition(otherUser.restoreProfiles(validIDs: [1, 2, 3]) == [])
        let otherPath = UploadPreferences(site: SiteOrigin("https://family.invalid/other/")!, ownerID: 1, defaults: defaults)
        precondition(otherPath.restoreProfiles(validIDs: [1, 2, 3]) == [])
        let otherHost = UploadPreferences(site: SiteOrigin("https://another.invalid/yearly/")!, ownerID: 1, defaults: defaults)
        precondition(otherHost.restoreProfiles(validIDs: [1, 2, 3]) == [])
        precondition(preferences.restoreProfiles(validIDs: [1, 2, 3]) == [1])
        precondition([otherUser, otherPath, otherHost].allSatisfy { $0.batchNameDraft == nil })
        otherUser.batchNameDraft = "另一个批次"
        restarted.batchNameDraft = ""
        precondition(preferences.batchNameDraft == "" && otherUser.batchNameDraft == "另一个批次")
        print("Upload preferences passed: batch drafts and profiles survive restart, explicit clearing, and account/site/path isolation.")
    }
}
