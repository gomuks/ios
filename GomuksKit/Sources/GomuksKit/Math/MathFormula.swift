import CoreText
import Foundation

/// A LaTeX formula that's ready to be drawn.
public struct MathFormula: @unchecked Sendable {
	public let width: Double
	public let ascent: Double
	public let descent: Double
	private let box: MathBox
	private let font: MathFont
	private let scale: Double

	public var height: Double { ascent + descent }

	private static let maxSize = 5000.0

	/// Returns nil if the source has unsupported commands or other errors.
	public init?(_ source: String, isBlock: Bool, size: Double) {
		guard let font = MathFont.shared, let node = try? LaTeXParser.parse(source) else {
			return nil
		}
		box = MathTypesetter(font: font).layout(node, isBlock ? .display : .text)
		self.font = font
		scale = size / font.unitsPerEm
		width = (box.width + max(0, box.italicCorrection)) * scale
		ascent = box.ascent * scale
		descent = box.descent * scale
		guard width > 0, width <= Self.maxSize, height > 0, height <= Self.maxSize else {
			return nil
		}
	}

	/// - Parameter origin: The start of the baseline in a context where Y coordinates go up.
	public func draw(in context: CGContext, at origin: CGPoint) {
		context.saveGState()
		defer { context.restoreGState() }
		context.translateBy(x: origin.x, y: origin.y)
		context.scaleBy(x: scale, y: scale)
		for item in box.items {
			context.textMatrix = .identity
			context.textPosition = .zero
			switch item {
			case .glyph(let glyph, let scale, let point):
				CTFontDrawGlyphs(font.ctFont(size: font.unitsPerEm * scale), [glyph], [point], 1, context)
			case .rule(let rect):
				context.fill(rect)
			case .line(let line, let point):
				context.textPosition = point
				CTLineDraw(line, context)
			case .stroke(let start, let end, let width):
				context.setLineWidth(width)
				context.strokeLineSegments(between: [start, end])
			}
		}
	}
}
