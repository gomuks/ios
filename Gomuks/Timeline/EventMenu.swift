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
	var canReact: Bool { !didFail && !isPending && ownLevel >= powerLevels.level(forEvent: EventType.reaction) }

	private var canRedact: Bool {
		event.redactedBy == nil && !isPending && powerLevels.canRedact(client.userID, eventFrom: event.sender)
	}

	private var hasText: Bool {
		switch item.kind {
		case .text, .gallery: event.content["body"]?.nonEmptyString != nil
		case .media: MediaContent.hasCaption(event.content)
		default: false
		}
	}

	func build() -> UIMenu {
		let sections = [primaryActions(), secondaryActions(), destructiveActions()].map(section)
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

	func reactionBar(dismiss: @escaping @MainActor () -> Void) -> ReactionBar.Model {
		let selected = Set(event.ownReactions.lazy.filter { !$0.value.isEmpty }.map(\.key))
		return ReactionBar.Model(emoji: session.store.quickReactions(in: room, count: 6), selected: selected) { choice in
			dismiss()
			switch choice {
			case .emoji(let emoji):
				toggleReaction(emoji)
			case .more:
				context.reactionTarget = event
			}
		}
	}

	/// The actions that are shown next to a message when the pointer is over it.
	func hoverActions() -> [UIAction] {
		[reactAction, replyAction, threadAction, editAction].compactMap(\.self)
	}

	/// Reactions with custom images are only available in the picker.
	func quickReactions(count: Int) -> [(emoji: Emoji, isSelected: Bool)] {
		guard canReact else {
			return []
		}
		return session.store.quickReactions(in: room, count: 12).lazy.filter { $0.customURI == nil }.prefix(count).map {
			($0, event.ownReactions[$0.key]?.isEmpty == false)
		}
	}

	func toggleReaction(_ emoji: Emoji) {
		session.perform { try await client.toggleReaction(emoji.key, shortcode: emoji.name, to: event, in: room) }
	}

	private var reactAction: UIAction? {
		action("React", "face.smiling", if: canReact) { context.reactionTarget = event }
	}

	private var replyAction: UIAction? {
		action("Reply", "arrowshape.turn.up.left", if: canReply) { context.reply(to: event) }
	}

	private var threadAction: UIAction? {
		action("Open Thread", "bubble.left.and.text.bubble.right", if: canReply && context.threadRoot == nil) {
			session.panel = .thread(roomID: room.roomID, rootID: event.threadRoot ?? event.eventID)
		}
	}

	private var editAction: UIAction? {
		action("Edit", "pencil", if: context.canEdit(event)) { context.startEditing(event) }
	}

	private func primaryActions() -> [UIAction?] {
		[
			action("Resend", "arrow.clockwise", if: didFail) {
				session.perform { try await client.resend(event, in: room) }
			},
			action("Undo Send", "arrow.uturn.backward", if: didFail) { context.undoSend(event) },
			// Elsewhere the reaction bar is displayed next to the message.
			Platform.isMac ? reactAction : nil,
			replyAction,
			threadAction,
			editAction,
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
			action("View Reactions", "face.smiling", if: !item.isRedacted && event.reactions.contains { $0.value > 0 }) {
				session.panel = .reactions(roomID: room.roomID, event.rowID)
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
