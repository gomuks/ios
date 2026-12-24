import Foundation

/// Matrix event content is arbitrary user-controlled JSON, so it's kept as a dynamic value
/// and read through accessors that return nil on unexpected types.
public enum JSONValue: Sendable, Hashable {
	case null
	case bool(Bool)
	case int(Int64)
	case double(Double)
	case string(String)
	case array([JSONValue])
	case object([String: JSONValue])

	public init(parsing data: Data) throws {
		self.init(any: try JSONSerialization.jsonObject(with: data, options: .fragmentsAllowed))
	}

	public init(any value: Any) {
		switch value {
		case let value as String:
			self = .string(value)
		case let value as NSNumber:
			if CFGetTypeID(value) == CFBooleanGetTypeID() {
				self = .bool(value.boolValue)
			} else if CFNumberIsFloatType(value) {
				self = .double(value.doubleValue)
			} else {
				self = .int(value.int64Value)
			}
		case let value as [String: Any]:
			self = .object(value.mapValues(JSONValue.init(any:)))
		case let value as [Any]:
			self = .array(value.map(JSONValue.init(any:)))
		default:
			self = .null
		}
	}

	public var any: Any {
		switch self {
		case .null: NSNull()
		case .bool(let value): value
		case .int(let value): value
		case .double(let value): value
		case .string(let value): value
		case .array(let value): value.map(\.any)
		case .object(let value): value.mapValues(\.any)
		}
	}

	public func serialized(pretty: Bool = false) -> Data {
		var options: JSONSerialization.WritingOptions = [.fragmentsAllowed, .withoutEscapingSlashes]
		if pretty {
			options.formUnion([.prettyPrinted, .sortedKeys])
		}
		return (try? JSONSerialization.data(withJSONObject: any, options: options)) ?? Data("null".utf8)
	}

	public subscript(key: String) -> JSONValue? {
		guard case .object(let dict) = self, let value = dict[key], value != .null else {
			return nil
		}
		return value
	}

	public var string: String? {
		if case .string(let value) = self { value } else { nil }
	}

	public var nonEmptyString: String? {
		if let string, !string.isEmpty { string } else { nil }
	}

	public var bool: Bool? {
		if case .bool(let value) = self { value } else { nil }
	}

	public var int: Int? {
		switch self {
		case .int(let value): Int(value)
		case .double(let value) where value.isFinite && abs(value) < 9e15: Int(value)
		default: nil
		}
	}

	public var double: Double? {
		switch self {
		case .int(let value): Double(value)
		case .double(let value): value
		default: nil
		}
	}

	public var array: [JSONValue]? {
		if case .array(let value) = self { value } else { nil }
	}

	public var object: [String: JSONValue]? {
		if case .object(let value) = self { value } else { nil }
	}

	public var stringArray: [String] {
		array?.compactMap(\.string) ?? []
	}

	public var isEmptyObject: Bool {
		object?.isEmpty ?? false
	}

	/// Returns a copy with the given key replaced, or removed if the value is nil.
	public func setting(_ key: String, _ value: JSONValue?) -> JSONValue {
		var dict = object ?? [:]
		dict[key] = value
		return .object(dict)
	}

	public func merging(_ other: [String: JSONValue]) -> JSONValue {
		.object((object ?? [:]).merging(other) { _, new in new })
	}
}

extension JSONValue: ExpressibleByStringLiteral, ExpressibleByIntegerLiteral, ExpressibleByBooleanLiteral,
	ExpressibleByArrayLiteral, ExpressibleByDictionaryLiteral, ExpressibleByNilLiteral, ExpressibleByFloatLiteral {
	public init(stringLiteral value: String) { self = .string(value) }
	public init(integerLiteral value: Int64) { self = .int(value) }
	public init(floatLiteral value: Double) { self = .double(value) }
	public init(booleanLiteral value: Bool) { self = .bool(value) }
	public init(arrayLiteral elements: JSONValue...) { self = .array(elements) }
	public init(nilLiteral: ()) { self = .null }
	public init(dictionaryLiteral elements: (String, JSONValue)...) {
		self = .object(Dictionary(elements) { _, last in last })
	}
}
