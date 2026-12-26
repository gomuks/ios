import Testing
@testable import GomuksKit

struct RevisionTests {
	private func event(_ id: Int64, _ extra: [String: JSONValue]) throws -> Event {
		let base: [String: JSONValue] = [
			"rowid": .int(id), "event_id": .string("$\(id)"), "sender": "@a:example.com",
			"type": "m.room.message", "timestamp": .int(id), "reactions": ["👍": 1],
		]
		return try #require(Event(.object(base.merging(extra) { $1 })))
	}

	private func edit(_ id: Int64, _ body: String, _ extra: [String: JSONValue] = [:]) throws -> Event {
		try event(id, [
			"relates_to": "$1", "relation_type": "m.replace", "content": [
				"msgtype": "m.text", "body": .string("* \(body)"),
				"m.new_content": ["msgtype": "m.text", "body": .string(body)],
			],
		].merging(extra) { $1 })
	}

	/// Renders changes as `[-removed-]` and `{+inserted+}`.
	private func describe(_ text: RichText?) -> String? {
		text.map { $0.blocks.map(describe).joined(separator: "|") }
	}

	private func describe(_ change: TextChange?, _ text: String) -> String {
		switch change {
		case .inserted: "{+\(text)+}"
		case .removed: "[-\(text)-]"
		case nil: text
		}
	}

	private func describe(_ content: [Inline]) -> String {
		content.map { inline in
			switch inline {
			case .text(let text, let style), .math(let text, let style): describe(style.change, text)
			case .image(let image, let style): describe(style.change, image.alt)
			}
		}.joined()
	}

	private func describe(_ block: RichBlock) -> String {
		switch block {
		case .paragraph(let content), .heading(_, let content): describe(content)
		case .quote(let blocks): "> " + blocks.map(describe).joined(separator: "|")
		case .list(let items): items.map { "* " + $0.content.map(describe).joined(separator: "|") }.joined(separator: ";")
		case .code(let tokens): tokens.map { describe($0.change, $0.text) }.joined()
		case .table(let rows): rows.map { $0.map { describe($0.content) }.joined(separator: ",") }.joined(separator: ";")
		case .rule: "---"
		case .details(_, let summary, let content):
			describe(summary) + ": " + content.map(describe).joined(separator: "|")
		case .math(let source): source
		case .image(let image): image.alt
		case .changed(let change, let block): describe(change, describe(block))
		}
	}

	private func diff(_ old: String, _ new: String) -> String? {
		describe(RichTextDiff.compare(RichText(html: old), RichText(html: new)))
	}

	@Test func buildsHistory() async throws {
		let original = try event(1, ["content": ["msgtype": "m.text", "body": "hello wrld"], "last_edit_rowid": 4])
		let history = try await EventRevision.history(of: original, edits: [
			edit(2, "hello world"),
			edit(3, "", ["redacted_by": "$5", "content": [:]]),
			edit(4, "hello world!"),
		])
		#expect(history.map { BodyKind($0.event, isRedacted: $0.event.redactedBy != nil) } == [
			.text, .text, .redacted, .text,
		])
		#expect(history.map { $0.event.content["body"]?.string } == ["hello wrld", "hello world", nil, "hello world!"])
		#expect(history.allSatisfy { $0.event.reactions.isEmpty })
		#expect(history.map { describe($0.changes) } == [
			nil, "hello [-wrld-]{+world+}", nil, "hello world{+!+}",
		])
	}

	@Test func ignoresFileNames() async throws {
		let image: JSONValue = ["msgtype": "m.image", "body": "a.png", "url": "mxc://example.com/a"]
		let captioned: JSONValue = [
			"msgtype": "m.image", "body": "caption", "filename": "a.png", "url": "mxc://example.com/a",
		]
		let history = try await EventRevision.history(
			of: event(1, ["content": image]), edits: [edit(2, "", ["content": ["m.new_content": captioned]])]
		)
		#expect(describe(history.last?.changes) == "{+caption+}")
	}

	@Test func marksWords() {
		#expect(diff("same text", "same text") == "same text")
		#expect(diff("I like red green cats", "I like big blue cats") == "I like [-red green-]{+big blue+} cats")
		#expect(diff("some bold text", "some <b>bold</b> text") == "some [-bold-]{+bold+} text")
		#expect(diff("first one<br>second", "first two<br>third") == "first [-one-]{+two+}\n[-second-]{+third+}")
		#expect(diff("completely different", "nothing shared") == "[-completely different-]|{+nothing shared+}")
	}

	@Test func ignoresSpoilerIndexes() {
		let spoiler = #"<span class="hicli-spoiler">secret</span>"#
		#expect(diff("hello there \(spoiler)", "hello \(spoiler) there \(spoiler)")
			== "hello {+secret+}{+ +}there secret")
	}

	@Test func marksBlocks() {
		#expect(diff("<p>one two</p>", "<p>intro</p><p>one three</p>") == "{+intro+}|one [-two-]{+three+}")
		#expect(diff("<p>a</p><hr><p>b</p>", "<p>a</p><p>b</p>") == "a|[-----]|b")
		#expect(diff("<ol><li>a</li><li>b</li></ol>", "<ol><li>a</li><li>new</li><li>b</li></ol>") == "* a;* {+new+};* b")
		#expect(diff("<blockquote>one two</blockquote>", "<blockquote>one</blockquote>") == "> one[- two-]")
		#expect(diff("<pre><code>let x = 1</code></pre>", "<pre><code>let x = 2</code></pre>")
			== "let x = [-1-]{+2+}")
		#expect(diff("<table><tr><td>a</td><td>b</td></tr></table>", "<table><tr><td>a</td><td>c</td></tr></table>")
			== "a,[-b-]{+c+}")
	}

	@Test func handlesLongMessages() {
		let old = (0..<20_000).map { "a\($0)" }.joined(separator: " ")
		let new = (0..<20_000).map { "b\($0)" }.joined(separator: " ")
		#expect(RichTextDiff.compare(RichText(plaintext: old), RichText(plaintext: new)).blocks.count == 2)
	}
}
