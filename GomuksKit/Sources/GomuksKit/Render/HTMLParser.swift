import Foundation

/// A node in the HTML produced by the backend's sanitizer.
///
/// The sanitizer guarantees that attributes are quoted, special characters are escaped and tags are balanced,
/// so there's no need for a full HTML5 parser.
indirect enum HTMLNode: Hashable {
	case text(String)
	case element(HTMLElement)

	static func parse(_ html: String) -> [HTMLNode] {
		var parser = HTMLParser(html)
		return parser.parse()
	}
}

struct HTMLElement: Hashable {
	let tag: String
	var attributes: [String: String] = [:]
	var children: [HTMLNode] = []

	var classes: Set<Substring> {
		Set((attributes["class"] ?? "").split(separator: " "))
	}

	var textContent: String {
		children.map { child in
			switch child {
			case .text(let text): text
			case .element(let element): element.textContent
			}
		}.joined()
	}
}

private struct HTMLParser {
	private static let voidTags: Set<String> = ["img", "br", "hr", "input"]

	private let bytes: [UInt8]
	private var position = 0
	private var stack = [HTMLElement(tag: "")]

	init(_ html: String) {
		bytes = Array(html.utf8)
	}

	mutating func parse() -> [HTMLNode] {
		while position < bytes.count {
			if bytes[position] == UInt8(ascii: "<"), parseTag() {
				continue
			}
			let start = position
			position += 1
			while position < bytes.count, bytes[position] != UInt8(ascii: "<") {
				position += 1
			}
			append(.text(Self.unescape(bytes[start..<position])))
		}
		while stack.count > 1 {
			closeTop()
		}
		return stack[0].children
	}

	private mutating func append(_ node: HTMLNode) {
		stack[stack.count - 1].children.append(node)
	}

	private mutating func closeTop() {
		append(.element(stack.removeLast()))
	}

	private mutating func append(closing element: HTMLElement) {
		stack[stack.count - 1].children.append(.element(element))
	}

	private mutating func parseTag() -> Bool {
		guard let end = tagEnd(from: position + 1) else {
			return false
		}
		var content = bytes[(position + 1)..<end]
		position = end + 1
		if content.first == UInt8(ascii: "/") {
			let tag = String(decoding: content.dropFirst(), as: UTF8.self)
				.trimmingCharacters(in: .whitespaces).lowercased()
			if let index = stack.lastIndex(where: { $0.tag == tag }), index > 0 {
				while stack.count > index {
					let element = stack.removeLast()
					append(closing: element)
				}
			}
			return true
		}
		let isSelfClosing = content.last == UInt8(ascii: "/")
		if isSelfClosing {
			content = content.dropLast()
		}
		let nameEnd = content.firstIndex { Self.isSpace($0) } ?? content.endIndex
		let tag = String(decoding: content[..<nameEnd], as: UTF8.self).lowercased()
		let element = HTMLElement(tag: tag, attributes: Self.parseAttributes(content[nameEnd...]))
		if isSelfClosing || Self.voidTags.contains(tag) {
			append(.element(element))
		} else {
			stack.append(element)
		}
		return true
	}

	private func tagEnd(from start: Int) -> Int? {
		var isQuoted = false
		for index in start..<bytes.count {
			if bytes[index] == UInt8(ascii: "\"") {
				isQuoted.toggle()
			} else if bytes[index] == UInt8(ascii: ">"), !isQuoted {
				return index
			}
		}
		return nil
	}

	private static func isSpace(_ byte: UInt8) -> Bool {
		byte == 0x20 || (0x09...0x0d).contains(byte)
	}

	private static func parseAttributes(_ content: ArraySlice<UInt8>) -> [String: String] {
		var output: [String: String] = [:]
		var rest = content
		while true {
			rest = rest.drop(while: isSpace)
			guard !rest.isEmpty else {
				return output
			}
			let name = rest.prefix { !isSpace($0) && $0 != UInt8(ascii: "=") }
			rest = rest.dropFirst(max(name.count, 1))
			var value: ArraySlice<UInt8> = []
			if name.isEmpty {
				continue
			}
			if rest.first == UInt8(ascii: "=") {
				rest = rest.dropFirst()
				if rest.first == UInt8(ascii: "\"") {
					value = rest.dropFirst().prefix { $0 != UInt8(ascii: "\"") }
					rest = rest.dropFirst(value.count + 2)
				} else {
					value = rest.prefix { !isSpace($0) }
					rest = rest.dropFirst(value.count)
				}
			}
			output[String(decoding: name, as: UTF8.self).lowercased()] = unescape(value)
		}
	}

	private static let namedEntities: [Substring: String] = [
		"amp": "&", "lt": "<", "gt": ">", "quot": "\"", "apos": "'", "nbsp": "\u{a0}",
	]

	private static func unescape(_ bytes: ArraySlice<UInt8>) -> String {
		let text = String(decoding: bytes, as: UTF8.self)
		guard text.contains("&") else {
			return text
		}
		var output = ""
		var rest = Substring(text)
		while let ampersand = rest.firstIndex(of: "&") {
			output += rest[..<ampersand]
			rest = rest[ampersand...]
			guard let semicolon = rest.prefix(12).firstIndex(of: ";") else {
				output.append(rest.removeFirst())
				continue
			}
			let entity = rest[rest.index(after: ampersand)..<semicolon]
			if let decoded = namedEntities[entity] ?? decodeNumeric(entity) {
				output += decoded
				rest = rest[rest.index(after: semicolon)...]
			} else {
				output.append(rest.removeFirst())
			}
		}
		return output + rest
	}

	private static func decodeNumeric(_ entity: Substring) -> String? {
		guard entity.hasPrefix("#") else {
			return nil
		}
		let digits = entity.dropFirst()
		let code = digits.lowercased().hasPrefix("x") ? UInt32(digits.dropFirst(), radix: 16) : UInt32(digits)
		return code.flatMap(Unicode.Scalar.init).map { String(Character($0)) }
	}
}
