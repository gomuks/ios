import CryptoKit
import Foundation

/// Identifies this installation to the backend. The key is only known by the backend and this device.
public struct PushIdentity: Codable, Sendable, Hashable {
	public let deviceID: UUID
	public let key: Data

	public init() {
		deviceID = UUID()
		key = SymmetricKey(size: .bits256).withUnsafeBytes { Data($0) }
	}

	init(deviceID: UUID, key: Data) {
		self.deviceID = deviceID
		self.key = key
	}
}

/// The decrypted content of a push notification sent by the backend.
public struct PushPayload: Sendable, Hashable {
	public struct User: Sendable, Hashable {
		public let id: String
		public let name: String
		public let avatar: ContentURI?

		init?(_ json: JSONValue?) {
			guard let id = json?["id"]?.nonEmptyString else {
				return nil
			}
			self.id = id
			name = json?["name"]?.nonEmptyString ?? MatrixID.localpart(id)
			avatar = json?["avatar"]?.string.flatMap(ContentURI.init(mediaPath:))
		}
	}

	public struct Call: Sendable, Hashable {
		public let expiresAt: Date
		public let hasEnded: Bool
		public let rings: Bool

		init(_ json: JSONValue) {
			expiresAt = Date(milliseconds: json["expires_at"]?.int ?? 0)
			hasEnded = json["ended"]?.bool ?? false
			rings = json["rings"]?.bool ?? false
		}
	}

	public struct Message: Sendable, Hashable {
		public let roomID: String
		public let roomName: String
		public let roomAvatar: ContentURI?
		public let isDM: Bool
		public let eventID: String
		public let timestamp: Int
		public let sender: User
		public let ownUser: User?
		public let text: String
		public let isMention: Bool
		public let isReply: Bool
		public let hasSound: Bool
		/// Set if the message is an invite to a call or the withdrawal of one.
		public let call: Call?

		init?(_ json: JSONValue) {
			guard let roomID = json["room_id"]?.string, let eventID = json["event_id"]?.string,
				let sender = User(json["per_message_profile"]) ?? User(json["sender"])
			else {
				return nil
			}
			self.roomID = roomID
			self.eventID = eventID
			self.sender = sender
			roomName = json["room_name"]?.nonEmptyString ?? "Unnamed room"
			roomAvatar = json["room_avatar"]?.string.flatMap(ContentURI.init(mediaPath:))
			isDM = json["is_dm"]?.bool ?? false
			timestamp = json["timestamp"]?.int ?? 0
			ownUser = User(json["self"])
			call = json["call"].map(Call.init)
			text = call?.hasEnded == true ? "Ended the call" : json["text"]?.nonEmptyString ?? "New message"
			isMention = json["mention"]?.bool ?? false
			isReply = json["reply"]?.bool ?? false
			hasSound = json["sound"]?.bool ?? false && call?.hasEnded != true
		}
	}

	public let message: Message?
	/// Rooms that had no unread messages when the push was sent.
	public let dismissedRooms: Set<String>
	public let timestamp: Int?
	public let imageAuthToken: String?
	public let unreadCount: Int?

	init(_ json: JSONValue) {
		message = json["messages"]?.array?.first.flatMap(Message.init)
		dismissedRooms = Set(json["dismiss"]?.array?.compactMap { $0["room_id"]?.string } ?? [])
		timestamp = json["timestamp"]?.int
		imageAuthToken = json["image_auth"]?.nonEmptyString
		unreadCount = json["unread_count"]?.int
	}

	/// Background pushes may be delivered long after they were sent, so newer messages must be kept.
	func dismisses(_ notification: MessageNotification) -> Bool {
		dismissedRooms.contains(notification.roomID) && notification.timestamp <= timestamp ?? .max
	}

	static func decrypt<Source>(_ userInfo: [AnyHashable: Any], keys: [(Source, Data)]) throws -> (Source, PushPayload) {
		for (source, key) in keys {
			if let payload = try? PushPayload(userInfo: userInfo, key: key) {
				return (source, payload)
			}
		}
		throw CryptoKitError.authenticationFailure
	}

	/// Decrypts the payload of a remote notification.
	init(userInfo: [AnyHashable: Any], key: Data) throws {
		guard let encoded = userInfo["payload"] as? String, let encrypted = Data(base64Encoded: encoded) else {
			throw CocoaError(.coderReadCorrupt)
		}
		let box = try AES.GCM.SealedBox(combined: encrypted)
		self.init(try JSONValue(parsing: try AES.GCM.open(box, using: SymmetricKey(data: key))))
	}
}
