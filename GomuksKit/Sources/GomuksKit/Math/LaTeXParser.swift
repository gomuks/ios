import Foundation

enum LaTeXError: Error, Equatable {
	case unknownCommand(String), unexpected(String), tooComplex
}

struct LaTeXParser {
	private enum Token: Equatable {
		case command(String), character(Character), space
	}

	private static let maxDepth = 40
	private static let maxLength = 5000

	private var tokens: [Token] = []
	private var position = 0
	private var depth = 0
	private var alphabet = MathAlphabet.automatic

	static func parse(_ source: String) throws -> MathNode {
		guard source.count <= maxLength else {
			throw LaTeXError.tooComplex
		}
		var parser = LaTeXParser(source)
		let node = try parser.parseRows { $0 == nil }
		return node
	}

	private init(_ source: String) {
		var input = source[...]
		while let character = input.popFirst() {
			if character == "\\" {
				let name = input.prefix { $0.isASCII && $0.isLetter }
				if name.isEmpty {
					tokens.append(.command(input.popFirst().map { $0.isWhitespace ? " " : String($0) } ?? " "))
				} else {
					input = input.dropFirst(name.count)
					tokens.append(.command(String(name)))
				}
			} else if character == "%" {
				input = input.drop { !$0.isNewline }
			} else if character.isWhitespace {
				if tokens.last != .space {
					tokens.append(.space)
				}
			} else {
				tokens.append(.character(character))
			}
		}
	}

	// MARK: Tokens

	private mutating func skipSpaces() {
		while position < tokens.count, tokens[position] == .space {
			position += 1
		}
	}

	private mutating func peek() -> Token? {
		skipSpaces()
		return position < tokens.count ? tokens[position] : nil
	}

	private mutating func next() throws -> Token {
		guard let token = peek() else {
			throw LaTeXError.unexpected("end")
		}
		position += 1
		return token
	}

	private mutating func skip(_ character: Character) -> Bool {
		guard peek() == .character(character) else {
			return false
		}
		position += 1
		return true
	}

	/// Returns the text in a group without parsing commands in it.
	private mutating func rawGroup(_ open: Character = "{", _ close: Character = "}") throws -> String {
		guard skip(open) else {
			switch try next() {
			case .character(let character): return String(character)
			case .command(let name): return name
			case .space: return " "
			}
		}
		var output = ""
		var nesting = 0
		while position < tokens.count {
			let token = tokens[position]
			position += 1
			switch token {
			case .character(close) where nesting == 0:
				return output
			case .character(let character):
				if character == open || character == close {
					nesting += character == open ? 1 : -1
				} else {
					output.append(character == "~" ? "\u{a0}" : character)
				}
			case .space: output.append(" ")
			case .command(let name) where LaTeXSymbols.spaces[name] != nil: output.append(" ")
			case .command(let name) where name.count == 1: output += name
			case .command(let name): throw LaTeXError.unknownCommand(name)
			}
		}
		throw LaTeXError.unexpected("end")
	}

	// MARK: Structure

	/// Parses content that may have multiple lines without an environment around it.
	private mutating func parseRows(until isEnd: (Token?) -> Bool) throws -> MathNode {
		var rows: [MathNode] = []
		while true {
			rows.append(try parseRow { isEnd($0) || $0 == .command("\\") || $0 == .command("newline") })
			guard let token = peek(), !isEnd(token) else {
				break
			}
			position += 1
		}
		return rows.count == 1 ? rows[0] : .table(MathTable(rows: rows.map { [$0] }, alignments: [.center], style: .display))
	}

	private mutating func parseRow(until isEnd: (Token?) -> Bool) throws -> MathNode {
		depth += 1
		let previousAlphabet = alphabet
		defer {
			depth -= 1
			alphabet = previousAlphabet
		}
		guard depth <= Self.maxDepth else {
			throw LaTeXError.tooComplex
		}
		var nodes: [MathNode] = []
		while true {
			let token = peek()
			if isEnd(token) {
				break
			}
			guard let token else {
				throw LaTeXError.unexpected("end")
			}
			if case .command(let name) = token {
				if let style = LaTeXSymbols.styles[name] {
					position += 1
					nodes.append(.styled(style, try parseRow(until: isEnd)))
					break
				} else if let alphabet = LaTeXSymbols.alphabetSwitches[name] {
					position += 1
					self.alphabet = alphabet
					continue
				} else if ["over", "atop", "choose"].contains(name) {
					position += 1
					let denominator = try parseRow(until: isEnd)
					let fraction = MathNode.fraction(.row(nodes), denominator, hasRule: name == "over", style: nil)
					nodes = [name == "choose" ? .delimited([fraction], delimiters: ["(", ")"]) : fraction]
					break
				} else if ["limits", "nolimits"].contains(name), let last = nodes.popLast() {
					position += 1
					nodes.append(try parseScripts(Self.setLimits(last, name == "limits")))
					continue
				}
			}
			if let atom = try parseAtom() {
				nodes.append(try parseScripts(atom))
			}
		}
		return nodes.count == 1 ? nodes[0] : .row(nodes)
	}

