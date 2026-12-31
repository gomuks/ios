import Foundation

public typealias EventRowID = Int
public typealias TimelineRowID = Int

public struct UnreadType: OptionSet, Sendable, Hashable {
	public let rawValue: Int
	public init(rawValue: Int) { self.rawValue = rawValue }

	public static let normal = UnreadType(rawValue: 1)
	public static let notify = UnreadType(rawValue: 2)
	public static let highlight = UnreadType(rawValue: 4)
	public static let sound = UnreadType(rawValue: 8)
}

public struct LocalContent: Sendable, Hashable {
	public var sanitizedHTML: String?
	public var previewText: String?
	public var editSource: String?
	public var wasPlaintext = false
	public var bigEmoji = false
	/// Whether a call membership only renews an earlier one.
	public var isCallRenewal = false
	/// Whether a call membership started the call.
	public var isCallStart = false

	public init(sanitizedHTML: String? = nil) {
		self.sanitizedHTML = sanitizedHTML
	}

	init(_ json: JSONValue) {
		sanitizedHTML = json["sanitized_html"]?.nonEmptyString
		previewText = json["preview_text"]?.nonEmptyString?.withoutBlankLines
		editSource = json["edit_source"]?.nonEmptyString
		wasPlaintext = json["was_plaintext"]?.bool ?? false
		bigEmoji = json["big_emoji"]?.bool ?? false
		isCallRenewal = json["rtc_renewal"]?.bool ?? false
		isCallStart = json["rtc_start"]?.bool ?? false
	}
}

public struct Event: Sendable, Identifiable {
	public static let unsentTimelineRowIDBase = 1_000_000_000_000_000
	/// The backend also uses negative IDs for command output, but they're close to zero.
	static let firstPlaceholderID = EventRowID.min

	public let rowID: EventRowID
	public var timelineRowID: TimelineRowID
	public let roomID: String
	public let eventID: String
	public let sender: String
	/// The decrypted type for encrypted events.
	public let type: String
	public let stateKey: String?
	public let timestamp: Int

	/// The decrypted and edited content.
	public var content: JSONValue
	public var localContent: LocalContent?
	public let unsigned: JSONValue
	public let transactionID: String?
	public let redactedBy: String?
	public let relatesTo: String?
	public internal(set) var relationType: String?
	public let decryptionError: String?
	public let sendError: String?
	public internal(set) var reactions: [String: Int]
	public internal(set) var ownReactions: [String: [String]]
	public let lastEditRowID: EventRowID?
	public let unreadType: UnreadType

	/// The event as it was received from the backend.
	public let raw: JSONValue
	public let isEncrypted: Bool
	public var isPending = false
	public var isViewingRedacted = false
	public var originalContent: JSONValue?
	public var originalLocalContent: LocalContent?
	public var lastEditTimestamp: Int?
	public var lastEditDecryptionError: String?
	/// Bumped every time the event changes in the store, so that views can cheaply check for changes.
	public var revision = 0

	public var id: EventRowID { rowID }

	public init?(_ json: JSONValue) {
		guard
			let rowID = json["rowid"]?.int,
			let eventID = json["event_id"]?.string,
			let sender = json["sender"]?.string,
			let type = json["type"]?.string
		else {
			return nil
		}
		raw = json
		self.rowID = rowID
		self.eventID = eventID
		self.sender = sender
		timelineRowID = json["timeline_rowid"]?.int ?? 0
		roomID = json["room_id"]?.string ?? ""
		stateKey = json["state_key"]?.string
		timestamp = json["timestamp"]?.int ?? 0
		if type == EventType.encrypted, let decrypted = json["decrypted"] {
			isEncrypted = true
			self.type = json["decrypted_type"]?.string ?? ""
			content = decrypted
		} else {
			isEncrypted = false
			self.type = type
			content = json["content"] ?? .object([:])
		}
		localContent = json["local_content"].map(LocalContent.init)
		unsigned = json["unsigned"] ?? .object([:])
		transactionID = json["transaction_id"]?.nonEmptyString
		redactedBy = json["redacted_by"]?.nonEmptyString
		relatesTo = json["relates_to"]?.nonEmptyString
		relationType = json["relation_type"]?.nonEmptyString
		decryptionError = json["decryption_error"]?.nonEmptyString
		sendError = json["send_error"]?.nonEmptyString
		reactions = json["reactions"]?.object?.compactMapValues(\.int) ?? [:]
		ownReactions = json["own_reactions"]?.object?.mapValues(\.stringArray) ?? [:]
		lastEditRowID = json["last_edit_rowid"]?.int.flatMap { $0 == 0 ? nil : $0 }
		unreadType = UnreadType(rawValue: json["unread_type"]?.int ?? 0)
	}

