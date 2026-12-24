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
			text = json["text"]?.nonEmptyString ?? "New message"
			isMention = json["mention"]?.bool ?? false
			isReply = json["reply"]?.bool ?? false
			hasSound = json["sound"]?.bool ?? false
		}
	}

	public struct Dismissal: Sendable, Hashable {
		public let roomID: String
		/// When the room was read. Background pushes may be delivered long after they were sent.
		public let timestamp: Int?

		public init(roomID: String, timestamp: Int? = nil) {
			self.roomID = roomID
			self.timestamp = timestamp
		}

		init?(_ json: JSONValue) {
			guard let roomID = json["room_id"]?.string else {
				return nil
			}
			self.init(roomID: roomID, timestamp: json["timestamp"]?.int)
		}

		func applies(toMessageIn roomID: String, at messageTimestamp: Int) -> Bool {
			roomID == self.roomID && messageTimestamp <= timestamp ?? .max
		}
	}

	public let message: Message?
	public let dismissals: [Dismissal]
	public let imageAuthToken: String?
	public let unreadCount: Int?

	init(_ json: JSONValue) {
		message = json["messages"]?.array?.first.flatMap(Message.init)
		dismissals = json["dismiss"]?.array?.compactMap(Dismissal.init) ?? []
		imageAuthToken = json["image_auth"]?.nonEmptyString
		unreadCount = json["unread_count"]?.int
	}

	/// Decrypts the payload of a remote notification.
	public init(userInfo: [AnyHashable: Any], key: Data) throws {
		guard let encoded = userInfo["payload"] as? String, let encrypted = Data(base64Encoded: encoded) else {
			throw CocoaError(.coderReadCorrupt)
		}
		let box = try AES.GCM.SealedBox(combined: encrypted)
		self.init(try JSONValue(parsing: try AES.GCM.open(box, using: SymmetricKey(data: key))))
	}
}
