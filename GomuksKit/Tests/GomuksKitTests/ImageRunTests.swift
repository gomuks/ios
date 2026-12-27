import CoreGraphics
import Testing
@testable import GomuksKit

struct ImageRunTests {
	private func content(_ html: String) throws -> [Inline] {
		let blocks = RichText(html: html).blocks
		guard blocks.count == 1, case .paragraph(let content) = blocks[0] else {
			throw UnexpectedContentError()
		}
		return content
	}

	private struct UnexpectedContentError: Error {}

	private func images(_ count: Int) -> String {
		String(repeating: #"<img alt="" src="mxc://example.com/a" class="hicli-custom-emoji">"#, count: count)
	}

	private func run(_ html: String) throws -> ImageRun {
		let parts = ParagraphPart.split(try content(html))
		guard parts.count == 1, case .images(let run) = parts[0] else {
			throw UnexpectedContentError()
		}
		return run
	}

	@Test func keepsShortRunsAsText() throws {
		let content = try content("a" + images(ImageRun.minLength - 1) + "b" + images(1))
		#expect(ParagraphPart.split(content) == [.text(content)])
	}

	@Test func separatesLongRuns() throws {
		let parts = ParagraphPart.split(try content("before<br>\(images(60))<br>\(images(60)) after \(images(2))"))
		try #require(parts.count == 3)
		#expect(parts[0] == .text([.text("before", TextStyle())]))
		guard case .images(let run) = parts[1], case .text(let after) = parts[2] else {
			throw UnexpectedContentError()
		}
		#expect(run.images.count == 120)
		#expect(run.items.count == 121)
		#expect(after.count == 3)
	}

	@Test func removesLineBreaksBetweenParts() throws {
		let parts = ParagraphPart.split(try content("before<br><br>\(images(60))<br>after"))
		try #require(parts.count == 3)
		#expect(parts[0] == .text([.text("before\n", TextStyle())]))
		#expect(parts[2] == .text([.text("after", TextStyle())]))
	}

	@Test func keepsLinkedAndHiddenImagesAsText() throws {
		for html in [
			"<a href=\"https://example.com\">\(images(60))</a>", "<span class=\"hicli-spoiler\">\(images(60))</span>",
		] {
			let content = try content(html)
			#expect(ParagraphPart.split(content) == [.text(content)])
		}
	}

	@Test func wrapsLines() throws {
		let layout = try run(images(60)).layout(maxWidth: 100, lineHeight: 10, spaceWidth: 3) { _ in 10 }
		#expect(layout.size == CGSize(width: 100, height: 60))
		#expect(layout.frames[9] == CGRect(x: 90, y: 0, width: 10, height: 10))
		#expect(layout.frames[10] == CGRect(x: 0, y: 10, width: 10, height: 10))
	}

	@Test func keepsLineBreaksAndSpaces() throws {
		let layout = try run("\(images(2)) \(images(1))<br>\(images(57))")
			.layout(maxWidth: .infinity, lineHeight: 10, spaceWidth: 3) { _ in 10 }
		#expect(layout.frames[2].minX == 23)
		#expect(layout.frames[3] == CGRect(x: 0, y: 10, width: 10, height: 10))
		#expect(layout.size == CGSize(width: 570, height: 20))
	}

	@Test func parsesContentURIs() {
		#expect(ContentURI("mxc://9f.fi/f")?.string == "mxc://9f.fi/f")
		#expect(ContentURI("mxc://example.com:8448/a_B-1")?.server == "example.com:8448")
		for invalid in [
			"mxc://9f.fi/", "mxc:///f", "mxc://9f.fi", "mxc://9f.fi/a/b", "mxc://9f.fi/a?b", "https://9f.fi/f",
			"mxc://ö.fi/f",
		] {
			#expect(ContentURI(invalid) == nil)
		}
	}
}
