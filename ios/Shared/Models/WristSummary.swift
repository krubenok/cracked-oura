import Foundation
import Security

struct WristSummary: Codable {
    let date: String
    let synced: Date?
    let battery, readiness, sleep, pulse: Int?
    let steps: Int

    #if os(watchOS)
    private static var query: [String: Any] {
        [kSecClass as String: kSecClassGenericPassword,
         kSecAttrService as String: "OuraLocalWatch",
         kSecAttrAccount as String: "summary",
         kSecAttrAccessGroup as String: Bundle.main.object(forInfoDictionaryKey: "WatchGroup") as? String ?? ""]
    }
    static func load() -> Self? {
        var q = query
        q[kSecReturnData as String] = true
        var data: CFTypeRef?
        guard SecItemCopyMatching(q as CFDictionary, &data) == errSecSuccess, let bytes = data as? Data else { return nil }
        return try? JSONDecoder().decode(Self.self, from: bytes)
    }
    static func store(_ data: Data) {
        let attrs: [String: Any] = [kSecValueData as String: data, kSecAttrAccessible as String: kSecAttrAccessibleAfterFirstUnlockThisDeviceOnly]
        if SecItemUpdate(query as CFDictionary, attrs as CFDictionary) == errSecItemNotFound {
            SecItemAdd(query.merging(attrs) { _, val in val } as CFDictionary, nil)
        }
    }
    #endif
}
