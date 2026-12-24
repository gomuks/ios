import Foundation

public struct RoomMeta: Sendable, Hashable {
	public let roomID: String
	public let raw: JSONValue

	public let type: String?
	public let predecessorRoomID: String?
	public let replacementRoomID: String?
	public let isTombstoned: Bool
	public let tombstoneBody: String?
	public let name: String?
	public let avatar: String?
	public let dmUserID: String?
	public let topic: String?
	public let canonicalAlias: String?
	public let joinedMemberCount: Int?
	public let invitedMemberCount: Int?
	public let encryptionAlgorithm: String?
	public var hasMemberList: Bool
	public var previewEventRowID: EventRowID
	public var sortingTimestamp: Int
	public let unreadHighlights: Int
	public let unreadNotifications: Int
	public let unreadMessages: Int
	public var markedUnread: Bool

	public init?(_ json: JSONValue) {
		guard let roomID = json["room_id"]?.string else {
			return nil
		}
		raw = json
		self.roomID = roomID
		type = json["creation_content"]?["type"]?.nonEmptyString
		predecessorRoomID = json["creation_content"]?["predecessor"]?["room_id"]?.nonEmptyString
		replacementRoomID = json["tombstone"]?["replacement_room"]?.nonEmptyString
		tombstoneBody = json["tombstone"]?["body"]?.nonEmptyString
		isTombstoned = json["tombstone"]?.object != nil
		name = json["name"]?.nonEmptyString
		avatar = json["avatar"]?.nonEmptyString
		dmUserID = json["dm_user_id"]?.nonEmptyString
		topic = json["topic"]?.nonEmptyString
		canonicalAlias = json["canonical_alias"]?.nonEmptyString
		joinedMemberCount = json["lazy_load_summary"]?["m.joined_member_count"]?.int
		invitedMemberCount = json["lazy_load_summary"]?["m.invited_member_count"]?.int
		encryptionAlgorithm = json["encryption_event"]?["algorithm"]?.nonEmptyString
		hasMemberList = json["has_member_list"]?.bool ?? false
		previewEventRowID = json["preview_event_rowid"]?.int ?? 0
		sortingTimestamp = json["sorting_timestamp"]?.int ?? 0
		unreadHighlights = json["unread_highlights"]?.int ?? 0
		unreadNotifications = json["unread_notifications"]?.int ?? 0
		unreadMessages = json["unread_messages"]?.int ?? 0
		markedUnread = json["marked_unread"]?.bool ?? false
	}

	public var displayName: String { name ?? "Unnamed room" }
	public var isEncrypted: Bool { encryptionAlgorithm == "m.megolm.v1.aes-sha2" }

	/// The metadata as JSON, including changes that were made locally after receiving it.
	var updatedJSON: JSONValue {
		raw.merging([
			"has_member_list": .bool(hasMemberList),
			"preview_event_rowid": .int(Int64(previewEventRowID)),
			"sorting_timestamp": .int(Int64(sortingTimestamp)),
			"marked_unread": .bool(markedUnread),
		])
	}
}

public struct TimelineRow: Sendable, Hashable {
	public let timelineRowID: TimelineRowID
	public let eventRowID: EventRowID

	public init(timelineRowID: TimelineRowID, eventRowID: EventRowID) {
		self.timelineRowID = timelineRowID
		self.eventRowID = eventRowID
	}

	init?(_ json: JSONValue) {
		guard let timelineRowID = json["timeline_rowid"]?.int, let eventRowID = json["event_rowid"]?.int else {
			return nil
		}
		self.init(timelineRowID: timelineRowID, eventRowID: eventRowID)
	}
}

public struct Receipt: Sendable, Hashable {
	public let userID: String
	public let eventID: String
	public let timestamp: Int
	public var timelineRowID: TimelineRowID = 0

	init?(_ json: JSONValue, eventID: String) {
		guard let userID = json["user_id"]?.string else {
			return nil
		}
		self.userID = userID
		self.eventID = eventID
		timestamp = json["timestamp"]?.int ?? 0
	}

	static func parseMap(_ json: JSONValue?) -> [String: [Receipt]] {
		var output: [String: [Receipt]] = [:]
		for (eventID, receipts) in json?.object ?? [:] {
			output[eventID] = receipts.array?.compactMap { Receipt($0, eventID: eventID) }
		}
		return output
	}
}

public struct SpaceEdge: Sendable, Hashable {
	public let childID: String
	public let order: String?
	public let suggested: Bool

	init(childID: String) {
		self.childID = childID
		order = nil
		suggested = false
	}

	init?(_ json: JSONValue) {
		guard let childID = json["child_id"]?.string else {
			return nil
		}
		self.childID = childID
		order = json["order"]?.string
		suggested = json["suggested"]?.bool ?? false
	}

	var json: JSONValue {
		JSONValue.object(["child_id": .string(childID), "suggested": .bool(suggested)])
			.setting("order", order.map(JSONValue.string))
	}
}

public struct MemberProfile: Sendable, Hashable {
	public var displayName: String?
	public var avatarURL: String?
	public var avatarIsEncrypted = false
	public var membership: String?

	public init(displayName: String? = nil, avatarURL: String? = nil, membership: String? = nil) {
		self.displayName = displayName
		self.avatarURL = avatarURL
		self.membership = membership
	}

	public init(_ json: JSONValue) {
		let name = json["displayname"]?.string?.trimmingCharacters(in: .whitespacesAndNewlines)
		displayName = name?.isEmpty == false ? name : nil
		avatarURL = json["avatar_file"]?["url"]?.nonEmptyString ?? json["avatar_url"]?.nonEmptyString
		avatarIsEncrypted = json["avatar_file"]?["url"]?.nonEmptyString != nil
		membership = json["membership"]?.string
	}
}
