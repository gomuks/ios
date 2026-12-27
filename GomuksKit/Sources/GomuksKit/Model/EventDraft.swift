import Foundation

/// A state event or account data whose content is being written as JSON.
public struct EventDraft: Sendable, Equatable, Identifiable {
	public struct InvalidJSONError: LocalizedError, Equatable {
		public let field: String
		public var errorDescription: String? { "\(field) isn't a valid JSON object." }
	}

	public enum Destination {
		case state(RoomStore)
		/// Global account data if the room is nil.
		case accountData(RoomStore?)
	}

	/// The content isn't what the draft was supposed to replace.
	public struct ConflictError: Error, Equatable {
		/// Nil if the event doesn't exist.
		public let current: JSONValue?
	}

	public static let emptyJSON = "{\n\n}"

	public let id = UUID()
	public var type: String
	public var stateKey: String
	public var content: String

	public init(type: String = "", stateKey: String = "", content: String = emptyJSON) {
		self.type = type
		self.stateKey = stateKey
		self.content = content
	}

	public init(type: String, stateKey: String = "", editing content: JSONValue) {
		self.init(
			type: type, stateKey: stateKey,
			content: content.isEmptyObject ? Self.emptyJSON : String(decoding: content.serialized(pretty: true), as: UTF8.self)
		)
	}

	public var isValid: Bool { !type.isEmpty && Self.isValidJSON(content) }

	public func parsedContent() throws -> JSONValue {
		try Self.parse(content, field: "The content of \(type)")
	}

	public static func isValidJSON(_ text: String) -> Bool {
		(try? parse(text, field: "")) != nil
	}

	static func parse(_ text: String, field: String) throws -> JSONValue {
		guard let value = try? JSONValue(parsing: Data(text.utf8)), value.object != nil else {
			throw InvalidJSONError(field: field)
		}
		return value
	}
}