	private static func setLimits(_ node: MathNode, _ hasLimits: Bool) -> MathNode {
		switch node {
		case .largeOperator(let symbol, _): .largeOperator(symbol, hasLimits: hasLimits)
		case .function(let name, _): .function(name, hasLimits: hasLimits)
		default: node
		}
	}

	private mutating func parseScripts(_ base: MathNode) throws -> MathNode {
		var sub: MathNode?
		var sup: MathNode?
		while let token = peek() {
			if token == .character("_"), sub == nil {
				position += 1
				sub = try parseArgument()
			} else if token == .character("^") {
				position += 1
				let script = try parseArgument()
				// Primes can be followed by a normal superscript.
				sup = sup.map { .row([$0, script]) } ?? script
			} else if token == .character("'") {
				var primes = ""
				while skip("'") {
					primes += "′"
				}
				let node = MathNode.symbol(primes, .ordinary)
				sup = sup.map { .row([$0, node]) } ?? node
			} else {
				break
			}
		}
		return sub == nil && sup == nil ? base : .scripts(base, sub: sub, sup: sup)
	}

	private mutating func parseArgument() throws -> MathNode {
		depth += 1
		defer { depth -= 1 }
		guard depth <= Self.maxDepth else {
			throw LaTeXError.tooComplex
		}
		guard let node = try parseAtom() else {
			throw LaTeXError.unexpected("argument")
		}
		return node
	}

	private mutating func parseOptionalArgument() throws -> MathNode? {
		guard skip("[") else {
			return nil
		}
		let node = try parseRow { $0 == .character("]") }
		position += 1
		return node
	}

	// MARK: Atoms

	/// Returns nil for commands that don't have any visible output.
	private mutating func parseAtom() throws -> MathNode? {
		switch try next() {
		case .space: return nil
		case .character(let character): return try parse(character)
		case .command(let name): return try parseCommand(name)
		}
	}

	private mutating func parse(_ character: Character) throws -> MathNode {
		switch character {
		case "{":
			let content = try parseRow { $0 == .character("}") }
			position += 1
			return .classified(.ordinary, content)
		case "}", "&", "#", "$": throw LaTeXError.unexpected(String(character))
		case "^", "_", "'":
			position -= 1
			return .row([])
		case "~": return .space(0.25)
		case "-": return .symbol("−", .binary)
		case "*": return .symbol("∗", .binary)
		case "+": return .symbol("+", .binary)
		case "=", "<", ">", ":": return .symbol(character == ":" ? "∶" : String(character), .relation)
		case ",", ";": return .symbol(String(character), .punctuation)
		case "(", "[": return .symbol(String(character), .opening)
		case ")", "]", "!", "?": return .symbol(String(character), .closing)
		default: return .symbol(LaTeXSymbols.convert(character, to: alphabet), .ordinary)
		}
	}

	private mutating func parseCommand(_ name: String) throws -> MathNode? {
		if let (symbol, mathClass) = LaTeXSymbols.symbols[name] {
			return .symbol(symbol, mathClass)
		} else if let letter = LaTeXSymbols.greek[name]?.first {
			return .symbol(LaTeXSymbols.convert(letter, to: alphabet), .ordinary)
		} else if let width = LaTeXSymbols.spaces[name] {
			return .space(width)
		} else if LaTeXSymbols.functions.contains(name) {
			return .function(name, hasLimits: false)
		} else if let function = LaTeXSymbols.limitFunctions[name] {
			return .function(function, hasLimits: true)
		} else if let symbol = LaTeXSymbols.largeOperators[name] {
			return .largeOperator(symbol, hasLimits: true)
		} else if let symbol = LaTeXSymbols.integrals[name] {
			return .largeOperator(symbol, hasLimits: false)
		} else if let accent = LaTeXSymbols.accents[name] {
			return .accent(accent, try parseArgument(), isWide: name.hasPrefix("wide"))
		} else if let textAlphabet = LaTeXSymbols.textAlphabets[name] {
			return .text(try rawGroup(), textAlphabet)
		} else if let newAlphabet = LaTeXSymbols.alphabets[name] {
			let previous = alphabet
			defer { alphabet = previous }
			alphabet = newAlphabet
			return try parseArgument()
		} else if let mathClass = LaTeXSymbols.classes[name] {
			return .classified(mathClass, try parseArgument())
		} else if let arrow = LaTeXSymbols.arrows[name] {
			let below = try parseOptionalArgument()
			return .arrow(arrow, above: try parseArgument(), below: below)
		} else if let delimiter = try parseSizedDelimiter(name) {
			return delimiter
		}
		return try parseStructure(name)
	}

