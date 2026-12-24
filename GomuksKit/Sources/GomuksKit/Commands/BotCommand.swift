import Foundation

/// A command that can be sent with structured arguments, as defined in MSC4391.
public struct BotCommand: Sendable, Hashable, Identifiable {
	/// The fake user that receives commands which are handled by the backend.
	public static let gomuksSource = "@gomuks"

	public indirect enum Schema: Sendable, Hashable {
		public enum Primitive: String, Sendable {
			case string, integer, boolean
			case serverName = "server_name"
			case userID = "user_id"
			case roomID = "room_id"
			case roomAlias = "room_alias"
			case eventID = "event_id"
		}

		case primitive(Primitive)
		case literal(JSONValue)
		case union([Schema])
		case array(Schema)
	}

	public struct Parameter: Sendable, Hashable, Identifiable {
		public let key: String
		public let schema: Schema
		public let isOptional: Bool
		public let description: String
		public let staticDefault: JSONValue?

		public var id: String { key }
		public var isArray: Bool { if case .array = schema { true } else { false } }
		public var defaultValue: JSONValue { staticDefault ?? (isOptional ? .null : schema.defaultValue) }
	}

	/// The user ID of the bot, or `gomuksSource`.
	public let source: String
	public let name: String
	public let aliases: [String]
	public let parameters: [Parameter]
	public let description: String
	/// Whether pressing a button with this command shouldn't be visible in the timeline.
	public let hidesInvocation: Bool
	/// An optional parameter that can be used without its name at the end of the command.
	let tailParameter: String?
	/// True for prefixes like `/me` that the backend parses from normal messages.
	public let isPrefix: Bool

	public var id: String { source + name }
	public var isInternal: Bool { source == Self.gomuksSource }

	public init?(_ json: JSONValue, source: String) {
		guard let name = json["command"]?.nonEmptyString else {
			return nil
		}
		var parameters: [Parameter] = []
		if let list = json["parameters"] {
			guard let items = list.array else {
				return nil
			}
			for item in items {
				guard let key = item["key"]?.string, let schema = item["schema"].flatMap({ Schema($0) }) else {
					return nil
				}
				parameters.append(Parameter(
					key: key, schema: schema, isOptional: item["optional"]?.bool ?? false,
					description: Self.text(item["description"]), staticDefault: item["static_default_value"]
				))
			}
		}
		self.source = source
		self.name = name
		self.parameters = parameters
		aliases = json["aliases"]?.stringArray ?? []
		description = Self.text(json["description"])
		hidesInvocation = json["hide_invocation"]?.bool ?? false
		tailParameter = json["fi.mau.tail_parameter"]?.string
		isPrefix = false
	}

	private init(prefix: String, description: String) {
		source = Self.gomuksSource
		name = prefix
		aliases = []
		parameters = []
		self.description = description
		hidesInvocation = false
		tailParameter = nil
		isPrefix = true
	}

	private static func text(_ content: JSONValue?) -> String {
		content?["m.text"]?.array?.first {
			$0["mimetype"]?.nonEmptyString.map { $0 == "text/plain" } ?? true
		}?["body"]?.string ?? ""
	}

	public static let prefixes = [
		BotCommand(prefix: "plain", description: "Send a plain text message without any formatting"),
		BotCommand(prefix: "html", description: "Send a formatted message with only HTML (no markdown)"),
		BotCommand(prefix: "rainbow", description: "Send a message with rainbow colors (markdown allowed)"),
		BotCommand(prefix: "htmlmd", description: "Send a formatted message that allows both HTML and markdown"),
		BotCommand(prefix: "me", description: "Send an m.emote message"),
		BotCommand(prefix: "notice", description: "Send an m.notice message"),
		BotCommand(prefix: "unencrypted", description: "Send an unencrypted message even if the room is encrypted"),
		BotCommand(prefix: "encrypted", description: "Send an encrypted message even if the room is unencrypted"),
		BotCommand(prefix: "rawinputbody", description: "Use the input as the body field as-is"),
		BotCommand(prefix: "timestamp", description: "Send a message with a custom timestamp"),
	]

	public func matches(_ query: String) -> Bool {
		([name] + aliases).contains { $0.hasPrefix(query) }
	}

	public var defaultArguments: [String: JSONValue] {
		Dictionary(parameters.map { ($0.key, $0.defaultValue) }) { first, _ in first }
	}
}

extension BotCommand.Schema {
	private enum Parent {
		case array, union
	}

