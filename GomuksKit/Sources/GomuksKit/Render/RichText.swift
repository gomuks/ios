import Foundation

/// How a part of a message differs from the previous revision.
public enum TextChange: Hashable, Sendable {
	case inserted
	case removed
}

public struct TextStyle: Hashable, Sendable {
	public struct Traits: OptionSet, Hashable, Sendable {
		public let rawValue: Int
		public init(rawValue: Int) { self.rawValue = rawValue }

		public static let bold = Traits(rawValue: 1)
		public static let italic = Traits(rawValue: 2)
		public static let underline = Traits(rawValue: 4)
		public static let strikethrough = Traits(rawValue: 8)
		public static let code = Traits(rawValue: 16)
		public static let superscript = Traits(rawValue: 32)
		public static let `subscript` = Traits(rawValue: 64)
		public static let small = Traits(rawValue: 128)
		public static let secondary = Traits(rawValue: 256)
	}

	public var traits: Traits = []
	/// Colors are 24-bit RGB values.
	public var color: UInt32?
	public var backgroundColor: UInt32?
	public var link: URL?
	/// True for mentions that should be highlighted with a background.
	public var isPill = false
	/// Identifies which spoiler in the message the text belongs to.
	public var spoiler: Int?
	/// The user whose name the text is, if it should be displayed in the color of that user.
	public var sender: String?
	public var change: TextChange?

	public init() {}
}

public struct InlineImage: Hashable, Sendable {
	public let uri: ContentURI
	public let alt: String
	public let isEmoji: Bool
	public let size: ImageSize?
}

public struct ImageSize: Hashable, Sendable {
	public let width: Double
	public let height: Double

	public init(width: Double, height: Double) {
		self.width = width
		self.height = height
	}
}

public enum Inline: Hashable, Sendable {
	case text(String, TextStyle)
	case image(InlineImage, TextStyle)
	/// A formula in LaTeX.
	case math(String, TextStyle)

	public var style: TextStyle {
		switch self {
		case .text(_, let style), .image(_, let style), .math(_, let style): style
		}
	}
}

public struct CodeToken: Hashable, Sendable {
	public let text: String
	/// The short Chroma class name, for example `kd` for keyword declarations.
	public let kind: String?
	public var change: TextChange?
}

public struct ListItem: Hashable, Sendable {
	public let number: Int?
	/// Nil if the item doesn't have a checkbox.
	public let isChecked: Bool?
	public let content: [RichBlock]
}

public struct TableCell: Hashable, Sendable {
	public let isHeader: Bool
	public let content: [Inline]
}

public indirect enum RichBlock: Hashable, Sendable {
	case paragraph([Inline])
	case heading(Int, [Inline])
	case quote([RichBlock])
	case list([ListItem])
	case code([CodeToken])
	case table([[TableCell]])
	case rule
	/// The index identifies which details block in the message it is.
	case details(index: Int, summary: [Inline], content: [RichBlock])
	case math(String)
	case image(InlineImage)
	case changed(TextChange, RichBlock)
}

/// A message body converted into blocks that map directly to native views.
public struct RichText: Hashable, Sendable {
	public let blocks: [RichBlock]

	public init(blocks: [RichBlock]) {
		self.blocks = blocks
	}

	public init(plaintext: String) {
		blocks = [.paragraph([.text(plaintext, TextStyle())])]
	}

	public init(html: String, preservesWhitespace: Bool = false) {
		var builder = RichTextBuilder(preservesWhitespace: preservesWhitespace)
		blocks = builder.build(HTMLNode.parse(html))
	}

	public init(_ content: LocalContent?, fallback: String) {
		if let html = content?.sanitizedHTML {
			self.init(html: html, preservesWhitespace: content?.wasPlaintext ?? false)
		} else {
			self.init(plaintext: fallback)
		}
	}

