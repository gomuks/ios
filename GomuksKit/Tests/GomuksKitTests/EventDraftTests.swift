import Testing
@testable import GomuksKit

struct EventDraftTests {
	@Test func editingKeepsContent() throws {
		let content: JSONValue = [
			"url": "https://example.com/a", "null": nil, "number": 9_007_199_254_740_991, "float": 0.5, "bool": true,
			"nested": ["array": [1, "“quotes”", [:]]],
		]
		let draft = EventDraft(type: "com.example", stateKey: "key", editing: content)
		#expect(draft.content.contains("https://example.com/a"))
		#expect(try draft.parsedContent() == content)
		#expect(draft.isValid)
	}

	@Test func emptyContentIsEditable() throws {
		let draft = EventDraft(type: "com.example", editing: [:])
		#expect(draft.content == EventDraft.emptyJSON)
		#expect(try draft.parsedContent() == [:])
	}

	@Test(arguments: ["", "{", "[]", "null", "\"text\"", #"{"a": 1,, }"#, "{“a”: 1}"])
	func rejectsInvalidContent(_ text: String) {
		let draft = EventDraft(type: "com.example", content: text)
		#expect(!draft.isValid)
		#expect(throws: EventDraft.InvalidJSONError(field: "The content of com.example")) { try draft.parsedContent() }
	}

	@Test func requiresType() {
		#expect(!EventDraft().isValid)
		#expect(EventDraft(type: "com.example").isValid)
	}
}

@MainActor
struct EventSavingTests {
	private nonisolated static let type = "com.example"
	private let storage = BackendStorage(.random())

	private nonisolated static func event(
		_ rowID: Int, _ content: JSONValue, type: String = type, stateKey: String = ""
	) -> JSONValue {
		[
			"rowid": .int(Int64(rowID)), "event_id": .string("$\(rowID)"), "room_id": "!a", "sender": "@a:example.com",
			"type": .string(type), "state_key": .string(stateKey), "content": content,
		]
	}

	private func makeClient(
		hasMemberList: Bool = true, respond: @escaping @Sendable (String, JSONValue) throws -> JSONValue
	) throws -> (client: Client, connection: FakeConnection, room: RoomStore) {
		let connection = FakeConnection([], respond: respond)
		let client = Client(connection: connection, storage: storage)
		client.store.applySync(SyncComplete(["rooms": ["!a": [
			"meta": ["room_id": "!a", "name": "A", "has_member_list": .bool(hasMemberList)],
			"events": [Self.event(1, ["value": 1])], "state": [Self.type: ["": 1]],
		]]]))
		return (client, connection, try #require(client.store.rooms["!a"]))
	}

	private let draft = EventDraft(type: type, editing: ["value": 3])

	@Test func savesUnchangedState() async throws {
		let (client, connection, room) = try makeClient { command, _ in
			command == "set_state" ? "$3" : [Self.event(1, ["value": 1])]
		}
		try await client.save(draft, to: .state(room), replacing: ["value": 1])
		#expect(await connection.commands == ["get_specific_room_state", "set_state"])
	}

	@Test func detectsStateChangedBeforeSyncing() async throws {
		let (client, connection, room) = try makeClient { _, _ in [Self.event(2, ["value": 2])] }
		await #expect(throws: EventDraft.ConflictError(current: ["value": 2])) {
			try await client.save(draft, to: .state(room), replacing: ["value": 1])
		}
		#expect(await connection.commands == ["get_specific_room_state"])
		#expect(room.stateEvent(Self.type)?.content == ["value": 2])
		try await client.save(draft, to: .state(room), replacing: ["value": 2])
		#expect(await connection.commands.last == "set_state")
	}

	@Test func doesNotSaveStateIfCheckFails() async throws {
		for respond in [
			{ _, _ in throw BackendError.command("Failed") }, { _, _ in ["unexpected": true] }, { _, _ in [[:]] },
		] as [@Sendable (String, JSONValue) throws -> JSONValue] {
			let (client, connection, room) = try makeClient(respond: respond)
			await #expect(throws: BackendError.self) {
				try await client.save(draft, to: .state(room), replacing: ["value": 1])
			}
			#expect(await connection.commands == ["get_specific_room_state"])
		}
	}

	@Test(arguments: [true, false])
	func detectsUncachedMember(backendHasMember: Bool) async throws {
		let member = Self.event(5, ["membership": "join"], type: EventType.member, stateKey: "@b:example.com")
		let (client, connection, room) = try makeClient(hasMemberList: backendHasMember) { command, data in
			if command == "get_room_state" {
				#expect(data["fetch_members"] == true)
				return [member]
			}
			return backendHasMember ? [member] : []
		}
		let draft = EventDraft(type: EventType.member, stateKey: "@b:example.com", editing: ["membership": "leave"])
		await #expect(throws: EventDraft.ConflictError(current: ["membership": "join"])) {
			try await client.save(draft, to: .state(room), replacing: nil)
		}
		#expect(await connection.commands
			== ["get_specific_room_state"] + (backendHasMember ? [] : ["get_room_state"]))
	}

	@Test func createsNewState() async throws {
		let (client, connection, room) = try makeClient { _, _ in [] }
		let draft = EventDraft(type: EventType.member, stateKey: "@b:example.com", editing: ["membership": "invite"])
		try await client.save(draft, to: .state(room), replacing: nil)
		#expect(await connection.commands == ["get_specific_room_state", "set_state"])
	}

	@Test func detectsChangedAccountData() async throws {
		let connection = FakeConnection([
			StreamMessage(requestID: -1, command: "sync_complete", data: [
				"account_data": [Self.type: ["content": ["value": 1]]],
				"rooms": ["!a": [
					"meta": ["room_id": "!a", "name": "A"], "account_data": [Self.type: ["content": ["value": 2]]],
				]],
			]),
			StreamMessage(requestID: -2, command: "init_complete", data: [:]),
		])
		let client = Client(connection: connection, storage: storage)
		await #expect(throws: BackendError.self) {
			try await client.save(draft, to: .accountData(nil), replacing: nil)
		}
		client.start()
		for _ in 0..<500 where !client.isInitialized {
			try await Task.sleep(for: .milliseconds(10))
		}
		let room = try #require(client.store.rooms["!a"])
		await #expect(throws: EventDraft.ConflictError(current: ["value": 1])) {
			try await client.save(draft, to: .accountData(nil), replacing: nil)
		}
		await #expect(throws: EventDraft.ConflictError(current: ["value": 2])) {
			try await client.save(draft, to: .accountData(room), replacing: ["value": 1])
		}
		#expect(await !connection.commands.contains("set_account_data"))
		try await client.save(draft, to: .accountData(nil), replacing: ["value": 1])
		try await client.save(draft, to: .accountData(room), replacing: ["value": 2])
		#expect(await connection.commands.filter { $0 == "set_account_data" }.count == 2)
		await client.reset()
		storage.delete(keepingDevicePreferences: false)
	}
}
