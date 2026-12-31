import Testing
@testable import GomuksKit

@MainActor
struct ResyncTests {
	private nonisolated static func event(_ rowID: Int, position: Int = 0, stateKey: String? = nil) -> JSONValue {
		var event: [String: JSONValue] = [
			"rowid": .int(Int64(rowID)), "event_id": .string("$\(rowID)"), "room_id": "!a", "sender": "@a:example.com",
			"type": "com.example", "timeline_rowid": .int(Int64(position)), "content": [:],
		]
		event["state_key"] = stateKey.map(JSONValue.string)
		return .object(event)
	}

	private func makeClient(
		respond: @escaping @Sendable (String, JSONValue) throws -> JSONValue
	) throws -> (client: Client, room: RoomStore) {
		let client = Client(connection: FakeConnection([], respond: respond), storage: BackendStorage(.random()))
		client.store.applySync(SyncComplete(["rooms": ["!a": [
			"meta": ["room_id": "!a", "name": "A", "has_member_list": true],
			"events": [Self.event(1, stateKey: "old"), Self.event(2)], "state": ["com.example": ["old": 1]],
			"timeline": [["timeline_rowid": 5, "event_rowid": 2]],
		]]]))
		return (client, try #require(client.store.rooms["!a"]))
	}

	@Test func resyncReplacesState() async throws {
		let (client, room) = try makeClient { command, data in
			#expect(command == "get_room_state")
			#expect(data["refetch"] == true)
			#expect(data["include_members"] == true)
			return [Self.event(3, stateKey: "new")]
		}
		try await client.resyncRoomState(room)
		#expect(room.stateKeys("com.example") == ["new"])
		#expect(room.hasFullMemberList)
	}

	@Test func resetReplacesTimeline() async throws {
		let (client, room) = try makeClient { command, data in
			#expect(command == "paginate")
			#expect(data["reset"] == true)
			#expect(data["max_timeline_id"] == 0)
			return ["events": [Self.event(4, position: -2), Self.event(3, position: -3)], "has_more": false]
		}
		try await client.resetTimeline(room)
		#expect(room.timeline.map(\.rowID) == [3, 4])
		#expect(!room.hasMoreHistory)
		#expect(!room.isPaginating)
	}

	@Test func failedResetKeepsTimeline() async throws {
		let (client, room) = try makeClient { _, _ in throw BackendError.command("Failed") }
		await #expect(throws: BackendError.self) { try await client.resetTimeline(room) }
		#expect(room.timeline.map(\.rowID) == [2])
		#expect(room.hasMoreHistory)
		#expect(!room.isPaginating)
	}

	@Test func paginationContinuesAfterReset() async throws {
		let (client, room) = try makeClient { _, data in
			guard data["max_timeline_id"] == 10 else {
				throw BackendError.command("context canceled")
			}
			return ["events": [Self.event(4, position: 9)], "has_more": false]
		}
		let load = Task { try await client.loadMoreHistory(room) }
		try await Task.sleep(for: .milliseconds(50))
		client.store.applySync(SyncComplete(["rooms": ["!a": [
			"events": [Self.event(5)], "reset": true, "timeline": [["timeline_rowid": 10, "event_rowid": 5]],
		]]]))
		try await load.value
		#expect(room.timeline.map(\.rowID) == [4, 5])
		#expect(!room.isPaginating)
	}

	@Test func paginationFailsWithoutReset() async throws {
		let (client, room) = try makeClient { _, _ in throw BackendError.command("Failed") }
		await #expect(throws: BackendError.self) { try await client.loadMoreHistory(room) }
		#expect(room.timeline.map(\.rowID) == [2])
		#expect(!room.isPaginating)
	}

	@Test func syncAfterPaginationDoesNotDuplicateEvents() async throws {
		let (client, room) = try makeClient { _, _ in
			["events": [Self.event(5, position: 11), Self.event(4, position: 10)], "has_more": false]
		}
		room.collectGarbage()
		try await client.loadMoreHistory(room)
		client.store.applySync(SyncComplete(["rooms": ["!a": [
			"events": [Self.event(4), Self.event(5), Self.event(6)],
			"timeline": [
				["timeline_rowid": 10, "event_rowid": 4], ["timeline_rowid": 11, "event_rowid": 5],
				["timeline_rowid": 12, "event_rowid": 6],
			],
		]]]))
		#expect(room.timeline.map(\.rowID) == [4, 5, 6])
	}
}
