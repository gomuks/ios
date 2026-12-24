import GomuksKit
import SwiftUI

struct RoomRow: View {
	let room: RoomListEntry
	@Environment(Session.self) private var session

	private struct Style {
		let avatarSize: Double
		let previewLines: Int
		let padding: Double
	}

	private var style: Style {
		switch session.preferences.string(.roomListStyle) {
		case "compact": Style(avatarSize: 32, previewLines: 1, padding: 0)
		case "spacious": Style(avatarSize: 56, previewLines: 2, padding: 6)
		default: Style(avatarSize: 48, previewLines: 2, padding: 2)
		}
	}

	private var hidesAvatar: Bool { room.isInvite && !session.preferences.bool(.showInviteAvatars) }

	private var preview: Text? {
		room.previewText.map { text in
			if let sender = room.previewSenderName, room.dmUserID == nil || sender == "You" {
				Text("\(sender): \(text)")
			} else {
				Text(text)
			}
		}
	}

	var body: some View {
		HStack(spacing: 12) {
			AvatarView(
				id: room.dmUserID ?? room.roomID, name: room.name, url: hidesAvatar ? nil : room.avatar,
				size: style.avatarSize
			)
			VStack(alignment: .leading, spacing: 2) {
				HStack(alignment: .firstTextBaseline) {
					Text(room.name)
						.font(.headline)
						.fontWeight(room.hasUnreads ? .bold : .medium)
						.lineLimit(1)
					if room.favoriteOrder != nil {
						Image(systemName: "star.fill")
							.font(.caption2)
							.foregroundStyle(.yellow)
							.accessibilityLabel("Favorite")
					}
					Spacer(minLength: 8)
					if let timestamp = room.previewTimestamp {
						Text(Date(timeIntervalSince1970: Double(timestamp) / 1000).listDescription)
							.font(.footnote)
							.foregroundStyle(.secondary)
					}
				}
				HStack(alignment: .top) {
					preview?
						.font(.subheadline)
						.foregroundStyle(.secondary)
						.lineLimit(style.previewLines)
					Spacer(minLength: 8)
					UnreadBadge(room: room)
				}
			}
		}
		.padding(.vertical, style.padding)
		.accessibilityElement(children: .combine)
		.task(id: room.previewSender) {
			if let sender = room.previewSender, let store = session.store.room(room.roomID) {
				session.client.requestMember(sender, in: store)
			}
		}
	}
}

private struct UnreadBadge: View {
	let room: RoomListEntry

	private var count: Int {
		[room.unreadHighlights, room.unreadNotifications, room.unreadMessages].first { $0 > 0 } ?? 0
	}

	private var color: Color {
		if room.unreadHighlights > 0 {
			.red
		} else if room.unreadNotifications > 0 || room.markedUnread {
			.accentColor
		} else {
			.gray
		}
	}

	var body: some View {
		if room.isInvite {
			label(Text("Invite"))
		} else if count > 0 {
			label(Text(count, format: .number)).accessibilityLabel("\(count) unread")
		} else if room.markedUnread {
			Circle().fill(color).frame(width: 12, height: 12).accessibilityLabel("Marked as unread")
		}
	}

	private func label(_ text: Text) -> some View {
		text
			.font(.caption.bold().monospacedDigit())
			.foregroundStyle(.white)
			.padding(.horizontal, 7)
			.padding(.vertical, 2)
			.background(color, in: .capsule)
	}
}

/// Swipe actions and the context menu for a room in the room list.
struct RoomActions: ViewModifier {
	let entry: RoomListEntry
	@Environment(Session.self) private var session
	@State private var isConfirmingLeave = false

	private var client: Client { session.client }

	/// The structure must not depend on the room, as the list would have to build every row to know how many there are.
	func body(content: Content) -> some View {
		content
			.swipeActions(edge: .leading) {
				if let room {
					readButton(room).tint(.accentColor)
				}
			}
			.swipeActions(edge: .trailing, allowsFullSwipe: false) {
				if let room {
					muteButton.tint(.indigo)
					favoriteButton(room).tint(.yellow)
				}
			}
			.contextMenu {
				if let room {
					menu(room)
				}
			}
			.confirmationDialog("Leave \(entry.name)?", isPresented: $isConfirmingLeave, titleVisibility: .visible) {
				Button("Leave", role: .destructive) {
					session.perform { try await client.leaveRoom(entry.roomID) }
				}
			}
	}

	private var room: RoomStore? { entry.isInvite ? nil : session.store.room(entry.roomID) }

	@ViewBuilder
	private func menu(_ room: RoomStore) -> some View {
		readButton(room)
		muteButton
		favoriteButton(room)
		lowPriorityButton(room)
		Button("Room Info", systemImage: "info.circle") { session.panel = .room(room.roomID) }
		Divider()
		Button("Leave", systemImage: "rectangle.portrait.and.arrow.right", role: .destructive) {
			isConfirmingLeave = true
		}
	}

	@ViewBuilder
	private func readButton(_ room: RoomStore) -> some View {
		if entry.hasUnreads {
			Button("Mark as Read", systemImage: "envelope.open") {
				session.perform { try await client.markRead(room, force: true) }
			}
		} else {
			Button("Mark as Unread", systemImage: "envelope.badge") {
				session.perform { try await client.markUnread(room) }
			}
		}
	}

	private var muteButton: some View {
		let isMuted = client.isMuted(entry.roomID)
		return Button(isMuted ? "Unmute" : "Mute", systemImage: isMuted ? "bell" : "bell.slash") {
			session.perform { try await client.setMuted(entry.roomID, !isMuted) }
		}
	}

	private func favoriteButton(_ room: RoomStore) -> some View {
		let isFavorite = entry.favoriteOrder != nil
		return Button(isFavorite ? "Unfavorite" : "Favorite", systemImage: isFavorite ? "star.slash" : "star") {
			session.perform { try await client.setTag("m.favourite", !isFavorite, on: room) }
		}
	}

	private func lowPriorityButton(_ room: RoomStore) -> some View {
		Button(
			entry.isLowPriority ? "Remove Low Priority" : "Low Priority",
			systemImage: entry.isLowPriority ? "arrow.up.to.line" : "arrow.down.to.line"
		) {
			session.perform { try await client.setTag("m.lowpriority", !entry.isLowPriority, on: room) }
		}
	}
}
