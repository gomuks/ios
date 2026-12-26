import Foundation

/// The state of a room that can be changed in the room info editor.
public struct RoomDetails: Sendable, Equatable {
	public var name: String
	public var topic: String
	public private(set) var avatar: JSONValue
	public var joinRule: String
	public var historyVisibility: String

	public static let eventTypes = [
		EventType.roomName, EventType.roomTopic, EventType.roomAvatar, EventType.joinRules, EventType.historyVisibility,
	]

	/// Uses the state events instead of the metadata, as the latter has a generated name and avatar in unnamed rooms.
	@MainActor
	public init(_ room: RoomStore) {
		func content(_ type: String) -> JSONValue? { room.stateEvent(type)?.content }
		name = content(EventType.roomName)?["name"]?.string ?? ""
		topic = content(EventType.roomTopic)?["topic"]?.string ?? ""
		avatar = content(EventType.roomAvatar) ?? [:]
		joinRule = content(EventType.joinRules)?["join_rule"]?.nonEmptyString ?? "invite"
		historyVisibility = content(EventType.historyVisibility)?["history_visibility"]?.nonEmptyString ?? "shared"
	}

	public var avatarURL: String? { avatar["url"]?.nonEmptyString }

	/// Sets the avatar to an image that was uploaded without encryption.
	public mutating func setAvatar(uploaded content: JSONValue) {
		avatar = JSONValue.object([:]).setting("url", content["url"]).setting("info", content["info"])
	}

	public mutating func removeAvatar() {
		avatar = [:]
	}

	/// The state events that have to be sent to apply the changes made since the original details.
	@MainActor
	public func changes(from original: RoomDetails, in room: RoomStore) -> [(type: String, content: JSONValue)] {
		var changes: [(type: String, content: JSONValue)] = []
		if name != original.name {
			changes.append((EventType.roomName, ["name": .string(name.trimmingCharacters(in: .whitespacesAndNewlines))]))
		}
		if topic != original.topic {
			changes.append((EventType.roomTopic, ["topic": .string(topic.trimmingCharacters(in: .whitespacesAndNewlines))]))
		}
		if avatarURL != original.avatarURL {
			changes.append((EventType.roomAvatar, avatar))
		}
		if historyVisibility != original.historyVisibility {
			changes.append((EventType.historyVisibility, ["history_visibility": .string(historyVisibility)]))
		}
		if joinRule != original.joinRule {
			// The list of allowed spaces has to be preserved.
			let content = room.stateEvent(EventType.joinRules)?.content ?? [:]
			changes.append((EventType.joinRules, content.setting("join_rule", .string(joinRule))))
		}
		return changes
	}
}

extension RoomStore {
	public func canSendState(_ type: String, as userID: String) -> Bool {
		let powerLevels = powerLevels
		return powerLevels.level(of: userID) >= powerLevels.level(forEvent: type, state: true)
	}

	/// Join rules that work in the version of the room. Restricted rules also need a list of allowed spaces.
	public var supportedJoinRules: [String] {
		let version = stateEvent(EventType.create)?.content["room_version"]?.string ?? "1"
		// Custom versions aren't numeric and are most likely based on a recent version.
		let number = Int(version) ?? .max
		var rules = ["public"]
		if !allowedJoinRooms.isEmpty {
			rules += (number >= 10 ? ["knock_restricted"] : []) + (number >= 8 ? ["restricted"] : [])
		}
		return rules + (number >= 7 ? ["knock"] : []) + ["invite"]
	}

	/// Rooms and spaces whose members can join when the join rule is restricted.
	public var allowedJoinRooms: [String] {
		stateEvent(EventType.joinRules)?.content["allow"]?.array?.compactMap { $0["room_id"]?.nonEmptyString } ?? []
	}
}
