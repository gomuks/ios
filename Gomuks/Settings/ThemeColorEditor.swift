import GomuksKit
import SwiftUI

struct ThemeColorEditor: View {
	private struct Draft: Equatable {
		let value: JSONValue?
	}

	let preference: Preference
	let level: PreferenceLevel
	let roomID: String?

	@Environment(Session.self) private var session
	/// The latest change, which is kept after saving because account data is only updated after the next sync.
	@State private var draft: Draft?
	@State private var savedDraft: Draft?
	@ScaledMetric(relativeTo: .caption) private var swatchWidth = 72.0

	private var preferences: PreferenceStore { session.preferences }
	private var isAccent: Bool { preference == .themeAccent }

	private var value: JSONValue? {
		draft.map(\.value) ?? preferences.value(preference, at: level, roomID: roomID)
	}

	private var colors: ThemeColors {
		ThemeColors(value ?? preferences.inherited(preference, at: level, roomID: roomID))
	}

	private func otherColors(_ other: Preference) -> ThemeColors {
		ThemeColors(
			preferences.value(other, at: level, roomID: roomID) ?? preferences.inherited(other, at: level, roomID: roomID)
		)
	}

	private var accent: ThemeColors { isAccent ? colors : otherColors(.themeAccent) }
	private var background: ThemeColors { isAccent ? otherColors(.themeBackground) : colors }

	var body: some View {
		List {
			Section {
				ViewThatFits(in: .horizontal) {
					HStack(spacing: 0) { previews }
					VStack(spacing: 0) { previews }
				}
				.listRowInsets(EdgeInsets())
			} footer: {
				Text(preference.explanation)
			}
			Section("Presets") {
				LazyVGrid(columns: [GridItem(.adaptive(minimum: swatchWidth), alignment: .top)], spacing: 16) {
					swatch("Default", ThemeColors())
					ForEach(isAccent ? ThemePreset.accents : ThemePreset.backgrounds) { swatch($0.name, $0.colors) }
				}
				.padding(.vertical, 8)
			}
			Section {
				picker("Light mode", isDark: false)
				picker("Dark mode", isDark: true)
			} header: {
				Text("Custom")
			} footer: {
				VStack(alignment: .leading, spacing: 4) {
					if !isReadable(isDark: false) {
						warning("light")
					}
					if !isReadable(isDark: true) {
						warning("dark")
					}
				}
			}
			if value != nil {
				Section {
					Button("Use inherited value", systemImage: "arrow.uturn.backward") { draft = Draft(value: nil) }
				}
			}
		}
		.navigationTitle(preference.title)
		.modifier(ThemeColorsModifier(accent: accent, background: ThemeColors()))
		// The color picker sends new colors continuously while dragging.
		.task(id: draft) {
			try? await Task.sleep(for: .milliseconds(500))
			if !Task.isCancelled {
				save()
			}
		}
		.onDisappear(perform: save)
	}

	private func save() {
		guard let draft, draft != savedDraft else {
			return
		}
		savedDraft = draft
		session.perform {
			do {
				try await session.client.setPreference(preference, draft.value, at: level, roomID: roomID)
			} catch {
				if self.draft == draft {
					self.draft = nil
				}
				savedDraft = nil
				throw error
			}
		}
	}

	@ViewBuilder
	private var previews: some View {
		let usesBubbles = preferences.bool(.messageBubbles, roomID: roomID)
		ForEach([ColorScheme.light, .dark], id: \.self) { scheme in
			ThemePreview(usesBubbles: usesBubbles)
				.modifier(ThemeColorsModifier(accent: accent, background: background))
				.environment(\.colorScheme, scheme)
		}
	}

