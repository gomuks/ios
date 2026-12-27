import CoreGraphics

/// Part of a paragraph. Long runs of images are separate, as they're too slow to be displayed as text.
public enum ParagraphPart: Hashable, Sendable {
	case text([Inline])
	case images(ImageRun)
}

/// Images with nothing but whitespace between them.
public struct ImageRun: Hashable, Sendable {
	public enum Item: Hashable, Sendable {
		case image(InlineImage)
		case space
		case lineBreak
	}

	public struct Layout: Equatable, Sendable {
		/// The frames of the images, in the same order as in `images`.
		public var frames: [CGRect] = []
		public var size = CGSize.zero
	}

	/// Shorter runs are displayed as text.
	static let minLength = 50

	public private(set) var items: [Item] = []
	public private(set) var images: [InlineImage] = []

	fileprivate mutating func append(_ inline: Inline) {
		switch inline {
		case .image(let image, _):
			items.append(.image(image))
			images.append(image)
		case .text(let text, _):
			items += text.map { $0.isNewline ? .lineBreak : .space }
		case .math:
			break
		}
	}

	/// Places the images on lines that aren't wider than the given width, unless a single image is.
	public func layout(
		maxWidth: Double, lineHeight: Double, spaceWidth: Double, imageWidth: (InlineImage) -> Double
	) -> Layout {
		var layout = Layout()
		layout.frames.reserveCapacity(images.count)
		var x = 0.0, y = 0.0
		for item in items {
			switch item {
			case .image(let image):
				let width = imageWidth(image)
				// Widths that add up to exactly the available width shouldn't wrap because of rounding.
				if x > 0, x + width > maxWidth + 0.01 {
					x = 0
					y += lineHeight
				}
				layout.frames.append(CGRect(x: x, y: y, width: width, height: lineHeight))
				x += width
				layout.size.width = max(layout.size.width, x)
			case .space:
				x += spaceWidth
			case .lineBreak:
				x = 0
				y += lineHeight
			}
		}
		layout.size.height = y + lineHeight
		return layout
	}
}

extension ParagraphPart {
	public static func split(_ content: [Inline]) -> [ParagraphPart] {
		guard content.count >= ImageRun.minLength else {
			return [.text(content)]
		}
		var parts: [ParagraphPart] = []
		var text: [Inline] = []
		var index = content.startIndex
		while index < content.endIndex {
			let end = content[index...].firstIndex { !$0.canBeInImageRun } ?? content.endIndex
			var run = ImageRun()
			for inline in content[index..<end] {
				run.append(inline)
			}
			if run.images.count >= ImageRun.minLength {
				text.removeLineBreak(atEnd: true)
				if !text.isEmpty {
					parts.append(.text(text))
					text = []
				}
				parts.append(.images(run.trimmed(isFirst: parts.isEmpty)))
			} else {
				text += content[index..<end]
			}
			index = end
			if index < content.endIndex {
				text.append(content[index])
				if text.count == 1, !parts.isEmpty {
					text.removeLineBreak(atEnd: false)
				}
				index += 1
			}
		}
		if !text.isEmpty {
			parts.append(.text(text))
		}
		return parts
	}
}

extension [Inline] {
	/// The parts of a paragraph are always on separate lines, so a line break between them would add an empty line.
	fileprivate mutating func removeLineBreak(atEnd: Bool) {
		guard let index = atEnd ? indices.last : indices.first, case .text(var text, let style) = self[index],
			(atEnd ? text.last : text.first) == "\n" else {
			return
		}
		if atEnd {
			text.removeLast()
		} else {
			text.removeFirst()
		}
		if text.isEmpty {
			remove(at: index)
		} else {
			self[index] = .text(text, style)
		}
	}
}

extension ImageRun {
	/// Removes whitespace next to other parts, which are always on separate lines.
	fileprivate func trimmed(isFirst: Bool) -> ImageRun {
		func isWhitespace(_ item: Item) -> Bool { item == .space || item == .lineBreak }
		var run = self
		if !isFirst {
			run.items = Array(run.items.drop(while: isWhitespace))
		}
		while let last = run.items.last, isWhitespace(last) {
			run.items.removeLast()
		}
		return run
	}
}

extension Inline {
	/// Links, spoilers and changes need to be displayed as text.
	fileprivate var canBeInImageRun: Bool {
		guard style.link == nil, style.spoiler == nil, style.change == nil else {
			return false
		}
		return switch self {
		case .image: true
		case .text(let text, _): text.allSatisfy(\.isWhitespace)
		case .math: false
		}
	}
}
