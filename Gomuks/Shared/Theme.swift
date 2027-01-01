import GomuksKit
import SwiftUI

extension UIColor {
	convenience init(rgb: UInt32) {
		self.init(
			red: Double(rgb >> 16 & 0xff) / 255, green: Double(rgb >> 8 & 0xff) / 255, blue: Double(rgb & 0xff) / 255,
			alpha: 1
		)
	}

	/// The system can resolve colors on any thread, so the closure must not be created in a main actor isolated context.
	convenience init(light: UInt32, dark: UInt32) {
		self.init { UIColor(rgb: $0.userInterfaceStyle == .dark ? dark : light) }
	}
}

extension Color {
	init(rgb: UInt32) {
		self.init(uiColor: UIColor(rgb: rgb))
	}

	init(light: UInt32, dark: UInt32) {
		self.init(uiColor: UIColor(light: light, dark: dark))
	}

	private static let senderColors: [Color] = [
		Color(light: 0xa4041d, dark: 0xff877c),
		Color(light: 0x9b2200, dark: 0xf6913d),
		Color(light: 0x803f00, dark: 0xdb9f00),
		Color(light: 0x005f00, dark: 0x56c02c),
		Color(light: 0x005c45, dark: 0x1fc090),
		Color(light: 0x00548c, dark: 0x21bacd),
		Color(light: 0x064ab1, dark: 0x7aacf4),
		Color(light: 0x5d26cd, dark: 0xad9cfe),
		Color(light: 0x822198, dark: 0xd991de),
		Color(light: 0x9f0850, dark: 0xfe84a2),
	]

	static func change(_ change: TextChange) -> Color {
		(change == .inserted ? Color.green : .red).opacity(0.25)
	}

	static func sender(_ userID: String) -> Color {
		senderColors[MatrixID.colorIndex(userID) % senderColors.count]
	}
}

extension Animation {
	static let detailsDuration = 0.35
	static let details = spring(duration: detailsDuration, bounce: 0)
	static let jumpDuration = 0.35
	static let keyboardDuration = 0.267
	/// Matches the system keyboard, so that the composer can grow and shrink while the keyboard is moving.
	static let keyboard = spring(duration: keyboardDuration, bounce: 0)
}
