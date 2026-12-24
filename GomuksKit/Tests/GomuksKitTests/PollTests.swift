import Foundation
import Testing
@testable import GomuksKit

struct PollTests {
	private static let poll = Poll([
		"org.matrix.msc3381.poll.start": [
			"kind": "org.matrix.msc3381.poll.disclosed", "max_selections": 2,
			"question": ["org.matrix.msc1767.text": "Which?"],
			"answers": [
				["id": "a", "org.matrix.msc1767.text": "A"], ["id": "b", "org.matrix.msc1767.text": "B"],
				["id": "c", "org.matrix.msc1767.text": "C"],
			],
		],
	])

	private static func vote(_ user: String, _ answers: [String], at timestamp: Int64) throws -> Event {
		try #require(Event([
			"rowid": .int(timestamp), "event_id": .string("$\(timestamp)"), "sender": .string(user), "timestamp": .int(timestamp),
			"type": .string(Poll.responseType),
			"content": [Poll.responseType: ["answers": .array(answers.map(JSONValue.string))]],
		]))
	}

	private static func end(_ user: String, at timestamp: Int64) throws -> Event {
		try #require(Event([
			"rowid": .int(timestamp), "event_id": .string("$\(timestamp)"), "sender": .string(user), "timestamp": .int(timestamp),
			"type": .string(Poll.endType), "content": .object([:]),
		]))
	}

	private static func results(_ responses: [Event]) -> PollResults {
		let powerLevels = PowerLevels(content: ["users": ["@mod:a": 50]], createEvent: nil)
		return PollResults(poll, startedBy: "@owner:a", responses: responses, powerLevels: powerLevels)
	}

	@Test func countsLatestVotes() throws {
		let results = Self.results([
			try Self.vote("@x:a", ["b"], at: 2), try Self.vote("@x:a", ["a"], at: 1),
			try Self.vote("@y:a", ["b", "b", "c"], at: 3), try Self.vote("@z:a", ["nope", "c"], at: 4),
		])
		#expect(results.votes == ["@x:a": ["b"], "@y:a": ["b"], "@z:a": ["c"]])
		#expect(results.voters(for: "b") == ["@x:a", "@y:a"])
		#expect(results.totalVotes == 3)
		#expect(!results.isClosed)
	}

	@Test func ignoresVotesAfterClosing() throws {
		let responses = [
			try Self.vote("@x:a", ["a"], at: 1), try Self.end("@x:a", at: 2), try Self.vote("@y:a", ["b"], at: 3),
		]
		#expect(!Self.results(responses).isClosed)
		let closed = Self.results(responses + [try Self.end("@mod:a", at: 4), try Self.vote("@z:a", ["c"], at: 5)])
		#expect(closed.isClosed)
		#expect(closed.votes.keys.sorted() == ["@x:a", "@y:a"])
	}

	@Test func limitsSelections() {
		#expect(Self.poll.toggling("c", in: ["a", "b"]) == ["b", "c"])
		#expect(Self.poll.toggling("a", in: ["a", "b"]) == ["b"])
	}

	@Test func parsesLocations() {
		#expect(GeoLocation(uri: "geo:60.17,24.94,10;u=35") == GeoLocation(latitude: 60.17, longitude: 24.94))
		#expect(GeoLocation(uri: "geo:91,0") == nil)
		#expect(GeoLocation(uri: "geo:a,1,2") == nil)
		#expect(GeoLocation(uri: "https://example.com") == nil)
		#expect(GeoLocation(latitude: -60.1699214, longitude: 0).uri == "geo:-60.169921,0")
	}

	@Test func parsesGIFs() throws {
		let klipy = GIFProvider.klipy.parse(["results": [[
			"id": "1", "title": "Cat", "content_description": "",
			"media_formats": ["webp": [
				"url": "https://static.klipy.com/ii/f87f46a2c5aeaeed4c68910815f73eaf/84/09/8l3Tirpu.webp",
				"dims": [220, 230], "size": 71688,
			]],
		], ["id": "2"]]])
		#expect(klipy.map(\.uri.string) == ["mxc://klipy.mau.dev/f87f46a2c5aeaeed4c68910815f73eaf84098l3Tirpu"])
		#expect(klipy.first?.title == "Cat")
		let tenor = GIFProvider.tenor.parse(["results": [[
			"id": "2",
			"media_formats": ["webp": ["url": "https://media.tenor.com/aGj-frNYMFEAAAAx/cat.webp", "dims": [1, 2]]],
		]]])
		#expect(tenor.first?.uri.string == "mxc://tenor.mau.dev/aGj-frNYMFEAAAAx")
		let giphy = GIFProvider.giphy.parse(["data": [[
			"id": "774u", "slug": "ai-cat",
			"images": ["original": [
				"webp": "https://media4.giphy.com/giphy.webp", "webp_size": "604566", "width": "480", "height": "360",
			]],
		]]])
		#expect(giphy.first?.messageContent["info"]?["h"] == 360)
		#expect(giphy.first?.uri.string == "mxc://giphy.mau.dev/774u")
	}
}