	private mutating func parseSizedDelimiter(_ name: String) throws -> MathNode? {
		for (suffix, mathClass) in [("l", MathClass.opening), ("r", .closing), ("m", .relation), ("", .ordinary)] {
			if name.hasSuffix(suffix), let scale = LaTeXSymbols.delimiterSizes[String(name.dropLast(suffix.count))] {
				return .sizedDelimiter(try parseDelimiter(), scale: scale, mathClass)
			}
		}
		return nil
	}

	private mutating func parseStructure(_ name: String) throws -> MathNode? {
		switch name {
		case "{", "}": return .symbol(name, name == "{" ? .opening : .closing)
		case "%", "$", "#", "&", "_": return .symbol(name, .ordinary)
		case "|", "Vert": return .symbol("‖", .ordinary)
		case "vert": return .symbol("|", .ordinary)
		case "frac", "dfrac", "tfrac", "cfrac":
			let style: MathStyle? = name == "frac" ? nil : name == "tfrac" ? .text : .display
			return .fraction(try parseArgument(), try parseArgument(), hasRule: true, style: style)
		case "binom", "dbinom", "tbinom":
			let style: MathStyle? = name == "binom" ? nil : name == "tbinom" ? .text : .display
			let fraction = MathNode.fraction(try parseArgument(), try parseArgument(), hasRule: false, style: style)
			return .delimited([fraction], delimiters: ["(", ")"])
		case "sqrt":
			let degree = try parseOptionalArgument()
			return .radical(try parseArgument(), degree: degree)
		case "left": return try parseDelimited()
		case "begin": return try parseEnvironment()
		case "overline", "underline": return .line(try parseArgument(), isAbove: name == "overline")
		case "overbrace", "underbrace":
			return .stretched(name == "overbrace" ? "⏞" : "⏟", try parseArgument(), isAbove: name == "overbrace")
		case "overrightarrow": return .stretched("→", try parseArgument(), isAbove: true)
		case "overleftarrow": return .stretched("←", try parseArgument(), isAbove: true)
		case "overset", "stackrel":
			let above = try parseArgument()
			return .stack(try parseArgument(), above: above, below: nil)
		case "underset":
			let below = try parseArgument()
			return .stack(try parseArgument(), above: nil, below: below)
		case "substack":
			guard skip("{") else {
				throw LaTeXError.unexpected("substack")
			}
			let content = try parseRows { $0 == .character("}") }
			position += 1
			if case .table(var table) = content {
				table.style = .script
				return .table(table)
			}
			return content
		case "operatorname":
			let hasLimits = skip("*")
			return .function(try rawGroup(), hasLimits: hasLimits)
		case "not": return .negated(try parseArgument())
		case "boxed", "fbox": return .boxed(try parseArgument())
		case "phantom": return .phantom(try parseArgument(), hasWidth: true, hasHeight: true)
		case "hphantom": return .phantom(try parseArgument(), hasWidth: true, hasHeight: false)
		case "vphantom": return .phantom(try parseArgument(), hasWidth: false, hasHeight: true)
		case "pmod": return .row([.space(1), .symbol("(", .opening), .text("mod ", .upright), try parseArgument(), .symbol(")", .closing)])
		case "bmod": return .classified(.binary, .text("mod", .upright))
		case "mod": return .row([.space(1), .text("mod ", .upright), try parseArgument()])
		case "color":
			_ = try rawGroup()
			return nil
		case "textcolor", "colorbox":
			_ = try rawGroup()
			return try parseArgument()
		case "tag", "label":
			let tag = try rawGroup()
			return name == "tag" ? .row([.space(2), .text("(\(tag))", .upright)]) : nil
		case "hspace", "kern", "mkern":
			return .space(try parseLength(isGroup: name == "hspace"))
		case "nonumber", "notag", "hline", "allowbreak", "nobreak", "relax", "strut", "mathstrut", "/": return nil
		default: throw LaTeXError.unknownCommand(name)
		}
	}

