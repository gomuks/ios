import GomuksKit
import OSLog
import UIKit
import UserNotifications

private let log = Logger(subsystem: "app.gomuks.ios", category: "push")

final class AppDelegate: NSObject, UIApplicationDelegate {
	private enum Action {
		static let reply = "reply"
		static let markRead = "mark-read"
	}

	let sessions: SessionManager
	let calls: CallManager

	override init() {
		sessions = SessionManager()
		calls = CallManager(sessions: sessions)
		super.init()
	}

	func application(
		_ application: UIApplication, didFinishLaunchingWithOptions options: [UIApplication.LaunchOptionsKey: Any]?
	) -> Bool {
		let center = UNUserNotificationCenter.current()
		center.delegate = self
		center.setNotificationCategories([
			UNNotificationCategory(
				identifier: MessageNotification.category,
				actions: [
					UNTextInputNotificationAction(
						identifier: Action.reply, title: "Reply", options: [],
						icon: UNNotificationActionIcon(systemImageName: "arrowshape.turn.up.left"),
						textInputButtonTitle: "Send", textInputPlaceholder: "Message"
					),
					UNNotificationAction(
						identifier: Action.markRead, title: "Mark as Read", options: [],
						icon: UNNotificationActionIcon(systemImageName: "checkmark.message")
					),
				],
				intentIdentifiers: [], hiddenPreviewsBodyPlaceholder: "New message"
			),
		])
		return true
	}

	func application(_ application: UIApplication, didRegisterForRemoteNotificationsWithDeviceToken token: Data) {
		Task { await sessions.push.register(token: token) }
	}

	func application(_ application: UIApplication, didFailToRegisterForRemoteNotificationsWithError error: any Error) {
		sessions.push.registrationFailed(error)
	}

	/// Handles pushes sent when messages are read on another device.
	func application(
		_ application: UIApplication, didReceiveRemoteNotification userInfo: [AnyHashable: Any]
	) async -> UIBackgroundFetchResult {
		do {
			try await sessions.handleBackgroundPush(userInfo)
			return .newData
		} catch {
			log.error("Failed to handle background push: \(error)")
			return .failed
		}
	}

	private func perform(_ action: String, on notification: MessageNotification, text: String?) async {
		guard let session = sessions.session(for: notification.backendID) else {
			return
		}
		do {
			switch action {
			case Action.reply:
				guard let text, !text.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty else {
					return
				}
				try await session.client.reply(to: notification, text: text)
			case Action.markRead:
				try await session.client.markRead(notification)
			case UNNotificationDefaultActionIdentifier:
				sessions.select(notification.backendID)
				session.open(notification)
				return
			default:
				return
			}
			await MessageNotification.removeDelivered(from: notification.backendID) { $0.roomID == notification.roomID }
		} catch {
			log.error("Failed to perform notification action \(action): \(error)")
			if action == Action.reply {
				await showReplyError(error, for: notification, text: text ?? "")
			}
		}
	}

	private func showReplyError(_ error: any Error, for notification: MessageNotification, text: String) async {
		let content = UNMutableNotificationContent()
		content.title = "Couldn't send message to \(notification.roomName)"
		content.subtitle = error.localizedDescription
		content.body = text
		content.sound = .default
		content.userInfo = notification.userInfo
		content.threadIdentifier = notification.room.conversationID
		content.categoryIdentifier = MessageNotification.category
		try? await UNUserNotificationCenter.current()
			.add(UNNotificationRequest(identifier: UUID().uuidString, content: content, trigger: nil))
	}
}

// The async versions of these methods would call the completion handlers on a background thread, which UIKit doesn't allow.
extension AppDelegate: @MainActor UNUserNotificationCenterDelegate {
	func userNotificationCenter(
		_ center: UNUserNotificationCenter, willPresent notification: UNNotification,
		withCompletionHandler completionHandler: @escaping (UNNotificationPresentationOptions) -> Void
	) {
		let content = notification.request.content
		let room = MessageNotification(userInfo: content.userInfo)?.room
		if let room, room == sessions.current?.selectedRoom, UIApplication.shared.applicationState == .active {
			completionHandler([])
		} else {
			completionHandler(content.interruptionLevel == .passive ? [.list, .badge] : [.banner, .list, .sound, .badge])
		}
	}

	func userNotificationCenter(
		_ center: UNUserNotificationCenter, didReceive response: UNNotificationResponse,
		withCompletionHandler completionHandler: @escaping () -> Void
	) {
		guard let notification = MessageNotification(userInfo: response.notification.request.content.userInfo) else {
			completionHandler()
			return
		}
		let action = response.actionIdentifier
		let text = (response as? UNTextInputNotificationResponse)?.userText
		let background = UIApplication.shared.beginBackgroundTask()
		Task {
			await perform(action, on: notification, text: text)
			completionHandler()
			UIApplication.shared.endBackgroundTask(background)
		}
	}
}
