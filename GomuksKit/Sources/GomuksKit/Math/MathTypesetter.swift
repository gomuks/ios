import CoreText
import Foundation

/// Positions the parts of a formula in font units using the rules from the OpenType math specification.
struct MathTypesetter {
	let font: MathFont

	private static let maxAssemblyRepeats = 500
	private static let scriptGap = 0.1

	func layout(_ node: MathNode, _ style: MathStyle) -> MathBox {
		let scale = font.scale(style)
		switch node {
		case .symbol(let text, _):
			return characters(text, scale)
		case .text(let text, let alphabet):
			let hasGlyphs = alphabet != .upright && alphabet != .automatic
			return self.text(hasGlyphs ? text.map { LaTeXSymbols.convert($0, to: alphabet) }.joined() : text, scale)
		case .function(let name, _):
			return text(name, scale)
		case .largeOperator(let symbol, _):
			return largeOperator(symbol, style)
		case .row(let nodes):
			return row(nodes, style)
		case .fraction(let numerator, let denominator, let hasRule, let override):
			return fraction(numerator, denominator, hasRule: hasRule, override ?? style)
		case .radical(let content, let degree):
			return radical(content, degree: degree, style)
		case .scripts(let base, let sub, let sup):
			return scripts(base, sub: sub, sup: sup, style)
		case .delimited(let parts, let delimiters):
			return delimited(parts, delimiters, style)
		case .sizedDelimiter(let delimiter, let size, _):
			return self.delimiter(delimiter, height: size * font.unitsPerEm * scale, scale)
		case .accent(let accent, let content, let isWide):
			return self.accent(accent, layout(content, style), isWide: isWide, scale)
		case .stretched(let symbol, let content, let isAbove):
			let content = layout(content, style)
			let gap = Self.scriptGap * font.unitsPerEm * scale
			return stack(content, stretch(symbol, width: content.width, scale), isAbove: isAbove, gap: gap)
		case .arrow(let symbol, let above, let below):
			return arrow(symbol, above, below, style)
		case .line(let content, let isAbove):
			return line(layout(content, style), isAbove: isAbove, scale)
		case .boxed(let content):
			return boxed(layout(content, style), scale)
		case .stack(let base, let above, let below):
			return limits(layout(base, style), sub: below, sup: above, style)
		case .table(let table):
			return self.table(table, style)
		case .space(let width):
			var box = MathBox()
			box.width = width * font.unitsPerEm * scale
			return box
		case .phantom(let content, let hasWidth, let hasHeight):
			var box = layout(content, style)
			box.items = []
			box.width = hasWidth ? box.width : 0
			(box.ascent, box.descent) = hasHeight ? (box.ascent, box.descent) : (0, 0)
			return box
		case .styled(let newStyle, let content):
			return layout(content, newStyle)
		case .classified(_, let content):
			return layout(content, style)
		case .negated(let content):
			var box = layout(content, style)
			let inset = box.width * 0.25
			box.items.append(.stroke(
				from: CGPoint(x: inset, y: -box.descent - inset * 0.3), to: CGPoint(x: box.width - inset, y: box.ascent + inset * 0.3),
				width: font.constant(.fractionRuleThickness) * scale
			))
			return box
		}
	}

	private func constant(_ constant: MathFont.Constant, _ scale: Double) -> Double {
		font.constant(constant) * scale
	}

	// MARK: Characters

	private func glyph(_ glyph: CGGlyph, _ scale: Double) -> MathBox {
		let bounds = font.bounds(glyph)
		var box = MathBox()
		box.width = font.advance(glyph) * scale
		box.ascent = max(0, bounds.maxY) * scale
		box.descent = max(0, -bounds.minY) * scale
		box.italicCorrection = font.italicCorrection(glyph) * scale
		box.accentPosition = font.accentPosition(glyph) * scale
		box.isCharacter = true
		box.items = [.glyph(glyph, scale: scale, .zero)]
		return box
	}

