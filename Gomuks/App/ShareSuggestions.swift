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
			guard !session.isRemoved else {
				return
			}
			let interaction = INInteraction(intent: intent, response: nil)
			interaction.identifier = UUID().uuidString
			interaction.direction = .outgoing
			interaction.groupIdentifier = session.id.rawValue
			do {
				try await interaction.donate()
			} catch {
				log.error("Failed to donate message: \(error)")
			}
			if session.isRemoved {
				try? await INInteraction.delete(with: [interaction.identifier])
			}
		}
	}

	static func clear(_ backendID: BackendID, from donations: DonationStore, isLast: Bool) async {
		savedTargets[backendID] = nil
		do {
			if isLast {
				try await donations.deleteAll()
			} else {
				try await donations.deleteGroup(backendID.rawValue)
			}
		} catch {
			log.error("Failed to delete donations: \(error)")
		}
	}
}

/// Deletes messages that the system has been told about for suggestions.
struct DonationStore {
	var deleteAll: @MainActor () async throws -> Void
	var deleteGroup: @MainActor (String) async throws -> Void

	static let system = DonationStore(
		deleteAll: { try await INInteraction.deleteAll() },
		deleteGroup: { try await INInteraction.delete(with: $0) }
	)
}
