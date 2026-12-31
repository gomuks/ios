import GomuksKit
import SwiftUI

struct EventRow: View {
	let item: TimelineItem
	let context: RoomContext
	var showsReceipts = true
	var usesBubbles = false
	var swipe: ReplySwipe?
	/// Shown instead of the text of the message in the edit history.
	var changes: RichText?

	@Environment(Session.self) private var session
	@Environment(\.theme) private var theme

	private var event: Event { item.event }
	private var room: RoomStore { context.room }
	private var isSmallReply: Bool { session.preferences.bool(.smallReplies, roomID: room.roomID) }

	private var replyID: String? {
		guard !item.kind.isSmall, !item.isRedacted else {
			return nil
		}
		return context.threadRoot != nil && event.isFallbackReply ? nil : event.replyTo
	}

	var body: some View {
		VStack(alignment: .leading, spacing: 2) {
			if item.startsNewDay {
				DateSeparator(date: event.date)
			}
			Group {
				if item.kind.isSmall {
					ReceiptLayout {
						VStack(alignment: .leading, spacing: 2) {
							SmallEventView(item: item, room: room)
							reactions.padding(.leading, SmallEventView.textInset)
						}
						receipts
					}
					.padding(.vertical, 1)
				} else if item.isCompactThreadMessage {
					ReceiptLayout {
						CompactThreadMessage(event: event, room: room)
						receipts
					}
				} else {
					if usesBubbles {
						bubbleMessage.padding(.vertical, 2)
					} else {
						message.padding(.vertical, 4)
					}
				}
			}
			.padding(.horizontal, 6)
			.background(highlight, in: .rect(cornerRadius: 10))
			.padding(.horizontal, -6)
			.padding(.top, item.showsSender && !item.kind.isSmall ? 8 : 0)
			.modifier(ReplySwipeEffect(swipe: swipe))
		}
		.labelStyle(InlineLabelStyle())
		// The timeline has to be resized without an animation, so this can't use withAnimation. See TimelineResize.
		.animation(.details, value: context.expandedDetails(in: item.id).wrappedValue)
		.task(id: event.sender) { session.client.requestMember(event.sender, in: room) }
		.accessibilityElement(children: .contain)
		.accessibilityLabel("\(senderName), \(event.date.timeDescription)")
		.accessibilityIdentifier("event")
	}

	private var senderName: String {
		PerMessageProfile(event)?.displayName ?? room.displayName(event.sender)
	}

	private var displaysReceipts: Bool {
		showsReceipts && session.preferences.bool(.displayReadReceipts, roomID: room.roomID)
	}

	@ViewBuilder
	private var receipts: some View {
		if displaysReceipts {
			ReceiptList(eventIDs: item.receiptEventIDs, room: room)
		}
	}

	private var isOwn: Bool { event.sender == session.client.userID }

	private var showsSendStatus: Bool {
		isOwn && event.transactionID != nil
			&& !(displaysReceipts && room.receipts(for: item.receiptEventIDs).contains { $0.userID != event.sender })
	}

	private var highlight: Color {
		if context.highlightedEvent == event.eventID {
			theme.accent.opacity(0.25)
		} else if event.unreadType.contains(.highlight) {
			.yellow.opacity(0.15)
		} else if event.isSoftFailed {
			.red.opacity(0.1)
		} else {
			.clear
		}
	}

	private var message: some View {
		HStack(alignment: .top, spacing: 10) {
			avatar
			ReceiptLayout {
				messageContent
				receipts
			}
			if showsSendStatus {
				SendStatus(event: event)
			}
		}
	}