	private func swatch(_ name: String, _ preset: ThemeColors) -> some View {
		let isSelected = colors == preset
		return Button { draft = Draft(value: preset.json) } label: {
			VStack(spacing: 6) {
				HStack(spacing: 0) {
					color(preset, isDark: false)
					color(preset, isDark: true)
				}
				.frame(width: 44, height: 44)
				.clipShape(.circle)
				.overlay { Circle().strokeBorder(.separator) }
				.padding(4)
				.overlay { Circle().strokeBorder(isSelected ? AnyShapeStyle(.primary) : AnyShapeStyle(.clear), lineWidth: 2) }
				Text(name).font(.caption).fontWeight(isSelected ? .semibold : .regular)
			}
			.frame(maxWidth: .infinity)
			.contentShape(.rect)
		}
		.buttonStyle(.plain)
		.accessibilityLabel(name)
		.accessibilityAddTraits(isSelected ? .isSelected : [])
	}

	private func picker(_ title: String, isDark: Bool) -> some View {
		ColorPicker(title, selection: Binding {
			color(colors, isDark: isDark)
		} set: { color in
			var colors = colors
			let other = rgb(colors, isDark: !isDark)
			let components = UIColor(color).rgbComponents
			colors[isDark: isDark] = RGBColor(red: components.red, green: components.green, blue: components.blue)
			colors[isDark: !isDark] = other
			draft = Draft(value: colors.json)
		}, supportsOpacity: false)
	}

	private func color(_ colors: ThemeColors, isDark: Bool) -> Color {
		Color(rgb: rgb(colors, isDark: isDark).value)
	}

	private func rgb(_ colors: ThemeColors, isDark: Bool) -> RGBColor {
		if let color = colors[isDark: isDark] {
			color
		} else if isAccent {
			isDark ? ThemeColors.defaultAccent.dark : ThemeColors.defaultAccent.light
		} else {
			isDark ? .black : .white
		}
	}

	private func isReadable(isDark: Bool) -> Bool {
		let text = isDark ? RGBColor.white : .black
		let background = background[isDark: isDark] ?? (isDark ? .black : .white)
		let accent = accent[isDark: isDark] ?? (isDark ? ThemeColors.defaultAccent.dark : ThemeColors.defaultAccent.light)
		return accent.contrast(with: background) >= 3 && text.contrast(with: background) >= 7
	}

	private func warning(_ mode: String) -> some View {
		Label("Text may be hard to read in \(mode) mode.", systemImage: "exclamationmark.triangle.fill")
			.foregroundStyle(.orange)
	}
}

/// A few example messages in the current theme.
private struct ThemePreview: View {
	let usesBubbles: Bool
	@Environment(\.theme) private var theme
	@Environment(\.colorScheme) private var colorScheme

	var body: some View {
		VStack(alignment: .leading, spacing: 10) {
			message("Alice", "How does this look?", isOwn: false)
			message("You", "Great, like [this link](https://example.com)", isOwn: true)
			Image(systemName: "arrow.up")
				.font(.footnote.bold())
				.foregroundStyle(theme.onAccent)
				.frame(width: 28, height: 28)
				.background(.tint, in: .circle)
				.frame(maxWidth: .infinity, alignment: .trailing)
		}
		.font(.subheadline)
		.padding(12)
		.frame(minWidth: 160, maxWidth: .infinity, maxHeight: .infinity, alignment: .top)
		// The system background would be lighter than in the timeline, as this is inside a sheet.
		.background(theme.background ?? (colorScheme == .dark ? .black : .white))
		.allowsHitTesting(false)
		.accessibilityHidden(true)
	}

	@ViewBuilder
	private func message(_ sender: String, _ text: LocalizedStringKey, isOwn: Bool) -> some View {
		if usesBubbles {
			Text(text)
				.foregroundStyle(Color.primary)
				.modifier(MessageBubble(isOwn: isOwn, isFirst: true))
				.frame(maxWidth: .infinity, alignment: isOwn ? .trailing : .leading)
		} else {
			VStack(alignment: .leading, spacing: 2) {
				Text(sender).fontWeight(.semibold).foregroundStyle(Color.sender(sender))
				Text(text).foregroundStyle(Color.primary)
			}
		}
	}
}

private extension UIColor {
	var rgbComponents: (red: Double, green: Double, blue: Double) {
		var red: CGFloat = 0, green: CGFloat = 0, blue: CGFloat = 0
		getRed(&red, green: &green, blue: &blue, alpha: nil)
		return (red, green, blue)
	}
}
