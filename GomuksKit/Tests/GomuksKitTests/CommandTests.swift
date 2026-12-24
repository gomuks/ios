import Foundation
import Testing
@testable import GomuksKit

struct CommandTests {
	private static func load(_ name: String) throws -> JSONValue {
		let url = Bundle.module.resourceURL?.appending(path: "Resources/\(name).json")
		return try JSONValue(parsing: Data(contentsOf: #require(url)))
	}

	@Test func parsesQuotedStrings() throws {
		for test in try #require(Self.load("parse_quote").array) {
			let output = CommandText.parseQuoted((test["input"]?.string ?? "")[...])
			let expected = try #require(test["output"]?.array)
			#expect(
				[.string(output.word), .string(String(output.rest)), .bool(output.wasQuoted)] == expected,
				"\(test["name"]?.string ?? "")"
			)
		}
	}

	/// The test data is copied from gomuks web.
	@Test(arguments: ["flags", "room_id_or_alias", "room_reference_list", "simple", "tail"])
	func parsesArguments(file: String) throws {
		let data = try Self.load("commands/\(file)")
		let spec = try #require(data["spec"])
		let command = try #require(BotCommand(spec, source: spec["source"]?.string ?? ""))
		for test in data["tests"]?.array ?? [] {
			let name = "\(test["name"]?.string ?? "")"
			let invocation = CommandInvocation(parsing: test["input"]?.string ?? "", commands: [command])
			#expect(invocation?.arguments == test["output"]?.object, "\(name)")
		}
	}

	private static let invite = BotCommand([
		"command": "invite", "aliases": ["add"],
		"parameters": [
			["key": "user_id", "schema": ["schema_type": "primitive", "type": "user_id"]],
			["key": "reason", "schema": ["schema_type": "primitive", "type": "string"], "optional": true],
		],
	], source: BotCommand.gomuksSource)

	@Test func detectsMissingArguments() throws {
		let invite = try #require(Self.invite)
		#expect(CommandInvocation(parsing: "/invitee", commands: [invite]) == nil)
		#expect(CommandInvocation(parsing: "/invite", commands: [invite])?.isIncomplete == true)
		#expect(CommandInvocation(parsing: "/invite meow", commands: [invite])?.isIncomplete == true)
		let mention = "[Alice](https://matrix.to/#/@alice:example.com)"
		for text in ["/invite \(mention)", "/add @alice:example.com", "/invite@gomuks @alice:example.com"] {
			let invocation = try #require(CommandInvocation(parsing: text, commands: [invite]))
			#expect(invocation.arguments["user_id"] == "@alice:example.com")
			#expect(!invocation.isIncomplete)
		}
	}

	@Test func formatsCommands() throws {
		var invocation = CommandInvocation(try #require(Self.invite))
		invocation.arguments = ["user_id": "@alice:example.com", "reason": "very good"]
		#expect(invocation.text == #"/invite@gomuks @alice:example.com --reason="very good""#)
		#expect(CommandInvocation(parsing: invocation.text, commands: [invocation.command])?.arguments == invocation.arguments)
	}

	@Test func prefersLongestName() throws {
		let commands = ["alias", "alias add"].compactMap { BotCommand(["command": .string($0)], source: "@gomuks") }
		#expect(CommandInvocation(parsing: "/alias add meow", commands: commands)?.command.name == "alias add")
	}

	@Test func rejectsInvalidSchemas() {
		let nested: JSONValue = ["schema_type": "array", "items": ["schema_type": "array", "items": [:]]]
		#expect(BotCommand(["command": "a", "parameters": [["key": "b", "schema": nested]]], source: "@a:b") == nil)
		#expect(BotCommand(["command": "a", "parameters": "b"], source: "@a:b") == nil)
	}

	private static func event(_ buttons: JSONValue) throws -> Event {
		try #require(Event([
			"rowid": 1, "event_id": "$a", "sender": "@bot:example.com", "type": "m.room.message",
			"content": ["com.beeper.msc4604.buttons": buttons],
		]))
	}

	@Test func groupsButtonsIntoRows() throws {
		func labels(_ rows: [Int64]) throws -> [[String]] {
			let buttons = rows.map { ["id": .string("\($0)"), "label": .string("\($0)"), "row": .int($0)] as JSONValue }
			return MessageButton.rows(in: try Self.event(.array(buttons)), ownUserID: "@me:example.com").map { $0.map(\.label) }
		}
		#expect(try labels([1, 1, 2, 3]) == [["1", "1"], ["2"], ["3"]])
		#expect(try labels([1, 3]) == [["1", "3"]])
		#expect(try labels([2, 3]) == [["2", "3"]])
		#expect(try labels([]) == [])
	}

	@Test func pressesButtons() throws {
		let event = try Self.event([
			["id": "a", "label": "Do it", "action": [
				"type": "command", "command": "do",
				"parameters": [["key": "count", "schema": ["schema_type": "primitive", "type": "integer"]]],
			]],
			["id": "b", "label": "Other", "action": ["type": "copy", "text": "x"], "target_users": ["@bob:example.com"]],
			["id": "c", "label": "Bad link", "action": ["type": "link", "url": "javascript:alert(1)"]],
		])
		let buttons = MessageButton.rows(in: event, ownUserID: "@me:example.com").flatMap(\.self)
		#expect(buttons.map { $0.action == nil } == [false, true, true])
		guard case .command(let command)? = buttons.first?.action else {
			Issue.record("Expected a command")
			return
		}
		let press = buttons[0].press(CommandInvocation(command, arguments: ["count": 5]), on: event)
		#expect(press.type == "m.room.message")
		#expect(press.content["body"] == #"Clicked "Do it" with count=5"#)
		#expect(press.content["m.mentions"]?["user_ids"] == ["@bot:example.com"])
	}
}
