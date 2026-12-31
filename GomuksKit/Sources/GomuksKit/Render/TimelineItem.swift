import Foundation

public enum BodyKind: Sendable, Hashable {
	case text
	case media
	case gallery
	case location
	case poll
	case redacted
	case encrypted
	case unknownMessage
	case state
	case hidden

	/// Events that are shown on a single line without a separate sender name.
	public var isSmall: Bool { self == .state || self == .hidden }

	public init(_ event: Event, isRedacted: Bool) {
		self = Self.resolve(event, isRedacted: isRedacted)
	}

	private static func resolve(_ event: Event, isRedacted: Bool) -> BodyKind {
		if event.relationType == "m.replace" {
			return .hidden
		}
		if let stateKey = event.stateKey {
			switch event.type {
			case EventType.roomName, EventType.roomTopic, EventType.roomAvatar, EventType.pinnedEvents:
				return stateKey.isEmpty && !isRedacted ? .state : .hidden
			case "m.room.server_acl", EventType.powerLevels, EventType.tombstone:
				return stateKey.isEmpty ? .state : .hidden
			case EventType.member, "m.policy.rule.user", "m.policy.rule.room", "m.policy.rule.server":
				return stateKey.isEmpty ? .hidden : .state
			default:
				return .hidden
			}
		}
		switch event.type {
		case EventType.message, EventType.sticker, EventType.pollStart, EventType.encrypted:
			if isRedacted {
				return .redacted
			}
		case EventType.callMember, EventType.callDecline:
			return isRedacted || CallEvent(event) == nil ? .hidden : .state
		default:
			return .hidden
		}
		switch event.type {
		case EventType.sticker: return .media
		case EventType.pollStart: return .poll
		case EventType.encrypted: return event.isEncrypted ? .hidden : .encrypted
		default: break
		}
		switch event.messageType {
		case "m.text", "m.notice", "m.emote": return .text
		case "m.image", "m.video", "m.audio", "m.file": return .media
		case "m.gallery", "dm.filament.gallery":
			return (event.content["items"] ?? event.content["itemtypes"])?.array == nil ? .unknownMessage : .gallery
		case "m.location": return .location
		default: return .unknownMessage
		}
	}
}

public struct PerMessageProfile: Sendable, Hashable {
	static let key = "com.beeper.per_message_profile"

	public let id: String
	public let displayName: String?
	public let avatarURL: String?
	public let isAvatarEncrypted: Bool

	public init?(_ event: Event) {
		guard event.type == EventType.message || event.type == EventType.sticker,
			let profile = event.content[Self.key], let id = profile["id"]?.nonEmptyString
		else {
			return nil
		}
		self.id = id
		displayName = profile["displayname"]?.nonEmptyString
		let encryptedAvatar = profile["avatar_file"]?["url"]?.nonEmptyString
		avatarURL = encryptedAvatar ?? profile["avatar_url"]?.nonEmptyString
		isAvatarEncrypted = encryptedAvatar != nil
	}
}

public struct TimelineItem: Sendable, Identifiable {
	/// The row ID of the event, or its placeholder if there was one.
	public let id: EventRowID
	public let event: Event
	public let kind: BodyKind
	public let isRedacted: Bool
	/// False if the message should be visually grouped with the previous one.
	public let showsSender: Bool
	public let startsNewDay: Bool
	/// True for thread messages that should be collapsed into one line.
	public let isCompactThreadMessage: Bool
	/// This event and any hidden events after it, whose read receipts should be shown on this event.
	public internal(set) var receiptEventIDs: [String]

	/// False for content that's displayed without a background in the bubble layout, like stickers and images.
	public var hasBubble: Bool {
		switch kind {
		case .text:
			return event.localContent?.bigEmoji != true
		case .media:
			guard let media = MediaContent(event.content, isSticker: event.type == EventType.sticker) else {
				return false
			}
			return !media.isVisual || MediaContent.hasCaption(event.content)
		case .state, .hidden:
			return false
		default:
			return true
		}
	}

	/// Whether the item has to be rendered again if it was previously displayed as the other item.
	public func isDisplayedLike(_ other: TimelineItem) -> Bool {
		event.revision == other.event.revision && kind == other.kind && isRedacted == other.isRedacted
			&& showsSender == other.showsSender && startsNewDay == other.startsNewDay
			&& isCompactThreadMessage == other.isCompactThreadMessage && receiptEventIDs == other.receiptEventIDs
	}
}

@MainActor
public struct TimelineBuilder {
	public struct Options {
		public var isThread = false
		public init(isThread: Bool = false) {
			self.isThread = isThread
		}
	}

	private let room: RoomStore
	private let options: Options
	private let showHidden, showRedacted, showMembership, showProfileChanges, smallThreads, smallReplies, dateSeparators: Bool
	private let redactLevel: Int
	private let powerLevels: PowerLevels

