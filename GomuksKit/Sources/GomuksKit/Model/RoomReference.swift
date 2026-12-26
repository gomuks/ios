import Foundation

/// A room that's identified outside of a session, as different backends can be in the same room.
public struct RoomReference: Hashable, Sendable {
	public let backendID: BackendID
	public let roomID: String

	public init(backendID: BackendID, roomID: String) {
		self.backendID = backendID
		self.roomID = roomID
	}

	/// Parses an identifier that was given to the system. Rooms of the original backend don't have a prefix, so that
	/// notifications and suggestions from old versions still work.
	public init(conversationID: String) {
		if !conversationID.hasPrefix("!"), let separator = conversationID.firstIndex(of: "/") {
			backendID = BackendID(rawValue: String(conversationID[..<separator]))
			roomID = String(conversationID[conversationID.index(after: separator)...])
		} else {
			backendID = .original
			roomID = conversationID
		}
	}

	public var conversationID: String {
		backendID == .original ? roomID : "\(backendID.rawValue)/\(roomID)"
	}
}
