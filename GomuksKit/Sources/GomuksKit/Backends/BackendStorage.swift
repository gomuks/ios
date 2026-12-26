import Foundation

/// Where the data of a backend is stored on the device. Nothing in here may be shared between backends.
public struct BackendStorage: Sendable {
	public let id: BackendID

	public init(_ id: BackendID) {
		self.id = id
	}

	private func name(_ base: String) -> String {
		id == .original ? base : "\(base)-\(id.rawValue)"
	}

	public var credentials: KeychainItem<Credentials> { KeychainItem(account: name("backend")) }
	public var pushIdentity: KeychainItem<PushIdentity> { KeychainItem(account: name("push")) }
	public var shareTargets: KeychainItem<[ShareTarget]> { KeychainItem(account: name("share-targets")) }
	public var unreadCount: KeychainItem<Int> { KeychainItem(account: name("unread-count")) }

	/// Preferences and drafts.
	public var defaults: UserDefaults {
		guard id != .original else {
			return .standard
		}
		guard let defaults = UserDefaults(suiteName: name("backend")) else {
			preconditionFailure("Invalid backend ID")
		}
		return defaults
	}

	var stateCache: URL { .applicationSupportDirectory.appending(path: "\(name("state-cache")).db") }

	public func cachesDirectory(_ base: String) -> URL {
		.cachesDirectory.appending(path: name(base))
	}

	public func temporaryDirectory(_ base: String) -> URL {
		.temporaryDirectory.appending(path: name(base))
	}

	/// Deletes everything that isn't deleted by `Client.reset()`.
	@MainActor
	public func delete(keepingDevicePreferences: Bool) {
		credentials.delete()
		pushIdentity.delete()
		shareTargets.delete()
		unreadCount.delete()
		if id != .original {
			UserDefaults.standard.removePersistentDomain(forName: name("backend"))
		} else if !keepingDevicePreferences {
			PreferenceStore.deleteDevicePreferences(from: defaults)
		}
	}

	public func connect(to location: BackendProfile.Location) -> (any BackendConnection)? {
		switch location {
		case .remote: credentials.load().map(connect)
		}
	}

	/// Creates a connection that saves the credentials after authenticating.
	public func connect(_ credentials: Credentials) -> RemoteConnection {
		RemoteConnection(credentials: credentials) { self.credentials.save($0) }
	}
}
