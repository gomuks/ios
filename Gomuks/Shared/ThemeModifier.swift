import GomuksKit
import SwiftUI

struct Theme: Equatable {
	/// `Color.accentColor` is always the default color, so use this or the tint instead.
	let accent: Color
	/// The color of content on top of the accent color.
	let onAccent: Color
	/// Only set inside timelines.
	let background: Color?

	init(accent: ThemeColors = ThemeColors(), background: ThemeColors = ThemeColors(), isDark: Bool) {
		let defaultAccent = ThemeColors.defaultAccent
		let accent = accent[isDark: isDark] ?? (isDark ? defaultAccent.dark : defaultAccent.light)
		self.accent = Color(rgb: accent.value)
		onAccent = Color(rgb: accent.foreground.value)
		self.background = background[isDark: isDark].map { Color(rgb: $0.value) }
	}
}

extension EnvironmentValues {
	@Entry var theme = Theme(isDark: false)
}

/// Applies the colors from the preferences of a room, or the global ones if the room ID is nil.
///
/// Has to be added separately to everything that doesn't inherit the environment, like timeline rows and pushed views.
struct Themed: ViewModifier {
	var roomID: String?
	var isTimeline = false
	@Environment(Session.self) private var session

	func body(content: Content) -> some View {
		content.modifier(ThemeColorsModifier(
			accent: session.preferences.colors(.themeAccent, roomID: roomID),
			background: isTimeline ? session.preferences.colors(.themeBackground, roomID: roomID) : ThemeColors()
		))
	}
}

struct ThemeColorsModifier: ViewModifier {
	let accent: ThemeColors
	let background: ThemeColors
	@Environment(\.colorScheme) private var colorScheme

	func body(content: Content) -> some View {
		let theme = Theme(accent: accent, background: background, isDark: colorScheme == .dark)
		content.tint(theme.accent).environment(\.theme, theme)
	}
}

struct TimelineBackground: View {
	@Environment(\.theme) private var theme

	var body: some View {
		(theme.background ?? .clear).ignoresSafeArea()
	}
}

/// Sets the tint of alerts and other things that the system displays outside of the view hierarchy of the app.
struct WindowTint: UIViewRepresentable {
	let colors: ThemeColors

	func makeUIView(context: Context) -> TintView { TintView() }

	func updateUIView(_ view: TintView, context: Context) {
		let fallback = ThemeColors.defaultAccent
		let light = (colors.light ?? fallback.light).value, dark = (colors.dark ?? fallback.dark).value
		view.color = UIColor { UIColor(rgb: $0.userInterfaceStyle == .dark ? dark : light) }
	}

	final class TintView: UIView {
		var color: UIColor? {
			didSet { window?.tintColor = color }
		}

		override func didMoveToWindow() {
			super.didMoveToWindow()
			window?.tintColor = color
		}
	}
}
