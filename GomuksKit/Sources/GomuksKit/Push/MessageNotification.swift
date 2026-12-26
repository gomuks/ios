import Foundation
import UserNotifications

/// The parts of a displayed notification that are needed for handling it later.
public struct MessageNotification: Sendable, Hashable {
	public static let category = "message"

	public let backendID: BackendID
	public let roomID: String
	public let roomName: String
	public let eventID: String
	public let timestamp: Int

	public init(_ message: PushPayload.Message, backendID: BackendID) {
		self.backendID = backendID
		roomID = message.roomID
		roomName = message.roomName
		eventID = message.eventID
		timestamp = message.timestamp
	}

	public init?(userInfo: [AnyHashable: Any]) {
		guard let roomID = userInfo["room_id"] as? String, let eventID = userInfo["event_id"] as? String else {
			return nil
		}
		backendID = (userInfo["backend_id"] as? String).map(BackendID.init(rawValue:)) ?? .original
		self.roomID = roomID
		self.eventID = eventID
		roomName = userInfo["room_name"] as? String ?? "Unnamed room"
		timestamp = userInfo["timestamp"] as? Int ?? 0
	}

	public var userInfo: [AnyHashable: Any] {
		[
			"backend_id": backendID.rawValue, "room_id": roomID, "room_name": roomName, "event_id": eventID,
			"timestamp": timestamp,
		]
	}

	public var room: RoomReference { RoomReference(backendID: backendID, roomID: roomID) }

	/// Removes delivered notifications of a backend that match a condition.
	public static func removeDelivered(
		from backendID: BackendID, where condition: @Sendable (Self) -> Bool = { _ in true }
	) async {
		let center = UNUserNotificationCenter.current()
		let identifiers = await center.deliveredNotifications().map(\.request).filter { request in
			Self(userInfo: request.content.userInfo).map { $0.backendID == backendID && condition($0) } ?? false
		}.map(\.identifier)
		if !identifiers.isEmpty {
			center.removeDeliveredNotifications(withIdentifiers: identifiers)
		}
	}

	public static func removeDismissed(by payload: PushPayload, from backendID: BackendID) async {
		if !payload.dismissedRooms.isEmpty {
			await removeDelivered(from: backendID, where: payload.dismisses)
		}
	}
}