	public var date: Date { Date(timeIntervalSince1970: Double(timestamp) / 1000) }
	public var messageType: String? { content["msgtype"]?.string }
	public var previousContent: JSONValue? { unsigned["prev_content"] }

	public var relation: JSONValue? {
		(originalContent ?? content)["m.relates_to"]
	}

	public var replyTo: String? {
		relation?["m.in_reply_to"]?["event_id"]?.string.flatMap { $0.hasPrefix("$") ? $0 : nil }
	}

	public var threadRoot: String? {
		guard relation?["rel_type"]?.string == "m.thread", let id = relation?["event_id"]?.string, id.hasPrefix("$") else {
			return nil
		}
		return id
	}

	public var isFallbackReply: Bool {
		relation?["is_falling_back"]?.bool ?? false
	}

	/// True if the event explicitly says who it mentions and the user isn't included.
	public func omitsMention(of userID: String) -> Bool {
		guard let mentions = content["m.mentions"] else {
			return false
		}
		return mentions["user_ids"]?.array?.contains(.string(userID)) != true
	}

	/// True if the text contains `@room`, but the event explicitly doesn't mention the room.
	public var omitsRoomMention: Bool {
		guard let mentions = content["m.mentions"], content["body"]?.string?.contains("@room") == true else {
			return false
		}
		return mentions["room"]?.bool != true
	}

	/// True until the homeserver has accepted the event.
	public var isLocalEcho: Bool { eventID.hasPrefix("~") }

	/// True for messages that the backend hasn't created an event for yet.
	public var isPlaceholder: Bool { rowID < EventRowID.min / 2 }

	public var realSendError: String? {
		sendError == "not sent" ? nil : sendError
	}

	public var isSoftFailed: Bool {
		unsigned["io.element.synapse.soft_failed"]?.bool ?? false
			|| unsigned["io.element.synapse.policy_server_spammy"]?.bool ?? false
	}

	mutating func applyEdit(_ edit: Event) {
		originalContent = originalContent ?? content
		originalLocalContent = originalLocalContent ?? localContent
		content = edit.content["m.new_content"] ?? edit.content
		localContent = edit.localContent
		lastEditTimestamp = edit.timestamp
		lastEditDecryptionError = edit.decryptionError
	}
}

public enum EventType {
	public static let message = "m.room.message"
	public static let encrypted = "m.room.encrypted"
	public static let sticker = "m.sticker"
	public static let reaction = "m.reaction"
	public static let member = "m.room.member"
	public static let create = "m.room.create"
	public static let powerLevels = "m.room.power_levels"
	public static let roomName = "m.room.name"
	public static let roomTopic = "m.room.topic"
	public static let roomAvatar = "m.room.avatar"
	public static let joinRules = "m.room.join_rules"
	public static let historyVisibility = "m.room.history_visibility"
	public static let encryption = "m.room.encryption"
	public static let tombstone = "m.room.tombstone"
	public static let pinnedEvents = "m.room.pinned_events"
	public static let redaction = "m.room.redaction"
	public static let pollStart = "org.matrix.msc3381.poll.start"
	public static let callSlot = "m.rtc.slot"
	public static let callMember = "m.rtc.member"
	public static let callInvite = "org.matrix.msc4075.rtc.notification"
	public static let callDecline = "org.matrix.msc4310.rtc.decline"
	public static let tag = "m.tag"
	public static let preferences = "fi.mau.gomuks.preferences"
}

extension String {
	/// Previews have a limited number of lines, so blank lines would look like missing text.
	fileprivate var withoutBlankLines: String {
		split(whereSeparator: \.isNewline).filter { !$0.allSatisfy(\.isWhitespace) }.joined(separator: "\n")
	}
}
