import Testing
@testable import GomuksKit

struct ShareTargetTests {
	private static func state(_ roomID: String, _ type: String, _ content: JSONValue) -> JSONValue {
		[
			"rowid": 1, "event_id": "$1", "room_id": .string(roomID), "sender": "@creator:example.com",
			"type": .string(type), "state_key": "", "content": content,
		]
	}

	private func readOnlyRooms(as userID: String) async throws -> Set<String> {
		let connection = FakeConnection([]) { _, _ in
			[
				Self.state("!announcements", EventType.powerLevels, ["events_default": 50, "users": ["@mod:example.com": 50]]),
				Self.state("!v12", EventType.powerLevels, ["events_default": 50]),
				Self.state("!v12", EventType.create, ["room_version": "12"]),
				Self.state("!encrypted", EventType.powerLevels, ["events": ["m.room.encrypted": 50]]),
				Self.state("!encrypted", EventType.encryption, ["algorithm": "m.megolm.v1.aes-sha2"]),
				Self.state("!unencrypted", EventType.powerLevels, ["events": ["m.room.encrypted": 50]]),
				Self.state("!tombstoned", EventType.tombstone, ["body": "Replaced"]),
				Self.state("!default", EventType.create, ["room_version": "11"]),
			]
		}
		return try await connection.readOnlyRooms(in: [ShareTarget(id: "!unknown", name: "Unknown")], userID: userID)
	}

	@Test func findsReadOnlyRooms() async throws {
		#expect(try await readOnlyRooms(as: "@me:example.com") == ["!announcements", "!v12", "!encrypted", "!tombstoned"])
		#expect(try await readOnlyRooms(as: "@mod:example.com") == ["!v12", "!encrypted", "!tombstoned"])
		#expect(try await readOnlyRooms(as: "@creator:example.com") == ["!announcements", "!encrypted", "!tombstoned"])
	}
}
