import GomuksKit
import SwiftUI
import XCTest

@testable import Gomuks

/// Lays out the largest and most deeply nested messages that can be received.
@MainActor
final class MessageLimitTests: XCTestCase {
	/// The maximum size of Matrix events.
	private static let maxSize = 65536
	/// The backend drops tags that are nested deeper than this when sanitizing HTML.
	private static let maxDepth = 100
	/// The main thread has 1 MB of stack on devices, some of which is used by the timeline before laying out a message.
	private static let availableStack = 900 * 1024

	func testColors() {
		render(repeating: "<span style=\"color: #ff0000\">a</span><span style=\"color: #00ff00\">b</span>")
	}

	func testBold() {
		render(repeating: "a<b>b</b>")
	}

	func testMentions() {
		render(repeating: "<a class=\"hicli-matrix-uri hicli-matrix-uri-user\" href=\"matrix:u/a:b.c\">a</a> ")
	}

	func testSpoilers() {
		render(repeating: "<span class=\"hicli-spoiler\">a</span> ")
	}

	func testMath() {
		render(repeating: "<hicli-math displaymode=\"inline\" latex=\"x\"></hicli-math> ")
	}

	func testCustomEmojis() {
		render(repeating: "<img alt=\"\" src=\"mxc://a.b/c\" class=\"hicli-custom-emoji\">")
	}

	func testCustomEmojisWithText() {
		render(repeating: "a<img alt=\"\" src=\"mxc://a.b/c\" class=\"hicli-custom-emoji\">")
	}

	func testParagraphs() {
		render(repeating: "<p>a</p>")
	}

	func testListItems() {
		render("<ul>" + String(repeating: "<li>a</li>", count: Self.maxSize / 10) + "</ul>")
	}

	func testTableCells() {
		render("<table><tr>" + String(repeating: "<td>a</td>", count: Self.maxSize / 10) + "</tr></table>")
	}

	func testTableRows() {
		render("<table>" + String(repeating: "<tr><td>a</td></tr>", count: Self.maxSize / 19) + "</table>")
	}

	func testNestedInline() {
		render(nested: ["b", "i", "u", "s", "sup"])
	}

	func testNestedQuotes() {
		render(nested: ["blockquote"])
	}

	func testNestedLists() {
		render(nested: ["ul", "li"])
	}

	func testNestedDetails() {
		render(nested: ["details"])
	}

	func testNestedMix() {
		render(nested: ["blockquote", "ul", "li", "details"])
	}

	private func render(repeating html: String) {
		render(String(repeating: html, count: Self.maxSize / html.utf8.count))
	}

	private func render(nested tags: [String]) {
		let tags = (0..<Self.maxDepth).map { tags[$0 % tags.count] }
		render(tags.map { "<\($0)>a" }.joined() + tags.reversed().map { "</\($0)>" }.joined())
	}

	/// Running out of stack space crashes the whole test process instead of failing the test.
	private func render(_ html: String) {
		let session = Session(connection: RemoteConnection(credentials: Credentials(
			server: URL(string: "http://localhost:1")!, username: "", password: ""
		)), storage: BackendStorage(.original))
		withLimitedStack {
			let controller = UIHostingController(
				rootView: RichTextView(text: RichText(html: html))
					.environment(\.expandedDetails, .constant(Set(0..<Self.maxDepth)))
					.environment(session)
					.environment(session.client)
			)
			let size = controller.sizeThatFits(in: CGSize(width: 400, height: CGFloat.infinity))
			XCTAssertGreaterThan(size.height, 0)
			let window = UIWindow(frame: CGRect(x: 0, y: 0, width: 400, height: 800))
			window.rootViewController = controller
			window.isHidden = false
			window.layoutIfNeeded()
			CATransaction.flush()
			window.isHidden = true
		}
	}

	/// The simulator has a larger stack than devices, so the extra space is used up with recursion first.
	private func withLimitedStack(_ action: () -> Void) {
		let thread = pthread_self()
		let bottom = UInt(bitPattern: pthread_get_stackaddr_np(thread)) - UInt(pthread_get_stacksize_np(thread))
		withUnsafeTemporaryAllocation(byteCount: 1024, alignment: 16) { buffer in
			if UInt(bitPattern: buffer.baseAddress!) - bottom > UInt(Self.availableStack) {
				withLimitedStack(action)
			} else {
				action()
			}
		}
	}
}