	private func characters(_ text: String, _ scale: Double) -> MathBox {
		guard let glyphs = font.glyphs(text) else {
			return self.text(text, scale)
		}
		if glyphs.count == 1 {
			return glyph(glyphs[0], scale)
		}
		return glyphs.reduce(into: MathBox()) { $0.append(glyph($1, scale)) }
	}

	private func text(_ text: String, _ scale: Double) -> MathBox {
		let attributes = [kCTFontAttributeName: font.ctFont(size: font.unitsPerEm * scale)] as [CFString: Any]
			as CFDictionary
		guard let string = CFAttributedStringCreate(nil, text as CFString, attributes) else {
			return MathBox()
		}
		let line = CTLineCreateWithAttributedString(string)
		var box = MathBox()
		box.width = CTLineGetTypographicBounds(line, nil, nil, nil)
		let bounds = CTLineGetBoundsWithOptions(line, .useGlyphPathBounds)
		box.ascent = max(0, bounds.isNull ? 0 : bounds.maxY)
		box.descent = max(0, bounds.isNull ? 0 : -bounds.minY)
		box.items = [.line(line, .zero)]
		return box
	}

	private func largeOperator(_ symbol: String, _ style: MathStyle) -> MathBox {
		let scale = font.scale(style)
		guard let base = font.glyphs(symbol)?.first else {
			return text(symbol, scale)
		}
		var selected = base
		if style == .display {
			let variants = font.variants(base, isVertical: true).glyphs
			selected = (variants.first { $0.size >= font.displayOperatorMinHeight } ?? variants.last)?.0 ?? base
		}
		let box = glyph(selected, scale)
		var output = MathBox()
		output.add(box, x: 0, y: constant(.axisHeight, scale) - (box.ascent - box.descent) / 2)
		output.italicCorrection = box.italicCorrection
		return output
	}

	// MARK: Stretching

	private func delimiter(_ delimiter: String, height: Double, _ scale: Double) -> MathBox {
		var output = MathBox()
		guard let base = font.glyphs(delimiter)?.first else {
			return output
		}
		let box = stretch(base, size: height, isVertical: true, scale)
		output.add(box, x: 0, y: constant(.axisHeight, scale) - (box.ascent - box.descent) / 2)
		return output
	}

	private func stretch(_ symbol: String, width: Double, _ scale: Double) -> MathBox {
		guard let base = font.glyphs(symbol)?.first else {
			return text(symbol, scale)
		}
		return stretch(base, size: width, isVertical: false, scale)
	}

	private func stretch(_ base: CGGlyph, size: Double, isVertical: Bool, _ scale: Double) -> MathBox {
		let target = size / scale
		let (variants, parts) = font.variants(base, isVertical: isVertical)
		let bounds = font.bounds(base)
		if (isVertical ? bounds.height : bounds.width) >= target {
			return glyph(base, scale)
		} else if let variant = variants.first(where: { $0.size >= target }) {
			return glyph(variant.0, scale)
		} else if parts.isEmpty {
			return glyph(variants.last?.0 ?? base, scale)
		}
		return assemble(parts, target: target, isVertical: isVertical, scale)
	}

