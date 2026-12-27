import Testing
@testable import GomuksKit

struct ReactionGroupTests {
	private func reaction(
		_ id: Int64, _ sender: String, _ key: String, _ extra: [String: JSONValue] = [:], shortcode: String? = nil
	) throws -> Event {
		var content: JSONValue = ["m.relates_to": ["rel_type": "m.annotation", "event_id": "$0", "key": .string(key)]]
		content = content.setting("com.beeper.reaction.shortcode", shortcode.map(JSONValue.string))
		let base: [String: JSONValue] = [
			"rowid": .int(id), "event_id": .string("$\(id)"), "sender": .string(sender),
			"type": "m.reaction", "timestamp": .int(id * 1000), "content": content,
		]
		return try #require(Event(.object(base.merging(extra) { $1 })))
	}

	@Test func groupsByKeyAndSender() throws {
		let groups = try ReactionGroup.groups(of: [
			reaction(1, "@a:a", "🎉"),
			reaction(2, "@b:a", "mxc://a/cat"),
			reaction(3, "@a:a", "mxc://a/cat", shortcode: ":cat:"),
			reaction(4, "@b:a", "mxc://a/cat"),
			reaction(5, "@c:a", "🎉", ["redacted_by": "$9"]),
			reaction(6, "@c:a", "🎉", ["event_id": "~pending"]),
			reaction(7, "@c:a", ""),
		])
		#expect(groups.map(\.key) == ["mxc://a/cat", "🎉"])
		#expect(groups.map(\.count) == [3, 1])
		#expect(groups.map(\.shortcode) == ["cat", nil])
		#expect(groups[0].senders.map(\.userID) == ["@b:a", "@a:a"])
		#expect(groups[0].senders.map(\.eventIDs) == [["$2", "$4"], ["$3"]])
		#expect(groups[0].senders[0].date.timeIntervalSince1970 == 2)
	}

	@Test func removesReactions() throws {
		let groups = try ReactionGroup.groups(of: [
			reaction(1, "@a:a", "🎉"), reaction(2, "@b:a", "👍"), reaction(3, "@b:a", "👍"),
		])
		#expect(groups.removing("$1").map(\.key) == ["👍"])
		#expect(groups.removing("$2").map(\.count) == [1, 1])
	}

	@Test func checksRedactionPermission() {
		let levels = PowerLevels(content: ["users": ["@mod:a": 50, "@muted:a": -1]], createEvent: nil)
		#expect(levels.canRedact("@a:a", eventFrom: "@a:a"))
		#expect(!levels.canRedact("@a:a", eventFrom: "@b:a"))
		#expect(levels.canRedact("@mod:a", eventFrom: "@b:a"))
		#expect(!levels.canRedact("@muted:a", eventFrom: "@muted:a"))
	}
}
