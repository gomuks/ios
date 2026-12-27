import GomuksKit
import SwiftUI
import XCTest

@testable import Gomuks

@MainActor
final class SpoilerTests: XCTestCase {
	func testRevealingTextKeepsSize() {
		assertRevealingKeepsSize("<span class=\"hicli-spoiler\">secret</span>")
	}

	func testRevealingMentionKeepsSize() {
		assertRevealingKeepsSize("""
			<span class="hicli-spoiler">hi <a class="hicli-matrix-uri hicli-matrix-uri-user" \
			href="matrix:u/alice:example.com">Alice Example</a></span>
			""")
	}

	private func assertRevealingKeepsSize(_ html: String) {
		guard case .paragraph(let content) = RichText(html: html).blocks.first else {
			return XCTFail("Expected a paragraph")
		}
		XCTAssertTrue(content.contains { $0.style.spoiler == 0 })
		let hidden = size(of: content, revealedSpoilers: [])
		let revealed = size(of: content, revealedSpoilers: [0])
		XCTAssertGreaterThan(hidden.width, 0)
		XCTAssertEqual(hidden.width, revealed.width, accuracy: 0.01)
		XCTAssertEqual(hidden.height, revealed.height, accuracy: 0.01)
	}

	private func size(of content: [Inline], revealedSpoilers: Set<Int>) -> CGSize {
		let session = Session(connection: RemoteConnection(credentials: Credentials(
			server: URL(string: "http://localhost:1")!, username: "", password: ""
		)), storage: BackendStorage(.original))
		return UIHostingController(
			rootView: InlineText(content: content)
				.environment(\.richTextOptions, RichTextOptions(revealedSpoilers: revealedSpoilers))
				.environment(session)
				.environment(session.client)
		).sizeThatFits(in: CGSize(width: 1000, height: CGFloat.infinity))
	}
}