	private func assemble(_ parts: [MathFont.Part], target: Double, isVertical: Bool, _ scale: Double) -> MathBox {
		func expand(_ repeats: Int) -> [MathFont.Part] {
			parts.flatMap { Array(repeating: $0, count: $0.isExtender ? repeats : 1) }
		}
		func overlap(_ first: MathFont.Part, _ second: MathFont.Part) -> Double {
			min(first.endConnector, second.startConnector, first.advance, second.advance)
		}
		func maxSize(_ parts: [MathFont.Part]) -> Double {
			parts.reduce(0) { $0 + $1.advance } - Double(max(0, parts.count - 1)) * font.minConnectorOverlap
		}
		var repeats = 0
		while maxSize(expand(repeats)) < target, repeats < Self.maxAssemblyRepeats, parts.contains(where: \.isExtender) {
			repeats += 1
		}
		let expanded = expand(repeats)
		let excess = max(0, maxSize(expanded) - target)
		let extraOverlap = excess / Double(max(1, expanded.count - 1))
		var output = MathBox()
		var position = 0.0
		for (index, part) in expanded.enumerated() {
			if index > 0 {
				let limit = max(font.minConnectorOverlap, overlap(expanded[index - 1], part))
				position -= min(limit, font.minConnectorOverlap + extraOverlap)
			}
			let box = glyph(part.glyph, scale)
			if isVertical {
				// Some parts start below the baseline.
				output.add(box, x: 0, y: (position - font.bounds(part.glyph).minY) * scale)
			} else {
				output.add(box, x: position * scale)
			}
			position += part.advance
		}
		if !isVertical {
			output.width = position * scale
		}
		return output
	}

	// MARK: Rows

	private func mathClass(_ node: MathNode) -> MathClass? {
		switch node {
		case .symbol(_, let mathClass), .classified(let mathClass, _), .sizedDelimiter(_, _, let mathClass): mathClass
		case .function, .largeOperator: .operator
		case .scripts(let base, _, _), .stack(let base, _, _), .negated(let base): mathClass(base)
		case .fraction, .delimited: .inner
		case .arrow: .relation
		case .space, .styled: nil
		default: .ordinary
		}
	}

	/// The space between two classes. 1 is thin, 2 is medium and 3 is thick. Negative values are only used outside of scripts.
	private static let spacing: [[Int]] = [
		[0, 1, -2, -3, 0, 0, 0, -1],
		[1, 1, 0, -3, 0, 0, 0, -1],
		[-2, -2, 0, 0, -2, 0, 0, -2],
		[-3, -3, 0, 0, -3, 0, 0, -3],
		[0, 0, 0, 0, 0, 0, 0, 0],
		[0, 1, -2, -3, 0, 0, 0, -1],
		[-1, -1, 0, -1, -1, -1, -1, -1],
		[-1, 1, -2, -3, -1, 0, -1, -1],
	]

	private func space(_ first: MathClass, _ second: MathClass, _ style: MathStyle) -> Double {
		let kind = Self.spacing[first.rawValue][second.rawValue]
		guard kind > 0 || style < .script else {
			return 0
		}
		return [0, 3, 4, 5][abs(kind)] / 18 * font.unitsPerEm * font.scale(style)
	}

	private func row(_ nodes: [MathNode], _ style: MathStyle) -> MathBox {
		var classes = nodes.map(mathClass)
		// Binary operators without operands on both sides are signs.
		var previous: MathClass?
		for index in classes.indices {
			guard let current = classes[index] else {
				continue
			}
			let next = classes[(index + 1)...].lazy.compactMap(\.self).first
			let isUnary = previous.map { [.binary, .relation, .operator, .opening, .punctuation].contains($0) } ?? true
			let isTrailing = next.map { [.relation, .closing, .punctuation].contains($0) } ?? true
			if current == .binary, isUnary || isTrailing {
				classes[index] = .ordinary
			}
			previous = classes[index]
		}
		var output = MathBox()
		var last: MathClass?
		for (node, mathClass) in zip(nodes, classes) {
			if let last, let mathClass {
				output.width += space(last, mathClass, style)
			}
			output.append(layout(node, style))
			last = mathClass ?? last
		}
		return output
	}

	// MARK: Scripts

