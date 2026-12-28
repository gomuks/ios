import GomuksKit
import SwiftUI

/// Shows the text of a message in a single text view, as SwiftUI can't select a part of a text.
struct TextSelectionView: View {
	private let paragraphs: [TextParagraph]
	@State private var revealedSpoilers: Set<Int> = []
	@Environment(\.dismiss) private var dismiss
	@Environment(\.dynamicTypeSize) private var typeSize

	init(event: Event) {
		paragraphs = RichText(event.localContent, fallback: event.content["body"]?.string ?? "").paragraphs
	}

	var body: some View {
		NavigationStack {
			SelectableText(
				content: .init(paragraphs: paragraphs, revealedSpoilers: revealedSpoilers, typeSize: typeSize)
			) { revealedSpoilers.insert($0) }
				.ignoresSafeArea(edges: .bottom)
				.navigationTitle("Select text")
				.navigationBarTitleDisplayMode(.inline)
				.dialogKeys(cancel: { dismiss() })
				.toolbar {
					ToolbarItem(placement: .topBarTrailing) {
						Button(role: .close) { dismiss() }
					}
				}
		}
		.presentationDetents([.medium, .large])
	}
}

private struct SelectableText: UIViewRepresentable {
	struct Content: Equatable {
		let paragraphs: [TextParagraph]
		let revealedSpoilers: Set<Int>
		let typeSize: DynamicTypeSize
	}

	let content: Content
	let onReveal: (Int) -> Void

	func makeCoordinator() -> Coordinator { Coordinator() }

	func makeUIView(context: Context) -> UITextView {
		let view = UITextView()
		view.isEditable = false
		view.backgroundColor = .clear
		view.alwaysBounceVertical = true
		view.textContainerInset = UIEdgeInsets(top: 8, left: 15, bottom: 16, right: 15)
		view.linkTextAttributes = [:]
		view.delegate = context.coordinator
		view.accessibilityIdentifier = "selectable-text"
		return view
	}

	func updateUIView(_ view: UITextView, context: Context) {
		context.coordinator.onReveal = onReveal
		view.tintColor = UIColor(context.environment.theme.accent)
		// Replacing the text clears the selection.
		if context.coordinator.content != content {
			context.coordinator.content = content
			view.attributedText = SelectableTextBuilder(
				revealedSpoilers: content.revealedSpoilers, traits: view.traitCollection
			).build(content.paragraphs)
		}
	}

	final class Coordinator: NSObject, UITextViewDelegate {
		var content: Content?
		var onReveal: (Int) -> Void = { _ in }

		func textView(_ view: UITextView, primaryActionFor item: UITextItem, defaultAction: UIAction) -> UIAction? {
			guard case .link(let url) = item.content, let spoiler = SpoilerLink.index(url) else {
				return nil
			}
			return UIAction { [weak self] _ in self?.onReveal(spoiler) }
		}

		func textView(
			_ view: UITextView, menuConfigurationFor item: UITextItem, defaultMenu: UIMenu
		) -> UITextItem.MenuConfiguration? {
			nil
		}
	}
}

@MainActor
private struct SelectableTextBuilder {
	let revealedSpoilers: Set<Int>
	let traits: UITraitCollection

	private static let indentWidth = 20.0

	func build(_ paragraphs: [TextParagraph]) -> NSAttributedString {
		let output = NSMutableAttributedString()
		for paragraph in paragraphs {
			if output.length > 0 {
				output.append(NSAttributedString(string: "\n", attributes: [.font: UIFont.preferredFont(
					forTextStyle: .body, compatibleWith: traits
				)]))
			}
			output.append(build(paragraph))
		}
		return output
	}

	private func build(_ paragraph: TextParagraph) -> NSAttributedString {
		let output = NSMutableAttributedString()
		let font = font(for: paragraph.kind)
		let color = paragraph.isQuote ? UIColor.secondaryLabel : .label
		var markerWidth = 0.0
		if let marker = paragraph.marker {
			output.append(NSAttributedString(
				string: "\(marker) ", attributes: [.font: font, .foregroundColor: UIColor.secondaryLabel]
			))
			markerWidth = output.size().width
		}
		var previousSpoiler: Int?
		for inline in paragraph.content {
			let spoiler = inline.style.spoiler.flatMap { revealedSpoilers.contains($0) ? nil : $0 }
			if let spoiler {
				if spoiler != previousSpoiler {
					output.append(placeholder(for: spoiler, font: font))
				}
			} else {
				output.append(render(inline, font: font, color: color))
			}
			previousSpoiler = spoiler
		}

		let indent = Double(paragraph.indent) * Self.indentWidth
		let style = NSMutableParagraphStyle()
		style.firstLineHeadIndent = max(indent - markerWidth, 0)
		style.headIndent = style.firstLineHeadIndent + markerWidth
		style.paragraphSpacingBefore = 6
		// Line breaks inside a paragraph start a new one in the text view, but shouldn't look like it.
		let continuedStyle = NSMutableParagraphStyle()
		continuedStyle.firstLineHeadIndent = style.headIndent
		continuedStyle.headIndent = style.headIndent
		let firstLine = (output.string as NSString).paragraphRange(for: NSRange(location: 0, length: 0))
		output.addAttribute(
			.paragraphStyle, value: continuedStyle, range: NSRange(location: 0, length: output.length)
		)
		output.addAttribute(.paragraphStyle, value: style, range: firstLine)
		return output
	}