	private mutating func parseLength(isGroup: Bool) throws -> Double {
		var text = ""
		if isGroup {
			_ = skip("*")
			text = try rawGroup()
		} else {
			while case .character(let character)? = peek(), text.count(where: \.isLetter) < 2 {
				text.append(character)
				position += 1
			}
		}
		guard let match = text.wholeMatch(of: /\s*(-?[0-9]*\.?[0-9]+)\s*([a-z]{2})\s*/), let value = Double(match.1) else {
			throw LaTeXError.unexpected(text)
		}
		let unit = switch match.2 {
		case "em": 1.0
		case "ex": 0.45
		case "mu": 1 / 18.0
		case "pt": 0.1
		case "px": 0.075
		case "mm": 0.285
		case "cm": 2.85
		case "in": 7.2
		default: throw LaTeXError.unexpected(text)
		}
		return min(max(value * unit, -20), 20)
	}

	private mutating func parseDelimiter() throws -> String {
		let delimiter: String
		switch try next() {
		case .character("."): return ""
		case .character("<"): return "⟨"
		case .character(">"): return "⟩"
		case .character(let character): delimiter = String(character)
		case .command("|"), .command("Vert"): return "‖"
		case .command("vert"): return "|"
		case .command(let name): delimiter = LaTeXSymbols.symbols[name]?.0 ?? name
		case .space: delimiter = ""
		}
		guard LaTeXSymbols.delimiters.contains(delimiter) else {
			throw LaTeXError.unexpected(delimiter)
		}
		return delimiter
	}

	private mutating func parseDelimited() throws -> MathNode {
		var delimiters = [try parseDelimiter()]
		var parts: [MathNode] = []
		while true {
			parts.append(try parseRow { $0 == .command("right") || $0 == .command("middle") })
			let isEnd = try next() == .command("right")
			delimiters.append(try parseDelimiter())
			if isEnd {
				return .delimited(parts, delimiters: delimiters)
			}
		}
	}

	// MARK: Environments

	private mutating func parseEnvironment() throws -> MathNode {
		let fullName = try rawGroup()
		let name = fullName.hasSuffix("*") ? String(fullName.dropLast()) : fullName
		var alignments: [MathTable.Alignment] = [.center]
		if name == "array" || name == "subarray" {
			alignments = try rawGroup().compactMap { character in
				switch character {
				case "l": .left
				case "c": .center
				case "r": .right
				default: nil
				}
			}
			if alignments.isEmpty {
				alignments = [.center]
			}
		} else if name == "alignedat" || name == "alignat" {
			_ = try rawGroup()
		}
		var table = MathTable(rows: try parseTableRows(), alignments: alignments)
		guard try rawGroup() == fullName else {
			throw LaTeXError.unexpected("end of environment")
		}
		let matrixDelimiters = [
			"pmatrix": ["(", ")"], "bmatrix": ["[", "]"], "Bmatrix": ["{", "}"], "vmatrix": ["|", "|"], "Vmatrix": ["‖", "‖"],
		]
		switch name {
		case "matrix", "array", "subarray": return .table(table)
		case "smallmatrix":
			table.style = .script
			table.columnSpacing = [0.5]
			return .table(table)
		case "pmatrix", "bmatrix", "Bmatrix", "vmatrix", "Vmatrix":
			return .delimited([.table(table)], delimiters: matrixDelimiters[name] ?? [])
		case "cases", "dcases", "rcases":
			table.alignments = [.left]
			table.style = name == "dcases" ? .display : .text
			return .delimited([.table(table)], delimiters: name == "rcases" ? ["", "}"] : ["{", ""])
		case "align", "aligned", "alignat", "alignedat", "split", "eqnarray":
			table.alignments = name == "eqnarray" ? [.right, .center, .left] : [.right, .left]
			table.columnSpacing = name == "eqnarray" ? [0.3] : [0, 2]
			table.style = .display
			// The equals sign is usually the first symbol after the separator, but it still needs space before it.
			table.rows = table.rows.map { row in
				row.enumerated().map { column, cell in
					guard column % table.alignments.count > 0 else {
						return cell
					}
					return if case .row(let nodes) = cell { .row([.row([])] + nodes) } else { .row([.row([]), cell]) }
				}
			}
			return .table(table)
		case "gather", "gathered", "equation", "multline", "displaymath", "math":
			table.style = .display
			return .table(table)
		default: throw LaTeXError.unknownCommand(name)
		}
	}

	private mutating func parseTableRows() throws -> [[MathNode]] {
		var rows: [[MathNode]] = [[]]
		while true {
			let cell = try parseRow {
				$0 == .character("&") || $0 == .command("\\") || $0 == .command("cr") || $0 == .command("end")
			}
			rows[rows.count - 1].append(cell)
			switch try next() {
			case .character: break
			case .command("end"):
				// The last row is often followed by a line break.
				if rows.count > 1, rows.last == [.row([])] {
					rows.removeLast()
				}
				return rows
			default:
				if peek() == .character("["), tokens[position...].prefix(8).contains(.character("]")) {
					_ = try rawGroup("[", "]")
				}
				rows.append([])
			}
		}
	}
}
