import Foundation
import Testing
@testable import GomuksKit

struct MathTests {
	@Test func parsesScripts() throws {
		#expect(try LaTeXParser.parse("x_1^2") == .scripts(
			.symbol("𝑥", .ordinary), sub: .symbol("1", .ordinary), sup: .symbol("2", .ordinary)
		))
		#expect(try LaTeXParser.parse("f''") == .scripts(.symbol("𝑓", .ordinary), sub: nil, sup: .symbol("′′", .ordinary)))
	}

	@Test func convertsAlphabets() {
		#expect(LaTeXSymbols.convert("h", to: .automatic) == "ℎ")
		#expect(LaTeXSymbols.convert("R", to: .blackboard) == "ℝ")
		#expect(LaTeXSymbols.convert("A", to: .blackboard) == "𝔸")
		#expect(LaTeXSymbols.convert("π", to: .automatic) == "𝜋")
		#expect(LaTeXSymbols.convert("ϕ", to: .automatic) == "𝜙")
		#expect(LaTeXSymbols.convert("7", to: .bold) == "𝟕")
	}

	@Test func parsesTables() throws {
		guard case .table(let table) = try LaTeXParser.parse(#"\begin{aligned} a &= b \\[2pt] c &= d \\ \end{aligned}"#) else {
			Issue.record("Expected a table")
			return
		}
		#expect(table.rows.map(\.count) == [2, 2])
	}

	@Test(arguments: [
		#"\unknown"#, "{", "}", #"\frac{a}"#, "a & b", #"\left( x"#, #"\begin{matrix} a \end{pmatrix}"#, "x^", #"\sqrt[3"#,
		String(repeating: "{", count: 1000), String(repeating: #"\sqrt"#, count: 900), String(repeating: "x", count: 5001),
	])
	func rejectsInvalidSource(source: String) {
		#expect(MathFormula(source, isBlock: true, size: 17) == nil)
	}

	@Test(arguments: [
		#"\frac{-b \pm \sqrt{b^2 - 4ac}}{2a}"#, #"\sum_{n=1}^\infty \frac{1}{n^2} = \frac{\pi^2}{6}"#,
		#"\left\{ \frac{x}{y} \middle| z \right."#, #"\begin{cases} x & \text{if } x > 0 \\ 0 \end{cases}"#,
		#"\overbrace{a+b}^{n} \xrightarrow[b]{a} \hat{x} \widehat{abc} \not= {n \choose k} \mathcal{L}\hspace{1em}"#,
		#"\int\limits_0^1 \operatorname*{arg\,max}_x \substack{a \\ b} \boxed{x} \Bigl( \kern1em \tag{1}"#,
	])
	func laysOutFormulas(source: String) throws {
		let block = try #require(MathFormula(source, isBlock: true, size: 17))
		let inline = try #require(MathFormula(source, isBlock: false, size: 17))
		#expect(block.height >= inline.height)
		#expect(block.width < 400)
	}
}