	private func font(for kind: TextParagraph.Kind) -> UIFont {
		let (style, traits): (UIFont.TextStyle, UIFontDescriptor.SymbolicTraits) = switch kind {
		case .body: (.body, [])
		case .code: (.callout, .traitMonoSpace)
		case .heading(1): (.title1, .traitBold)
		case .heading(2): (.title2, .traitBold)
		case .heading(3): (.title3, .traitBold)
		case .heading: (.headline, [])
		}
		return UIFont.preferredFont(forTextStyle: style, compatibleWith: self.traits).adding(traits)
	}

	/// Hidden text is left out completely, so that it can't be copied or read by VoiceOver by accident.
	private func placeholder(for spoiler: Int, font: UIFont) -> NSAttributedString {
		var attributes: [NSAttributedString.Key: Any] = [
			.font: font, .foregroundColor: UIColor.secondaryLabel, .backgroundColor: UIColor.secondarySystemFill,
		]
		attributes[.link] = SpoilerLink.url(spoiler)
		return NSAttributedString(string: "Hidden spoiler", attributes: attributes)
	}

	private func render(_ inline: Inline, font: UIFont, color: UIColor) -> NSAttributedString {
		let style = inline.style
		var traits: UIFontDescriptor.SymbolicTraits = []
		let text: String
		switch inline {
		case .text(let content, _):
			text = content
		case .image(let image, _):
			text = image.alt
		case .math(let source, _):
			text = source
			traits.insert(.traitMonoSpace)
		}
		if style.traits.contains(.bold) || style.isPill {
			traits.insert(.traitBold)
		}
		if style.traits.contains(.italic) {
			traits.insert(.traitItalic)
		}
		if style.traits.contains(.code) {
			traits.insert(.traitMonoSpace)
		}
		var font = font.adding(traits)
		var attributes: [NSAttributedString.Key: Any] = [:]
		if style.traits.contains(.superscript) || style.traits.contains(.subscript) {
			attributes[.baselineOffset] = font.pointSize * (style.traits.contains(.superscript) ? 0.35 : -0.15)
			font = font.withSize(font.pointSize * 0.7)
		} else if style.traits.contains(.small) {
			font = font.withSize(font.pointSize * 0.8)
		}
		attributes[.font] = font
		if style.traits.contains(.underline) {
			attributes[.underlineStyle] = NSUnderlineStyle.single.rawValue
		}
		if style.traits.contains(.strikethrough) {
			attributes[.strikethroughStyle] = NSUnderlineStyle.single.rawValue
		}
		if let color = style.backgroundColor {
			attributes[.backgroundColor] = UIColor(rgb: color)
		} else if style.traits.contains(.code) {
			attributes[.backgroundColor] = UIColor.secondarySystemFill
		}
		// Actual links would open a preview instead of selecting the text when they're long pressed.
		attributes[.foregroundColor] = if let color = style.color {
			UIColor(rgb: color)
		} else if style.link != nil {
			UIColor.tintColor
		} else {
			style.traits.contains(.secondary) ? .secondaryLabel : color
		}
		return NSAttributedString(string: text, attributes: attributes)
	}
}

extension UIFont {
	fileprivate func adding(_ traits: UIFontDescriptor.SymbolicTraits) -> UIFont {
		guard !traits.isEmpty else {
			return self
		}
		let base = traits.contains(.traitMonoSpace) ? fontDescriptor.withDesign(.monospaced) : nil
		let descriptor = base ?? fontDescriptor
		let combined = descriptor.symbolicTraits.union(traits)
		return UIFont(descriptor: descriptor.withSymbolicTraits(combined) ?? descriptor, size: pointSize)
	}
}
