import Foundation

public struct BackendID: RawRepresentable, Codable, Hashable, Sendable {
	public let rawValue: String

	public init(rawValue: String) {
		self.rawValue = rawValue
	}

	/// The only backend in versions that didn't support more than one. Its data has the same location as it had in them.
	public static let original = BackendID(rawValue: "original")

	public static func random() -> BackendID {
		BackendID(rawValue: UUID().uuidString)
	}
}

/// A backend that the user has added, without any secrets.
public struct BackendProfile: Codable, Hashable, Sendable, Identifiable {
	/// What's needed for creating a `BackendConnection`. A backend that's bundled in the app would be another case.
	public enum Location: Codable, Hashable, Sendable {
		case remote(server: URL)
	}

	public enum ConnectionMode: String, Codable, CaseIterable, Sendable {
		/// Connected whenever the app is open.
		case eager
		/// Only connected while it's the selected backend.
		case lazy
	}

	/// The Matrix account of the backend when it was last connected.
	public struct User: Codable, Hashable, Sendable {
		public let id: String
		public let displayName: String?
		public let avatarURL: String?

		public init(id: String, displayName: String?, avatarURL: String?) {
			self.id = id
			self.displayName = displayName
			self.avatarURL = avatarURL
		}
	}

	public let id: BackendID
	public let location: Location
	public var connectionMode: ConnectionMode
	public var allowsNotifications = true
	/// A name chosen by the user.
	public var name: String?
	public var user: User?

	public init(id: BackendID, location: Location, connectionMode: ConnectionMode = .eager) {
		self.id = id
		self.location = location
		self.connectionMode = connectionMode
	}

	public var title: String {
		name ?? user.map { $0.displayName ?? MatrixID.localpart($0.id) } ?? address
	}

	public var address: String {
		switch location {
		case .remote(let server): server.absoluteString
		}
	}
}
