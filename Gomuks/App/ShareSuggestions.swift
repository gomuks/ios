import GomuksKit
import Intents
import OSLog
import UIKit

private let log = Logger(subsystem: "app.gomuks.ios", category: "share")

/// Provides rooms for the share extension and the suggestions in the system share sheet.
@MainActor
enum ShareSuggestions {
	private static var savedTargets: [ShareTarget]?

	static func save(_ rooms: [RoomListEntry]) {
		let targets = ShareTarget.recent(in: rooms)
		if !targets.isEmpty, targets != savedTargets {
			KeychainItem.shareTargets.save(targets)
			savedTargets = targets
		}
	}

	/// Tells the system that a message was sent to the room.
	static func donate(_ room: RoomMeta, media: MediaLoader) {
		Task {
			var image: INImage?
			if let request = AvatarView(room: room).request {
				image = (try? await media.image(request))?.image.pngData().map(INImage.init(imageData:))
			}
			let recipient = room.dmUserID.map { userID in
				INPerson(
					personHandle: INPersonHandle(value: userID, type: .unknown), nameComponents: nil,
					displayName: room.displayName, image: image, contactIdentifier: nil, customIdentifier: userID
				)
			}
			let intent = INSendMessageIntent(
				recipients: recipient.map { [$0] }, outgoingMessageType: .outgoingMessageText, content: nil,
				speakableGroupName: INSpeakableString(spokenPhrase: room.displayName),
				conversationIdentifier: room.roomID, serviceName: nil, sender: nil, attachments: nil
			)
			if let image {
				intent.setImage(image, forParameterNamed: \.speakableGroupName)
			}
			let interaction = INInteraction(intent: intent, response: nil)
			interaction.direction = .outgoing
			do {
				try await interaction.donate()
			} catch {
				log.error("Failed to donate message: \(error)")
			}
		}
	}

	static func clear() async {
		savedTargets = nil
		KeychainItem.shareTargets.delete()
		try? await INInteraction.deleteAll()
	}
}
