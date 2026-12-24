import GomuksKit
import SwiftUI

/// Draws formulas as template images, which take the color of the text around them.
@MainActor
enum MathImage {
	struct Rendered {
		let image: UIImage
		let descent: Double
	}

	private final class Entry {
		let rendered: Rendered?
		init(_ rendered: Rendered?) { self.rendered = rendered }
	}

	private static let cache = {
		let cache = NSCache<NSString, Entry>()
		cache.countLimit = 200
		return cache
	}()

	/// Returns nil if the formula isn't supported.
	static func render(_ source: String, isBlock: Bool, size: Double) -> Rendered? {
		let key = "\(isBlock) \(size) \(source)" as NSString
		if let cached = cache.object(forKey: key) {
			return cached.rendered
		}
		let rendered = MathFormula(source, isBlock: isBlock, size: size).map(draw)
		cache.setObject(Entry(rendered), forKey: key)
		return rendered
	}

	private static func draw(_ formula: MathFormula) -> Rendered {
		// Glyphs can extend slightly outside their bounds.
		let padding = 1.0
		let descent = (formula.descent + padding).rounded(.up)
		let size = CGSize(
			width: (formula.width + padding * 2).rounded(.up), height: (formula.ascent + padding).rounded(.up) + descent
		)
		let image = UIGraphicsImageRenderer(size: size).image { context in
			context.cgContext.translateBy(x: 0, y: size.height)
			context.cgContext.scaleBy(x: 1, y: -1)
			formula.draw(in: context.cgContext, at: CGPoint(x: padding, y: descent))
		}
		return Rendered(image: image.withRenderingMode(.alwaysTemplate), descent: descent)
	}
}

struct MathBlock: View {
	let source: String
	@ScaledMetric(relativeTo: .body) private var fontSize = 19.0

	var body: some View {
		ScrollView(.horizontal) {
			if let rendered = MathImage.render(source, isBlock: true, size: fontSize) {
				Image(uiImage: rendered.image).accessibilityLabel(source)
			} else {
				Text(source).font(.body.monospaced())
			}
		}
		.scrollIndicators(.hidden)
		.scrollBounceBehavior(.basedOnSize, axes: .horizontal)
	}
}
