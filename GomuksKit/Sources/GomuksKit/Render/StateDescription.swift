import Foundation

/// Human-readable descriptions of state events.
@MainActor
public struct StateDescription {
	public let text: String
	/// Avatars related to the change, for example the old and new avatar when a user changes theirs.
	public let avatars: [String]
	/// Whether the event is about a call instead of the state of the room.
	public let isCall: Bool

	public init?(_ event: Event, in room: RoomStore) {
		if let call = CallEvent(event) {
			text = "\(room.displayName(event.sender)) \(call.description)"
			avatars = []
			isCall = true
			return
		}
		isCall = false
		guard let stateKey = event.stateKey else {
			return nil
		}
		let sender = room.displayName(event.sender)
		let content = event.content
		let previous = event.previousContent
		let text: String
		var avatars: [String] = []
		switch event.type {
		case EventType.member where !stateKey.isEmpty:
			(text, avatars) = Self.describeMember(event, target: stateKey, sender: sender)
		case "m.policy.rule.user", "m.policy.rule.room", "m.policy.rule.server":
			text = "\(sender) \(Self.describePolicy(event.type, content, previous))"
		case EventType.roomName:
			text = "\(sender) \(Self.describeChange("room name", old: previous?["name"], new: content["name"]))"
		case EventType.roomTopic:
			text = "\(sender) \(Self.describeChange("room topic", old: previous?["topic"], new: content["topic"]))"
		case EventType.roomAvatar:
			let old = previous?["url"]?.nonEmptyString, new = content["url"]?.nonEmptyString
			avatars = old == new ? [] : [old, new].compactMap(\.self)
			let change = switch (old, new) {
			case _ where old == new: "sent a room avatar event with no change"
			case (nil, _): "set the room avatar"
			case (_, nil): "removed the room avatar"
			default: "changed the room avatar"
			}
			text = "\(sender) \(change)"
		case "m.room.server_acl":
			text = "\(sender) changed the server ACLs. \(Self.describeACL(content, previous))"
		case EventType.pinnedEvents:
			text = "\(sender) \(Self.describePins(content, previous))"
		case EventType.powerLevels:
			text = "\(sender) \(Self.describePowerLevels(content, previous, in: room))"
		case EventType.tombstone:
			let message = content["body"]?.nonEmptyString.map { " with the message: \($0)" } ?? "."
			text = content["replacement_room"]?.nonEmptyString != nil
				? "\(sender) replaced this room with a new one\(message)" : "\(sender) shut down this room\(message)"
		default:
			return nil
		}
		self.text = text
		self.avatars = avatars
	}

	private static func describeMember(
		_ event: Event, target targetID: String, sender: String
	) -> (text: String, avatars: [String]) {
		let new = MemberProfile(event.content)
		let old = event.previousContent.map(MemberProfile.init)
		// Bans may intentionally remove the name of the user.
		let usesOldName = new.displayName == nil && new.membership != "ban"
		let target = MatrixID.displayName(targetID, usesOldName ? old : new)
		let isSelf = event.sender == targetID
		var description: String
		var includesSender = true
		var avatars: [String] = []
		switch (old?.membership, new.membership) {
		case let (oldMembership, newMembership) where oldMembership == newMembership:
			if !isSelf {
				description = "made no change to \(target)"
			} else if old?.displayName != new.displayName, old?.avatarURL != new.avatarURL {
				description = "changed their displayname and avatar"
				avatars = [old?.avatarURL, new.avatarURL].compactMap(\.self)
			} else if old?.displayName != new.displayName {
				if let oldName = old?.displayName {
					includesSender = false
					description = new.displayName.map { "\(oldName) changed their displayname to \($0)" }
						?? "\(oldName) removed their displayname"
				} else {
					description = "set their displayname to \(new.displayName ?? "")"
				}
			} else if old?.avatarURL != new.avatarURL {
				avatars = [old?.avatarURL, new.avatarURL].compactMap(\.self)
				description = new.avatarURL == nil ? "removed their avatar"
					: old?.avatarURL == nil ? "set their avatar" : "changed their avatar"
			} else {
				description = "made no change"
			}
		case (_, "join"): description = "joined the room"
		case ("knock", "invite"): description = "accepted \(target)'s join request"
		case (_, "invite"): description = "invited \(target)"
		case (_, "ban"): description = "banned \(target)"
		case (_, "knock"): description = "requested to join the room"
		case ("knock", "leave"):
			description = isSelf ? "cancelled their join request" : "rejected \(target)'s join request"
		case ("invite", "leave"): description = isSelf ? "rejected the invite" : "disinvited \(target)"
		case ("ban", "leave") where !isSelf: description = "unbanned \(target)"
		case (_, "leave"): description = isSelf ? "left the room" : "kicked \(target)"
		default: description = "made an unknown membership change"
		}
		if let reason = event.content["reason"]?.nonEmptyString {
			description += " for \(reason)"
		}
		return (includesSender ? "\(sender) \(description)" : description, avatars)
	}

	private static func describeChange(_ thing: String, old: JSONValue?, new: JSONValue?) -> String {
		switch (old?.nonEmptyString, new?.nonEmptyString) {
		case let (old, new) where old == new: "sent a \(thing) event with no change"
		case (let old?, let new?): "changed the \(thing) from \(old) to \(new)"
		case (nil, let new?): "set the \(thing) to \(new)"
		default: "removed the \(thing)"
		}
	}

