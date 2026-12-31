import GomuksKit
import SwiftUI

/// A single paragraph of formatted text, which may include small images.
struct InlineText: View {
	let content: [Inline]
	var font: Font?

	@Environment(Session.self) private var session
	@Environment(\.richTextOptions) private var options
	@ScaledMetric(relativeTo: .body) private var emojiSize = 20.0
	@ScaledMetric(relativeTo: .body) private var mathSize = 17.0
	@State private var images = InlineImages()

	private var imageURIs: [ContentURI] {
		options.showsImages ? content.compactMap { inline in
			if case .image(let image, _) = inline { image.uri } else { nil }
		} : []
	}

	private var imageHeight: Double { options.imageHeight(emojiSize: emojiSize) }

	private var hasSpoilers: Bool {
		content.contains { $0.style.spoiler != nil }
	}

	private var hasHiddenSpoilers: Bool {
		content.contains { isHidden($0.style) }
	}

	private var hasPills: Bool {
		content.contains { inline in
			if case .text(_, let style) = inline { style.isPill } else { false }
		}
	}

	private var hasChanges: Bool {
		content.contains { $0.style.change != nil }
	}

	var body: some View {
		Group {
			// Observing the text layout is slow, so it can't be done for all messages.
			if hasSpoilers {
				decoratedText.overlayPreferenceValue(Text.LayoutKey.self) { layouts in
					if hasHiddenSpoilers {
						SpoilerOverlay(layouts: layouts).transition(.opacity)
					}
				}
			} else {
				decoratedText
			}
		}
		.fixedSize(horizontal: false, vertical: true)
		.loadImages(imageURIs, height: imageHeight, into: images)
	}

	@ViewBuilder
	private var decoratedText: some View {
		if hasPills || hasHiddenSpoilers || hasChanges {
			text.textRenderer(DecoratedTextRenderer())
				.accessibilityRepresentation { spokenText }
		} else {
			text
		}
	}

	private var text: Text {
		Text(joining: content.map(render))
			.font(options.bigEmoji ? .system(size: imageHeight) : font ?? options.font)
	}

	/// VoiceOver ignores labels inside text, so hidden spoilers have to be replaced instead.
	private var spokenText: Text {
		var previousSpoiler: Int?
		return Text(joining: content.compactMap { inline in
			guard isHidden(inline.style), let spoiler = inline.style.spoiler else {
				previousSpoiler = nil
				return render(inline)
			}
			defer { previousSpoiler = spoiler }
			guard previousSpoiler != spoiler else {
				return nil
			}
			var placeholder = AttributedString("Hidden spoiler")
			placeholder.link = SpoilerLink.url(spoiler)
			return Text(placeholder)
		})
	}

	private func render(_ inline: Inline) -> Text {
		let text = renderContent(inline)
		return inline.style.change.map { text.customAttribute(ChangeAttribute(change: $0)) } ?? text
	}

	private func renderContent(_ inline: Inline) -> Text {
		switch inline {
		case .text(let content, let style):
			return render(content, style)
		case .image(let image, let style):
			guard options.showsImages, let loaded = icon(image) else {
				return render(image.alt, style)
			}
			let icon = Text(loaded)
				.baselineOffset(emojiSize * (options.bigEmoji ? 0 : -0.2))
				.accessibilityLabel(image.alt)
			return isHidden(style) ? icon.customAttribute(SpoilerAttribute()) : icon
		case .math(let source, let style):
			guard let rendered = MathImage.render(source, isBlock: false, size: mathSize) else {
				var style = style
				style.traits.insert(.code)
				return render(source, style)
			}
			let formula = Text(Image(uiImage: rendered.image))
				.baselineOffset(-rendered.descent)
				.accessibilityLabel(source)
			return isHidden(style) ? formula.customAttribute(SpoilerAttribute()) : formula
		}
	}

	private func isHidden(_ style: TextStyle) -> Bool {
		style.spoiler.map { !options.revealedSpoilers.contains($0) } ?? false
	}

	private func render(_ content: String, _ style: TextStyle) -> Text {
		var string = AttributedString(content)
		var intent: InlinePresentationIntent = []
		if style.traits.contains(.bold) || style.isPill {
			intent.insert(.stronglyEmphasized)
		}
		if style.traits.contains(.italic) {
			intent.insert(.emphasized)
		}
		if style.traits.contains(.code) {
			intent.insert(.code)
			string.backgroundColor = Color(uiColor: .secondarySystemFill)
		}
		string.inlinePresentationIntent = intent
		if style.traits.contains(.underline) {
			string.underlineStyle = .single
		}
		if style.traits.contains(.strikethrough) || style.change == .removed {
			string.strikethroughStyle = .single
		}
		if style.traits.contains(.superscript) || style.traits.contains(.subscript) {
			string.font = .caption
			string.baselineOffset = style.traits.contains(.superscript) ? emojiSize * 0.3 : -emojiSize * 0.15
		} else if style.traits.contains(.small) {
			string.font = .footnote
		}
		if style.traits.contains(.secondary) {
			string.foregroundColor = .secondary
		}
		if let sender = style.sender {
			string.foregroundColor = .sender(sender)
			string.font = options.font
		}
		if let color = style.color {
			string.foregroundColor = Color(rgb: color)
		}
		if let color = style.backgroundColor {
			string.backgroundColor = Color(rgb: color)
		}
		if style.isPill, style.link != nil {
			// Lines can break after a normal no-break space if the name is too long to fit on one line.
			let padding = AttributedString("\u{202f}\u{202f}")
			string = padding + string + padding
		}
		if isHidden(style), let spoiler = style.spoiler {
			string.link = SpoilerLink.url(spoiler)
			string.backgroundColor = nil
			return Text(string).customAttribute(SpoilerAttribute())
		}
		string.link = style.link
		if style.isPill, let link = style.link {
			let identifier = MatrixURI(link)?.identifier ?? ""
			string.foregroundColor = identifier == session.client.userID ? .white : .sender(identifier)
			return Text(string).customAttribute(PillAttribute(
				link: link, color: identifier == session.client.userID ? .red : .sender(identifier).opacity(0.15)
			))
		}
		return Text(string)
	}