	private var bubbleMessage: some View {
		HStack(alignment: .top, spacing: 8) {
			if !isOwn {
				avatar
			}
			ReceiptLayout(isMirrored: isOwn, minGap: MessageBubble.minGap, maxContentWidth: MessageBubble.maxWidth) {
				VStack(alignment: isOwn ? .trailing : .leading, spacing: 4) {
					compactReply
					if item.showsSender {
						SenderLine(event: event, room: room, showsName: !isOwn || PerMessageProfile(event) != nil)
							.padding(.horizontal, 4)
					}
					if item.hasBubble {
						VStack(alignment: .leading, spacing: 6) { messageBody }
							.modifier(MessageBubble(isOwn: isOwn, isFirst: item.showsSender))
					} else {
						messageBody
					}
					messageDetails
				}
				if showsSendStatus {
					SendStatus(event: event)
				} else {
					receipts
				}
			}
		}
	}

	@ViewBuilder
	private var avatar: some View {
		if item.showsSender {
			SenderAvatar(event: event, room: room, size: 36)
				.padding(.top, replyID != nil && isSmallReply ? 20 : 2)
		} else {
			Color.clear.frame(width: 36, height: 1)
		}
	}

	private var messageContent: some View {
		VStack(alignment: .leading, spacing: 4) {
			compactReply
			if item.showsSender {
				SenderLine(event: event, room: room)
			}
			messageBody
			messageDetails
		}
	}

	@ViewBuilder
	private var compactReply: some View {
		if let replyID, isSmallReply {
			ReplyPreview(eventID: replyID, context: context, isCompact: true)
		}
	}

	@ViewBuilder
	private var messageBody: some View {
		if let replyID, !isSmallReply {
			ReplyPreview(eventID: replyID, context: context)
		}
		EventBody(item: item, room: room, changes: changes)
			.environment(\.expandedDetails, context.expandedDetails(in: item.id))
		if !item.isRedacted {
			MessageButtonList(event: event, context: context)
			URLPreviewList(event: event, room: room)
		}
	}

	@ViewBuilder
	private var messageDetails: some View {
		if let error = event.realSendError {
			Label(error, systemImage: "exclamationmark.triangle.fill")
				.font(.caption)
				.foregroundStyle(.red)
		}
		if let editedAt = event.lastEditTimestamp {
			Button("edited at \(Date(timeIntervalSince1970: Double(editedAt) / 1000).timeDescription)") {
				session.panel = .editHistory(roomID: room.roomID, event.rowID)
			}
			.expandedButton(margin: 8)
			.font(.caption2)
			.foregroundStyle(.secondary)
		}
		reactions
	}

	@ViewBuilder
	private var reactions: some View {
		if !event.reactions.isEmpty, !item.isRedacted {
			ReactionList(event: event, room: room)
		}
	}
}

/// The default style reserves space for icons like in a settings list when used in a collection view.
private struct InlineLabelStyle: LabelStyle {
	func makeBody(configuration: Configuration) -> some View {
		HStack(alignment: .firstTextBaseline, spacing: 6) {
			configuration.icon
			configuration.title
		}
	}
}

private struct DateSeparator: View {
	let date: Date

	var body: some View {
		Text(date, format: .dateTime.weekday(.wide).day().month(.wide).year())
			.font(.footnote.weight(.semibold))
			.foregroundStyle(.secondary)
			.frame(maxWidth: .infinity)
			.padding(.vertical, 12)
			.accessibilityAddTraits(.isHeader)
	}
}

struct SenderAvatar: View {
	let event: Event
	let room: RoomStore
	let size: Double
	@Environment(Session.self) private var session

	var body: some View {
		let profile = room.member(event.sender)
		let messageProfile = PerMessageProfile(event)
		Button {
			session.panel = .user(event.sender, roomID: room.roomID)
		} label: {
			AvatarView(
				id: messageProfile?.id ?? event.sender,
				name: messageProfile?.displayName ?? profile?.displayName,
				url: messageProfile?.avatarURL ?? profile?.avatarURL,
				isEncrypted: messageProfile?.avatarURL == nil
					? profile?.avatarIsEncrypted ?? false : messageProfile?.isAvatarEncrypted ?? false,
				size: size
			)
		}
		.buttonStyle(.plain)
		.accessibilityLabel("View profile of \(room.displayName(event.sender))")
	}
}

