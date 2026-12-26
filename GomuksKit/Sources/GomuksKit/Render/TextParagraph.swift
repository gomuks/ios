/// A part of a message that's displayed as plain lines of text, for when the entire message has to be a single string.
public struct TextParagraph: Hashable, Sendable {
	public enum Kind: Hashable, Sendable {
		case body
		case heading(Int)
		case code
	}

	public var kind = Kind.body
	public var content: [Inline]
	/// The bullet or number in front of the first paragraph of a list item.
	public var marker: String?
	public var indent = 0
	public var isQuote = false
}

extension RichText {
	public var paragraphs: [TextParagraph] { blocks.flatMap(\.paragraphs) }
}

extension RichBlock {
	fileprivate var paragraphs: [TextParagraph] {
		switch self {
		case .paragraph(let content):
			[TextParagraph(content: content)]
		case .heading(let level, let content):
			[TextParagraph(kind: .heading(level), content: content)]
		case .quote(let blocks):
			blocks.flatMap(\.paragraphs).map { paragraph in
				var paragraph = paragraph
				paragraph.indent += 1
				paragraph.isQuote = true
				return paragraph
			}
		case .list(let items):
			items.flatMap(\.paragraphs)
		case .code(let tokens):
			[TextParagraph(kind: .code, content: [.text(tokens.map(\.text).joined(), TextStyle())])]
		case .table(let rows):
			rows.map { TextParagraph(content: Array($0.map(\.content).joined(separator: [.text("\t", TextStyle())]))) }
		case .rule:
			[]
		case .details(_, let summary, let content):
			[TextParagraph(content: summary)] + content.flatMap(\.paragraphs).map { paragraph in
				var paragraph = paragraph
				paragraph.indent += 1
				return paragraph
			}
		case .math(let source):
			[TextParagraph(kind: .code, content: [.text(source, TextStyle())])]
		case .image(let image):
			image.alt.isEmpty ? [] : [TextParagraph(content: [.image(image, TextStyle())])]
		case .changed(_, let block):
			block.paragraphs
		}
	}
}

extension ListItem {
	private var marker: String {
		if let isChecked {
			isChecked ? "☑" : "☐"
		} else {
			number.map { "\($0)." } ?? "•"
		}
	}

	fileprivate var paragraphs: [TextParagraph] {
		var paragraphs = content.flatMap(\.paragraphs)
		if paragraphs.isEmpty {
			paragraphs.append(TextParagraph(content: []))
		}
		for index in paragraphs.indices {
			paragraphs[index].indent += 1
		}
		paragraphs[0].marker = [marker, paragraphs[0].marker].compactMap(\.self).joined(separator: " ")
		return paragraphs
	}
}
