import CryptoKit
import Foundation

/// The MatrixRTC call in a room.
public struct RoomRTC: Sendable, Hashable {
	public let isSlotOpen: Bool
	public let isEncrypted: Bool
	/// The members who have joined, earliest first.
	public let members: [RTCMember]
	/// An invite that the user hasn't answered or declined yet.
	public let invite: RTCInvite?
	/// Whether everyone that the user's own invite was for has declined it.
	public let isDeclined: Bool

	init(_ json: JSONValue) {
		isSlotOpen = json["slot_open"]?.bool ?? false
		isEncrypted = json["encrypted"]?.bool ?? false
		members = json["members"]?.array?.compactMap(RTCMember.init) ?? []
		invite = json["invite"].flatMap(RTCInvite.init)
		isDeclined = json["declined"]?.bool ?? false
	}
}

public struct RTCMember: Sendable, Hashable {
	public let userID: String
	public let memberID: String
	/// The identity of the member in LiveKit.
	public let identity: String
	public let transport: RTCTransport?
	public let joinedAt: Date

	init?(_ json: JSONValue) {
		guard let userID = json["user_id"]?.nonEmptyString, let memberID = json["member_id"]?.nonEmptyString,
			let identity = json["identity"]?.nonEmptyString
		else {
			return nil
		}
		self.userID = userID
		self.memberID = memberID
		self.identity = identity
		transport = json["transport"].flatMap(RTCTransport.init)
		joinedAt = Date(milliseconds: json["joined_at"]?.int ?? 0)
	}

	/// MSC4195: the unpadded base64 of the hash of the canonical JSON array of the user and member ID.
	static func identity(userID: String, memberID: String) -> String {
		let hash = SHA256.hash(data: JSONValue.array([.string(userID), .string(memberID)]).serialized())
		return Data(hash).base64EncodedString().trimmingCharacters(in: ["="])
	}
}

public struct RTCTransport: Sendable, Hashable {
	public let url: String
	let json: JSONValue

	init?(_ json: JSONValue) {
		guard let url = json["url"]?.nonEmptyString else {
			return nil
		}
		self.url = url
		self.json = json
	}
}

public struct RTCInvite: Sendable, Hashable {
	public let roomID: String
	public let eventID: String
	public let sender: String
	public let expiresAt: Date
	/// Whether the invite should ring instead of only being shown in the room.
	public let rings: Bool

	init?(_ json: JSONValue) {
		guard let roomID = json["room_id"]?.nonEmptyString, let eventID = json["event_id"]?.nonEmptyString else {
			return nil
		}
		self.roomID = roomID
		self.eventID = eventID
		sender = json["sender"]?.string ?? ""
		expiresAt = Date(milliseconds: json["expires_at"]?.int ?? 0)
		rings = json["rings"]?.bool ?? false
	}
}

public struct RTCKey: Sendable, Hashable {
	public let roomID: String
	public let identity: String
	public let index: Int
	public let key: Data
	/// For the user's own keys, whether to start encrypting with it.
	public let use: Bool

	init?(_ json: JSONValue) {
		guard let identity = json["identity"]?.nonEmptyString, let index = json["index"]?.int, 0..<256 ~= index,
			let key = json["key"]?.string.flatMap({ Data(base64Encoded: $0) }), !key.isEmpty
		else {
			return nil
		}
		roomID = json["room_id"]?.string ?? ""
		self.identity = identity
		self.index = index
		self.key = key
		use = json["use"]?.bool ?? false
	}
}

struct RTCJoinResponse: Sendable {
	let memberID: String
	let url: String
	let token: String
	let isEncrypted: Bool

	init?(_ json: JSONValue) {
		guard let memberID = json["member_id"]?.nonEmptyString, let url = json["url"]?.nonEmptyString,
			let token = json["token"]?.nonEmptyString, let isEncrypted = json["encrypted"]?.bool
		else {
			return nil
		}
		self.memberID = memberID
		self.url = url
		self.token = token
		self.isEncrypted = isEncrypted
	}
}

extension Date {
	init(milliseconds: Int) {
		self.init(timeIntervalSince1970: Double(milliseconds) / 1000)
	}
}
