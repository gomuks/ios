import Foundation

public struct InvitedRoom: Sendable, Identifiable {
	public let raw: JSONValue
	public let roomID: String
	public let createdAt: Int
	public let name: String
	public let topic: String?
	public let avatar: String?
	public let canonicalAlias: String?
	public let encryption: String?
	public let roomVersion: String?
	public let joinRule: String?
	public let invitedBy: String?
	public let inviterProfile: MemberProfile?
	public let isDirect: Bool
	public let dmUserID: String?

	public var id: String { roomID }

	init?(_ json: JSONValue, ownUserID: String) {
		guard let roomID = json["room_id"]?.string else {
			return nil
		}
		raw = json
		self.roomID = roomID
		createdAt = json["created_at"]?.int ?? 0
		var state: [String: JSONValue] = [:]
		var members: [String: JSONValue] = [:]
		for event in json["invite_state"]?.array ?? [] {
			guard let type = event["type"]?.string else {
				continue
			}
			if type == EventType.member, let userID = event["state_key"]?.string {
				members[userID] = event
			} else {
				state[type] = event["content"]
			}
		}
		let ownMember = members[ownUserID]
		invitedBy = ownMember?["sender"]?.string
		inviterProfile = invitedBy.flatMap { members[$0]?["content"] }.map(MemberProfile.init)
		isDirect = ownMember?["content"]?["is_direct"]?.bool ?? false
		topic = state[EventType.roomTopic]?["topic"]?.nonEmptyString
		canonicalAlias = state["m.room.canonical_alias"]?["alias"]?.nonEmptyString
		encryption = state["m.room.encryption"]?["algorithm"]?.nonEmptyString
		roomVersion = state[EventType.create]?["room_version"]?.nonEmptyString
		joinRule = state["m.room.join_rules"]?["join_rule"]?.nonEmptyString
		let explicitName = state[EventType.roomName]?["name"]?.nonEmptyString
		let explicitAvatar = state[EventType.roomAvatar]?["url"]?.nonEmptyString
		if let invitedBy, isDirect, joinRule == "invite",
			explicitName == nil, explicitAvatar == nil, topic == nil, canonicalAlias == nil {
			dmUserID = invitedBy
			name = MatrixID.displayName(invitedBy, inviterProfile)
			avatar = inviterProfile?.avatarURL
		} else {
			dmUserID = nil
			name = explicitName ?? "Unnamed room"
			avatar = explicitAvatar
		}
	}
}

public struct RoomListEntry: Sendable, Identifiable, Hashable {
	public let roomID: String
	public let name: String
	public let searchName: String
	public let avatar: String?
	public let dmUserID: String?
	public let sortingTimestamp: Int
	public let previewText: String?
	public let previewSender: String?
	public let previewSenderName: String?
	public let previewTimestamp: Int?
	public let unreadMessages: Int
	public let unreadNotifications: Int
	public let unreadHighlights: Int
	public let markedUnread: Bool
	public let isInvite: Bool
	public let favoriteOrder: Double?
	public let isLowPriority: Bool

	public var id: String { roomID }

	public var hasUnreads: Bool {
		markedUnread || unreadMessages > 0 || unreadNotifications > 0 || unreadHighlights > 0
	}

	init(invite: InvitedRoom) {
		roomID = invite.roomID
		name = invite.name
		searchName = invite.name.searchable
		avatar = invite.avatar
		dmUserID = invite.dmUserID
		sortingTimestamp = 1_000_000_000_000_000 + invite.createdAt
		previewText = invite.invitedBy.map { "Invited by \(MatrixID.displayName($0, invite.inviterProfile))" } ?? "Invite"
		previewSender = nil
		previewSenderName = nil
		previewTimestamp = invite.createdAt
		unreadMessages = 0
		unreadNotifications = 0
		unreadHighlights = 1
		markedUnread = true
		isInvite = true
		favoriteOrder = nil
		isLowPriority = false
	}

	init(
		meta: RoomMeta, preview: Event?, previewSenderName: String?, tags: JSONValue?, muteLowPriority: Bool
	) {
		roomID = meta.roomID
		name = meta.displayName
		searchName = (meta.displayName).searchable
		avatar = meta.avatar
		dmUserID = meta.dmUserID
		sortingTimestamp = meta.sortingTimestamp
		previewText = preview?.localContent?.previewText
		previewSender = preview?.sender
		self.previewSenderName = previewSenderName
		previewTimestamp = preview?.timestamp
		isLowPriority = tags?["m.lowpriority"] != nil
		favoriteOrder = tags?["m.favourite"].map { $0["order"]?.double ?? Double($0["order"]?.string ?? "") ?? 0 }
		unreadMessages = isLowPriority && muteLowPriority ? 0 : meta.unreadMessages
		unreadNotifications = meta.unreadNotifications
		unreadHighlights = meta.unreadHighlights
		markedUnread = meta.markedUnread
		isInvite = false
	}
}

public struct UnreadCounts: Sendable, Hashable {
	public var messages = 0
	public var notifications = 0
	public var highlights = 0

	public init() {}

	mutating func add(_ entry: RoomListEntry) {
		messages += entry.unreadMessages
		notifications += entry.unreadNotifications
		highlights += entry.unreadHighlights
	}
}
