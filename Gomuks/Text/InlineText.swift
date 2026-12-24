import GomuksKit
import SwiftUI

/// A single paragraph of formatted text, which may include small images.
struct InlineText: View {
	let content: [Inline]
	var font = Font.body

	@Environment(Session.self) private var session
	@Environment(\.richTextOptions) private var options
	@ScaledMetric(relativeTo: .body) private var emojiSize = 20.0
	@State private var images: [ContentURI: UIImage] = [:]

	private static let bigEmojiScale = 2.0

	private var imageURIs: [ContentURI] {
		options.showsImages ? content.compactMap { inline in
			if case .image(let image, _) = inline { image.uri } else { nil }
		} : []
	}

	private var needsRenderer: Bool {
		content.contains { inline in
			guard case .text(_, let style) = inline else {
				return false
			}
			return style.isPill || style.spoiler.map { !options.revealedSpoilers.contains($0) } ?? false
		}
	}

	var body: some View {
		Group {
			if needsRenderer {
				text.textRenderer(DecoratedTextRenderer())
			} else {
				text
			}
		}
		.fixedSize(horizontal: false, vertical: true)
		.task(id: imageURIs) { await loadImages() }
	}

	private var text: Text {
		content.reduce(Text(verbatim: "")) { text, inline in
			Text("\(text)\(render(inline))")
		}
		.font(options.bigEmoji ? .system(size: emojiSize * Self.bigEmojiScale) : font)
	}

	private func render(_ inline: Inline) -> Text {
		switch inline {
		case .text(let content, let style):
			return render(content, style)
		case .image(let image, let style):
			guard options.showsImages, let loaded = images[image.uri] else {
				return render(image.alt, style)
			}
			let icon = Text(Image(uiImage: loaded))
				.baselineOffset(emojiSize * (options.bigEmoji ? 0 : -0.2))
				.accessibilityLabel(image.alt)
			return isHidden(style) ? icon.customAttribute(SpoilerAttribute()) : icon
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
		if style.traits.contains(.strikethrough) {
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
		if let color = style.color {
			string.foregroundColor = Color(rgb: color)
		}
		if let color = style.backgroundColor {
			string.backgroundColor = Color(rgb: color)
		}
		if isHidden(style), let spoiler = style.spoiler {
			string.link = SpoilerLink.url(spoiler)
			string.backgroundColor = nil
			return Text(string)
				.customAttribute(SpoilerAttribute())
				.accessibilityLabel("Hidden spoiler")
		}
		string.link = style.link
		if style.isPill, let link = style.link {
			let identifier = MatrixURI(link)?.identifier ?? ""
			string.foregroundColor = identifier == session.client.userID ? .white : .sender(identifier)
			return Text(string).customAttribute(PillAttribute(
				color: identifier == session.client.userID ? .red : .sender(identifier).opacity(0.15)
			))
		}
		return Text(string)
	}

	private func loadImages() async {
		let height = emojiSize * (options.bigEmoji ? Self.bigEmojiScale : 1.2)
		for uri in Set(imageURIs) where images[uri] == nil {
			guard let loaded = try? await session.media.image(ImageRequest(uri: uri, maxPixelSize: 256)) else {
				continue
			}
			let original = loaded.image.size
			let scale = min(height / max(original.height, 1), height * 4 / max(original.width, 1))
			let size = CGSize(width: original.width * scale, height: original.height * scale)
			images[uri] = UIGraphicsImageRenderer(size: size).image { _ in
				loaded.image.draw(in: CGRect(origin: .zero, size: size))
			}
		}
	}
}

private struct PillAttribute: TextAttribute {
	let color: Color
}

private struct SpoilerAttribute: TextAttribute {}

/// Draws backgrounds for mentions and covers up spoilers.
private struct DecoratedTextRenderer: TextRenderer {
	var displayPadding: EdgeInsets { EdgeInsets(top: 2, leading: 4, bottom: 2, trailing: 4) }

	func draw(layout: Text.Layout, in context: inout GraphicsContext) {
		for line in layout {
			for run in line {
				let bounds = run.typographicBounds.rect
				if run[SpoilerAttribute.self] != nil {
					context.fill(
						Path(roundedRect: bounds.insetBy(dx: -0.5, dy: 1), cornerRadius: 4), with: .color(.secondary)
					)
					continue
				}
				if let pill = run[PillAttribute.self] {
					context.fill(
						Path(roundedRect: bounds.insetBy(dx: -2, dy: 0), cornerRadius: bounds.height / 2),
						with: .color(pill.color)
					)
				}
				context.draw(run)
			}
		}
	}
}
