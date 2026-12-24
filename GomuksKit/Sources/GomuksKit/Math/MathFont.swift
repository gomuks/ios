import CoreText
import Foundation

/// Reads the typesetting parameters from the font that's included in the system.
final class MathFont: @unchecked Sendable {
	enum Constant: Int {
		case axisHeight = 1
		case accentBaseHeight
		case subscriptShiftDown = 4
		case subscriptTopMax, subscriptBaselineDropMin
		case superscriptShiftUp
		case superscriptBottomMin = 9
		case superscriptBaselineDropMax, subSuperscriptGapMin
		case spaceAfterScript = 13
		case upperLimitGapMin, upperLimitBaselineRiseMin, lowerLimitGapMin, lowerLimitBaselineDropMin
		case stackTopShiftUp, stackTopDisplayStyleShiftUp, stackBottomShiftDown, stackBottomDisplayStyleShiftDown
		case stackGapMin, stackDisplayStyleGapMin
		case fractionNumeratorShiftUp = 28
		case fractionNumeratorDisplayStyleShiftUp, fractionDenominatorShiftDown, fractionDenominatorDisplayStyleShiftDown
		case fractionNumeratorGapMin, fractionNumeratorDisplayStyleGapMin, fractionRuleThickness
		case fractionDenominatorGapMin, fractionDenominatorDisplayStyleGapMin
		case overbarVerticalGap = 39
		case overbarRuleThickness
		case radicalVerticalGap = 45
		case radicalDisplayStyleVerticalGap, radicalRuleThickness, radicalExtraAscender
		case radicalKernBeforeDegree, radicalKernAfterDegree
	}

	struct Part {
		let glyph: CGGlyph
		let startConnector: Double
		let endConnector: Double
		let advance: Double
		let isExtender: Bool
	}

	static let shared = MathFont(name: "STIXTwoMath-Regular") ?? MathFont(name: "STIXTwoMath")

	/// All measurements are in font units, which is why the font is loaded with one point per unit.
	private let font: CTFont
	private let table: Data
	let unitsPerEm: Double
	let minConnectorOverlap: Double
	private let variantsOffset: Int
	private let italicCorrections: [CGGlyph: Double]
	private let accentPositions: [CGGlyph: Double]

	private init?(name: String) {
		let font = CTFontCreateWithName(name as CFString, 1000, nil)
		guard (CTFontCopyFamilyName(font) as String).contains("STIX Two Math"),
			let table = CTFontCopyTable(font, CTFontTableTag(kCTFontTableMATH), []) as Data?, table.count > 10
		else {
			return nil
		}
		unitsPerEm = Double(CTFontGetUnitsPerEm(font))
		self.font = CTFontCreateWithName(name as CFString, unitsPerEm, nil)
		self.table = table
		variantsOffset = table.uint16(8)
		minConnectorOverlap = Double(table.uint16(variantsOffset))
		let glyphInfo = table.uint16(6)
		func values(_ offset: Int) -> [CGGlyph: Double] {
			let start = glyphInfo + table.uint16(glyphInfo + offset)
			let glyphs = table.coverage(start + table.uint16(start))
			return Dictionary(glyphs.enumerated().map { ($1, Double(table.int16(start + 4 + $0 * 4))) }) { first, _ in first }
		}
		italicCorrections = values(0)
		accentPositions = values(2)
	}

	func ctFont(size: Double) -> CTFont {
		CTFontCreateCopyWithAttributes(font, size, nil, nil)
	}

	func constant(_ constant: Constant) -> Double {
		Double(table.int16(table.uint16(4) + 8 + constant.rawValue * 4))
	}

	var displayOperatorMinHeight: Double { Double(table.uint16(table.uint16(4) + 6)) }

	func scale(_ style: MathStyle) -> Double {
		switch style {
		case .display, .text: 1
		case .script: Double(table.int16(table.uint16(4))) / 100
		case .scriptScript: Double(table.int16(table.uint16(4) + 2)) / 100
		}
	}

	func glyphs(_ text: String) -> [CGGlyph]? {
		let characters = Array(text.utf16)
		var glyphs = [CGGlyph](repeating: 0, count: characters.count)
		guard CTFontGetGlyphsForCharacters(font, characters, &glyphs, characters.count) else {
			return nil
		}
		return zip(characters, glyphs).filter { !UTF16.isTrailSurrogate($0.0) }.map(\.1)
	}

	func advance(_ glyph: CGGlyph) -> Double {
		CTFontGetAdvancesForGlyphs(font, .horizontal, [glyph], nil, 1)
	}

	func bounds(_ glyph: CGGlyph) -> CGRect {
		CTFontGetBoundingRectsForGlyphs(font, .horizontal, [glyph], nil, 1)
	}

	func italicCorrection(_ glyph: CGGlyph) -> Double { italicCorrections[glyph] ?? 0 }

	func accentPosition(_ glyph: CGGlyph) -> Double { accentPositions[glyph] ?? bounds(glyph).midX }

	/// Returns larger versions of the glyph, and the parts for assembling an even larger one.
	func variants(_ glyph: CGGlyph, isVertical: Bool) -> (glyphs: [(CGGlyph, size: Double)], parts: [Part]) {
		let verticalCount = table.uint16(variantsOffset + 6)
		let coverage = table.uint16(variantsOffset + (isVertical ? 2 : 4))
		guard coverage != 0, let index = table.coverage(variantsOffset + coverage).firstIndex(of: glyph) else {
			return ([], [])
		}
		let construction = variantsOffset
			+ table.uint16(variantsOffset + 10 + (isVertical ? index : verticalCount + index) * 2)
		let variants = (0..<table.uint16(construction + 2)).map { index in
			let offset = construction + 4 + index * 4
			return (CGGlyph(table.uint16(offset)), size: Double(table.uint16(offset + 2)))
		}
		guard table.uint16(construction) != 0 else {
			return (variants, [])
		}
		let assembly = construction + table.uint16(construction)
		let parts = (0..<table.uint16(assembly + 4)).map { index in
			let offset = assembly + 6 + index * 10
			return Part(
				glyph: CGGlyph(table.uint16(offset)), startConnector: Double(table.uint16(offset + 2)),
				endConnector: Double(table.uint16(offset + 4)), advance: Double(table.uint16(offset + 6)),
				isExtender: table.uint16(offset + 8) & 1 == 1
			)
		}
		return (variants, parts)
	}
}

extension Data {
	fileprivate func uint16(_ offset: Int) -> Int {
		offset + 1 < count ? Int(self[startIndex + offset]) << 8 | Int(self[startIndex + offset + 1]) : 0
	}

	fileprivate func int16(_ offset: Int) -> Int {
		Int(Int16(truncatingIfNeeded: uint16(offset)))
	}

	fileprivate func coverage(_ offset: Int) -> [CGGlyph] {
		let count = uint16(offset + 2)
		if uint16(offset) == 1 {
			return (0..<count).map { CGGlyph(uint16(offset + 4 + $0 * 2)) }
		}
		return (0..<count).flatMap { index in
			let start = uint16(offset + 4 + index * 6)
			return (start...Swift.max(start, uint16(offset + 6 + index * 6))).map { CGGlyph($0) }
		}
	}
}
