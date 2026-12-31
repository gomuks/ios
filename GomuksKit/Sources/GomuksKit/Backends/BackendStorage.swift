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
	/// The share targets that were read-only when the share extension last checked.
	public var readOnlyRooms: KeychainItem<Set<String>> { KeychainItem(account: name("read-only-rooms")) }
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
		readOnlyRooms.delete()
		unreadCount.delete()
		if id != .original {
			UserDefaults.standard.removePersistentDomain(forName: name("backend"))
		} else if !keepingDevicePreferences {
			PreferenceStore.deleteDevicePreferences(from: defaults)
		}
	}

	/// Saves the credentials of a new login. Connections that were created before this can't change them.
	public func saveLogin(_ credentials: Credentials) {
		self.credentials.save(credentials, version: UUID().uuidString)
	}

	/// Allows connections to save new tokens for a login from a version of the app that didn't use `saveLogin`.
	public func migrateLogin() {
		if let (credentials, version) = credentials.loadVersioned(), version == nil {
			saveLogin(credentials)
		}
	}

	public func connect(to location: BackendProfile.Location) -> (any BackendConnection)? {
		switch location {
		case .remote: connectRemote()
		}
	}

	/// The connection may outlive the login, for example if it's authenticating while the backend is removed.
	/// New tokens are therefore only saved if the login is still the same one.
	func connectRemote() -> RemoteConnection? {
		guard let (credentials, version) = credentials.loadVersioned() else {
			return nil
		}
		return RemoteConnection(credentials: credentials) { newCredentials in
			if let version {
				self.credentials.update(newCredentials, version: version)
			}
		}
	}
}