struct SenderLine: View {
	let event: Event
	let room: RoomStore
	var showsName = true

	var body: some View {
		let messageProfile = PerMessageProfile(event)
		let realName = room.displayName(event.sender)
		let name = messageProfile?.displayName ?? realName
		HStack(alignment: .firstTextBaseline, spacing: 6) {
			if showsName {
				Text(name)
					.font(.subheadline.bold())
					.foregroundStyle(Color.sender(messageProfile?.id ?? event.sender))
					.lineLimit(1)
				if name != realName {
					Text("via \(Text(realName).foregroundStyle(Color.sender(event.sender)))")
						.font(.caption)
						.foregroundStyle(.secondary)
						.lineLimit(1)
				}
			}
			Text(event.date.timeDescription)
				.font(.caption)
				.foregroundStyle(.secondary)
				.layoutPriority(1)
		}
	}
}

private struct SmallEventView: View {
	static let textInset = avatarWidth + spacing
	private static let avatarWidth = 36.0, spacing = 10.0

	let item: TimelineItem
	let room: RoomStore
	@Environment(Session.self) private var session

	var body: some View {
		HStack(alignment: .firstTextBaseline, spacing: Self.spacing) {
			SenderAvatar(event: item.event, room: room, size: 18)
				.frame(width: Self.avatarWidth, alignment: .trailing)
				.alignmentGuide(.firstTextBaseline) { $0.height * 0.78 }
			Group {
				if item.kind == .state, let description = StateDescription(item.event, in: room) {
					HStack(spacing: 6) {
						if description.isCall {
							Image(systemName: "phone.fill").imageScale(.small).accessibilityHidden(true)
						}
						Text(description.text)
						ForEach(Array(description.avatars.enumerated()), id: \.offset) { index, url in
							if index > 0 {
								Image(systemName: "arrow.right").imageScale(.small)
							}
							AvatarView(id: item.event.stateKey ?? item.event.sender, name: nil, url: url, size: 20)
						}
					}
				} else {
					Button("{ \"type\": \"\(item.event.type)\" }") {
						session.panel = .source(roomID: room.roomID, item.event.rowID)
					}
					.buttonStyle(.plain)
					.font(.caption.monospaced())
				}
			}
			.frame(maxWidth: .infinity, alignment: .leading)
			Text(item.event.date.timeDescription).font(.caption2)
		}
		.font(.footnote)
		.foregroundStyle(.secondary)
		.padding(.vertical, 2)
	}
}

private struct CompactThreadMessage: View {
	let event: Event
	let room: RoomStore
	@Environment(Session.self) private var session

	var body: some View {
		Button {
			if let root = event.threadRoot {
				session.panel = .thread(roomID: room.roomID, rootID: root)
			}
		} label: {
			HStack(spacing: 6) {
				Image(systemName: "bubble.left.and.text.bubble.right")
					.foregroundStyle(event.threadRoot.map(Color.sender) ?? .secondary)
					.frame(width: 36, alignment: .trailing)
				Text("""
					\(Text(room.displayName(event.sender)).bold().foregroundStyle(Color.sender(event.sender))) \
					\(EventSummary.text(event, in: room))
					""")
					.lineLimit(1)
			}
			.font(.footnote)
			.frame(maxWidth: .infinity, alignment: .leading)
			.padding(.vertical, 5)
			.contentShape(.rect)
		}
		.buttonStyle(.plain)
	}
}

private struct SendStatus: View {
	let event: Event

	var body: some View {
		Group {
			if event.realSendError != nil {
				Image(systemName: "exclamationmark.circle.fill").foregroundStyle(.red).accessibilityLabel("Failed to send")
			} else if event.isLocalEcho {
				Image(systemName: "clock").accessibilityLabel("Sending")
			} else {
				Image(systemName: "checkmark.circle").accessibilityLabel("Sent")
			}
		}
		.font(.caption2)
		.foregroundStyle(.secondary)
	}
}