	private func scripts(_ base: MathNode, sub: MathNode?, sup: MathNode?, _ style: MathStyle) -> MathBox {
		var box = layout(base, style)
		switch base {
		case .largeOperator(_, true), .function(_, true):
			if style == .display {
				return limits(box, sub: sub, sup: sup, style)
			}
		case .classified(.operator, _) where style == .display:
			return limits(box, sub: sub, sup: sup, style)
		case .stretched(_, _, let isAbove):
			let output = limits(box, sub: isAbove ? nil : sub, sup: isAbove ? sup : nil, style)
			let (otherSub, otherSup) = isAbove ? (sub, nil) : (nil, sup)
			return otherSub == nil && otherSup == nil ? output : attach(output, sub: otherSub, sup: otherSup, style)
		default: break
		}
		if case .largeOperator = base {
			// The subscripts of integrals are closer to the symbol, because it's slanted.
			box.width -= box.italicCorrection
		}
		return attach(box, sub: sub, sup: sup, style)
	}

	private func attach(_ base: MathBox, sub: MathNode?, sup: MathNode?, _ style: MathStyle) -> MathBox {
		let scale = font.scale(style)
		let sub = sub.map { layout($0, style.script) }
		let sup = sup.map { layout($0, style.script) }
		var up = 0.0, down = 0.0
		if let sup {
			up = max(constant(.superscriptShiftUp, scale), sup.descent + constant(.superscriptBottomMin, scale))
			if !base.isCharacter {
				up = max(up, base.ascent - constant(.superscriptBaselineDropMax, scale))
			}
		}
		if let sub {
			down = max(constant(.subscriptShiftDown, scale), sub.ascent - constant(.subscriptTopMax, scale))
			if !base.isCharacter {
				down = max(down, base.descent + constant(.subscriptBaselineDropMin, scale))
			}
		}
		if let sub, let sup {
			down += max(0, constant(.subSuperscriptGapMin, scale) - ((up - sup.descent) - (sub.ascent - down)))
		}
		var output = base
		output.isCharacter = false
		output.italicCorrection = 0
		if let sup {
			output.add(sup, x: base.width + base.italicCorrection, y: up)
		}
		if let sub {
			output.add(sub, x: base.width, y: -down)
		}
		output.width += constant(.spaceAfterScript, scale)
		return output
	}

	private func limits(_ base: MathBox, sub: MathNode?, sup: MathNode?, _ style: MathStyle) -> MathBox {
		let scale = font.scale(style)
		let sub = sub.map { layout($0, style.script) }
		let sup = sup.map { layout($0, style.script) }
		let width = max(base.width, sub?.width ?? 0, sup?.width ?? 0)
		var output = base.centered(in: width)
		if let sup {
			let shift = max(constant(.upperLimitBaselineRiseMin, scale), constant(.upperLimitGapMin, scale) + sup.descent)
			output.add(sup, x: (width - sup.width + base.italicCorrection) / 2, y: base.ascent + shift)
		}
		if let sub {
			let shift = max(constant(.lowerLimitBaselineDropMin, scale), constant(.lowerLimitGapMin, scale) + sub.ascent)
			output.add(sub, x: (width - sub.width - base.italicCorrection) / 2, y: -base.descent - shift)
		}
		return output
	}

	private func stack(_ content: MathBox, _ other: MathBox, isAbove: Bool, gap: Double) -> MathBox {
		let width = max(content.width, other.width)
		var output = content.centered(in: width)
		let y = isAbove ? content.ascent + gap + other.descent : -content.descent - gap - other.ascent
		output.add(other, x: (width - other.width) / 2, y: y)
		return output
	}

	private func arrow(_ symbol: String, _ above: MathNode?, _ below: MathNode?, _ style: MathStyle) -> MathBox {
		let scale = font.scale(style)
		let padding = 0.5 * font.unitsPerEm * scale
		let width = [above, below].compactMap(\.self).map { layout($0, style.script).width }.max() ?? 0
		return limits(stretch(symbol, width: width + padding, scale), sub: below, sup: above, style)
	}

	// MARK: Fractions and roots

