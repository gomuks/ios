enum LaTeXSymbols {
	private static func parse(_ list: String) -> [String: String] {
		let words = list.split(whereSeparator: \.isWhitespace).map(String.init)
		return Dictionary(uniqueKeysWithValues: stride(from: 0, to: words.count - 1, by: 2).map { (words[$0], words[$0 + 1]) })
	}

	static let symbols: [String: (String, MathClass)] = {
		var output: [String: (String, MathClass)] = [:]
		for (list, mathClass) in [
			(ordinary, MathClass.ordinary), (binary, .binary), (relations, .relation), (openers, .opening), (closers, .closing),
		] {
			output.merge(parse(list).mapValues { ($0, mathClass) }) { first, _ in first }
		}
		output["colon"] = (":", .punctuation)
		output["cdotp"] = ("·", .punctuation)
		output["ldotp"] = (".", .punctuation)
		return output
	}()

	static let greek = parse("""
		alpha α beta β gamma γ delta δ epsilon ϵ varepsilon ε zeta ζ eta η theta θ vartheta ϑ iota ι kappa κ
		varkappa ϰ lambda λ mu μ nu ν xi ξ omicron ο pi π varpi ϖ rho ρ varrho ϱ sigma σ varsigma ς tau τ upsilon υ
		phi ϕ varphi φ chi χ psi ψ omega ω Gamma Γ Delta Δ Theta Θ Lambda Λ Xi Ξ Pi Π Sigma Σ Upsilon Υ Phi Φ Psi Ψ
		Omega Ω
		""")

	private static let ordinary = """
		infty ∞ partial ∂ nabla ∇ forall ∀ exists ∃ nexists ∄ emptyset ∅ varnothing ∅ neg ¬ lnot ¬ hbar ℏ hslash ℏ
		ell ℓ Re ℜ Im ℑ wp ℘ aleph ℵ beth ℶ gimel ℷ daleth ℸ angle ∠ measuredangle ∡ sphericalangle ∢ top ⊤ bot ⊥
		prime ′ backprime ‵ degree ° triangle △ square □ Box □ blacksquare ■ Diamond ◊ lozenge ◊ blacklozenge ⧫
		clubsuit ♣ diamondsuit ♢ heartsuit ♡ spadesuit ♠ flat ♭ natural ♮ sharp ♯ checkmark ✓ dag † ddag ‡ S § P ¶
		copyright © pounds £ yen ¥ euro € imath ı jmath ȷ eth ð mho ℧ complement ∁ bigstar ★ surd √ backslash \\
		vdots ⋮ ldots … dots … dotsc … dotso … cdots ⋯ dotsb ⋯ dotsm ⋯ dotsi ⋯ ddots ⋱ iddots ⋰ And & lq ‘ rq ’
		"""

	private static let binary = """
		pm ± mp ∓ times × div ÷ cdot ⋅ ast ∗ star ⋆ circ ∘ bullet ∙ cap ∩ cup ∪ uplus ⊎ sqcap ⊓ sqcup ⊔ vee ∨ lor ∨
		wedge ∧ land ∧ setminus ∖ smallsetminus ∖ wr ≀ diamond ⋄ bigtriangleup △ bigtriangledown ▽ triangleleft ◁
		triangleright ▷ oplus ⊕ ominus ⊖ otimes ⊗ oslash ⊘ odot ⊙ dagger † ddagger ‡ amalg ⨿ ltimes ⋉ rtimes ⋊
		bowtie ⋈ dotplus ∔ boxplus ⊞ boxminus ⊟ boxtimes ⊠ boxdot ⊡ barwedge ⊼ veebar ⊻ curlywedge ⋏ curlyvee ⋎
		intercal ⊺ Cap ⋒ Cup ⋓ divideontimes ⋇ circledast ⊛ circledcirc ⊚ circleddash ⊝ bigcirc ◯ gtrdot ⋗ lessdot ⋖
		"""

	private static let relations = """
		leq ≤ le ≤ geq ≥ ge ≥ neq ≠ ne ≠ equiv ≡ approx ≈ approxeq ≊ cong ≅ sim ∼ simeq ≃ propto ∝ varpropto ∝ ll ≪
		gg ≫ lll ⋘ ggg ⋙ leqslant ⩽ geqslant ⩾ leqq ≦ geqq ≧ lesssim ≲ gtrsim ≳ lessgtr ≶ gtrless ≷ prec ≺ succ ≻
		preceq ⪯ succeq ⪰ precsim ≾ succsim ≿ subset ⊂ supset ⊃ subseteq ⊆ supseteq ⊇ subseteqq ⫅ supseteqq ⫆
		subsetneq ⊊ supsetneq ⊋ nsubseteq ⊈ nsupseteq ⊉ sqsubset ⊏ sqsupset ⊐ sqsubseteq ⊑ sqsupseteq ⊒ in ∈ notin ∉
		ni ∋ owns ∋ vdash ⊢ dashv ⊣ models ⊨ vDash ⊨ Vdash ⊩ Vvdash ⊪ nvdash ⊬ nvDash ⊭ mid ∣ nmid ∤ parallel ∥
		nparallel ∦ perp ⟂ asymp ≍ doteq ≐ doteqdot ≑ triangleq ≜ coloneqq ≔ eqqcolon ≕ circeq ≗ bumpeq ≏ Bumpeq ≎
		frown ⌢ smile ⌣ between ≬ pitchfork ⋔ therefore ∴ because ∵ nless ≮ ngtr ≯ nleq ≰ ngeq ≱ ncong ≇ nsim ≁
		lneq ⪇ gneq ⪈ lneqq ≨ gneqq ≩ backsim ∽ backsimeq ⋍ trianglelefteq ⊴ trianglerighteq ⊵ vartriangleleft ⊲
		vartriangleright ⊳ to → rightarrow → leftarrow ← gets ← uparrow ↑ downarrow ↓ leftrightarrow ↔ updownarrow ↕
		Rightarrow ⇒ Leftarrow ⇐ Uparrow ⇑ Downarrow ⇓ Leftrightarrow ⇔ Updownarrow ⇕ longrightarrow ⟶
		longleftarrow ⟵ longleftrightarrow ⟷ Longrightarrow ⟹ implies ⟹ Longleftarrow ⟸ impliedby ⟸
		Longleftrightarrow ⟺ iff ⟺ mapsto ↦ longmapsto ⟼ hookrightarrow ↪ hookleftarrow ↩ nearrow ↗ searrow ↘
		swarrow ↙ nwarrow ↖ rightharpoonup ⇀ rightharpoondown ⇁ leftharpoonup ↼ leftharpoondown ↽
		rightleftharpoons ⇌ leftrightharpoons ⇋ rightleftarrows ⇄ leftrightarrows ⇆ rightrightarrows ⇉
		leftleftarrows ⇇ nrightarrow ↛ nleftarrow ↚ nRightarrow ⇏ nLeftarrow ⇍ nleftrightarrow ↮ nLeftrightarrow ⇎
		twoheadrightarrow ↠ twoheadleftarrow ↞ rightarrowtail ↣ leftarrowtail ↢ rightsquigarrow ⇝ leadsto ⇝
		curvearrowright ↷ curvearrowleft ↶ circlearrowright ↻ circlearrowleft ↺ Lsh ↰ Rsh ↱ multimap ⊸ dashrightarrow ⇢
		dashleftarrow ⇠
		"""

	private static let openers = "langle ⟨ lfloor ⌊ lceil ⌈ lbrace { lbrack [ lvert | lVert ‖ lgroup ⟮ llbracket ⟦"
	private static let closers = "rangle ⟩ rfloor ⌋ rceil ⌉ rbrace } rbrack ] rvert | rVert ‖ rgroup ⟯ rrbracket ⟧"

	static let delimiters: Set<String> = [
		"(", ")", "[", "]", "{", "}", "|", "‖", "/", "\\", "⟨", "⟩", "⌊", "⌋", "⌈", "⌉", "⟮", "⟯", "⟦", "⟧", "↑", "↓", "↕", "⇑",
		"⇓", "⇕",
	]

	static let largeOperators = parse("""
		sum ∑ prod ∏ coprod ∐ bigcup ⋃ bigcap ⋂ bigvee ⋁ bigwedge ⋀ bigoplus ⨁ bigotimes ⨂ bigodot ⨀ biguplus ⨄ bigsqcup ⨆
		""")
	static let integrals = parse("int ∫ iint ∬ iiint ∭ oint ∮ oiint ∯ oiiint ∰ intop ∫ smallint ∫")

	static let functions: Set<String> = [
		"arccos", "arcsin", "arctan", "arg", "cos", "cosh", "cot", "coth", "csc", "deg", "dim", "exp", "hom", "ker", "lg",
		"ln", "log", "sec", "sin", "sinh", "tan", "tanh", "arcctg", "arctg", "ch", "ctg", "cth", "sh", "tg", "th",
	]
	static let limitFunctions = [
		"det": "det", "gcd": "gcd", "inf": "inf", "lim": "lim", "max": "max", "min": "min", "Pr": "Pr", "sup": "sup",
		"liminf": "lim inf", "limsup": "lim sup", "argmax": "arg max", "argmin": "arg min",
	]

	static let accents = [
		"hat": "\u{302}", "widehat": "\u{302}", "check": "\u{30c}", "widecheck": "\u{30c}", "tilde": "\u{303}",
		"widetilde": "\u{303}", "acute": "\u{301}", "grave": "\u{300}", "dot": "\u{307}", "ddot": "\u{308}",
		"dddot": "\u{20db}", "breve": "\u{306}", "bar": "\u{304}", "vec": "\u{20d7}", "mathring": "\u{30a}",
	]

	static let spaces: [String: Double] = [
		"quad": 1, "qquad": 2, ",": 3 / 18.0, "thinspace": 3 / 18.0, ":": 4 / 18.0, ">": 4 / 18.0, "medspace": 4 / 18.0,
		";": 5 / 18.0, "thickspace": 5 / 18.0, "!": -3 / 18.0, "negthinspace": -3 / 18.0, " ": 0.25, "enspace": 0.5,
		"space": 0.25, "nobreakspace": 0.25,
	]

	static let alphabets: [String: MathAlphabet] = [
		"mathrm": .upright, "mathnormal": .automatic, "mathit": .italic, "mathbf": .bold, "mathbb": .blackboard,
		"Bbb": .blackboard, "mathcal": .calligraphic, "mathscr": .calligraphic, "mathfrak": .fraktur, "frak": .fraktur,
		"mathsf": .sans, "mathtt": .monospace, "boldsymbol": .boldItalic, "bm": .boldItalic, "bold": .bold,
	]
	/// Commands that apply to the rest of the group.
	static let alphabetSwitches: [String: MathAlphabet] = [
		"rm": .upright, "it": .italic, "bf": .bold, "cal": .calligraphic, "sf": .sans, "tt": .monospace,
	]
	static let textAlphabets: [String: MathAlphabet] = [
		"text": .upright, "textrm": .upright, "textnormal": .upright, "mbox": .upright, "hbox": .upright, "textup": .upright,
		"textbf": .bold, "textit": .italic, "emph": .italic, "textsf": .sans, "texttt": .monospace,
	]
	static let styles: [String: MathStyle] = [
		"displaystyle": .display, "textstyle": .text, "scriptstyle": .script, "scriptscriptstyle": .scriptScript,
	]
	static let classes: [String: MathClass] = [
		"mathord": .ordinary, "mathbin": .binary, "mathrel": .relation, "mathopen": .opening, "mathclose": .closing,
		"mathpunct": .punctuation, "mathinner": .inner, "mathop": .operator,
	]
	static let delimiterSizes = ["big": 1.2, "Big": 1.8, "bigg": 2.4, "Bigg": 3.0]
	static let arrows = parse("""
		xrightarrow → xleftarrow ← xleftrightarrow ↔ xRightarrow ⇒ xLeftarrow ⇐ xmapsto ↦ xhookrightarrow ↪
		""")

	/// Converts a letter or digit to the matching character in the mathematical alphanumeric symbols block.
	static func convert(_ character: Character, to alphabet: MathAlphabet) -> String {
		guard let scalar = character.unicodeScalars.first, character.unicodeScalars.count == 1 else {
			return String(character)
		}
		let value = scalar.value
		func offset(_ base: UInt32, _ start: UInt32) -> String {
			Unicode.Scalar(base + value - start).map { String(Character($0)) } ?? String(character)
		}
		switch value {
		case 0x41...0x5a, 0x61...0x7a:
			let isUpper = value < 0x61
			let base: UInt32
			switch alphabet {
			case .upright: return String(character)
			case .automatic, .italic: base = 0x1d434
			case .bold: base = 0x1d400
			case .boldItalic: base = 0x1d468
			case .blackboard: base = 0x1d538
			case .calligraphic: base = 0x1d49c
			case .fraktur: base = 0x1d504
			case .sans: base = 0x1d5a0
			case .monospace: base = 0x1d670
			}
			return reservedLetters[alphabet == .automatic ? .italic : alphabet]?[character]
				?? offset(isUpper ? base : base + 26, isUpper ? 0x41 : 0x61)
		case 0x30...0x39:
			switch alphabet {
			case .bold, .boldItalic: return offset(0x1d7ce, 0x30)
			case .blackboard: return offset(0x1d7d8, 0x30)
			case .sans: return offset(0x1d7e2, 0x30)
			case .monospace: return offset(0x1d7f6, 0x30)
			default: return String(character)
			}
		case 0x391...0x3a9:
			switch alphabet {
			case .bold: return offset(0x1d6a8, 0x391)
			case .italic: return offset(0x1d6e2, 0x391)
			case .boldItalic: return offset(0x1d71c, 0x391)
			default: return String(character)
			}
		case 0x3b1...0x3c9:
			switch alphabet {
			case .upright: return String(character)
			case .bold: return offset(0x1d6c2, 0x3b1)
			case .boldItalic: return offset(0x1d736, 0x3b1)
			default: return offset(0x1d6fc, 0x3b1)
			}
		default:
			guard alphabet != .upright, let index = Array("∂ϵϑϰϕϱϖ").firstIndex(of: character), character != "∂" else {
				return String(character)
			}
			let base: UInt32 = alphabet == .boldItalic ? 0x1d74f : 0x1d715
			return Unicode.Scalar(base + UInt32(index)).map { String(Character($0)) } ?? String(character)
		}
	}

	/// Letters that were already elsewhere in Unicode and are therefore missing from the alphabets.
	private static let reservedLetters: [MathAlphabet: [Character: String]] = [
		.italic: ["h": "ℎ"],
		.blackboard: ["C": "ℂ", "H": "ℍ", "N": "ℕ", "P": "ℙ", "Q": "ℚ", "R": "ℝ", "Z": "ℤ"],
		.calligraphic: [
			"B": "ℬ", "E": "ℰ", "F": "ℱ", "H": "ℋ", "I": "ℐ", "L": "ℒ", "M": "ℳ", "R": "ℛ", "e": "ℯ", "g": "ℊ", "o": "ℴ",
		],
		.fraktur: ["C": "ℭ", "H": "ℌ", "I": "ℑ", "R": "ℜ", "Z": "ℨ"],
	]
}
