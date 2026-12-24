import CoreText
import Foundation

/// A positioned part of a formula. The origin is at the start of the baseline, and Y coordinates go up.
struct MathBox {
	enum Item {
		case glyph(CGGlyph, scale: Double, CGPoint)
		case rule(CGRect)
		/// Text that isn't in the math font.
		case line(CTLine, CGPoint)
		case stroke(from: CGPoint, to: CGPoint, width: Double)

		func moved(_ x: Double, _ y: Double) -> Item {
			func move(_ point: CGPoint) -> CGPoint { CGPoint(x: point.x + x, y: point.y + y) }
			return switch self {
			case .glyph(let glyph, let scale, let point): .glyph(glyph, scale: scale, move(point))
			case .rule(let rect): .rule(rect.offsetBy(dx: x, dy: y))
			case .line(let line, let point): .line(line, move(point))
			case .stroke(let start, let end, let width): .stroke(from: move(start), to: move(end), width: width)
			}
		}
	}

	var width = 0.0
	var ascent = 0.0
	var descent = 0.0
	/// How far the top of the last glyph goes past the width.
	var italicCorrection = 0.0
	/// Where to center an accent, if it's not in the middle.
	var accentPosition: Double?
	/// The baselines of scripts depend on the height only if the base isn't a single character.
	var isCharacter = false
	var items: [Item] = []

	var height: Double { ascent + descent }

	mutating func add(_ box: MathBox, x: Double, y: Double = 0) {
		items += box.items.map { $0.moved(x, y) }
		width = max(width, x + box.width)
		ascent = max(ascent, box.ascent + y)
		descent = max(descent, box.descent - y)
	}

	mutating func append(_ box: MathBox) {
		add(box, x: width)
		italicCorrection = box.italicCorrection
	}

	mutating func addRule(x: Double, y: Double, width: Double, thickness: Double) {
		var box = MathBox()
		box.width = width
		box.ascent = thickness
		box.items = [.rule(CGRect(x: 0, y: 0, width: width, height: thickness))]
		add(box, x: x, y: y)
	}

	func centered(in width: Double) -> MathBox {
		var output = MathBox()
		output.add(self, x: max(0, (width - self.width) / 2))
		output.width = max(width, self.width)
		return output
	}
}
