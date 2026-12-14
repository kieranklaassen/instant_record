import Foundation
import Security

/// Small secrets by name, such as a session an app keeps between launches.
/// They stay on this device, and a page cannot read them: what the `keychain`
/// group keeps for pages is kept apart.
@MainActor
public enum Keychain {
    public static func set(_ name: String, _ value: String) throws { try set(name, value, for: .app) }
    public static func get(_ name: String) throws -> String? { try get(name, for: .app) }
    public static func delete(_ name: String) throws { try delete(name, for: .app) }

    /// Whose secrets, by the keychain service they are kept under.
    enum Keeper: String {
        case app = "instant-record-app"
        case page = "instant-record-capabilities"
    }

    struct Store {
        let add: ([CFString: Any]) -> OSStatus
        let update: ([CFString: Any], [CFString: Any]) -> OSStatus
        let copyMatching: ([CFString: Any]) -> (OSStatus, Data?)
        let delete: ([CFString: Any]) -> OSStatus

        static var system: Store {
            Store(
                add: { SecItemAdd($0 as CFDictionary, nil) },
                update: { SecItemUpdate($0 as CFDictionary, $1 as CFDictionary) },
                copyMatching: { query in
                    var found: CFTypeRef?
                    let status = SecItemCopyMatching(query as CFDictionary, &found)
                    return (status, found as? Data)
                },
                delete: { SecItemDelete($0 as CFDictionary) }
            )
        }
    }

    private static func query(_ name: String, _ keeper: Keeper) -> [CFString: Any] {
        [kSecClass: kSecClassGenericPassword, kSecAttrService: keeper.rawValue, kSecAttrAccount: name]
    }

    static func set(_ name: String, _ value: String, for keeper: Keeper, store: Store = .system) throws {
        let match = query(name, keeper)
        let attributes: [CFString: Any] = [
            kSecValueData: Data(value.utf8),
            kSecAttrAccessible: kSecAttrAccessibleAfterFirstUnlockThisDeviceOnly,
        ]
        let updateStatus = store.update(match, attributes)
        if updateStatus == errSecSuccess { return }
        guard updateStatus == errSecItemNotFound else {
            throw Capabilities.Failure("The keychain answered \(updateStatus)")
        }
        let item = match.merging(attributes) { _, new in new }
        let addStatus = store.add(item)
        if addStatus == errSecSuccess { return }
        if addStatus == errSecDuplicateItem {
            let retryStatus = store.update(match, attributes)
            guard retryStatus == errSecSuccess else {
                throw Capabilities.Failure("The keychain answered \(retryStatus)")
            }
            return
        }
        throw Capabilities.Failure("The keychain answered \(addStatus)")
    }

    static func get(_ name: String, for keeper: Keeper, store: Store = .system) throws -> String? {
        var item = query(name, keeper)
        item[kSecReturnData] = true
        item[kSecMatchLimit] = kSecMatchLimitOne
        let (status, data) = store.copyMatching(item)
        if status == errSecItemNotFound { return nil }
        guard status == errSecSuccess else {
            throw Capabilities.Failure("The keychain answered \(status)")
        }
        return data.map { String(decoding: $0, as: UTF8.self) }
    }

    static func delete(_ name: String, for keeper: Keeper, store: Store = .system) throws {
        let status = store.delete(query(name, keeper))
        guard [errSecSuccess, errSecItemNotFound].contains(status) else {
            throw Capabilities.Failure("The keychain answered \(status)")
        }
    }
}
