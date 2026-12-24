import Foundation
import OSLog
import Security

/// Secrets that are shared between the app and the notification service extension.
public struct KeychainItem<Value: Codable & Sendable>: Sendable {
	let account: String

	private var query: [CFString: Any] {
		[
			kSecClass: kSecClassGenericPassword,
			kSecAttrService: "app.gomuks.ios",
			kSecAttrAccount: account,
		]
	}

	public func load() -> Value? {
		var result: CFTypeRef?
		let query = query.merging([kSecReturnData: true]) { _, new in new }
		guard SecItemCopyMatching(query as CFDictionary, &result) == errSecSuccess, let data = result as? Data else {
			return nil
		}
		return try? JSONDecoder().decode(Value.self, from: data)
	}

	public func save(_ value: Value) {
		guard let data = try? JSONEncoder().encode(value) else {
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
			Logger(subsystem: "app.gomuks.ios", category: "keychain").error("Failed to save \(account): \(status)")
		}
	}

	public func delete() {
		SecItemDelete(query as CFDictionary)
	}
}

extension KeychainItem<Credentials> {
	public static var credentials: Self { Self(account: "backend") }
}

extension KeychainItem<PushIdentity> {
	public static var pushIdentity: Self { Self(account: "push") }
}
