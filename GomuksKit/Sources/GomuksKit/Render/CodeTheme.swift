import Foundation

/// A syntax highlighting theme parsed from the CSS that the backend generates with Chroma.
public struct CodeTheme: Sendable, Equatable {
	public struct Style: Sendable, Equatable {
		public var color: UInt32?
		public var backgroundColor: UInt32?
		public var isBold = false
		public var isItalic = false
		public var isUnderlined = false

		public init() {}
	}

	/// The default text and background colors.
	public private(set) var base = Style()
	private var tokens: [String: Style] = [:]

	public init(css: String) {
		let withoutComments = css.replacing(/\/\*.*?\*\//.dotMatchesNewlines(), with: "")
		for match in withoutComments.matches(of: /([^{}]+)\{([^{}]*)\}/) {
			let style = Self.parse(match.2)
			for selector in match.1.split(separator: ",") {
				let classes = selector.split(whereSeparator: \.isWhitespace)
				guard let last = classes.last, last.hasPrefix(".") else {
					continue
				}
				let name = String(last.dropFirst())
				if name == "chroma" || name == "bg" {
					base = style
				} else {
					tokens[name] = style
				}
			}
		}
	}

	public func style(for kind: String?) -> Style? {
		guard let kind else {
			return nil
		}
		if let style = tokens[kind] {
			return style
		}
		// Subcategories like `s2` inherit from their parent category like `s` if they have no style of their own.
		return kind.count > 1 ? tokens[String(kind.prefix(1))] : nil
	}

	private static func parse(_ declarations: Substring) -> Style {
		var style = Style()
		for declaration in declarations.split(separator: ";") {
			let parts = declaration.split(separator: ":", maxSplits: 1).map { $0.trimmingCharacters(in: .whitespaces) }
			guard parts.count == 2 else {
				continue
			}
			switch parts[0] {
			case "color": style.color = parseColor(parts[1])
			case "background-color": style.backgroundColor = parseColor(parts[1])
			case "font-weight": style.isBold = parts[1] == "bold"
			case "font-style": style.isItalic = parts[1] == "italic"
			case "text-decoration": style.isUnderlined = parts[1] == "underline"
			default: break
			}
		}
		return style
	}

	private static func parseColor(_ value: String) -> UInt32? {
		guard value.hasPrefix("#") else {
			return nil
		}
		var hex = value.dropFirst()
		if hex.count == 3 {
			hex = Substring(hex.map { "\($0)\($0)" }.joined())
		}
		return hex.count == 6 ? UInt32(hex, radix: 16) : nil
	}
}