	/// Adds the name of the sender to the beginning of the first paragraph, like in `* Alice waves`.
	public func asEmote(sender: String, name: String) -> RichText {
		var style = TextStyle()
		style.sender = sender
		let prefix = Inline.text("* \(name)", style)
		guard case .paragraph(let content)? = blocks.first else {
			return RichText(blocks: [.paragraph([prefix])] + blocks)
		}
		return RichText(blocks: [.paragraph([prefix, .text(" ", TextStyle())] + content)] + blocks.dropFirst())
	}
}

private struct RichTextBuilder {
	private static let blockTags: Set<String> = [
		"p", "div", "h1", "h2", "h3", "h4", "h5", "h6", "blockquote", "ul", "ol", "pre", "table", "hr", "details", "li",
	]

	let preservesWhitespace: Bool
	private var spoilerCount = 0
	private var detailsCount = 0

	init(preservesWhitespace: Bool) {
		self.preservesWhitespace = preservesWhitespace
	}

	mutating func build(_ nodes: [HTMLNode], style: TextStyle = TextStyle()) -> [RichBlock] {
		var collector = Collector(preservesWhitespace: preservesWhitespace)
		visit(nodes, style: style, into: &collector)
		return collector.finish()
	}

	private mutating func buildInline(_ nodes: [HTMLNode], style: TextStyle = TextStyle()) -> [Inline] {
		var output: [Inline] = []
		for block in build(nodes, style: style) {
			if !output.isEmpty {
				output.append(.text("\n", TextStyle()))
			}
			switch block {
			case .paragraph(let content), .heading(_, let content): output += content
			case .image(let image): output.append(.image(image, TextStyle()))
			case .math(let source): output.append(.math(source, TextStyle()))
			default: break
			}
		}
		return output
	}

	private mutating func visit(_ nodes: [HTMLNode], style: TextStyle, into collector: inout Collector) {
		for node in nodes {
			switch node {
			case .text(let text): collector.append(text, style)
			case .element(let element): visit(element, style: style, into: &collector)
			}
		}
	}

	private mutating func visit(_ element: HTMLElement, style: TextStyle, into collector: inout Collector) {
		var inner = style
		let classes = element.classes
		switch element.tag {
		case "p", "div", "li", "caption":
			collector.endParagraph()
			visit(element.children, style: style, into: &collector)
			collector.endParagraph()
			return
		case "h1", "h2", "h3", "h4", "h5", "h6":
			let level = Int(element.tag.dropFirst()) ?? 1
			collector.append(block: .heading(level, buildInline(element.children, style: style)))
			return
		case "blockquote":
			collector.append(block: .quote(build(element.children, style: style)))
			return
		case "ul", "ol":
			collector.append(block: .list(buildList(element, style: style)))
			return
		case "pre":
			collector.append(block: .code(Self.buildCode(element)))
			return
		case "table":
			collector.append(block: .table(buildTable(element, style: style)))
			return
		case "hr":
			collector.append(block: .rule)
			return
		case "details":
			let summary = element.children.compactMap { node -> HTMLElement? in
				if case .element(let child) = node, child.tag == "summary" { child } else { nil }
			}.first
			let content = element.children.filter { node in
				if case .element(let child) = node { child.tag != "summary" } else { true }
			}
			let index = detailsCount
			detailsCount += 1
			collector.append(block: .details(
				index: index,
				summary: summary.map { buildInline($0.children, style: style) } ?? [.text("Details", style)],
				content: build(content, style: style)
			))
			return
		case "hicli-math":
			let source = element.attributes["latex"] ?? element.textContent
			if element.attributes["displaymode"] == "block" {
				collector.append(block: .math(source))
			} else {
				collector.append(math: source, style)
			}
			return
		case "br":
			collector.appendLineBreak(style)
			return
		case "img":
			if let image = Self.parseImage(element, classes) {
				if image.size != nil, !image.isEmoji {
					collector.append(block: .image(image))
				} else {
					collector.append(image, style)
				}
			}
			return
		case "input":
			return
		case "b", "strong": inner.traits.insert(.bold)
		case "i", "em": inner.traits.insert(.italic)
		case "u": inner.traits.insert(.underline)
		case "s", "del": inner.traits.insert(.strikethrough)
		case "code": inner.traits.insert(.code)
		case "sup": inner.traits.insert(.superscript)
		case "sub": inner.traits.insert(.subscript)
		case "small": inner.traits.insert(.small)
		case "a":
			if classes.contains("hicli-inline-img-fallback") {
				return
			}
			if let mxc = element.attributes["data-mxc"] {
				inner.link = URL(string: mxc)
			} else {
				inner.link = element.attributes["href"].flatMap(URL.init(string:))
			}
			inner.isPill = !classes.contains("hicli-matrix-uri-plaintext")
				&& (classes.contains("hicli-matrix-uri-user") || classes.contains("hicli-matrix-uri-room-alias"))
		case "span":
			if classes.contains("spoiler-reason") {
				inner.traits.formUnion([.small, .secondary])
				collector.append("(", inner)
				visit(element.children, style: inner, into: &collector)
				collector.append(") ", inner)
				return
			}
			if classes.contains("hicli-spoiler") {
				inner.spoiler = spoilerCount
				spoilerCount += 1
			}
			Self.applyColors(element.attributes["style"], to: &inner)
		default:
			break
		}
		visit(element.children, style: inner, into: &collector)
	}

