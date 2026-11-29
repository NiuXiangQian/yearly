import Combine
import Foundation

@MainActor final class NativeInputHistory: ObservableObject {
    enum Field: String {
        case sceneSearch, batchSearch, profileSearch, avatarPhotoSearch, uploaderSearch
        case batchName, locationName, shareTitle, shareHours, relationship, species, breed
    }

    enum Key {
        case siteAddress
        case account(Field, scope: String?)

        fileprivate var storageKey: String? {
            switch self {
            case .siteAddress: return "siteAddress"
            case let .account(field, scope): return scope.map { "\(field.rawValue)|\($0)" }
            }
        }
    }

    static let shared = NativeInputHistory()
    private static let defaultsKey = "yearlyInputHistory"
    private static let limit = 5
    private let defaults: UserDefaults
    @Published private var values: [String: [String]]

    init(defaults: UserDefaults = .standard) {
        self.defaults = defaults
        values = defaults.dictionary(forKey: Self.defaultsKey) as? [String: [String]] ?? [:]
    }

    func entries(for key: Key) -> [String] {
        guard let storageKey = key.storageKey else { return [] }
        return values[storageKey] ?? []
    }

    func record(_ input: String, for key: Key) {
        let value = input.trimmingCharacters(in: .whitespacesAndNewlines)
        guard let storageKey = key.storageKey, !value.isEmpty, value.utf8.count <= 8192 else { return }
        let current = entries(for: key)
        guard current.first != value else { return }
        let recent = [value] + current.filter { $0 != value }
        values[storageKey] = Array(recent.prefix(Self.limit))
        defaults.set(values, forKey: Self.defaultsKey)
    }

    func clear(_ key: Key) {
        guard let storageKey = key.storageKey, values[storageKey] != nil else { return }
        values.removeValue(forKey: storageKey)
        defaults.set(values, forKey: Self.defaultsKey)
    }
}
