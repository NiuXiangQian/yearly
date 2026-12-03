import Foundation
import CryptoKit

struct UploadPreferences {
    private let defaults: UserDefaults
    private let scope: String
    private var profileKey: String { "yearly.upload.profiles." + scope }
    private var batchNameKey: String { "yearly.upload.batchName." + scope }
    private var submittedDraftKey: String { "yearly.upload.submittedDraft." + scope }

    init(site: SiteOrigin, ownerID: Int, defaults: UserDefaults = .standard) {
        self.defaults = defaults
        let account = "\(site.url.absoluteString)|\(ownerID)"
        scope = SHA256.hash(data: Data(account.utf8)).map { String(format: "%02x", $0) }.joined()
    }

    var batchNameDraft: String? {
        get { defaults.string(forKey: batchNameKey) }
        nonmutating set { defaults.set(newValue, forKey: batchNameKey) }
    }

    var submittedDraftIDs: Set<UUID> {
        get { Set(defaults.stringArray(forKey: submittedDraftKey)?.compactMap(UUID.init(uuidString:)) ?? []) }
        nonmutating set { defaults.set(newValue.isEmpty ? nil : newValue.map(\.uuidString), forKey: submittedDraftKey) }
    }

    var selectedProfiles: Set<Int> {
        guard let data = defaults.data(forKey: profileKey) else { return [] }
        return Set((try? JSONDecoder().decode([Int].self, from: data)) ?? [])
    }

    func saveProfiles(_ ids: Set<Int>) {
        let valid = ids.filter { $0 > 0 }.sorted()
        if let data = try? JSONEncoder().encode(valid) { defaults.set(data, forKey: profileKey) }
    }
    func restoreProfiles(validIDs: Set<Int>) -> Set<Int> {
        let selection = selectedProfiles.intersection(validIDs)
        saveProfiles(selection) // Retire deleted profiles only after a successful profile list fetch.
        return selection
    }
}