	private func fraction(
		_ numerator: MathNode, _ denominator: MathNode, hasRule: Bool, _ style: MathStyle
	) -> MathBox {
		let scale = font.scale(style)
		let isDisplay = style == .display
		let top = layout(numerator, style.fraction)
		let bottom = layout(denominator, style.fraction)
		let axis = constant(.axisHeight, scale)
		let thickness = hasRule ? constant(.fractionRuleThickness, scale) : 0
		let padding = hasRule ? thickness : 0
		let width = max(top.width, bottom.width) + padding * 2
		var up, down: Double
		if hasRule {
			up = constant(isDisplay ? .fractionNumeratorDisplayStyleShiftUp : .fractionNumeratorShiftUp, scale)
			down = constant(isDisplay ? .fractionDenominatorDisplayStyleShiftDown : .fractionDenominatorShiftDown, scale)
			let topGap = constant(isDisplay ? .fractionNumeratorDisplayStyleGapMin : .fractionNumeratorGapMin, scale)
			let bottomGap = constant(isDisplay ? .fractionDenominatorDisplayStyleGapMin : .fractionDenominatorGapMin, scale)
			up = max(up, axis + thickness / 2 + topGap + top.descent)
			down = max(down, bottom.ascent + bottomGap + thickness / 2 - axis)
		} else {
			up = constant(isDisplay ? .stackTopDisplayStyleShiftUp : .stackTopShiftUp, scale)
			down = constant(isDisplay ? .stackBottomDisplayStyleShiftDown : .stackBottomShiftDown, scale)
			let gap = constant(isDisplay ? .stackDisplayStyleGapMin : .stackGapMin, scale)
			let missing = max(0, gap - ((up - top.descent) - (bottom.ascent - down)))
			up += missing / 2
			down += missing / 2
		}
		var output = MathBox()
		output.add(top, x: (width - top.width) / 2, y: up)
		output.add(bottom, x: (width - bottom.width) / 2, y: -down)
		if hasRule {
			output.addRule(x: 0, y: axis - thickness / 2, width: width, thickness: thickness)
		}
		output.width = width
		return output
	}

	private func radical(_ content: MathNode, degree: MathNode?, _ style: MathStyle) -> MathBox {
		let scale = font.scale(style)
		let content = layout(content, style)
		let thickness = constant(.radicalRuleThickness, scale)
		let minGap = constant(style == .display ? .radicalDisplayStyleVerticalGap : .radicalVerticalGap, scale)
		guard let base = font.glyphs("√")?.first else {
			return content
		}
		let sign = stretch(base, size: content.height + minGap + thickness, isVertical: true, scale)
		let gap = max(minGap, (sign.height - thickness - content.height + minGap) / 2)
		let top = content.ascent + gap + thickness
		var output = MathBox()
		var x = 0.0
		if let degree {
			let degree = layout(degree, .scriptScript)
			x = max(0, constant(.radicalKernBeforeDegree, scale)) + degree.width
			let bottom = top - sign.height * 0.4
			output.add(degree, x: max(0, constant(.radicalKernBeforeDegree, scale)), y: bottom + degree.descent)
			x = max(0, x + constant(.radicalKernAfterDegree, scale))
		}
		output.add(sign, x: x, y: top - sign.ascent)
		x += sign.width
		output.add(content, x: x)
		output.addRule(x: x, y: top - thickness, width: content.width, thickness: thickness)
		output.ascent += constant(.radicalExtraAscender, scale)
		return output
	}

	// MARK: Decorations

	private func delimited(_ parts: [MathNode], _ delimiters: [String], _ style: MathStyle) -> MathBox {
		let scale = font.scale(style)
		let axis = constant(.axisHeight, scale)
		let parts = parts.map { layout($0, style) }
		let reach = parts.map { max($0.ascent - axis, $0.descent + axis) }.max() ?? 0
		// Same as the defaults in TeX: at least 90% of the content has to be covered.
		let height = max(reach * 2 * 0.901, reach * 2 - 0.5 * font.unitsPerEm * scale)
		var output = MathBox()
		for (index, delimiter) in delimiters.enumerated() {
			if delimiter.isEmpty {
				output.width += 0.1 * font.unitsPerEm * scale
			} else {
				output.append(self.delimiter(delimiter, height: height, scale))
			}
			if index < parts.count {
				output.append(parts[index])
			}
		}
		output.italicCorrection = 0
		return output
	}

