import Foundation

/// A pair of colors for light and dark mode, where nil means the default color of the app.
public struct ThemeColors: Sendable, Hashable {
	public static let defaultAccent = (light: RGBColor(0x008a2e), dark: RGBColor(0x00c853))

	public var light: RGBColor?
	public var dark: RGBColor?

	public init(light: RGBColor? = nil, dark: RGBColor? = nil) {
		self.light = light
		self.dark = dark
	}

	/// Values that aren't understood are treated as missing, as newer versions may support something else than colors.
	public init(_ json: JSONValue) {
		self.init(
			light: json["light"]?.string.flatMap(RGBColor.init(hex:)), dark: json["dark"]?.string.flatMap(RGBColor.init(hex:))
		)
	}

	public var json: JSONValue {
		JSONValue.object([:]).setting("light", light.map { .string($0.hex) }).setting("dark", dark.map { .string($0.hex) })
	}

	public subscript(isDark isDark: Bool) -> RGBColor? {
		get { isDark ? dark : light }
		set {
			if isDark {
				dark = newValue
			} else {
				light = newValue
			}
		}
	}
}

public struct RGBColor: Sendable, Hashable {
	public static let black = RGBColor(0x000000), white = RGBColor(0xffffff)

	public let value: UInt32

	public init(_ value: UInt32) {
		self.value = value
	}

	/// Clamps components outside of sRGB, which color pickers can return on wide color displays.
	public init(red: Double, green: Double, blue: Double) {
		value = [red, green, blue].reduce(0) { $0 << 8 | UInt32((min(max($1, 0), 1) * 255).rounded()) }
	}

	public init?(hex: String) {
		guard hex.utf8.count == 7, hex.hasPrefix("#"), hex.dropFirst().allSatisfy(\.isHexDigit),
			let value = UInt32(hex.dropFirst(), radix: 16)
		else {
			return nil
		}
		self.value = value
	}

	public var hex: String { String(format: "#%06x", value) }

	/// The contrast ratio defined by WCAG, from 1 to 21.
	public func contrast(with other: RGBColor) -> Double {
		let (a, b) = (luminance, other.luminance)
		return (max(a, b) + 0.05) / (min(a, b) + 0.05)
	}

	private var luminance: Double {
		func linear(_ shift: UInt32) -> Double {
			let component = Double(value >> shift & 0xff) / 255
			return component <= 0.04045 ? component / 12.92 : pow((component + 0.055) / 1.055, 2.4)
		}
		return 0.2126 * linear(16) + 0.7152 * linear(8) + 0.0722 * linear(0)
	}

	/// The color for text and icons on top of this color. White is preferred even if black has a slightly better contrast,
	/// like in system controls.
	public var foreground: RGBColor { contrast(with: .white) >= 2 ? .white : .black }
}

public struct ThemePreset: Sendable, Identifiable {
	public let name: String
	public let colors: ThemeColors

	public var id: String { name }

	private init(_ name: String, _ light: UInt32, _ dark: UInt32) {
		self.name = name
		colors = ThemeColors(light: RGBColor(light), dark: RGBColor(dark))
	}

	public static let accents = [
		ThemePreset("Teal", 0x00786f, 0x2dd4c4),
		ThemePreset("Cyan", 0x007394, 0x3cc8f0),
		ThemePreset("Blue", 0x0067d6, 0x4ba3ff),
		ThemePreset("Indigo", 0x4b4fd1, 0x8c93ff),
		ThemePreset("Purple", 0x7a3fd0, 0xb18cff),
		ThemePreset("Magenta", 0xa832a8, 0xe07ee0),
		ThemePreset("Pink", 0xc92c74, 0xff7eb0),
		ThemePreset("Red", 0xc8322f, 0xff6f69),
		ThemePreset("Orange", 0xb04f00, 0xff9f43),
		ThemePreset("Yellow", 0x856600, 0xf5c542),
		ThemePreset("Lime", 0x4a780e, 0xa3d93f),
		ThemePreset("Brown", 0x835c3b, 0xc9a27f),
		ThemePreset("Graphite", 0x5b6470, 0xa7b0bd),
	]

	public static let backgrounds = [
		ThemePreset("Warm", 0xf7f2e8, 0x17130d),
		ThemePreset("Rose", 0xfbf0f1, 0x1a1013),
		ThemePreset("Green", 0xeef6ef, 0x0d1610),
		ThemePreset("Cool", 0xecf3fa, 0x0c131c),
		ThemePreset("Lavender", 0xf3f0fa, 0x13101c),
		ThemePreset("Gray", 0xf0f0f2, 0x1c1c1e),
	]
}