	/// Returns nil if the image couldn't be loaded.
	private func icon(_ image: InlineImage) -> Image? {
		switch images.state(of: image.uri, height: imageHeight, in: session.inlineImages) {
		case .loaded(let image): Image(uiImage: image)
		case .loading: Image(size: CGSize(width: imageHeight, height: imageHeight)) { _ in }
		case .failed: nil
		}
	}
}

extension Text {
	/// SwiftUI resolves nested text recursively, so appending parts one by one would overflow the stack in messages
	/// with hundreds of parts. Joining halves keeps the nesting shallow.
	fileprivate init(joining parts: [Text]) {
		self.init(joining: parts[...])
	}

	private init(joining parts: ArraySlice<Text>) {
		guard parts.count > 1 else {
			self = parts.first ?? Text(verbatim: "")
			return
		}
		let middle = parts.startIndex + parts.count / 2
		self.init("\(Text(joining: parts[..<middle]))\(Text(joining: parts[middle...]))")
	}
}

private struct PillAttribute: TextAttribute {
	/// Distinguishes pills that are directly next to each other.
	let link: URL
	let color: Color
}

private struct SpoilerAttribute: TextAttribute {}

private struct ChangeAttribute: TextAttribute {
	let change: TextChange
}

private struct SpoilerOverlay: View {
	let layouts: Text.LayoutKey.Value

	var body: some View {
		GeometryReader { geometry in
			ForEach(Array(bounds(in: geometry).enumerated()), id: \.offset) { _, rect in
				SpoilerEffect(style: .text)
					.frame(width: rect.width, height: rect.height)
					.offset(x: rect.minX, y: rect.minY)
			}
		}
		.allowsHitTesting(false)
		.accessibilityHidden(true)
	}

	private func bounds(in geometry: GeometryProxy) -> [CGRect] {
		layouts.flatMap { anchored in
			let origin = geometry[anchored.origin]
			return anchored.layout.flatMap(\.spoilerBounds).map { $0.offsetBy(dx: origin.x, dy: origin.y) }
		}
	}
}

extension Text.Layout.Line {
	/// The areas covered by spoilers, with adjacent runs merged into one.
	fileprivate var spoilerBounds: [CGRect] {
		var bounds: [CGRect] = []
		var continuesPrevious = false
		for run in self {
			let isSpoiler = run[SpoilerAttribute.self] != nil
			if isSpoiler {
				let rect = run.typographicBounds.rect
				if continuesPrevious, let last = bounds.popLast() {
					bounds.append(last.union(rect))
				} else {
					bounds.append(rect)
				}
			}
			continuesPrevious = isSpoiler
		}
		return bounds
	}

	/// Mentions in this line. Names with multiple words consist of multiple runs.
	fileprivate var pills: [(pill: PillAttribute, bounds: CGRect)] {
		var pills: [(pill: PillAttribute, bounds: CGRect)] = []
		var previous: URL?
		for run in self {
			let pill = run[SpoilerAttribute.self] == nil ? run[PillAttribute.self] : nil
			if let pill {
				let bounds = run.typographicBounds.rect
				if pill.link == previous, let last = pills.popLast() {
					pills.append((pill, last.bounds.union(bounds)))
				} else {
					pills.append((pill, bounds))
				}
			}
			previous = pill?.link
		}
		return pills
	}

	fileprivate var changes: [(change: TextChange, bounds: CGRect)] {
		var changes: [(change: TextChange, bounds: CGRect)] = []
		var previous: TextChange?
		for run in self {
			let change = run[SpoilerAttribute.self] == nil ? run[ChangeAttribute.self]?.change : nil
			if let change {
				let bounds = run.typographicBounds.rect
				if change == previous, let last = changes.popLast() {
					changes.append((change, last.bounds.union(bounds)))
				} else {
					changes.append((change, bounds))
				}
			}
			previous = change
		}
		return changes
	}
}

/// Draws backgrounds for mentions and changes, and leaves out hidden spoilers.
///
/// This can't have any display padding, as the text would be wrapped at a different width than in `Text.LayoutKey`.
private struct DecoratedTextRenderer: TextRenderer {
	func draw(layout: Text.Layout, in context: inout GraphicsContext) {
		for line in layout {
			for (change, bounds) in line.changes {
				context.fill(Path(roundedRect: bounds, cornerRadius: 3), with: .color(.change(change)))
			}
			for (pill, bounds) in line.pills {
				context.fill(
					Path(roundedRect: bounds.insetBy(dx: -1.5, dy: 0), cornerRadius: bounds.height / 2),
					with: .color(pill.color)
				)
			}
			for run in line {
				guard run[SpoilerAttribute.self] == nil else {
					continue
				}
				context.draw(run)
			}
		}
	}
}
