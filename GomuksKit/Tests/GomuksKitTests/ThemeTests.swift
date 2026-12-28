import Foundation
import Testing

@testable import GomuksKit

@MainActor
struct ThemeTests {
	@Test func parsesColors() {
		let json: JSONValue = ["light": "#0067D6", "dark": "#4ba3ff"]
		let colors = ThemeColors(json)
		#expect(colors == ThemeColors(light: RGBColor(0x0067d6), dark: RGBColor(0x4ba3ff)))
		#expect(colors.json == ["light": "#0067d6", "dark": "#4ba3ff"])
		#expect(ThemeColors().json == [:])
		#expect(ThemeColors(["light": ["gradient": []], "dark": "#000001"]) == ThemeColors(dark: RGBColor(1)))
	}

	@Test(arguments: ["", "#fff", "0067d6", "#0067dg", "#+067d6", "#0067d6ff", "default"])
	func ignoresInvalidColors(hex: String) {
		#expect(RGBColor(hex: hex) == nil)
	}

	@Test func clampsWideColors() {
		#expect(RGBColor(red: 1.2, green: -0.1, blue: 0.5) == RGBColor(0xff0080))
	}

	@Test func choosesForeground() {
		#expect(abs(RGBColor.white.contrast(with: .black) - 21) < 0.001)
		#expect(ThemeColors.defaultAccent.light.foreground == .white)
		#expect(ThemeColors.defaultAccent.dark.foreground == .white)
		#expect(RGBColor(0xf5c542).foreground == .black)
	}

	@Test func presetsAreReadable() {
		for background in ThemePreset.backgrounds.map(\.colors) + [ThemeColors(light: .white, dark: .black)] {
			for accent in ThemePreset.accents {
				#expect(accent.colors.light!.contrast(with: background.light!) >= 4.5, "\(accent.name)")
				#expect(accent.colors.dark!.contrast(with: background.dark!) >= 4.5, "\(accent.name)")
			}
		}
	}

	@Test func replacesInheritedColorsAsWhole() throws {
		let suite = "test-\(UUID().uuidString)"
		let defaults = try #require(UserDefaults(suiteName: suite))
		defer { defaults.removePersistentDomain(forName: suite) }
		let preferences = PreferenceStore(defaults: defaults)
		#expect(preferences.colors(.themeAccent) == ThemeColors())
		preferences.setAccount(["ios_theme_accent": ["light": "#111111", "dark": "#222222"]])
		preferences.setLocal(.themeAccent, ["dark": "#333333"], roomID: "!a")
		preferences.setLocal(.themeAccent, [:], roomID: "!b")
		preferences.setLocal(.themeAccent, "red", roomID: "!c")
		let account = ThemeColors(light: RGBColor(0x111111), dark: RGBColor(0x222222))
		#expect(preferences.colors(.themeAccent, roomID: "!a") == ThemeColors(dark: RGBColor(0x333333)))
		#expect(preferences.colors(.themeAccent, roomID: "!b") == ThemeColors())
		#expect(preferences.colors(.themeAccent, roomID: "!c") == account)
		#expect(preferences.colors(.themeAccent) == account)
		#expect(preferences.colors(.themeBackground, roomID: "!a") == ThemeColors())
	}
}
