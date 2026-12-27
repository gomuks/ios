import GomuksKit
import SwiftUI

/// Renders a formatted message with native views.
struct RichTextView: View {
	let text: RichText
	var roomID: String?
	var bigEmoji = false
	var font = Font.body

	@State private var revealedSpoilers: Set<Int> = []
	@Environment(Session.self) private var session
	@Environment(\.openURL) private var openURL

	var body: some View {
		BlockList(blocks: text.blocks)
			.environment(\.richTextOptions, RichTextOptions(
				roomID: roomID, revealedSpoilers: revealedSpoilers,
				showsImages: session.preferences.bool(.showInlineImages, roomID: roomID),
				bigEmoji: bigEmoji, font: font
			))
			.environment(\.openURL, OpenURLAction { url in
				if let spoiler = SpoilerLink.index(url) {
					withAnimation { _ = revealedSpoilers.insert(spoiler) }
					return .handled
				} else if session.panel == nil, session.open(url, from: roomID) {
					return .handled
				}
				openURL(url)
				return .handled
			})
	}
}

struct RichTextOptions: Equatable {
	var roomID: String?
	var revealedSpoilers: Set<Int> = []
	var showsImages = true
	var bigEmoji = false
	var font = Font.body

	func imageHeight(emojiSize: Double) -> Double { emojiSize * (bigEmoji ? 2 : 1.2) }
}

extension EnvironmentValues {
	@Entry var richTextOptions = RichTextOptions()
	/// Overrides where the indexes of expanded details blocks are stored. They're part of the view by default.
	@Entry var expandedDetails: Binding<Set<Int>>?
}

enum SpoilerLink {
	static func url(_ index: Int) -> URL? { URL(string: "gomuks-spoiler:\(index)") }

	static func index(_ url: URL) -> Int? {
		url.scheme == "gomuks-spoiler" ? Int(url.absoluteString.dropFirst("gomuks-spoiler:".count)) : nil
	}
}

private struct BlockList: View {
	let blocks: [RichBlock]

	var body: some View {
		VStack(alignment: .leading, spacing: 6) {
			ForEach(Array(blocks.enumerated()), id: \.offset) { _, block in
				BlockView(block: block)
			}
		}
	}
}

private struct BlockView: View {
	let block: RichBlock

	var body: some View {
		switch block {
		case .paragraph(let content):
			ParagraphView(content: content)
		case .heading(let level, let content):
			InlineText(content: content, font: Self.headingFont(level))
				.accessibilityAddTraits(.isHeader)
		case .quote(let blocks):
			BlockList(blocks: blocks)
				.foregroundStyle(.secondary)
				.padding(.leading, 11)
				.overlay(alignment: .leading) {
					Capsule().fill(.tertiary).frame(width: 3)
				}
		case .list(let items):
			ListView(items: items)
		case .code(let tokens):
			CodeBlock(tokens: tokens)
		case .table(let rows):
			TableView(rows: rows)
		case .rule:
			Divider()
		case .details(let index, let summary, let content):
			DetailsView(index: index, summary: summary, content: content)
		case .math(let source):
			MathBlock(source: source)
		case .image(let image):
			InlineMediaView(image: image)
		case .changed(let change, let block):
			BlockView(block: block)
				.strikethrough(change == .removed)
				.padding(.horizontal, 6)
				.padding(.vertical, 2)
				.background(Color.change(change), in: .rect(cornerRadius: 6))
				// Removed blocks may have the same index as a block that still exists.
				.transformEnvironment(\.expandedDetails) { expanded in
					if change == .removed {
						expanded = nil
					}
				}
		}
	}

	private static func headingFont(_ level: Int) -> Font {
		switch level {
		case 1: .title.bold()
		case 2: .title2.bold()
		case 3: .title3.bold()
		default: .headline
		}
	}
}

private struct ParagraphView: View {
	let content: [Inline]
	@Environment(\.richTextOptions) private var options

