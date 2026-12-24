import CryptoKit
import GomuksKit
import Intents
import OSLog
import UIKit
import UserNotifications

private let log = Logger(subsystem: "app.gomuks.ios", category: "notification-service")

/// Decrypts pushes and replaces the placeholder text sent through Apple with the actual message.
final class NotificationService: UNNotificationServiceExtension {
	private var delivery: Delivery?

	override func didReceive(
		_ request: UNNotificationRequest, withContentHandler contentHandler: @escaping (UNNotificationContent) -> Void
	) {
		let delivery = Delivery(request.content, handler: contentHandler)
		self.delivery = delivery
		Task { await delivery.process() }
	}

	override func serviceExtensionTimeWillExpire() {
		delivery?.finish()
	}
}

/// Makes sure that the best available content is delivered exactly once.
private final class Delivery: @unchecked Sendable {
	private let lock = NSLock()
	private var content: UNNotificationContent
	private var handler: ((UNNotificationContent) -> Void)?

	init(_ content: UNNotificationContent, handler: @escaping (UNNotificationContent) -> Void) {
		self.content = content
		self.handler = handler
	}

	private func update(_ newContent: UNNotificationContent) {
		lock.withLock { content = newContent }
	}

	func finish() {
		let (handler, content) = lock.withLock {
			defer { self.handler = nil }
			return (self.handler, self.content)
		}
		handler?(content)
	}

	func process() async {
		defer { finish() }
		guard let key = KeychainItem.pushIdentity.load()?.key else {
			log.error("No push encryption key found")
			return
		}
		let payload: PushPayload
		do {
			payload = try PushPayload(userInfo: content.userInfo, key: key)
		} catch {
			log.error("Failed to decrypt push: \(error)")
			return
		}
		await MessageNotification.removeDismissed(by: payload)
		guard let message = payload.message, let content = content.mutableCopy() as? UNMutableNotificationContent else {
			return
		}
		content.title = message.sender.name
		content.subtitle = message.isDM ? "" : message.roomName
		content.body = message.text
		content.badge = payload.unreadCount.map(NSNumber.init(value:))
		content.sound = message.hasSound ? .default : nil
		content.interruptionLevel = message.hasSound ? .active : .passive
		content.threadIdentifier = message.roomID
		content.categoryIdentifier = MessageNotification.category
		content.userInfo = MessageNotification(message).userInfo
		update(content)

		let intent = await makeIntent(message, avatars: AvatarLoader(authToken: payload.imageAuthToken))
		let interaction = INInteraction(intent: intent, response: nil)
		interaction.direction = .incoming
		do {
			try await interaction.donate()
			update(try content.updating(from: intent))
		} catch {
			log.error("Failed to create communication notification: \(error)")
		}
	}

	private func makeIntent(_ message: PushPayload.Message, avatars: AvatarLoader) async -> INSendMessageIntent {
		async let senderAvatar = avatars.load(message.sender.avatar)
		async let roomAvatar = message.isDM ? nil : avatars.load(message.roomAvatar)
		let sender = person(message.sender, image: await senderAvatar)
		let ownUser = message.ownUser.map { person($0, isMe: true) }
		let intent = INSendMessageIntent(
			// The group name is only displayed if there's more than one recipient.
			recipients: message.isDM ? nil : [sender, ownUser].compactMap(\.self),
			outgoingMessageType: .outgoingMessageText,
			content: message.text,
			speakableGroupName: message.isDM ? nil : INSpeakableString(spokenPhrase: message.roomName),
			conversationIdentifier: message.roomID,
			serviceName: nil,
			sender: sender,
			attachments: nil
		)
		if let image = await roomAvatar {
			intent.setImage(image, forParameterNamed: \.speakableGroupName)
		}
		let metadata = INSendMessageIntentDonationMetadata()
		metadata.mentionsCurrentUser = message.isMention
		metadata.isReplyToCurrentUser = message.isReply && message.isMention
		intent.donationMetadata = metadata
		return intent
	}

	private func person(_ user: PushPayload.User, image: INImage? = nil, isMe: Bool = false) -> INPerson {
		INPerson(
			personHandle: INPersonHandle(value: user.id, type: .unknown),
			nameComponents: nil, displayName: user.name, image: image,
			contactIdentifier: nil, customIdentifier: user.id, isMe: isMe
		)
	}
}

private struct AvatarLoader {
	private static let directory = URL.cachesDirectory.appending(path: "avatars")

	private let connection = KeychainItem.credentials.load().map { BackendConnection(credentials: $0) }
	let authToken: String?

	init(authToken: String?) {
		self.authToken = authToken
	}

	/// Avatars are cached so that they work even if the backend can't be reached, for example without a VPN.
	func load(_ uri: ContentURI?) async -> INImage? {
		guard let uri, let connection else {
			return nil
		}
		let name = SHA256.hash(data: Data(uri.string.utf8)).map { String(format: "%02x", $0) }.joined()
		let file = Self.directory.appending(path: name)
		if let cached = try? Data(contentsOf: file) {
			return INImage(imageData: cached)
		}
		var request = URLRequest(url: connection.mediaURL(uri, isAvatar: true, authToken: authToken))
		request.timeoutInterval = 5
		do {
			let (data, response) = try await connection.data(for: request)
			// The system doesn't support all the image formats that the backend may return.
			guard response.statusCode == 200, data.count < 1024 * 1024, let png = UIImage(data: data)?.pngData() else {
				log.error("Got unusable avatar with HTTP status \(response.statusCode)")
				return nil
			}
			try FileManager.default.createDirectory(at: Self.directory, withIntermediateDirectories: true)
			try png.write(to: file)
			return INImage(imageData: png)
		} catch {
			log.error("Failed to download avatar: \(error)")
			return nil
		}
	}
}
