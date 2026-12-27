import Foundation
import Testing
@testable import GomuksKit

@MainActor
struct RawCommandTests {
	private static let content: JSONValue = [
		"msgtype": "m.text", "body": "two  spaces, \"quotes\" \\ and\n\n  lines /", "m.mentions": [:], "number": 1.5,
	]
	private static let commands = ["raw", "unencryptedraw", "rawstate"].compactMap { name in
		let keys = ["event_type"] + (name == "rawstate" ? ["state_key"] : []) + ["json"]
		return BotCommand([
			"command": .string(name),
			"parameters": .array(keys.map {
				["key": .string($0), "schema": ["schema_type": "primitive", "type": "string"]]
			}),
		], source: BotCommand.gomuksSource)
	}

	private let store: StateStore

	init() throws {
		let defaults = try #require(UserDefaults(suiteName: "test-\(UUID().uuidString)"))
		store = StateStore(preferences: PreferenceStore(defaults: defaults))
	}

	private func room(isEncrypted: Bool = false) throws -> RoomStore {
		var meta: [String: JSONValue] = ["room_id": "!a", "name": "A", "sorting_timestamp": 1]
		if isEncrypted {
			meta["encryption_event"] = ["algorithm": "m.megolm.v1.aes-sha2"]
		}
		store.applySync(SyncComplete(["rooms": ["!a": [
			"meta": .object(meta),
			"state": ["m.room.member": ["@alice:example.com": 1]],
			"events": [[
				"rowid": 1, "event_id": "$1", "sender": "@alice:example.com", "type": "m.room.member",
				"state_key": "@alice:example.com",
				"content": ["membership": "join", "displayname": "Alice", "avatar_url": "mxc://example.com/alice"],
			]],
		]]]))
		return try #require(store.rooms["!a"])
	}

	private func event(_ extra: [String: JSONValue] = [:]) throws -> Event {
		try #require(Event(JSONValue.object([
			"rowid": 2, "event_id": "$2", "sender": "@alice:example.com", "type": "m.room.message",
			"content": Self.content,
		]).merging(extra)))
	}

	private func parse(_ text: String) throws -> (name: String, arguments: [String: JSONValue], content: JSONValue) {
		let invocation = try #require(CommandInvocation(parsing: text, commands: Self.commands))
		#expect(!invocation.isIncomplete)
		let json = try #require(invocation.arguments["json"]?.string)
		return (invocation.command.name, invocation.arguments, try JSONValue(parsing: Data(json.utf8)))
	}

	@Test func keepsContent() throws {
		let command = try parse(room().rawCommand(for: event()))
		#expect(command.name == "raw")
		#expect(command.arguments["event_type"] == "m.room.message")
		#expect(command.content == Self.content)
	}

	@Test func keepsEncryption() throws {
		let room = try room(isEncrypted: true)
		#expect(try parse(room.rawCommand(for: event())).name == "unencryptedraw")
		let encrypted = try event([
			"type": "m.room.encrypted", "content": [:], "decrypted_type": "m.room.message", "decrypted": Self.content,
		])
		let command = try parse(room.rawCommand(for: encrypted))
		#expect(command.name == "raw")
		#expect(command.arguments["event_type"] == "m.room.message")
		#expect(command.content == Self.content)
	}

	@Test(arguments: ["", "@alice:example.com", "with \"quotes\" and spaces"])
	func keepsStateKey(_ stateKey: String) throws {
		let command = try parse(room().rawCommand(for: event(["type": "com.example.state", "state_key": .string(stateKey)])))
		#expect(command.name == "rawstate")
		#expect(command.arguments["state_key"] == .string(stateKey))
		#expect(command.content == Self.content)
	}

	@Test func requiresStateKey() {
		#expect(CommandInvocation(parsing: "/rawstate m.room.name", commands: Self.commands)?.isIncomplete == true)
	}

	@Test func includesProfile() throws {
		let room = try room()
		let key = PerMessageProfile.key
		let command = try parse(room.rawCommand(for: event(), includingProfile: true))
		#expect(command.content == Self.content.setting(key, [
			"id": "@alice:example.com", "displayname": "Alice", "avatar_url": "mxc://example.com/alice",
		]))

		let unknown = try parse(room.rawCommand(for: event(["sender": "@bob:example.com"]), includingProfile: true))
		#expect(unknown.content[key] == ["id": "@bob:example.com", "displayname": "bob", "avatar_url": ""])

		let existing = Self.content.setting(key, ["id": "meow"])
		#expect(try parse(room.rawCommand(for: event(["content": existing]), includingProfile: true)).content == existing)
	}

	@Test func copiesCommandOutput() throws {
		let output = try event([
			"sender": "@gomuks", "content": [:], "local_content": ["sanitized_html": "<b>meow</b>"],
		])
		let command = try parse(room().rawCommand(for: output, includingProfile: true))
		#expect(command.content["formatted_body"] == "<b>meow</b>")
		#expect(command.content[PerMessageProfile.key]?["displayname"] == "gomuks")
	}
}
