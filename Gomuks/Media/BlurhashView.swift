import GomuksKit
import SwiftUI

struct BlurhashView: View {
	let hash: String?

	private static let cache = NSCache<NSString, UIImage>()

	var body: some View {
		if let image = hash.flatMap(Self.image) {
			Image(uiImage: image).resizable().interpolation(.high)
		} else {
			Rectangle().fill(.fill.tertiary)
		}
	}

	private static func image(_ hash: String) -> UIImage? {
		if let cached = cache.object(forKey: hash as NSString) {
			return cached
		}
		let size = 32
		guard let pixels = Blurhash(hash)?.pixels(width: size, height: size),
			let provider = CGDataProvider(data: Data(pixels) as CFData),
			let image = CGImage(
				width: size, height: size, bitsPerComponent: 8, bitsPerPixel: 32, bytesPerRow: size * 4,
				space: CGColorSpace(name: CGColorSpace.sRGB) ?? CGColorSpaceCreateDeviceRGB(),
				bitmapInfo: CGBitmapInfo(rawValue: CGImageAlphaInfo.noneSkipLast.rawValue), provider: provider,
				decode: nil, shouldInterpolate: true, intent: .defaultIntent
			)
		else {
			return nil
		}
		let result = UIImage(cgImage: image)
		cache.setObject(result, forKey: hash as NSString)
		return result
	}
}