	private func accent(_ accent: String, _ content: MathBox, isWide: Bool, _ scale: Double) -> MathBox {
		guard let base = font.glyphs(accent)?.first else {
			return content
		}
		var selected = base
		if isWide {
			let fitting = font.variants(base, isVertical: false).glyphs.last { $0.size * scale <= content.width }
			selected = fitting?.0 ?? base
		}
		let shift = max(0, content.ascent - constant(.accentBaseHeight, scale))
		let center = content.accentPosition ?? content.width / 2
		let x = center - font.accentPosition(selected) * scale
		let bounds = font.bounds(selected)
		var output = content
		output.items.append(.glyph(selected, scale: scale, CGPoint(x: x, y: shift)))
		output.ascent = max(output.ascent, shift + bounds.maxY * scale)
		return output
	}

	private func line(_ content: MathBox, isAbove: Bool, _ scale: Double) -> MathBox {
		let gap = constant(.overbarVerticalGap, scale)
		let thickness = constant(.overbarRuleThickness, scale)
		var output = content
		output.isCharacter = false
		output.accentPosition = nil
		let y = isAbove ? content.ascent + gap : -content.descent - gap - thickness
		output.addRule(x: 0, y: y, width: content.width, thickness: thickness)
		output.descent = max(output.descent, isAbove ? 0 : -y)
		return output
	}

	private func boxed(_ content: MathBox, _ scale: Double) -> MathBox {
		let padding = 0.3 * font.unitsPerEm * scale
		let thickness = constant(.fractionRuleThickness, scale)
		var output = MathBox()
		output.add(content, x: padding)
		let width = content.width + padding * 2
		let bottom = -content.descent - padding, height = content.height + padding * 2
		output.addRule(x: 0, y: content.ascent + padding - thickness, width: width, thickness: thickness)
		output.addRule(x: 0, y: bottom, width: width, thickness: thickness)
		for x in [0, width - thickness] {
			output.items.append(.rule(CGRect(x: x, y: bottom, width: thickness, height: height)))
		}
		output.descent = -bottom
		return output
	}

	private func table(_ table: MathTable, _ style: MathStyle) -> MathBox {
		let cellStyle = max(style, table.style)
		let em = font.unitsPerEm * font.scale(cellStyle)
		let rows = table.rows.map { $0.map { layout($0, cellStyle) } }
		let columnCount = rows.map(\.count).max() ?? 0
		let widths = (0..<columnCount).map { column in
			rows.compactMap { column < $0.count ? $0[column].width : nil }.max() ?? 0
		}
		let gap = (cellStyle == .display ? 0.45 : 0.25) * em
		var output = MathBox()
		var y = 0.0
		for row in rows {
			// Every row should have at least the height of a normal line.
			let ascent = max(row.map(\.ascent).max() ?? 0, 0.7 * em)
			let descent = max(row.map(\.descent).max() ?? 0, 0.25 * em)
			y -= ascent
			var x = 0.0
			for (column, cell) in row.enumerated() {
				let free = widths[column] - cell.width
				let offset = switch table.alignments[column % table.alignments.count] {
				case .left: 0.0
				case .center: free / 2
				case .right: free
				}
				output.add(cell, x: x + offset, y: y)
				x += widths[column] + table.columnSpacing[column % table.columnSpacing.count] * em
			}
			y -= descent + gap
		}
		y += gap
		let axis = constant(.axisHeight, font.scale(style))
		var centered = MathBox()
		output.ascent = 0
		output.descent = -y
		centered.add(output, x: 0, y: axis - y / 2)
		return centered
	}
}