	var body: some View {
		let parts = options.showsImages ? ParagraphPart.split(content) : [.text(content)]
		if case .text(let content)? = parts.first, parts.count == 1 {
			InlineText(content: content)
		} else {
			VStack(alignment: .leading, spacing: 0) {
				ForEach(Array(parts.enumerated()), id: \.offset) { _, part in
					switch part {
					case .text(let content): InlineText(content: content)
					case .images(let run): ImageRunView(run: run)
					}
				}
			}
		}
	}
}

private struct DetailsView: View {
	let index: Int
	let summary: [Inline]
	let content: [RichBlock]
	@State private var isExpandedLocally = false
	@Environment(\.expandedDetails) private var expandedDetails

	private var isExpanded: Bool { expandedDetails?.wrappedValue.contains(index) ?? isExpandedLocally }

	var body: some View {
		VStack(alignment: .leading, spacing: 0) {
			// Links in the summary wouldn't work inside a button.
			HStack(alignment: .firstTextBaseline, spacing: 8) {
				Image(systemName: "chevron.right")
					.font(.footnote.weight(.semibold))
					.foregroundStyle(.secondary)
					.rotationEffect(.degrees(isExpanded ? 90 : 0))
					.accessibilityHidden(true)
				InlineText(content: summary)
					.frame(maxWidth: .infinity, alignment: .leading)
			}
			.padding(.horizontal, 12)
			.padding(.vertical, 10)
			.frame(minHeight: 44)
			.contentShape(.rect)
			.onTapGesture(perform: toggle)
			.accessibilityElement(children: .combine)
			.accessibilityAddTraits(.isButton)
			.accessibilityValue(isExpanded ? "Expanded" : "Collapsed")
			.accessibilityAction(.default, toggle)
			if isExpanded {
				Divider()
				BlockList(blocks: content)
					.frame(maxWidth: .infinity, alignment: .leading)
					.padding(12)
			}
		}
		.fixedSize(horizontal: false, vertical: true)
		.clipShape(.rect(cornerRadius: 8))
		.overlay { RoundedRectangle(cornerRadius: 8).strokeBorder(.separator) }
	}

	private func toggle() {
		if let expandedDetails {
			expandedDetails.wrappedValue.formSymmetricDifference([index])
		} else {
			withAnimation { isExpandedLocally.toggle() }
		}
	}
}

private struct ListView: View {
	let items: [ListItem]
	@ScaledMetric private var digitWidth = 11.0

	private var markerWidth: Double {
		if items.contains(where: { $0.isChecked != nil }) {
			return digitWidth * 2
		}
		let digits = items.compactMap(\.number).map { String($0).count }.max() ?? 0
		return digitWidth * Double(digits) + digitWidth / 2
	}

	var body: some View {
		let markerWidth = markerWidth
		// A Grid would split the width evenly between the markers and the text, which wraps long items too early.
		VStack(alignment: .leading, spacing: 4) {
			ForEach(Array(items.enumerated()), id: \.offset) { _, item in
				HStack(alignment: .top, spacing: 6) {
					marker(item)
						.lineLimit(1)
						.fixedSize()
						.frame(minWidth: markerWidth, alignment: .trailing)
					BlockList(blocks: item.content)
				}
			}
		}
	}

	@ViewBuilder
	private func marker(_ item: ListItem) -> some View {
		if let isChecked = item.isChecked {
			Image(systemName: isChecked ? "checkmark.square.fill" : "square")
				.foregroundStyle(isChecked ? AnyShapeStyle(.tint) : AnyShapeStyle(.secondary))
				.accessibilityLabel(isChecked ? "Checked" : "Unchecked")
		} else if let number = item.number {
			Text("\(number).").monospacedDigit().foregroundStyle(.secondary)
		} else {
			Text("•").foregroundStyle(.secondary)
		}
	}
}

private struct TableView: View {
	let rows: [[TableCell]]

