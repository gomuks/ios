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

	let account = Account()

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
		Task { await account.push.register(token: token, client: account.session?.client) }
	}

	func application(_ application: UIApplication, didFailToRegisterForRemoteNotificationsWithError error: any Error) {
		account.push.registrationFailed(error)
	}

	/// Handles pushes sent when messages are read on another device.
	func application(
		_ application: UIApplication, didReceiveRemoteNotification userInfo: [AnyHashable: Any]
	) async -> UIBackgroundFetchResult {
		guard let key = KeychainItem.pushIdentity.load()?.key else {
			return .failed
		}
		do {
			let payload = try PushPayload(userInfo: userInfo, key: key)
			await MessageNotification.removeDismissed(by: payload)
			if let unreadCount = payload.unreadCount {
				try await UNUserNotificationCenter.current().setBadgeCount(unreadCount)
			}
			return .newData
		} catch {
			log.error("Failed to handle background push: \(error)")
			return .failed
		}
	}

	private func perform(_ action: String, on notification: MessageNotification, text: String?) async {
		guard let session = account.session else {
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
				session.open(notification)
				return
			default:
				return
			}
			await MessageNotification.removeDelivered { $0.roomID == notification.roomID }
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
		content.threadIdentifier = notification.roomID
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
		let roomID = MessageNotification(userInfo: content.userInfo)?.roomID
		if let roomID, roomID == account.session?.selectedRoomID, UIApplication.shared.applicationState == .active {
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
