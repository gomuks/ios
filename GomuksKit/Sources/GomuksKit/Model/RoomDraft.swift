import Foundation

/// The options for creating a room.
public struct RoomDraft: Sendable, Equatable {
	public enum Kind: Sendable, CaseIterable {
		case room, directChat, space
	}

	public enum Preset: String, Sendable, CaseIterable {
		case publicChat = "public_chat"
		case privateChat = "private_chat"
		case trustedPrivateChat = "trusted_private_chat"
	}

	public struct Invite: Sendable, Equatable, Identifiable {
		public let id = UUID()
		public var userID: String

		public init(userID: String = "") {
			self.userID = userID
		}
	}

	public struct StateEvent: Sendable, Equatable, Identifiable {
		public let id = UUID()
		public var type: String
		public var stateKey: String
		public var content: String

		public init(type: String = "", stateKey: String = "", content: String = "{\n\n}") {
			self.type = type
			self.stateKey = stateKey
			self.content = content
		}
	}

	public struct InvalidJSONError: LocalizedError, Equatable {
		public let field: String
		public var errorDescription: String? { "\(field) isn't a valid JSON object." }
	}

	private static let emptyJSON = "{\n\n}"

	public var name = ""
	public var topic = ""
	public var aliasLocalpart = ""
	public var isEncrypted = true
	public var preset = Preset.privateChat {
		didSet {
			if preset == .publicChat, oldValue != .publicChat {
				isEncrypted = false
			}
		}
	}
	public var invites: [Invite] = []
	public var isDirect = false
	public var roomVersion = "12"
	/// Milliseconds since the Unix epoch.
	public var createTimestamp = ""
	public var customRoomID = ""
	public var powerLevelOverride = emptyJSON
	public var creationContent = emptyJSON
	public var initialState: [StateEvent] = []

	public init() {}

	/// Derived from the other options, and changing it applies a template to them.
	public var kind: Kind {
		get {
			if (try? Self.parse(creationContent, field: ""))?["type"]?.string == "m.space" {
				.space
			} else {
				isDirect ? .directChat : .room
			}
		}
		set {
			guard newValue != kind else {
				return
			}
			isDirect = newValue == .directChat
			Self.set("type", newValue == .space ? "m.space" : nil, in: &creationContent)
			Self.set("events_default", newValue == .space ? 100 : nil, in: &powerLevelOverride)
			if newValue == .directChat {
				preset = .trustedPrivateChat
				if invites.isEmpty {
					invites.append(Invite())
				}
			} else if preset == .trustedPrivateChat {
				preset = .privateChat
			}
			isEncrypted = newValue == .directChat || (newValue == .room && preset != .publicChat)
		}
	}

	/// Since v12, room IDs are derived from the create event instead of being chosen by the server.
	public var hasDerivedRoomID: Bool {
		PowerLevels.creatorsHaveInfinitePower(inVersion: trimmedVersion)
	}

	private var trimmedVersion: String { roomVersion.trimmingCharacters(in: .whitespaces) }

	private var timestamp: Int64? {
		guard hasDerivedRoomID, let timestamp = Int64(createTimestamp), timestamp != 0 else {
			return nil
		}
		return timestamp
	}

	/// The parameters for calculating the room ID, or nil if the server is going to decide it.
	func roomIDCalculation() throws -> JSONValue? {
		guard let timestamp else {
			return nil
		}
		let content = try Self.parse(creationContent, field: "Creation content")
		return [
			"timestamp": .int(timestamp), "content": content.setting("room_version", .string(trimmedVersion)),
		]
	}

	func request(derivedRoomID: String? = nil) throws -> JSONValue {
		var state = try initialState.filter { !$0.type.isEmpty && !$0.content.isEmpty }.map { event -> JSONValue in
			[
				"type": .string(event.type), "state_key": .string(event.stateKey),
				"content": try Self.parse(event.content, field: "The content of \(event.type)"),
			]
		}
		if isEncrypted {
			state.append(["type": "m.room.encryption", "content": ["algorithm": "m.megolm.v1.aes-sha2"]])
		}
		var request: [String: JSONValue] = [
			"preset": .string(preset.rawValue),
			"is_direct": .bool(isDirect),
			"invite": .array(invites.compactMap { Self.nonEmpty($0.userID) }),
			"initial_state": .array(state),
			"creation_content": try Self.parse(creationContent, field: "Creation content"),
			"power_level_content_override": try Self.parse(powerLevelOverride, field: "Power level override"),
		]
		request["name"] = Self.nonEmpty(name)
		request["topic"] = Self.nonEmpty(topic)
		request["room_alias_name"] = Self.nonEmpty(aliasLocalpart)
		request["room_version"] = Self.nonEmpty(roomVersion)
		request["fi.mau.origin_server_ts"] = timestamp.map(JSONValue.int)
		request["fi.mau.room_id"] = hasDerivedRoomID ? derivedRoomID.map(JSONValue.string) : Self.nonEmpty(customRoomID)
		return .object(request)
	}

	public static func isValidJSON(_ text: String) -> Bool {
		(try? parse(text, field: "")) != nil
	}

	private static func parse(_ text: String, field: String) throws -> JSONValue {
		guard let value = try? JSONValue(parsing: Data(text.utf8)), value.object != nil else {
			throw InvalidJSONError(field: field)
		}
		return value
	}

	private static func set(_ key: String, _ value: JSONValue?, in json: inout String) {
		let content = (try? parse(json, field: "")) ?? [:]
		json = String(decoding: content.setting(key, value).serialized(pretty: true), as: UTF8.self)
	}

	private static func nonEmpty(_ text: String) -> JSONValue? {
		let trimmed = text.trimmingCharacters(in: .whitespacesAndNewlines)
		return trimmed.isEmpty ? nil : .string(trimmed)
	}
}
