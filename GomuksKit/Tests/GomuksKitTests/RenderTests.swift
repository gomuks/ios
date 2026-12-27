import CoreGraphics
import Foundation
import Testing
@testable import GomuksKit

struct RenderTests {
	private func style(_ traits: TextStyle.Traits) -> TextStyle {
		var style = TextStyle()
		style.traits = traits
		return style
	}

	@Test func parsesInlineFormatting() {
		let text = RichText(html: "hello <strong>big <em>world</em></strong>\n  &amp; &#39;co&#39;<br>next")
		#expect(text.blocks == [.paragraph([
			.text("hello ", TextStyle()), .text("big ", style(.bold)), .text("world", style([.bold, .italic])),
			.text(" & 'co'\nnext", TextStyle()),
		])])
	}

	@Test func addsSenderToEmotes() {
		var sender = TextStyle()
		sender.sender = "@a:example.com"
		func emote(_ html: String) -> [RichBlock] {
			RichText(html: html).asEmote(sender: "@a:example.com", name: "Alice").blocks
		}
		#expect(emote("waves<hr>") == [
			.paragraph([.text("* Alice", sender), .text(" ", TextStyle()), .text("waves", TextStyle())]), .rule,
		])
		#expect(emote("<hr>") == [.paragraph([.text("* Alice", sender)]), .rule])
	}

	@Test func parsesBlocks() {
		let text = RichText(html: """
			<h2>Title</h2>
			<blockquote><p>one</p><p>two</p></blockquote>
			<ol start="3"><li>a</li><li>b<ul><li>c</li></ul></li></ol>
			<hr>
			<details><summary>More</summary><details>hidden</details></details>
			<details>other</details>
			""")
		func paragraph(_ text: String) -> RichBlock { .paragraph([.text(text, TextStyle())]) }
		#expect(text.blocks == [
			.heading(2, [.text("Title", TextStyle())]),
			.quote([paragraph("one"), paragraph("two")]),
			.list([
				ListItem(number: 3, isChecked: nil, content: [paragraph("a")]),
				ListItem(number: 4, isChecked: nil, content: [
					paragraph("b"), .list([ListItem(number: nil, isChecked: nil, content: [paragraph("c")])]),
				]),
			]),
			.rule,
			.details(index: 0, summary: [.text("More", TextStyle())], content: [
				.details(index: 1, summary: [.text("Details", TextStyle())], content: [paragraph("hidden")]),
			]),
			.details(index: 2, summary: [.text("Details", TextStyle())], content: [paragraph("other")]),
		])
	}

	@Test func flattensBlocks() {
		let text = RichText(html: """
			<h2>Title</h2>
			<blockquote><p>quote</p></blockquote>
			<ol start="3"><li>a<p>b</p></li><li><ul><li>c</li></ul></li><li></li></ol>
			<hr>
			<details><summary>More</summary>hidden</details>
			<table><tr><td>1</td><td>2</td></tr></table>
			""")
		func inline(_ text: String) -> [Inline] { [.text(text, TextStyle())] }
		#expect(text.paragraphs == [
			TextParagraph(kind: .heading(2), content: inline("Title")),
			TextParagraph(content: inline("quote"), indent: 1, isQuote: true),
			TextParagraph(content: inline("a"), marker: "3.", indent: 1),
			TextParagraph(content: inline("b"), indent: 1),
			TextParagraph(content: inline("c"), marker: "4. •", indent: 2),
			TextParagraph(content: [], marker: "5.", indent: 1),
			TextParagraph(content: inline("More")),
			TextParagraph(content: inline("hidden"), indent: 1),
			TextParagraph(content: inline("1") + inline("\t") + inline("2")),
		])
	}

	@Test func parsesCodeBlocks() {
		let text = RichText(html: """
			<pre class="chroma"><code><span class="line"><span class="cl"><span class="kd">let</span> x
			</span></span></code></pre>
			""")
		#expect(text.blocks == [.code([CodeToken(text: "let", kind: "kd"), CodeToken(text: " x", kind: nil)])])
	}

	@Test func parsesMentionsSpoilersAndImages() throws {
		let text = RichText(html: """
			<a class="hicli-matrix-uri hicli-matrix-uri-user" href="matrix:u/a:example.com">A</a>\
			<span class="hicli-spoiler">secret</span>\
			<img class="hicli-custom-emoji" alt=":x:" src="_gomuks/media/example.com/abc?encrypted=false">
			""")
		guard case .paragraph(let inlines)? = text.blocks.first, inlines.count == 3,
			case .text("A", let mention) = inlines[0], case .text("secret", let spoiler) = inlines[1],
			case .image(let image, _) = inlines[2]
		else {
			Issue.record("Unexpected blocks: \(text.blocks)")
			return
		}
		#expect(mention.isPill)
		#expect(mention.link.flatMap(MatrixURI.init)?.identifier == "@a:example.com")
		#expect(spoiler.spoiler == 0)
		#expect(image.isEmoji)
		#expect(image.uri.string == "mxc://example.com/abc")
	}

	@Test func describesLinkedMedia() throws {
		let uri = try #require(ContentURI("mxc://example.com/abc"))
		func media(_ headers: [String: String]) throws -> MediaContent {
			let url = try #require(URL(string: "https://gomuks.example.com/_gomuks/media/example.com/abc"))
			let response = try #require(
				HTTPURLResponse(url: url, statusCode: 200, httpVersion: nil, headerFields: headers)
			)
			return try #require(MediaContent(uri, response: response))
		}
		let image = try media([
			"Content-Type": "image/png", "Content-Length": "123",
			"Content-Disposition": "inline; filename=cat.png",
		])
		#expect(image.kind == .image)
		#expect(image.uri == uri)
		#expect(!image.isEncrypted)
		#expect(image.filename == "cat.png")
		#expect(image.byteCount == 123)
		#expect(try media(["Content-Type": "video/mp4"]).kind == .video)
		#expect(try media(["Content-Type": "audio/ogg"]).kind == .audio)
		#expect(try media(["Content-Type": "image/svg+xml"]).kind == .file)
		let unnamed = try media(["Content-Type": "application/pdf"])
		#expect(unnamed.kind == .file)
		#expect(unnamed.filename == "abc.pdf")
	}

	@Test func survivesMalformedHTML() {
		for html in ["<", "<b", "</b>", "<b>x", "a < b", "<a href=\"x>y", "&;&#xffffffff;&bogus;", "<li><p></li>"] {
			_ = RichText(html: html)
		}
		#expect(RichText(html: "<b>x").blocks == [.paragraph([.text("x", style(.bold))])])
	}

	@Test func parsesTables() {
		let text = RichText(html: "<table><thead><tr><th>H</th></tr></thead><tbody><tr><td>1</td></tr></tbody></table>")
		#expect(text.blocks == [.table([
			[TableCell(isHeader: true, content: [.text("H", style(.bold))])],
			[TableCell(isHeader: false, content: [.text("1", TextStyle())])],
		])])
	}

	@Test func parsesCodeTheme() {
		let theme = CodeTheme(css: """
			/* Background */ .chroma { color: #fff; background-color: #0d1117; }
			/* Keyword */ .chroma .k { color: #ff7b72; font-weight: bold }
			""")
		#expect(theme.base.backgroundColor == 0x0d1117)
		#expect(theme.base.color == 0xffffff)
		#expect(theme.style(for: "kd")?.color == 0xff7b72)
		#expect(theme.style(for: "kd")?.isBold == true)
		#expect(theme.style(for: "zz") == nil)
	}

	@Test func decodesBlurhash() throws {
		let hash = try #require(Blurhash("LEHV6nWB2yk8pyo0adR*.7kCMdnj"))
		#expect(hash.pixels(width: 8, height: 8).count == 256)
		#expect(Blurhash("nope") == nil)
		#expect(Blurhash("LEHV6nWB2yk8") == nil)
	}

	@Test func calculatesMediaSize() throws {
		func size(_ info: JSONValue) throws -> CGSize {
			let media = try #require(MediaContent([
				"msgtype": "m.image", "body": "a.png", "url": "mxc://a/b", "info": info,
			]))
			return media.displaySize(fitting: CGSize(width: 340, height: 340))
		}
		#expect(try size(["w": 6800, "h": 3400]) == CGSize(width: 340, height: 170))
		#expect(try size(["w": 3400, "h": 6800]) == CGSize(width: 170, height: 340))
		#expect(try size(["w": 128, "h": 128]) == CGSize(width: 128, height: 128))
		#expect(try size([:]) == CGSize(width: 320, height: 240))
	}

	@Test func hasEmoji() {
		#expect(EmojiCategory.standard.count == 9)
		#expect(EmojiCategory.standard.flatMap(\.emoji).contains { $0.matches("thumbsup") })
	}

	@Test func findsPreviewableLinks() {
		let text = "See https://example.com/a_b?c=d. and HTTP://Example.org, not https://matrix.to/#/@a:b or https://example.com/a_b?c=d"
		#expect(LinkFinder.previewableURLs(in: text) == ["https://example.com/a_b?c=d", "HTTP://Example.org"])
		#expect(LinkFinder.previewableURLs(in: "no links").isEmpty)
	}
}
