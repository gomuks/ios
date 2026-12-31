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

extension BackendConnection {
	public func isEncrypted(_ target: ShareTarget) async throws -> Bool {
		let events = try await execute("get_specific_room_state", ["keys": [
			["room_id": .string(target.id), "type": .string(EventType.encryption), "state_key": ""],
		]])
		return events.array?.isEmpty == false
	}

	/// Returns the IDs of the rooms that the user can't send messages to.
	public func readOnlyRooms(in targets: [ShareTarget], userID: String) async throws -> Set<String> {
		let types = [EventType.powerLevels, EventType.create, EventType.encryption, EventType.tombstone]
		let response = try await execute("get_specific_room_state", ["keys": .array(targets.flatMap { target in
			types.map { ["room_id": .string(target.id), "type": .string($0), "state_key": ""] }
		})])
		let events = Dictionary(grouping: (response.array ?? []).compactMap(Event.init), by: \.roomID)
		return Set(events.filter { _, state in
			let powerLevels = PowerLevels(
				content: state.first { $0.type == EventType.powerLevels }?.content,
				createEvent: state.first { $0.type == EventType.create }
			)
			let isEncrypted = state.contains { $0.type == EventType.encryption }
			return state.contains { $0.type == EventType.tombstone }
				|| !powerLevels.canSendMessages(userID, isEncrypted: isEncrypted)
		}.keys)
	}

	public func send(_ text: String, content: JSONValue? = nil, to target: ShareTarget) async throws {
		// Shared text should never be treated as a command.
		let text = text.hasPrefix("/") ? "/\(text)" : text
		var params: [String: JSONValue] = ["room_id": .string(target.id), "text": .string(text)]
		params["base_content"] = content
		_ = try await execute("send_message", .object(params))
	}
}
