import SwiftUI

extension View {
	/// Blurs potentially abusive content until it's tapped.
	func blurred(_ isBlurred: Bool, revealLabel: LocalizedStringKey) -> some View {
		modifier(BlurredContent(isBlurred: isBlurred, revealLabel: revealLabel))
	}
}

private struct BlurredContent: ViewModifier {
	let isBlurred: Bool
	let revealLabel: LocalizedStringKey
	@State private var isRevealed = false

	private var isHidden: Bool { isBlurred && !isRevealed }

	func body(content: Content) -> some View {
		content
			.blur(radius: isHidden ? 10 : 0)
			.allowsHitTesting(!isHidden)
			.accessibilityHidden(isHidden)
			.overlay {
				if isHidden {
					Button {
						withAnimation { isRevealed = true }
					} label: {
						Color.clear.contentShape(.rect)
					}
					.buttonStyle(.plain)
					.accessibilityLabel(revealLabel)
				}
			}
	}
}
