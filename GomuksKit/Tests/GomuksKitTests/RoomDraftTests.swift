import Testing
@testable import GomuksKit

struct RoomDraftTests {
	private let encryption: JSONValue = [
		"type": "m.room.encryption", "content": ["algorithm": "m.megolm.v1.aes-sha2"],
	]

	@Test func defaultsMatchWeb() throws {
		#expect(try RoomDraft().request() == [
			"preset": "private_chat", "is_direct": false, "invite": [], "initial_state": [encryption],
			"room_version": "12", "creation_content": [:], "power_level_content_override": [:],
		])
	}

	@Test func includesAllOptions() throws {
		var draft = RoomDraft()
		draft.name = "Meow"
		draft.topic = "Meowing"
		draft.aliasLocalpart = "meow"
		draft.preset = .publicChat
		draft.invites = [.init(userID: " @a:example.com"), .init()]
		draft.roomVersion = "11"
		draft.customRoomID = "!meow:example.com"
		draft.createTimestamp = "123"
		draft.powerLevelOverride = #"{"invite": 50}"#
		draft.creationContent = #"{"m.federate": false}"#
		draft.initialState = [.init(type: "com.example", stateKey: "key", content: #"{"a": 1}"#), .init()]
		#expect(try draft.request() == [
			"name": "Meow", "topic": "Meowing", "room_alias_name": "meow", "preset": "public_chat", "is_direct": false,
			"invite": ["@a:example.com"], "room_version": "11", "fi.mau.room_id": "!meow:example.com",
			"power_level_content_override": ["invite": 50], "creation_content": ["m.federate": false],
			"initial_state": [["type": "com.example", "state_key": "key", "content": ["a": 1]]],
		])
	}

	@Test func kindAppliesTemplate() throws {
		var draft = RoomDraft()
		draft.creationContent = #"{"m.federate": false}"#
		draft.kind = .space
		#expect(draft.kind == .space)
		#expect(!draft.isEncrypted)
		var request = try draft.request()
		#expect(request["creation_content"] == ["m.federate": false, "type": "m.space"])
		#expect(request["power_level_content_override"] == ["events_default": 100])

		draft.kind = .directChat
		#expect(draft.kind == .directChat)
		#expect(draft.isEncrypted)
		#expect(draft.preset == .trustedPrivateChat)
		#expect(draft.invites.count == 1)
		request = try draft.request()
		#expect(request["is_direct"] == true)
		#expect(request["creation_content"] == ["m.federate": false])
		#expect(request["power_level_content_override"] == [:])

		draft.kind = .room
		#expect(draft.kind == .room)
		#expect(draft.preset == .privateChat)
	}

	@Test func publicRoomsArentEncryptedByDefault() {
		var draft = RoomDraft()
		draft.preset = .publicChat
		#expect(!draft.isEncrypted)
		draft.isEncrypted = true
		draft.preset = .publicChat
		#expect(draft.isEncrypted)
	}

	@Test func derivesRoomIDFromTimestamp() throws {
		var draft = RoomDraft()
		draft.customRoomID = "!ignored:example.com"
		#expect(try draft.roomIDCalculation() == nil)
		#expect(try draft.request()["fi.mau.room_id"] == nil)
		draft.createTimestamp = "123"
		#expect(try draft.roomIDCalculation() == ["timestamp": 123, "content": ["room_version": "12"]])
		let request = try draft.request(derivedRoomID: "!hash")
		#expect(request["fi.mau.room_id"] == "!hash")
		#expect(request["fi.mau.origin_server_ts"] == 123)
		draft.roomVersion = ""
		#expect(try draft.roomIDCalculation() == nil)
	}

	@Test func rejectsInvalidJSON() {
		var draft = RoomDraft()
		draft.creationContent = "[]"
		#expect(throws: EventDraft.InvalidJSONError(field: "Creation content")) { try draft.request() }
		draft.creationContent = "{}"
		draft.initialState = [.init(type: "com.example", content: "{")]
		#expect(throws: EventDraft.InvalidJSONError(field: "The content of com.example")) { try draft.request() }
	}
}
