import Foundation

public struct CommandInvocation: Sendable {
	public let command: BotCommand
	public var arguments: [String: JSONValue]
	/// Parameters that were explicitly specified as `""`, like the state key of most state events.
	private var emptyParameters: Set<String> = []

	public init(_ command: BotCommand, arguments: [String: JSONValue]? = nil) {
		self.command = command
		self.arguments = arguments ?? command.defaultArguments
	}

	/// Finds the command with the longest name that matches the text.
	public init?(parsing text: String, commands: [BotCommand]) {
		let matches = commands.lazy.filter { !$0.isPrefix }.compactMap { command in
			command.matchName(text).map { (command: command, length: $0.count, input: String(text.dropFirst($0.count))) }
		}
		guard let best = matches.max(by: { $0.length < $1.length }) else {
			return nil
		}
		command = best.command
		(arguments, emptyParameters) = best.command.parseArguments(best.input)
	}

	/// Whether a parameter that must be specified is missing or was invalid.
	public var isIncomplete: Bool {
		command.parameters.contains { parameter in
			guard !parameter.isOptional, parameter.staticDefault == nil else {
				return false
			}
			return switch arguments[parameter.key] {
			case .string("")?: !emptyParameters.contains(parameter.key)
			case nil, .null?: true
			default: false
			}
		}
	}

	public var text: String {
		(["/\(command.name)\(command.source)"] + argumentText { parameter, value in
			parameter.isOptional ? "--\(parameter.key)=\(value)" : value
		}).joined(separator: " ")
	}

	/// The visible message for pressing a button.
	func text(forButton label: String) -> String {
		guard !command.parameters.isEmpty else {
			return label
		}
		let arguments = argumentText { "\($0.key)=\($1)" }
		return (["Clicked \(CommandText.quote(label))"] + (arguments.isEmpty ? [] : ["with"]) + arguments)
			.joined(separator: " ")
	}

	private func argumentText(_ format: (BotCommand.Parameter, String) -> String) -> [String] {
		command.parameters.enumerated().compactMap { index, parameter in
			let isLast = index == command.parameters.count - 1
			return (arguments[parameter.key].flatMap { CommandText.format($0, in: parameter, isLast: isLast) }
				?? CommandText.format(parameter.defaultValue, in: parameter, isLast: isLast))
				.map { format(parameter, $0) }
		}
	}
}

extension BotCommand {
	/// Returns the part of the text that contains the command name.
	fileprivate func matchName(_ text: String) -> String? {
		for name in [name] + aliases {
			for prefix in ["/\(name)\(source)", "/\(name)"] where text.hasPrefix(prefix) {
				if text.count == prefix.count {
					return prefix
				} else if text.dropFirst(prefix.count).first?.isWhitespace == true {
					return String(text.prefix(prefix.count + 1))
				}
			}
		}
		return nil
	}

	fileprivate func parseArguments(_ text: String) -> (arguments: [String: JSONValue], empty: Set<String>) {
		var parser = ArgumentParser(input: text[...])
		var named: Set<String> = []
		for (index, parameter) in parameters.enumerated() {
			while let name = parser.nextName(), let match = parameters.first(where: { $0.key == name }) {
				parser.skipName(name)
				named.insert(match.key)
				parser.parse(match, isNamed: true)
			}
			let isTail = parameter.key == tailParameter
			guard !named.contains(parameter.key), !parameter.isOptional || isTail else {
				continue
			}
			parser.parse(parameter, isLast: index == parameters.count - 1, isTail: isTail)
		}
		return (parser.arguments, parser.emptyParameters)
	}
}

private struct ArgumentParser {
	var input: Substring
	var arguments: [String: JSONValue] = [:]
	var emptyParameters: Set<String> = []

	func nextName() -> String? {
		input.hasPrefix("--") ? String(input.dropFirst(2).prefix { $0 != "=" && $0 != " " }) : nil
	}

	/// Leaves the space after the name alone, so that the value is treated as empty.
	mutating func skipName(_ name: String) {
		input = input.dropFirst(2 + name.count)
		if input.first == "=" {
			input = input.dropFirst()
		}
	}

