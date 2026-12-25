import Testing
@testable import GomuksKit

struct EditableContentTests {
	private func event(_ content: JSONValue, type: String = "m.room.message") throws -> Event {
		try #require(Event([
			"rowid": 1, "timeline_rowid": 1, "room_id": "!a", "event_id": "$1", "sender": "@a:b", "type": .string(type),
			"timestamp": 1, "content": content,
		]))
	}

	@Test func textHasNoMedia() throws {
		let event = try event(["msgtype": "m.text", "body": "hi"])
		#expect(event.editableText == "hi")
		#expect(event.editableMedia == nil)
	}

	@Test func filenameIsNotCaption() throws {
		let event = try event(["msgtype": "m.image", "body": "a.png", "url": "mxc://a/b"])
		#expect(event.editableText == "")
		#expect(event.editableMedia == [
			"msgtype": "m.image", "body": "a.png", "filename": "a.png", "url": "mxc://a/b",
		])
	}

	@Test func captionIsSeparatedFromMedia() throws {
		let event = try event([
			"msgtype": "m.file", "body": "*hi*", "format": "org.matrix.custom.html", "formatted_body": "<em>hi</em>",
			"filename": "a.pdf", "file": ["url": "mxc://a/b"], "m.mentions": ["user_ids": ["@c:d"]],
			"m.relates_to": ["m.in_reply_to": ["event_id": "$0"]],
		])
		#expect(event.editableText == "*hi*")
		#expect(event.editableMedia == [
			"msgtype": "m.file", "body": "a.pdf", "filename": "a.pdf", "file": ["url": "mxc://a/b"],
		])
	}

	@Test func stickerStaysSticker() throws {
		let event = try event(["body": "cat", "url": "mxc://a/b"], type: "m.sticker")
		#expect(event.editableText == "cat")
		#expect(event.editableMedia == ["msgtype": "m.sticker", "body": "cat", "url": "mxc://a/b"])
	}

	@Test func galleryKeepsItems() throws {
		let items: JSONValue = [["msgtype": "m.image", "body": "a.png", "url": "mxc://a/b"]]
		let event = try event(["msgtype": "m.gallery", "body": "hi", "items": items])
		#expect(event.editableText == "hi")
		#expect(event.editableMedia == ["msgtype": "m.gallery", "body": "", "items": items])
	}
}
