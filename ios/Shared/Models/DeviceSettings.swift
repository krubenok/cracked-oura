import Foundation
import Security

/// A development install can receive a one-time JSON file in the app's tmp folder.
/// The widget shares Worker settings and a snapshot. The ring key is app-only.
struct DeviceSettings: Codable {
    let workerURL: String
    let syncToken: String
    let ringKey: String
    let ringTag: String

    static var workerURL: String {
        read("cf_worker_url") ?? LocalConfig.workerURL
    }
    static var syncToken: String {
        read("cf_sync_token") ?? LocalConfig.syncToken
    }
    static var ringTag: String {
        UserDefaults.standard.string(forKey: "oura_ring_tag") ?? LocalConfig.lockedRingTag
    }

    static var ringKey: String {
        read("oura_auth_key") ?? LocalConfig.ringAuthKeyHex
    }

    private static func query(_ name: String) -> [String: Any] {
        var query: [String: Any] = [
            kSecClass as String: kSecClassGenericPassword,
            kSecAttrService as String: "OuraLocal",
            kSecAttrAccount as String: name
        ]
        if name != "oura_auth_key", let group = Bundle.main.object(forInfoDictionaryKey: "OuraKeychainGroup") as? String {
            query[kSecAttrAccessGroup as String] = group
        }
        return query
    }

    static func read(_ name: String) -> String? {
        var q = query(name)
        q[kSecReturnData as String] = true
        var result: CFTypeRef?
        if SecItemCopyMatching(q as CFDictionary, &result) == errSecSuccess, let data = result as? Data {
            return String(data: data, encoding: .utf8)
        }
        return UserDefaults.standard.string(forKey: name)
    }

    static func store(_ value: String, _ name: String) -> Bool {
        let q = query(name)
        let attrs: [String: Any] = [
            kSecValueData as String: Data(value.utf8),
            kSecAttrAccessible as String: kSecAttrAccessibleAfterFirstUnlockThisDeviceOnly
        ]
        var status = SecItemUpdate(q as CFDictionary, attrs as CFDictionary)
        if status == errSecItemNotFound {
            status = SecItemAdd(q.merging(attrs) { _, new in new } as CFDictionary, nil)
        }
        if status == errSecSuccess { UserDefaults.standard.removeObject(forKey: name) }
        return status == errSecSuccess
    }

    func save() -> Bool {
        guard (try? WorkerRequest.make(workerURL, syncToken, path: "state")) != nil,
              !syncToken.isEmpty, ringTag.count == 2, ringTag.allSatisfy(\.isHexDigit),
              ringKey.isEmpty || (ringKey.count == 32 && ringKey.allSatisfy(\.isHexDigit)),
              Self.store(workerURL, "cf_worker_url"), Self.store(syncToken, "cf_sync_token"),
              Self.store(ringTag.lowercased(), "widget_ring_tag"),
              Self.store(ringKey, "oura_auth_key") else { return false }
        UserDefaults.standard.set(ringTag.lowercased(), forKey: "oura_ring_tag")
        return true
    }

    static func importIfPresent() {
        if read("widget_ring_tag") != ringTag.lowercased() {
            _ = store(ringTag.lowercased(), "widget_ring_tag")
        }
        let file = FileManager.default.temporaryDirectory.appendingPathComponent("oura-setup.json")
        guard let data = try? Data(contentsOf: file) else { return }
        defer { try? FileManager.default.removeItem(at: file) }
        guard let settings = try? JSONDecoder().decode(Self.self, from: data), settings.save() else { return }
    }
}
