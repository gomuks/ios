import Foundation

/// The list of backends, which is shared with the extensions.
public struct BackendRegistry: Sendable {
	private let profiles: KeychainItem<[BackendProfile]>

	public init(name: String = "backends") {
		profiles = KeychainItem(account: name)
	}

	public func load() -> [BackendProfile] {
		Self.resolve(saved: profiles.load(), original: BackendStorage(.original).credentials.load())
	}

	public func save(_ backends: [BackendProfile]) {
		profiles.save(backends)
	}

	public func delete() {
		profiles.delete()
	}

	/// The list doesn't exist before it's changed for the first time after updating from a version with a single backend.
	static func resolve(saved: [BackendProfile]?, original: Credentials?) -> [BackendProfile] {
		saved ?? original.map { [BackendProfile(id: .original, location: .remote(server: $0.server))] } ?? []
	}

	/// The ID for a new backend. Users with a single backend can log out and back in without losing their preferences.
	public static func newID(existing: [BackendProfile]) -> BackendID {
		existing.isEmpty ? .original : .random()
	}

	/// The number for the badge of the app icon. Every backend only knows about its own notifications.
	public func totalUnread() -> Int {
		load().filter(\.allowsNotifications).reduce(0) { $0 + (BackendStorage($1.id).unreadCount.load() ?? 0) }
	}

	/// Finds out which backend a push is from, as only the correct key can decrypt it.
	public func decryptPush(_ userInfo: [AnyHashable: Any]) throws -> (backend: BackendProfile, payload: PushPayload) {
		let backends = load()
		let keys = backends.compactMap { backend in
			BackendStorage(backend.id).pushIdentity.load().map { (backend, $0.key) }
		}
		return try PushPayload.decrypt(userInfo, keys: keys)
	}
}
