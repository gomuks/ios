import Foundation

/// A button attached to a message, as defined in MSC4604.
public struct MessageButton: Sendable, Hashable, Identifiable {
	public enum Style: String, Sendable {
		case neutral = "", primary, secondary, success, warning, danger
	}

	public enum Action: Sendable, Hashable {
		case link(URL)
		case copy(String)
		case command(BotCommand)
	}

	public struct Icon: Sendable, Hashable {
		public let emoji: String?
		public let uri: ContentURI?
		public let isEncrypted: Bool
	}

	public let id: String
	public let label: String
	public let icon: Icon?
	public let style: Style
	/// Nil if the button can't be used by this user or in this app.
	public let action: Action?
	fileprivate let row: Int?

	private static let allowedSchemes = ["http", "https", "mailto", "matrix"]

	init?(_ json: JSONValue, event: Event, ownUserID: String) {
		guard let id = json["id"]?.nonEmptyString else {
			return nil
		}
		self.id = id
		label = json["label"]?.string ?? ""
		let encryptedURI = ContentURI(json["icon"]?["file"]?["url"]?.string)
		let uri = encryptedURI ?? ContentURI(json["icon"]?["url"]?.string)
		let emoji = json["icon"]?["emoji"]?.nonEmptyString
		icon = uri != nil || emoji != nil ? Icon(emoji: emoji, uri: uri, isEncrypted: encryptedURI != nil) : nil
		guard icon != nil || !label.isEmpty else {
			return nil
		}
		style = json["style"]?.string.flatMap(Style.init) ?? .neutral
		row = json["row"]?.int
		if let targets = json["target_users"]?.array, !targets.contains(.string(ownUserID)) {
			action = nil
		} else {
			action = json["action"].flatMap { Self.parseAction($0, sender: event.sender) }
		}
	}

	private static func parseAction(_ json: JSONValue, sender: String) -> Action? {
		switch json["type"]?.string {
		case "link":
			guard let url = json["url"]?.string.flatMap(URL.init(string:)),
				let scheme = url.scheme?.lowercased(), allowedSchemes.contains(scheme) else {
				return nil
			}
			return .link(url)
		case "copy": return json["text"]?.string.map(Action.copy)
		case "command": return BotCommand(json, source: sender).map(Action.command)
		default: return nil
		}
	}

	/// Returns the buttons in a message grouped into rows. Invalid row numbers cause all buttons to be in a single row.
	public static func rows(in event: Event, ownUserID: String) -> [[MessageButton]] {
		let buttons = (event.content["com.beeper.msc4604.buttons"]?.array ?? []).compactMap {
			MessageButton($0, event: event, ownUserID: ownUserID)
		}
		var rows: [[MessageButton]] = []
		var current = 1
		for button in buttons {
			guard let row = button.row, row == current || (row == current + 1 && !rows.isEmpty), row <= 16 else {
				return [buttons]
			}
			if rows.isEmpty || row != current {
				rows.append([])
			}
			rows[rows.count - 1].append(button)
			current = row
		}
		return rows
	}

	/// The type and content of the event that tells the bot about the button being pressed.
	public func press(_ invocation: CommandInvocation, on event: Event) -> (type: String, content: JSONValue) {
		var content: [String: JSONValue] = [
			"org.matrix.msc4391.command": [
				"command": .string(invocation.command.name), "arguments": .object(invocation.arguments),
			],
			"com.beeper.msc4604.button_press": ["button_id": .string(id), "event_id": .string(event.eventID)],
			"m.mentions": ["user_ids": [.string(event.sender)]],
		]
		if let threadRoot = event.threadRoot {
			content["m.relates_to"] = ["rel_type": "m.thread", "event_id": .string(threadRoot)]
		}
		if invocation.command.hidesInvocation {
			return ("org.matrix.msc4391.command_invocation", .object(content))
		}
		content["msgtype"] = "m.text"
		content["body"] = .string(preview(invocation))
		return (EventType.message, .object(content))
	}

	public func preview(_ invocation: CommandInvocation) -> String {
		invocation.text(forButton: label.isEmpty ? id : label)
	}
}
