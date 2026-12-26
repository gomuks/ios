import AVFoundation
import GomuksKit
import SwiftUI

/// The long press menu of an event.
@MainActor
struct EventMenu {
	private let item: TimelineItem
	private let context: RoomContext
	private let session: Session
	private let powerLevels: PowerLevels

	private var event: Event { item.event }
	private var room: RoomStore { context.room }
	private var client: Client { session.client }
	private var isPending: Bool { event.isPending || event.isLocalEcho }
	private var didFail: Bool { event.realSendError != nil && event.transactionID != nil }

	init(_ item: TimelineItem, _ context: RoomContext, _ session: Session) {
		self.item = item
		self.context = context
		self.session = session
		powerLevels = context.room.powerLevels
	}

	private var ownLevel: Int { powerLevels.level(of: client.userID) }

	private var canSend: Bool {
		let type = room.meta.isEncrypted ? EventType.encrypted : EventType.message
		return !didFail && ownLevel >= powerLevels.level(forEvent: type)
	}

	var canReply: Bool { canSend && !isPending && context.editing == nil }
	private var canReact: Bool { !didFail && !isPending && ownLevel >= powerLevels.level(forEvent: EventType.reaction) }

	private var canEdit: Bool {
		canSend && !isPending && event.sender == client.userID && event.redactedBy == nil
			&& (event.type == EventType.message || event.type == EventType.sticker) && event.relationType != "m.replace"
	}

	private var canRedact: Bool {
		event.redactedBy == nil && !isPending && ownLevel >= powerLevels.level(forEvent: EventType.redaction)
			&& (event.sender == client.userID || ownLevel >= powerLevels.level(for: .redact))
	}

	private var hasText: Bool {
		switch item.kind {
		case .text, .gallery: event.content["body"]?.nonEmptyString != nil
		case .media: MediaContent.hasCaption(event.content)
		default: false
		}
	}

	func build() -> UIMenu {
		var sections: [UIMenuElement] = []
		if canReact {
			sections.append(reactionPalette())
		}
		sections.append(section(primaryActions()))
		sections.append(section(secondaryActions()))
		sections.append(section(destructiveActions()))
		return UIMenu(title: event.date.fullDescription, children: sections)
	}

	private func section(_ actions: [UIAction?]) -> UIMenu {
		UIMenu(options: .displayInline, children: actions.compactMap(\.self))
	}

	private func action(
		_ title: String, _ icon: String, if condition: Bool = true, attributes: UIMenuElement.Attributes = [],
		_ handler: @escaping @MainActor () -> Void
	) -> UIAction? {
		condition ? UIAction(title: title, image: UIImage(systemName: icon), attributes: attributes) { _ in handler() } : nil
	}

	private func reactionPalette() -> UIMenu {
		var actions = session.store.quickReactions(in: room, count: 5).map { emoji in
			let isSelected = event.ownReactions[emoji.key]?.isEmpty == false
			return UIAction(title: emoji.title, image: image(for: emoji), state: isSelected ? .on : .off) { _ in
				session.perform { try await client.toggleReaction(emoji.key, shortcode: emoji.name, to: event, in: room) }
			}
		}
		actions.append(UIAction(title: "More reactions", image: UIImage(systemName: "face.dashed")) { _ in
			context.reactionTarget = event
		})
		return UIMenu(options: [.displayInline, .displayAsPalette], preferredElementSize: .small, children: actions)
	}

	private func image(for emoji: Emoji) -> UIImage? {
		guard emoji.customURI != nil else {
			return Self.render(emoji.key)
		}
		return session.reactionImages[emoji.key].map(Self.render) ?? UIImage(systemName: "photo")
	}

	private static func render(_ image: UIImage) -> UIImage {
		let bounds = CGRect(x: 0, y: 0, width: 28, height: 28)
		return UIGraphicsImageRenderer(bounds: bounds).image { _ in
			image.draw(in: AVMakeRect(aspectRatio: image.size, insideRect: bounds))
		}.withRenderingMode(.alwaysOriginal)
	}

	private static func render(_ emoji: String) -> UIImage {
		let text = emoji as NSString
		let attributes: [NSAttributedString.Key: Any] = [.font: UIFont.systemFont(ofSize: 24)]
		return UIGraphicsImageRenderer(size: text.size(withAttributes: attributes)).image { _ in
			text.draw(at: .zero, withAttributes: attributes)
		}.withRenderingMode(.alwaysOriginal)
	}

	private func primaryActions() -> [UIAction?] {
		[
			action("Resend", "arrow.clockwise", if: didFail) {
				session.perform { try await client.resend(event, in: room) }
			},
			action("Undo Send", "arrow.uturn.backward", if: didFail) { context.undoSend(event) },
			action("Reply", "arrowshape.turn.up.left", if: canReply) { context.reply(to: event) },
			action("Open Thread", "bubble.left.and.text.bubble.right", if: canReply && context.threadRoot == nil) {
				session.panel = .thread(roomID: room.roomID, rootID: event.threadRoot ?? event.eventID)
			},
			action("Edit", "pencil", if: canEdit) { context.startEditing(event) },
			action("Copy Text", "doc.on.doc", if: item.kind == .text || event.content["body"]?.nonEmptyString != nil) {
				UIPasteboard.general.string = event.content["body"]?.string
			},
			action("Select Text", "text.cursor", if: hasText) { context.selectionTarget = event },
		]
	}

	private func secondaryActions() -> [UIAction?] {
		let isPinned = room.pinnedEvents.contains(event.eventID)
		let canPin = !isPending && ownLevel >= powerLevels.level(forEvent: EventType.pinnedEvents, state: true)
		return [
			action(isPinned ? "Unpin" : "Pin", isPinned ? "pin.slash" : "pin", if: canPin) {
				session.perform { try await client.setPinned(event.eventID, !isPinned, in: room) }
			},
			action("Share Link", "square.and.arrow.up", if: !isPending) {
				let via = room.viaServers(ownUserID: client.userID)
				if let link = MatrixURI.matrixTo(room.roomID, eventID: event.eventID, via: via) {
					ShareSheet.present([link])
				}
			},
			action("Request Key", "key", if: event.decryptionError != nil && event.content["session_id"] != nil) {
				session.perform { try await client.requestSession(for: event, in: room) }
			},
			action("View Source", "curlybraces") {
				session.panel = .source(roomID: room.roomID, event.rowID)
			},
			action("View Deleted Content", "eye", if: item.isRedacted) {
				session.perform { try await client.setViewingRedacted(event, in: room, true) }
			},
			action("Hide Deleted Content", "eye.slash", if: event.isViewingRedacted) {
				session.perform { try await client.setViewingRedacted(event, in: room, false) }
			},
		]
	}

	private func destructiveActions() -> [UIAction?] {
		[
			action("Report", "exclamationmark.bubble", if: !isPending && event.sender != client.userID, attributes: .destructive) {
				context.reasonPrompt = .init(action: .report, event: event)
			},
			action("Remove", "trash", if: canRedact, attributes: .destructive) {
				context.reasonPrompt = .init(action: .redact, event: event)
			},
		]
	}
}
