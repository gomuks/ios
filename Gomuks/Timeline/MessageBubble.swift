import SwiftUI

struct MessageBubble: ViewModifier {
	let isOwn: Bool
	/// Whether this is the first message of a group from the same sender.
	let isFirst: Bool

	/// The space left empty on the opposite side of the bubble.
	static let minGap = 44.0
	static let maxWidth = 560.0
	private static let cornerRadius = 18.0, senderCornerRadius = 5.0

	@Environment(\.colorScheme) private var colorScheme

	func body(content: Content) -> some View {
		content
			.environment(\.isInBubble, true)
			.padding(.horizontal, 12)
			.padding(.vertical, 8)
			.background(background, in: .rect(
				topLeadingRadius: isFirst && !isOwn ? Self.senderCornerRadius : Self.cornerRadius,
				bottomLeadingRadius: Self.cornerRadius, bottomTrailingRadius: Self.cornerRadius,
				topTrailingRadius: isFirst && isOwn ? Self.senderCornerRadius : Self.cornerRadius
			))
	}

	/// Own messages only have a light tint, so that links, mentions and code are readable in the same colors as elsewhere.
	private var background: AnyShapeStyle {
		isOwn ? AnyShapeStyle(.tint.opacity(colorScheme == .dark ? 0.25 : 0.15)) : AnyShapeStyle(.fill.tertiary)
	}
}

/// The background of content like files and polls, which isn't needed inside a bubble.
struct MessageCard: ViewModifier {
	let fill: AnyShapeStyle
	var insets = EdgeInsets(top: 10, leading: 10, bottom: 10, trailing: 16)
	let cornerRadius: Double

	@Environment(\.isInBubble) private var isInBubble

	func body(content: Content) -> some View {
		content
			.padding(isInBubble ? EdgeInsets() : insets)
			.background(isInBubble ? AnyShapeStyle(.clear) : fill, in: .rect(cornerRadius: cornerRadius))
	}
}

extension EnvironmentValues {
	@Entry var isInBubble = false
}
