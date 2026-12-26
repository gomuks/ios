import GomuksKit
import Intents
import OSLog
import UIKit

private let log = Logger(subsystem: "app.gomuks.ios", category: "share")

/// Provides rooms for the share extension and the suggestions in the system share sheet.
@MainActor
enum ShareSuggestions {
	private static var savedTargets: [BackendID: [ShareTarget]] = [:]

	static func save(_ session: Session) {
		let targets = ShareTarget.recent(in: session.store.roomList)
		if !targets.isEmpty, targets != savedTargets[session.id] {
			session.client.storage.shareTargets.save(targets)
			savedTargets[session.id] = targets
		}
	}

	/// Tells the system that a message was sent to the room.
	static func donate(_ room: RoomMeta, session: Session) {
		Task {
			var image: INImage?
			if let request = AvatarView(room: room).request {
				image = (try? await session.media.image(request))?.image.pngData().map(INImage.init(imageData:))
			}
			let recipient = room.dmUserID.map { userID in
				INPerson(
					personHandle: INPersonHandle(value: userID, type: .unknown), nameComponents: nil,
					displayName: room.displayName, image: image, contactIdentifier: nil, customIdentifier: userID
				)
			}
			let reference = RoomReference(backendID: session.id, roomID: room.roomID)
			let intent = INSendMessageIntent(
				recipients: recipient.map { [$0] }, outgoingMessageType: .outgoingMessageText, content: nil,
				speakableGroupName: INSpeakableString(spokenPhrase: room.displayName),
				conversationIdentifier: reference.conversationID, serviceName: nil, sender: nil, attachments: nil
			)
			if let image {
				intent.setImage(image, forParameterNamed: \.speakableGroupName)
			}
			let interaction = INInteraction(intent: intent, response: nil)
			interaction.direction = .outgoing
			interaction.groupIdentifier = session.id.rawValue
			do {
				try await interaction.donate()
			} catch {
				log.error("Failed to donate message: \(error)")
			}
		}
	}

	static func clear(_ backendID: BackendID) async {
		savedTargets[backendID] = nil
		if backendID == .original {
			// Old versions didn't set the group.
			try? await INInteraction.deleteAll()
		} else {
			try? await INInteraction.delete(with: backendID.rawValue)
		}
	}
}
