import Foundation
import OSLog
import Security

/// Secrets that are shared between the app and its extensions.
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
		save(value, version: nil)
	}

	func save(_ value: Value, version: String?) {
		guard let data = try? JSONEncoder().encode(value) else {
			return
		}
		var attributes: [CFString: Any] = [
			kSecValueData: data,
			kSecAttrAccessible: kSecAttrAccessibleAfterFirstUnlockThisDeviceOnly,
		]
		if let version {
			attributes[kSecAttrGeneric] = Data(version.utf8)
		}
		var status = SecItemUpdate(query as CFDictionary, attributes as CFDictionary)
		if status == errSecItemNotFound {
			status = SecItemAdd(query.merging(attributes) { _, new in new } as CFDictionary, nil)
		}
		if status != errSecSuccess {
			Logger(subsystem: "app.gomuks.ios", category: "keychain").error("Failed to save \(account): \(status)")
		}
	}

	/// The version is only changed by `save(_:version:)`, and is nil for items that were never saved with one.
	func loadVersioned() -> (value: Value, version: String?)? {
		var result: CFTypeRef?
		let query = query.merging([kSecReturnData: true, kSecReturnAttributes: true]) { _, new in new }
		guard SecItemCopyMatching(query as CFDictionary, &result) == errSecSuccess,
			let item = result as? [CFString: Any], let data = item[kSecValueData] as? Data,
			let value = try? JSONDecoder().decode(Value.self, from: data)
		else {
			return nil
		}
		let version = item[kSecAttrGeneric] as? Data
		return (value, version.flatMap { $0.isEmpty ? nil : String(decoding: $0, as: UTF8.self) })
	}

	/// Changes the value only if the item still exists and has the same version. This is a single operation in the
	/// keychain, so it can't overwrite changes made by other tasks or processes.
	@discardableResult
	func update(_ value: Value, version: String) -> Bool {
		guard let data = try? JSONEncoder().encode(value) else {
			return false
		}
		let query = query.merging([kSecAttrGeneric: Data(version.utf8)]) { _, new in new }
		return SecItemUpdate(query as CFDictionary, [kSecValueData: data] as CFDictionary) == errSecSuccess
	}

	public func delete() {
		SecItemDelete(query as CFDictionary)
	}
}