	var body: some View {
		ScrollView(.horizontal) {
			Grid(alignment: .leading, horizontalSpacing: 0, verticalSpacing: 0) {
				ForEach(Array(rows.enumerated()), id: \.offset) { index, row in
					if index > 0 {
						Divider().gridCellUnsizedAxes(.horizontal)
					}
					GridRow {
						ForEach(Array(row.enumerated()), id: \.offset) { _, cell in
							TableCellLayout(maxWidth: 240) { InlineText(content: cell.content) }
								.padding(.horizontal, 10)
								.padding(.vertical, 6)
						}
					}
				}
			}
			.clipShape(.rect(cornerRadius: 8))
			.overlay { RoundedRectangle(cornerRadius: 8).strokeBorder(.separator) }
		}
		.scrollIndicators(.hidden)
	}
}

/// Wraps text at the maximum width regardless of the available space.
///
/// A flexible frame with a fixed size would use the height that the text has without wrapping.
private struct TableCellLayout: Layout {
	let maxWidth: Double

	func sizeThatFits(proposal: ProposedViewSize, subviews: Subviews, cache: inout ()) -> CGSize {
		guard let content = subviews.first else { return .zero }
		let size = content.sizeThatFits(.unspecified)
		return size.width <= maxWidth ? size : content.sizeThatFits(ProposedViewSize(width: maxWidth, height: nil))
	}

	func placeSubviews(in bounds: CGRect, proposal: ProposedViewSize, subviews: Subviews, cache: inout ()) {
		subviews.first?.place(at: bounds.origin, proposal: ProposedViewSize(bounds.size))
	}
}

private struct CodeBlock: View {
	let tokens: [CodeToken]
	@Environment(Session.self) private var session
	@Environment(\.richTextOptions) private var options
	@Environment(\.colorScheme) private var colorScheme

	var body: some View {
		let theme = session.codeThemes.theme(
			session.preferences.string(.codeBlockTheme, roomID: options.roomID), colorScheme
		)
		let text = Text(Self.highlight(tokens, theme)).font(.callout.monospaced())
		Group {
			if session.preferences.bool(.codeBlockLineWrap, roomID: options.roomID) {
				text
					.padding(10)
					.frame(maxWidth: .infinity, alignment: .leading)
			} else {
				ScrollView(.horizontal) {
					text.fixedSize().padding(10)
				}
				.scrollBounceBehavior(.basedOnSize, axes: .horizontal)
			}
		}
		.background(theme?.base.backgroundColor.map(Color.init(rgb:)) ?? Color(uiColor: .secondarySystemBackground))
		.clipShape(.rect(cornerRadius: 8))
	}

	private static func highlight(_ tokens: [CodeToken], _ theme: CodeTheme?) -> AttributedString {
		tokens.reduce(into: AttributedString()) { output, token in
			var part = AttributedString(token.text)
			let style = theme?.style(for: token.kind)
			if let color = style?.color ?? theme?.base.color {
				part.foregroundColor = Color(rgb: color)
			}
			if let style {
				part.inlinePresentationIntent = [
					style.isBold ? .stronglyEmphasized : [], style.isItalic ? .emphasized : [],
				]
				part.underlineStyle = style.isUnderlined ? .single : nil
			}
			if let change = token.change {
				part.backgroundColor = .change(change)
				part.strikethroughStyle = change == .removed ? .single : nil
			}
			output += part
		}
	}
}

private struct InlineMediaView: View {
	let image: InlineImage
	@Environment(\.richTextOptions) private var options

	private var size: ImageSize { image.size ?? ImageSize(width: 320, height: 240) }

	var body: some View {
		if options.showsImages {
			RemoteImage(request: ImageRequest(uri: image.uri)) { _ in
				RoundedRectangle(cornerRadius: 8).fill(.quaternary)
			}
			.frame(maxWidth: size.width, maxHeight: size.height)
			.aspectRatio(size.width / size.height, contentMode: .fit)
			.accessibilityLabel(image.alt)
		} else {
			Text(image.alt)
		}
	}
}
