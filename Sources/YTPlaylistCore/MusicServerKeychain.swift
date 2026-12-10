import Foundation

#if canImport(Security)
import Security
#endif

// MARK: - Server passwords in the Keychain (Yingxia `SecretVault`, Wave 1)
//
// The passwords of the listener's Subsonic servers, kept as one
// Keychain item: a JSON dictionary of server ID to password.
// (Yingxia `MusicServerLibrary.swift:11-13`, 65b207d:
// `SecretVault(store: SecretStores.app, account:
// "music-servers")` — device only, no iCloud sync, no backups.)
//
// Yingxia's `SecretVault` source file itself was not reachable at
// the pinned commit, so this is the smallest equivalent written
// against the Security framework directly, with the same account
// name and the same storage shape (one item, `[serverID:
// password]`), not a copy of its code:
// - One generic-password item: service `music-servers`, account
//   `servers` (the single blob key).
// - `kSecAttrAccessibleAfterFirstUnlockThisDeviceOnly`: the item
//   is readable after first unlock, and `ThisDeviceOnly` keeps it
//   out of iCloud and device backups.
// - `kSecAttrSynchronizable: false`: explicitly never synced.
// - Passwords NEVER go to UserDefaults or a plist; a missing or
//   unreadable Keychain reads as "no passwords", it never falls
//   back to plaintext storage.
//
// Gap (stated, not solved here): Keychain behavior under the
// Gnoix host's certificate and bundle ID is untested on device.
// If the host keychain is unavailable, Wave 2 reports it —
// there is no plaintext fallback.
//
// On Linux there is no Security framework: the type still exists
// so the core builds, but every operation throws
// `.unavailable`. The plugin is iOS, where the real item runs.

public enum MusicServerKeychainError: Error {
    case unavailable
    case osStatus(Int32)
}

/// One Keychain item holding the servers' passwords.
public struct MusicServerKeychain: Sendable {

    /// Yingxia's account name (`MusicServerLibrary.swift:12`, 65b207d).
    public static let account = "music-servers"

    /// The single blob key inside the item.
    static let blobAccount = "servers"

    public let service: String

    public init(service: String = Self.account) { self.service = service }

    /// All saved passwords, by server ID. Empty when the item does
    /// not exist or cannot be read.
    public func passwords() -> [String: String] {
        (try? readData()).flatMap { try? JSONDecoder().decode([String: String].self, from: $0) } ?? [:]
    }

    /// The saved password for one server, or nil.
    public func password(for serverID: String) -> String? { passwords()[serverID] }

    /// Saves (or, with nil, removes) one server's password. An empty password is stored as the empty string,
    /// not removed: Yingxia stores it the same way (`MusicServerLibrary.swift:76-77`, HEAD 1e1ac37 —
    /// `all[connected.id] = secret`, where the secret may be `""`), so an empty-password server stays signed in.
    /// Only nil removes the entry.
    public func setPassword(_ password: String?, for serverID: String) throws {
        var all = passwords()
        if let password { all[serverID] = password } else { all.removeValue(forKey: serverID) }
        try write(all.isEmpty ? nil : all)
    }

    /// Removes every saved password (the item itself is deleted).
    public func removeAll() throws { try write(nil) }

    private func write(_ passwords: [String: String]?) throws {
        #if canImport(Security)
        guard let data = passwords.flatMap({ try? JSONEncoder().encode($0) }) else {
            let status = SecItemDelete(query() as CFDictionary)
            guard status == errSecSuccess || status == errSecItemNotFound else { throw MusicServerKeychainError.osStatus(status) }
            return
        }
        let attributes: [String: Any] = [
            kSecValueData as String: data,
            kSecAttrAccessible as String: kSecAttrAccessibleAfterFirstUnlockThisDeviceOnly,
            kSecAttrSynchronizable as String: false,
        ]
        var status = SecItemUpdate(query() as CFDictionary, attributes as CFDictionary)
        if status == errSecItemNotFound {
            var add = query()
            add.merge(attributes) { _, new in new }
            status = SecItemAdd(add as CFDictionary, nil)
        }
        guard status == errSecSuccess else { throw MusicServerKeychainError.osStatus(status) }
        #else
        throw MusicServerKeychainError.unavailable
        #endif
    }

    private func readData() throws -> Data {
        #if canImport(Security)
        var query = query()
        query[kSecReturnData as String] = true
        query[kSecMatchLimit as String] = kSecMatchLimitOne
        var item: CFTypeRef?
        let status = SecItemCopyMatching(query as CFDictionary, &item)
        guard status == errSecSuccess, let data = item as? Data else {
            if status == errSecItemNotFound { throw MusicServerKeychainError.unavailable }
            throw MusicServerKeychainError.osStatus(status)
        }
        return data
        #else
        throw MusicServerKeychainError.unavailable
        #endif
    }

    #if canImport(Security)
    private func query() -> [String: Any] {
        [
            kSecClass as String: kSecClassGenericPassword,
            kSecAttrService as String: service,
            kSecAttrAccount as String: Self.blobAccount,
        ]
    }
    #endif
}