	init?(_ json: JSONValue) {
		self.init(json, parent: nil)
	}

	private init?(_ json: JSONValue, parent: Parent?) {
		switch json["schema_type"]?.string {
		case "primitive":
			guard let type = json["type"]?.string.flatMap(Primitive.init) else {
				return nil
			}
			self = .primitive(type)
		case "literal":
			switch json["value"] {
			case .string?, .int?, .double?, .bool?: break
			case let value? where ["room_id", "event_id"].contains(value["type"]?.string): break
			default: return nil
			}
			self = .literal(json["value"] ?? .null)
		case "union" where parent != .union:
			guard let variants = json["variants"]?.array, !variants.isEmpty else {
				return nil
			}
			let parsed = variants.compactMap { Self($0, parent: .union) }
			guard parsed.count == variants.count else {
				return nil
			}
			self = .union(parsed)
		case "array" where parent == nil:
			guard let items = json["items"].flatMap({ Self($0, parent: .array) }) else {
				return nil
			}
			self = .array(items)
		default:
			return nil
		}
	}

	public var defaultValue: JSONValue {
		switch self {
		case .primitive(.boolean): false
		case .primitive(.integer): 0
		case .primitive: ""
		case .literal(let value): value
		case .union(let variants): variants.first?.defaultValue ?? .null
		case .array: .array([])
		}
	}

	public func allows(_ primitive: Primitive) -> Bool {
		switch self {
		case .primitive(let type): type == primitive
		case .literal: false
		case .union(let variants): variants.contains { $0.allows(primitive) }
		case .array(let items): items.allows(primitive)
		}
	}

	/// Converts text to a valid value, or returns nil if it doesn't match the schema.
	public func parse(_ text: String) -> JSONValue? {
		switch self {
		case .primitive(let type): type.parse(text)
		case .literal(let value): Self.isEqual(value, text) ? value : nil
		case .union(let variants): variants.lazy.compactMap { $0.parse(text) }.first
		case .array(let items): items.parse(text)
		}
	}

	private static func isEqual(_ value: JSONValue, _ text: String) -> Bool {
		switch value {
		case .string(let expected): expected == text
		case .int, .double: Primitive.integer.parse(text) == value
		case .bool: Primitive.boolean.parse(text) == value
		default: value["type"]?.string.flatMap(Primitive.init)?.parse(text) == value
		}
	}
}

extension BotCommand.Schema.Primitive {
	func parse(_ text: String) -> JSONValue? {
		switch self {
		case .string:
			return .string(text)
		case .integer:
			return Int64(text).map(JSONValue.int)
		case .boolean:
			switch text.lowercased() {
			case "t", "true", "y", "yes", "1": return true
			case "f", "false", "n", "no", "0": return false
			default: return nil
			}
		case .serverName:
			return text.wholeMatch(of: /[a-zA-Z0-9.\-]+(:\d+)?|\[[0-9a-fA-F:.]+\](:\d+)?/) != nil ? .string(text) : nil
		case .userID, .roomID, .roomAlias, .eventID:
			return parseIdentifier(text)
		}
	}

	private func parseIdentifier(_ text: String) -> JSONValue? {
		let text = text.wholeMatch(of: /\[.+\]\(([^)]+)\)/).map { String($0.1) } ?? text
		var identifier = text
		var eventID: String?
		var via: [String] = []
		if text.hasPrefix("matrix:") || text.hasPrefix("https://matrix.to/") {
			guard let uri = URL(string: text).flatMap(MatrixURI.init) else {
				return nil
			}
			(identifier, eventID, via) = (uri.identifier, uri.eventID, uri.via)
		}
		let hasServer = identifier.dropFirst().contains(":") && identifier.last != ":"
		var output: [String: JSONValue] = ["id": .string(identifier)]
		if !via.isEmpty {
			output["via"] = .array(via.map(JSONValue.string))
		}
		switch self {
		case .userID:
			return identifier.hasPrefix("@") && hasServer ? .string(identifier) : nil
		case .roomAlias:
			return identifier.hasPrefix("#") && hasServer ? .string(identifier) : nil
		case .roomID where identifier.hasPrefix("!") && identifier.count > 1:
			output["type"] = "room_id"
			return .object(output)
		case .eventID where identifier.hasPrefix("!"):
			guard let eventID else {
				return nil
			}
			output["type"] = "event_id"
			output["event_id"] = .string(eventID)
			return .object(output)
		default:
			return nil
		}
	}
}