	private static func describePolicy(_ type: String, _ content: JSONValue, _ previous: JSONValue?) -> String {
		func entity(_ content: JSONValue?) -> String? { content?["entity"]?.nonEmptyString }
		func hash(_ content: JSONValue?) -> String? {
			content?["org.matrix.msc4205.hashes"]?["sha256"]?.nonEmptyString
		}
		func isValid(_ content: JSONValue?) -> Bool {
			(entity(content) ?? hash(content)) != nil && content?["recommendation"]?.nonEmptyString != nil
		}
		let target = type.replacing("m.policy.rule.", with: "")
		guard let recommendation = (content["recommendation"] ?? previous?["recommendation"])?.nonEmptyString else {
			return "sent an invalid policy rule"
		}
		let subject: String
		if let entity = entity(content) ?? entity(previous) {
			let isGlob = entity.contains("*") || entity.contains("?")
			subject = type == "m.policy.rule.user" && !isGlob ? "user \(entity)" : "\(target)s matching \(entity)"
		} else if let hash = hash(content) ?? hash(previous) {
			subject = "the \(target) with hash \(hash)"
		} else {
			return "sent an invalid policy rule"
		}
		let action = isValid(previous) ? isValid(content) ? "updated" : "removed" : "added"
		let name = switch recommendation {
		case "m.ban": "ban"
		case "org.matrix.msc4204.takedown": "takedown"
		default: recommendation
		}
		let reason = content["reason"]?.nonEmptyString.map { " for \($0)" } ?? ""
		return "\(action) a \(name) rule for \(subject)\(reason)"
	}

	private static func describePins(_ content: JSONValue, _ previous: JSONValue?) -> String {
		let new = Set(content["pinned"]?.stringArray ?? []), old = Set(previous?["pinned"]?.stringArray ?? [])
		func messages(_ count: Int) -> String { count == 1 ? "a message" : "\(count) messages" }
		return switch (new.subtracting(old).count, old.subtracting(new).count) {
		case (0, 0): "sent a no-op pin event"
		case (let added, 0): "pinned \(messages(added))"
		case (0, let removed): "unpinned \(messages(removed))"
		case (let added, let removed): "pinned \(messages(added)) and unpinned \(messages(removed))"
		}
	}

	private static func describeACL(_ content: JSONValue, _ previous: JSONValue?) -> String {
		func changes(_ key: String) -> (added: [String], removed: [String]) {
			let new = Set(content[key]?.stringArray ?? []), old = Set(previous?[key]?.stringArray ?? [])
			return (new.subtracting(old).sorted(), old.subtracting(new).sorted())
		}
		let deny = changes("deny"), allow = changes("allow")
		let newIP = content["allow_ip_literals"]?.bool ?? true, oldIP = previous?["allow_ip_literals"]?.bool ?? true
		if !(content["allow"]?.stringArray.isEmpty == false) {
			return "🎉 All servers are banned from participating!"
		}
		let parts = [
			deny.added.isEmpty ? nil : "Servers matching \(humanJoin(deny.added)) are now banned.",
			deny.removed.isEmpty ? nil : "Servers matching \(humanJoin(deny.removed)) were removed from the ban list.",
			allow.added.isEmpty ? nil : "Servers matching \(humanJoin(allow.added)) are now allowed.",
			allow.removed.isEmpty
				? nil : "Servers matching \(humanJoin(allow.removed)) were removed from the allowed list.",
			newIP == oldIP ? nil
				: "Participating from a server using an IP literal hostname is now \(newIP ? "allowed" : "banned").",
		].compactMap(\.self)
		return parts.isEmpty ? "No changes." : parts.joined(separator: " ")
	}

	private static func describePowerLevels(
		_ content: JSONValue, _ previous: JSONValue?, in room: RoomStore
	) -> String {
		var changes: [String] = []
		func compare(_ name: String, _ defaultValue: Int, _ read: (JSONValue?) -> JSONValue?) {
			let old = read(previous)?.int ?? defaultValue, new = read(content)?.int ?? defaultValue
			if old != new {
				changes.append("changed the \(name) power level from \(old) to \(new)")
			}
		}
		compare("default user", 0) { $0?["users_default"] }
		compare("default event", 0) { $0?["events_default"] }
		compare("default state event", 50) { $0?["state_default"] }
		compare("ban", 50) { $0?["ban"] }
		compare("kick", 50) { $0?["kick"] }
		compare("redact", 50) { $0?["redact"] }
		compare("invite", 0) { $0?["invite"] }
		compare("@room notification", 50) { $0?["notifications"]?["room"] }

		let oldUsers = previous?["users"]?.object ?? [:], newUsers = content["users"]?.object ?? [:]
		for userID in Set(oldUsers.keys).union(newUsers.keys).sorted() {
			let old = oldUsers[userID]?.int ?? previous?["users_default"]?.int ?? 0
			let new = newUsers[userID]?.int ?? content["users_default"]?.int ?? 0
			if old != new {
				changes.append("changed \(room.displayName(userID))'s power level from \(old) to \(new)")
			}
		}
		let oldEvents = previous?["events"]?.object ?? [:], newEvents = content["events"]?.object ?? [:]
		for type in Set(oldEvents.keys).union(newEvents.keys).sorted() {
			switch (oldEvents[type]?.int, newEvents[type]?.int) {
			case let (old, new) where old == new: break
			case (nil, let new?): changes.append("set the power level for \(type) to \(new)")
			case (let old?, nil): changes.append("removed the power level for \(type) (was \(old))")
			case (let old?, let new?): changes.append("changed the power level for \(type) from \(old) to \(new)")
			default: break
			}
		}
		return changes.isEmpty ? "sent a power level event with no changes" : humanJoin(changes)
	}
}
