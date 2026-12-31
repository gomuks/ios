import Foundation

public struct PowerLevels: Sendable {
	public let content: JSONValue
	private let creators: Set<String>

	private static let versionsWithoutCreatorPower: Set<String> = [
		"", "1", "2", "3", "4", "5", "6", "7", "8", "9", "10", "11",
	]

	public init(content: JSONValue?, createEvent: Event?) {
		self.content = content ?? .object([:])
		let version = createEvent?.content["room_version"]?.string ?? ""
		if let createEvent, Self.creatorsHaveInfinitePower(inVersion: version) {
			creators = Set(createEvent.content["additional_creators"]?.stringArray ?? []).union([createEvent.sender])
		} else {
			creators = []
		}
	}

	static func creatorsHaveInfinitePower(inVersion version: String) -> Bool {
		!versionsWithoutCreatorPower.contains(version)
	}

	public func isCreator(_ userID: String) -> Bool {
		creators.contains(userID)
	}

	/// Creators in v12+ rooms have infinite power, which is represented by `Int.max`.
	public func level(of userID: String) -> Int {
		isCreator(userID) ? .max : content["users"]?[userID]?.int ?? usersDefault
	}

	public func hasExplicitLevel(_ userID: String) -> Bool {
		content["users"]?[userID] != nil
	}

	public var usersDefault: Int { content["users_default"]?.int ?? 0 }

	public func level(forEvent type: String, state: Bool = false) -> Int {
		content["events"]?[type]?.int
			?? content[state ? "state_default" : "events_default"]?.int
			?? (state ? 50 : 0)
	}

	public enum Action: String, Sendable {
		case invite, kick, ban, redact
	}

	public func level(for action: Action) -> Int {
		content[action.rawValue]?.int ?? (action == .invite ? 0 : 50)
	}

	public func can(_ userID: String, _ action: Action, target: String? = nil) -> Bool {
		let own = level(of: userID)
		guard own >= level(for: action) else {
			return false
		}
		guard action == .kick || action == .ban, let target else {
			return true
		}
		return own > level(of: target)
	}

	public func canRedact(_ userID: String, eventFrom sender: String) -> Bool {
		level(of: userID) >= level(forEvent: EventType.redaction) && (sender == userID || can(userID, .redact))
	}

	public func canSendMessages(_ userID: String, isEncrypted: Bool) -> Bool {
		level(of: userID) >= level(forEvent: isEncrypted ? EventType.encrypted : EventType.message)
	}

	public func settingLevel(of userID: String, to level: Int) -> JSONValue {
		let users = (content["users"] ?? .object([:]))
			.setting(userID, level == usersDefault ? nil : .int(Int64(level)))
		return content.setting("users", users)
	}
}
