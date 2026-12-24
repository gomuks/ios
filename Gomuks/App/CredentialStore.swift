import Foundation
import GomuksKit
import OSLog
import Security

enum CredentialStore {
	private static var query: [CFString: Any] {
		[
			kSecClass: kSecClassGenericPassword,
			kSecAttrService: "app.gomuks.ios",
			kSecAttrAccount: "backend",
		]
	}

	static func load() -> Credentials? {
		var result: CFTypeRef?
		let query = query.merging([kSecReturnData: true]) { _, new in new }
		guard SecItemCopyMatching(query as CFDictionary, &result) == errSecSuccess, let data = result as? Data else {
			return nil
		}
		return try? JSONDecoder().decode(Credentials.self, from: data)
	}

	static func save(_ credentials: Credentials) {
		guard let data = try? JSONEncoder().encode(credentials) else {
			return
		}
		let attributes: [CFString: Any] = [
			kSecValueData: data,
			kSecAttrAccessible: kSecAttrAccessibleAfterFirstUnlockThisDeviceOnly,
		]
		var status = SecItemUpdate(query as CFDictionary, attributes as CFDictionary)
		if status == errSecItemNotFound {
			status = SecItemAdd(query.merging(attributes) { _, new in new } as CFDictionary, nil)
		}
		if status != errSecSuccess {
			Logger(subsystem: "app.gomuks.ios", category: "keychain").error("Failed to save credentials: \(status)")
		}
	}

	static func delete() {
		SecItemDelete(query as CFDictionary)
	}
}
