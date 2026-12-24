import Foundation

/// A room in the share extension, which doesn't have access to the normal room list.
public struct ShareTarget: Codable, Sendable, Hashable, Identifiable {
	/// Secrets in the keychain are loaded into memory at once, so the list shouldn't be too long.
	private static let maxCount = 500

	public let id: String
	public let name: String
	public let avatar: String?
	public let dmUserID: String?

	public init(id: String, name: String, avatar: String? = nil, dmUserID: String? = nil) {
		self.id = id
		self.name = name
		self.avatar = avatar
		self.dmUserID = dmUserID
	}

	/// Returns the rooms with the latest messages.
	public static func recent(in rooms: [RoomListEntry]) -> [ShareTarget] {
		rooms.filter { !$0.isInvite }.sorted { $0.sortingTimestamp > $1.sortingTimestamp }.prefix(maxCount).map {
			ShareTarget(id: $0.roomID, name: $0.name, avatar: $0.avatar, dmUserID: $0.dmUserID)
		}
	}

	public func matches(_ searchableQuery: String) -> Bool {
		searchableQuery.isEmpty || name.searchable.contains(searchableQuery)
	}
}

extension KeychainItem<[ShareTarget]> {
	public static var shareTargets: Self { Self(account: "share-targets") }
}

extension BackendConnection {
	public func isEncrypted(_ target: ShareTarget) async throws -> Bool {
		let events = try await execute("get_specific_room_state", ["keys": [
			["room_id": .string(target.id), "type": "m.room.encryption", "state_key": ""],
		]])
		return events.array?.isEmpty == false
	}

	public func send(_ text: String, content: JSONValue? = nil, to target: ShareTarget) async throws {
		// Shared text should never be treated as a command.
		let text = text.hasPrefix("/") ? "/\(text)" : text
		var params: [String: JSONValue] = ["room_id": .string(target.id), "text": .string(text)]
		params["base_content"] = content
		_ = try await execute("send_message", .object(params))
	}
}