	mutating func parse(
		_ parameter: BotCommand.Parameter, isLast: Bool = false, isTail: Bool = false, isNamed: Bool = false
	) {
		if parameter.isArray {
			let items = parseArray(parameter.schema, isLast: isLast)
			arguments[parameter.key] = items.isEmpty ? parameter.defaultValue : .array(items)
			return
		}
		let original = input
		var (text, wasQuoted) = nextWord()
		if isLast || isTail, !wasQuoted, !input.isEmpty {
			// The rest of the text doesn't need quotes in the last parameter.
			text += " " + input
			input = ""
		}
		if text.isEmpty, !wasQuoted, isNamed, parameter.schema.allows(.boolean) {
			arguments[parameter.key] = true
			return
		}
		if text.isEmpty, wasQuoted {
			emptyParameters.insert(parameter.key)
		}
		let value = parameter.schema.parse(text)
		arguments[parameter.key] = value ?? parameter.defaultValue
		if value == nil, parameter.isOptional, !isLast, !isNamed {
			input = original.drop(while: \.isWhitespace)
		}
	}

	private mutating func parseArray(_ schema: BotCommand.Schema, isLast: Bool) -> [JSONValue] {
		var items: [JSONValue] = []
		let hasOpener = input.first == CommandText.arrayOpener
		var isClosed = false
		if hasOpener {
			input = input.dropFirst()
			isClosed = skipArrayCloser()
		}
		while !input.isEmpty, !isClosed {
			var (text, wasQuoted) = nextWord()
			if !wasQuoted, hasOpener, text.last == CommandText.arrayCloser {
				text.removeLast()
				isClosed = true
			} else if hasOpener, skipArrayCloser() {
				isClosed = true
			} else if !hasOpener, !isLast {
				isClosed = true
			}
			if let value = schema.parse(text) {
				items.append(value)
			}
		}
		return items
	}

	private mutating func skipArrayCloser() -> Bool {
		guard input.first == CommandText.arrayCloser else {
			return false
		}
		input = input.dropFirst().drop(while: \.isWhitespace)
		return true
	}

	private mutating func nextWord() -> (String, wasQuoted: Bool) {
		let (word, rest, wasQuoted) = CommandText.parseQuoted(input)
		input = rest
		return (word, wasQuoted)
	}
}

enum CommandText {
	static let arrayOpener: Character = "<"
	static let arrayCloser: Character = ">"

	static func quote(_ value: String) -> String {
		guard !value.isEmpty else {
			return "\"\""
		}
		let escaped = value.replacing("\\", with: "\\\\").replacing("\"", with: "\\\"")
		let needsQuotes = escaped.contains { $0 == " " || $0 == "\\" || $0 == arrayCloser }
			|| escaped.first == arrayOpener
		return needsQuotes ? "\"\(escaped)\"" : escaped
	}

	/// Splits the first word or quoted string from the text.
	static func parseQuoted(_ text: Substring) -> (word: String, rest: Substring, wasQuoted: Bool) {
		guard text.first == "\"" else {
			let word = text.prefix { $0 != " " }
			return (String(word), text.dropFirst(word.count).drop(while: \.isWhitespace), false)
		}
		var output = ""
		var index = text.index(after: text.startIndex)
		while index < text.endIndex {
			let character = text[index]
			index = text.index(after: index)
			if character == "\"" {
				break
			} else if character == "\\" {
				if index < text.endIndex {
					output.append(text[index])
					index = text.index(after: index)
				}
			} else {
				output.append(character)
			}
		}
		return (output, text[index...].drop(while: \.isWhitespace), true)
	}

	static func format(_ value: JSONValue, in parameter: BotCommand.Parameter, isLast: Bool) -> String? {
		guard parameter.isArray else {
			return plain(value).map(quote)
		}
		guard let items = value.array else {
			return nil
		}
		let text = items.compactMap(plain).map(quote).joined(separator: " ")
		return isLast && !items.isEmpty ? text : "\(arrayOpener)\(text)\(arrayCloser)"
	}

	static func plain(_ value: JSONValue) -> String? {
		switch value {
		case .string(let value): return value
		case .int(let value): return String(value)
		case .double(let value): return String(value)
		case .bool(let value): return String(value)
		case .null, .array: return nil
		case .object:
			guard let id = value["id"]?.string else {
				return nil
			}
			return MatrixURI.matrixTo(
				id, eventID: value["event_id"]?.string, via: value["via"]?.stringArray ?? []
			)?.absoluteString
		}
	}
}

extension JSONValue {
	/// The text representation of a single command argument.
	public var argumentText: String { CommandText.plain(self) ?? "" }
}
