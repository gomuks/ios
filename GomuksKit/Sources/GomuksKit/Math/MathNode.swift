/// Determines the spacing around a part of a formula.
enum MathClass: Int, Sendable {
	case ordinary, `operator`, binary, relation, opening, closing, punctuation, inner
}

enum MathStyle: Int, Comparable, Sendable {
	case display, text, script, scriptScript

	static func < (lhs: Self, rhs: Self) -> Bool { lhs.rawValue < rhs.rawValue }

	var script: MathStyle { self >= .script ? .scriptScript : .script }
	var fraction: MathStyle { self == .display ? .text : script }
}

enum MathAlphabet: Sendable {
	case automatic, upright, bold, italic, boldItalic, blackboard, calligraphic, fraktur, sans, monospace
}

struct MathTable: Equatable, Sendable {
	enum Alignment: Sendable {
		case left, center, right
	}

	var rows: [[MathNode]]
	var alignments: [Alignment]
	/// The space between columns in ems. The last value is repeated.
	var columnSpacing: [Double] = [1]
	var style = MathStyle.text
}

indirect enum MathNode: Equatable, Sendable {
	case symbol(String, MathClass)
	case text(String, MathAlphabet)
	/// A named operator like sin or lim.
	case function(String, hasLimits: Bool)
	case largeOperator(String, hasLimits: Bool)
	case row([MathNode])
	case fraction(MathNode, MathNode, hasRule: Bool, style: MathStyle?)
	case radical(MathNode, degree: MathNode?)
	case scripts(MathNode, sub: MathNode?, sup: MathNode?)
	/// Parts separated by delimiters. There's always one more delimiter than parts.
	case delimited([MathNode], delimiters: [String])
	case sizedDelimiter(String, scale: Double, MathClass)
	case accent(String, MathNode, isWide: Bool)
	/// A stretched symbol above or below the content, such as an overbrace.
	case stretched(String, MathNode, isAbove: Bool)
	case arrow(String, above: MathNode?, below: MathNode?)
	case line(MathNode, isAbove: Bool)
	case boxed(MathNode)
	case stack(MathNode, above: MathNode?, below: MathNode?)
	case table(MathTable)
	case space(Double)
	case phantom(MathNode, hasWidth: Bool, hasHeight: Bool)
	case styled(MathStyle, MathNode)
	case classified(MathClass, MathNode)
	case negated(MathNode)
}