	private static func applyColors(_ css: String?, to style: inout TextStyle) {
		for declaration in css?.split(separator: ";") ?? [] {
			let parts = declaration.split(separator: ":", maxSplits: 1).map { $0.trimmingCharacters(in: .whitespaces) }
			guard parts.count == 2, parts[1].hasPrefix("#"), let color = UInt32(parts[1].dropFirst(), radix: 16) else {
				continue
			}
			if parts[0] == "color" {
				style.color = color
			} else if parts[0] == "background-color" {
				style.backgroundColor = color
			}
		}
	}

	private static func parseImage(_ element: HTMLElement, _ classes: Set<Substring>) -> InlineImage? {
		guard let uri = element.attributes["src"].flatMap(ContentURI.init(mediaPath:)) else {
			return nil
		}
		var size: ImageSize?
		if let match = element.attributes["style"]?.firstMatch(of: /width: ([0-9.]+)px; height: ([0-9.]+)px/),
			let width = Double(match.1), let height = Double(match.2) {
			size = ImageSize(width: width, height: height)
		}
		return InlineImage(
			uri: uri, alt: element.attributes["alt"] ?? "", isEmoji: classes.contains("hicli-custom-emoji"), size: size
		)
	}

	private mutating func buildList(_ list: HTMLElement, style: TextStyle) -> [ListItem] {
		var number = Int(list.attributes["start"] ?? "") ?? 1
		var items: [ListItem] = []
		for case .element(let item) in list.children where item.tag == "li" {
			number = Int(item.attributes["value"] ?? "") ?? number
			let checkbox = item.children.lazy.compactMap { node -> HTMLElement? in
				if case .element(let child) = node, child.tag == "input" { child } else { nil }
			}.first
			items.append(ListItem(
				number: list.tag == "ol" ? number : nil,
				isChecked: checkbox.map { $0.attributes["checked"] != nil },
				content: build(item.children, style: style)
			))
			number += 1
		}
		return items
	}

	private mutating func buildTable(_ table: HTMLElement, style: TextStyle) -> [[TableCell]] {
		var rows: [[TableCell]] = []
		for case .element(let child) in table.children {
			if child.tag == "tr" {
				var cells: [TableCell] = []
				for case .element(let cell) in child.children where cell.tag == "td" || cell.tag == "th" {
					var cellStyle = style
					if cell.tag == "th" {
						cellStyle.traits.insert(.bold)
					}
					cells.append(TableCell(
						isHeader: cell.tag == "th", content: buildInline(cell.children, style: cellStyle)
					))
				}
				rows.append(cells)
			} else if child.tag == "thead" || child.tag == "tbody" {
				rows += buildTable(child, style: style)
			}
		}
		return rows
	}

