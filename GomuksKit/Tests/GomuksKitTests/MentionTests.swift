import Testing
@testable import GomuksKit

struct MentionTests {
	private func event(_ content: JSONValue) throws -> Event {
		try #require(Event([
			"rowid": 1, "timeline_rowid": 1, "room_id": "!a", "event_id": "$1", "sender": "@a:b", "type": "m.room.message",
			"timestamp": 1, "content": content,
		]))
	}

	@Test func detectsOmittedMentions() throws {
		let silent = try event(["body": "hi @room", "m.mentions": [:]])
		#expect(silent.omitsMention(of: "@c:d"))
		#expect(silent.omitsRoomMention)

		let mentioning = try event(["body": "hi @room", "m.mentions": ["user_ids": ["@c:d"], "room": true]])
		#expect(!mentioning.omitsMention(of: "@c:d"))
		#expect(mentioning.omitsMention(of: "@e:f"))
		#expect(!mentioning.omitsRoomMention)
	}

	@Test func omissionMustBeExplicit() throws {
		let legacy = try event(["body": "hi @room"])
		#expect(!legacy.omitsMention(of: "@c:d"))
		#expect(!legacy.omitsRoomMention)
		#expect(try !event(["body": "hi", "m.mentions": [:]]).omitsRoomMention)
	}

	@Test func threadFallbacksCannotMention() throws {
		let message = ReplyTarget(try event(["body": "hi"]))
		#expect(message.canMention(inThread: nil))
		let threadMessage = ReplyTarget(try event([
			"body": "hi", "m.relates_to": ["rel_type": "m.thread", "event_id": "$0"],
		]))
		#expect(!threadMessage.canMention(inThread: nil))
		#expect(threadMessage.canMention(inThread: "$0"))
		#expect(threadMessage.mentionedUser(inThread: nil) == nil)
		#expect(threadMessage.mentionedUser(inThread: "$0") == "@a:b")
	}

	@Test func silentRepliesDoNotMention() throws {
		var reply = ReplyTarget(try event(["body": "hi"]))
		#expect(reply.mentionedUser(inThread: nil) == "@a:b")
		reply.isSilent = true
		#expect(reply.mentionedUser(inThread: nil) == nil)
	}
}
