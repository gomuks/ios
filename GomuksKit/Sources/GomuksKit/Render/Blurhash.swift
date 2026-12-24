import Foundation

public struct Blurhash: Sendable {
	private let columns: Int
	private let rows: Int
	private let components: [SIMD3<Float>]

	private static let digits: [UInt8: Int] = Dictionary(uniqueKeysWithValues:
		"0123456789ABCDEFGHIJKLMNOPQRSTUVWXYZabcdefghijklmnopqrstuvwxyz#$%*+,-.:;=?@[]^_{|}~".utf8
			.enumerated().map { ($0.element, $0.offset) }
	)

	public init?(_ hash: String) {
		let values = hash.utf8.compactMap { Self.digits[$0] }
		guard values.count == hash.utf8.count, values.count >= 6 else {
			return nil
		}
		func decode(_ range: Range<Int>) -> Int { values[range].reduce(0) { $0 * 83 + $1 } }
		columns = values[0] % 9 + 1
		rows = values[0] / 9 + 1
		guard values.count == 4 + 2 * columns * rows else {
			return nil
		}
		let maximum = Float(values[1] + 1) / 166
		let average = decode(2..<6)
		components = [SIMD3(
			Self.toLinear(average >> 16 & 255), Self.toLinear(average >> 8 & 255), Self.toLinear(average & 255)
		)] + (1..<(columns * rows)).map { index in
			let value = decode((4 + index * 2)..<(6 + index * 2))
			func component(_ digit: Int) -> Float {
				let normalized = Float(digit - 9) / 9
				return normalized * abs(normalized) * maximum
			}
			return SIMD3(component(value / 361), component(value / 19 % 19), component(value % 19))
		}
	}

	/// Returns the pixels of the decoded image as RGBX bytes.
	public func pixels(width: Int, height: Int) -> [UInt8] {
		var output = [UInt8](repeating: 255, count: width * height * 4)
		for y in 0..<height {
			for x in 0..<width {
				var color = SIMD3<Float>()
				for row in 0..<rows {
					for column in 0..<columns {
						let basis = cos(.pi * Float(x * column) / Float(width)) * cos(.pi * Float(y * row) / Float(height))
						color += components[row * columns + column] * basis
					}
				}
				for channel in 0..<3 {
					output[(y * width + x) * 4 + channel] = Self.toSRGB(color[channel])
				}
			}
		}
		return output
	}

	private static func toLinear(_ value: Int) -> Float {
		let value = Float(value) / 255
		return value <= 0.04045 ? value / 12.92 : pow((value + 0.055) / 1.055, 2.4)
	}

	private static func toSRGB(_ value: Float) -> UInt8 {
		let value = min(max(value, 0), 1)
		return UInt8((value <= 0.0031308 ? value * 12.92 : 1.055 * pow(value, 1 / 2.4) - 0.055) * 255 + 0.5)
	}
}