	private static func buildCode(_ pre: HTMLElement) -> [CodeToken] {
		var tokens: [CodeToken] = []
		func visit(_ nodes: [HTMLNode], kind: String?) {
			for node in nodes {
				switch node {
				case .text(let text):
					if let last = tokens.last, last.kind == kind {
						tokens[tokens.count - 1] = CodeToken(text: last.text + text, kind: kind)
					} else {
						tokens.append(CodeToken(text: text, kind: kind))
					}
				case .element(let element):
					let elementClass = element.attributes["class"]
					if elementClass == "ln" {
						continue
					}
					let isToken = element.tag == "span" && elementClass != "line" && elementClass != "cl"
					visit(element.children, kind: isToken ? elementClass : kind)
				}
			}
		}
		visit(pre.children, kind: nil)
		while let last = tokens.last, let trimmed = last.text.trimmingTrailingNewlines() {
			tokens.removeLast()
			if !trimmed.isEmpty {
				tokens.append(CodeToken(text: trimmed, kind: last.kind))
				break
			}
		}
		return tokens
	}

	/// Collects inline content into paragraphs while collapsing whitespace like a browser would.
	private struct Collector {
		let preservesWhitespace: Bool
		private var blocks: [RichBlock] = []
		private var inlines: [Inline] = []
		private var endsWithSpace = true

		init(preservesWhitespace: Bool) {
			self.preservesWhitespace = preservesWhitespace
		}

		mutating func append(_ text: String, _ style: TextStyle) {
			var text = text
			if !preservesWhitespace {
				var collapsed = ""
				for character in text {
					if character.isWhitespace, character != "\u{a0}" {
						if !endsWithSpace {
							collapsed.append(" ")
							endsWithSpace = true
						}
					} else {
						collapsed.append(character)
						endsWithSpace = false
					}
				}
				text = collapsed
			}
			appendRaw(text, style)
		}

		private mutating func appendRaw(_ text: String, _ style: TextStyle) {
			guard !text.isEmpty else {
				return
			}
			if case .text(let previous, style)? = inlines.last {
				inlines[inlines.count - 1] = .text(previous + text, style)
			} else {
				inlines.append(.text(text, style))
			}
		}

		mutating func append(_ image: InlineImage, _ style: TextStyle) {
			inlines.append(.image(image, style))
			endsWithSpace = false
		}

		mutating func append(math source: String, _ style: TextStyle) {
			inlines.append(.math(source, style))
			endsWithSpace = false
		}

		mutating func appendLineBreak(_ style: TextStyle) {
			appendRaw("\n", style)
			endsWithSpace = true
		}

		mutating func append(block: RichBlock) {
			endParagraph()
			blocks.append(block)
		}

		mutating func endParagraph() {
			while case .text(let text, let style)? = inlines.last {
				var trimmed = text
				while trimmed.last == " " || trimmed.last == "\n" {
					trimmed.removeLast()
				}
				inlines.removeLast()
				if !trimmed.isEmpty {
					inlines.append(.text(trimmed, style))
					break
				}
			}
			if !inlines.isEmpty {
				blocks.append(.paragraph(inlines))
				inlines = []
			}
			endsWithSpace = true
		}

		mutating func finish() -> [RichBlock] {
			endParagraph()
			return blocks
		}
	}
}

extension String {
	/// Returns nil if there were no newlines at the end.
	fileprivate func trimmingTrailingNewlines() -> String? {
		guard last == "\n" else {
			return nil
		}
		var output = self
		while output.last == "\n" {
			output.removeLast()
		}
		return output
	}
}
