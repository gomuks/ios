import Foundation
import UserNotifications

/// The parts of a displayed notification that are needed for handling it later.
public struct MessageNotification: Sendable, Hashable {
	public static let category = "message"

	public let roomID: String
	public let roomName: String
	public let eventID: String
	public let timestamp: Int

	public init(_ message: PushPayload.Message) {
		roomID = message.roomID
		roomName = message.roomName
		eventID = message.eventID
		timestamp = message.timestamp
	}

	public init?(userInfo: [AnyHashable: Any]) {
		guard let roomID = userInfo["room_id"] as? String, let eventID = userInfo["event_id"] as? String else {
			return nil
		}
		self.roomID = roomID
		self.eventID = eventID
		roomName = userInfo["room_name"] as? String ?? "Unnamed room"
		timestamp = userInfo["timestamp"] as? Int ?? 0
	}

	public var userInfo: [AnyHashable: Any] {
		["room_id": roomID, "room_name": roomName, "event_id": eventID, "timestamp": timestamp]
	}

	/// Removes delivered notifications that match a condition.
	public static func removeDelivered(where condition: @Sendable (Self) -> Bool) async {
		let center = UNUserNotificationCenter.current()
		let identifiers = await center.deliveredNotifications().map(\.request).filter { request in
			Self(userInfo: request.content.userInfo).map(condition) ?? false
		}.map(\.identifier)
		if !identifiers.isEmpty {
			center.removeDeliveredNotifications(withIdentifiers: identifiers)
		}
	}

	public static func dismiss(_ dismissals: [PushPayload.Dismissal]) async {
		guard !dismissals.isEmpty else {
			return
		}
		await removeDelivered { notification in
			dismissals.contains { $0.applies(toMessageIn: notification.roomID, at: notification.timestamp) }
		}
	}
}
