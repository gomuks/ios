import SwiftUI

/// A plain icon button whose entire frame can be tapped.
///
/// Applying the frame outside the button doesn't enlarge the button itself, and iOS 26 ignores all taps on
/// such buttons when they're inside interactive glass.
struct IconButtonStyle: ButtonStyle {
	let width: Double
	let height: Double

	func makeBody(configuration: Configuration) -> some View {
		configuration.label
			.labelStyle(.iconOnly)
			.frame(width: width, height: height)
			.contentShape(.rect)
			.opacity(configuration.isPressed ? 0.5 : 1)
	}
}

extension ButtonStyle where Self == IconButtonStyle {
	static func icon(width: Double, height: Double) -> Self {
		Self(width: width, height: height)
	}
}