	private static let sameSenderInterval = 15 * 60 * 1000
	/// Hidden events from this user are never shown, same as in gomuks web.
	private static let alwaysHiddenSender = "@github:maunium.net"

	public init(room: RoomStore, preferences: PreferenceStore, options: Options = Options()) {
		self.room = room
		self.options = options
		let id = room.roomID
		showHidden = preferences.bool(.showHiddenEvents, roomID: id)
		showRedacted = preferences.bool(.showRedactedEvents, roomID: id)
		showMembership = preferences.bool(.showMembershipEvents, roomID: id)
		showProfileChanges = preferences.bool(.showProfileChanges, roomID: id)
		smallThreads = preferences.bool(.smallThreads, roomID: id) && !options.isThread
		smallReplies = preferences.bool(.smallReplies, roomID: id)
		dateSeparators = preferences.bool(.showDateSeparators, roomID: id)
		powerLevels = room.powerLevels
		redactLevel = powerLevels.level(for: .redact)
	}

	public func build(_ events: [Event]) -> [TimelineItem] {
		var output: [TimelineItem] = []
		output.reserveCapacity(events.count)
		let calendar = Calendar.current
		var day: DateInterval?
		for event in events {
			let isRedacted = isRedacted(event)
			let kind = BodyKind(event, isRedacted: isRedacted)
			guard !shouldHide(event, kind: kind) else {
				if !output.isEmpty {
					output[output.count - 1].receiptEventIDs.append(event.eventID)
				}
				continue
			}
			let isNewDay = day.map { !($0.start..<$0.end).contains(event.date) } ?? true
			if isNewDay {
				day = calendar.dateInterval(of: .day, for: event.date)
			}
			let startsNewDay = dateSeparators && isNewDay
			output.append(TimelineItem(
				id: room.displayID(event),
				event: event, kind: kind, isRedacted: isRedacted,
				showsSender: startsNewDay || !isGrouped(event, kind: kind, with: output.last),
				startsNewDay: startsNewDay,
				isCompactThreadMessage: smallThreads && event.threadRoot != nil && !kind.isSmall && !isRedacted,
				receiptEventIDs: [event.eventID]
			))
		}
		return output
	}

	/// Creates an item for showing a single event outside of the timeline.
	public func buildStandalone(_ event: Event) -> TimelineItem {
		let isRedacted = isRedacted(event)
		return TimelineItem(
			id: room.displayID(event),
			event: event, kind: BodyKind(event, isRedacted: isRedacted), isRedacted: isRedacted, showsSender: true,
			startsNewDay: false, isCompactThreadMessage: false, receiptEventIDs: []
		)
	}

	public func isRedacted(_ event: Event) -> Bool {
		if event.isViewingRedacted {
			return false
		} else if event.redactedBy != nil {
			return true
		}
		// MSC4293: bans can redact all messages from the banned user.
		guard let member = room.stateEvent(EventType.member, event.sender),
			member.content["org.matrix.msc4293.redact_events"]?.bool == true,
			member.content["membership"]?.string == "ban"
		else {
			return false
		}
		return redactLevel <= powerLevels.level(of: member.sender)
	}

	private func isGrouped(_ event: Event, kind: BodyKind, with previous: TimelineItem?) -> Bool {
		guard let previous, !kind.isSmall, !previous.kind.isSmall else {
			return false
		}
		if smallReplies, event.replyTo != nil, !(options.isThread && event.isFallbackReply) {
			return false
		}
		return previous.event.sender == event.sender
			&& previous.event.timestamp + Self.sameSenderInterval > event.timestamp
			&& PerMessageProfile(previous.event)?.id == PerMessageProfile(event)?.id
			&& previous.event.threadRoot == event.threadRoot
	}

	private func shouldHide(_ event: Event, kind: BodyKind) -> Bool {
		if event.type == EventType.member {
			let isProfileChange = event.previousContent?["membership"]?.string == event.content["membership"]?.string
			if !showMembership || (!showProfileChanges && isProfileChange) {
				return true
			}
		}
		if let call = CallEvent(event), !showMembership, call == .joined || call == .left {
			return true
		}
		let isUnredactable = [EventType.powerLevels, EventType.create, EventType.member].contains(event.type)
		if event.redactedBy != nil, !showRedacted, !isUnredactable {
			return true
		}
		return (!showHidden || event.sender == Self.alwaysHiddenSender) && isHidden(event, kind: kind)
	}

	private func isHidden(_ event: Event, kind: BodyKind) -> Bool {
		if event.type == EventType.member, let previous = event.previousContent {
			return MemberProfile(previous) == MemberProfile(event.content)
		}
		return kind == .hidden || event.type == "m.room.server_acl"
	}
}
