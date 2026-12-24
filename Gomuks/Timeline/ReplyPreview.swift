import GomuksKit
import SwiftUI

struct ReplyPreview: View {
	let eventID: String
	let context: RoomContext
	var isCompact = false

	@Environment(Session.self) private var session

	private var room: RoomStore { context.room }

	var body: some View {
		let event = room.event(eventID)
		Button {
			session.perform { try await context.jump(to: eventID) }
		} label: {
			if isCompact {
				compact(event)
			} else {
				full(event)
			}
		}
		.buttonStyle(.plain)
		.accessibilityHint("Jumps to the message")
		.task(id: event?.sender) {
			if let event {
				session.client.requestMember(event.sender, in: room)
			} else {
				session.client.requestEvent(eventID, in: room)
			}
		}
	}

	private func name(_ event: Event) -> some View {
		let profile = PerMessageProfile(event)
		return Text(profile?.displayName ?? room.displayName(event.sender))
			.bold()
			.foregroundStyle(Color.sender(profile?.id ?? event.sender))
			.lineLimit(1)
			.layoutPriority(1)
	}

	@ViewBuilder
	private func compact(_ event: Event?) -> some View {
		HStack(spacing: 5) {
			Image(systemName: "arrowshape.turn.up.right.fill")
				.imageScale(.small)
				.foregroundStyle(.tertiary)
			if let event {
				AvatarView(userID: event.sender, profile: room.member(event.sender), size: 16)
				name(event)
				Text(EventSummary.text(event, in: room)).lineLimit(1)
			} else {
				Text("Loading message…")
			}
		}
		.font(.caption)
		.foregroundStyle(.secondary)
	}

	private func full(_ event: Event?) -> some View {
		VStack(alignment: .leading, spacing: 2) {
			if let event {
				HStack(spacing: 5) {
					AvatarView(userID: event.sender, profile: room.member(event.sender), size: 16)
					name(event)
				}
				Text(EventSummary.text(event, in: room))
					.foregroundStyle(.secondary)
					.lineLimit(2)
			} else {
				Text("Loading message…").foregroundStyle(.secondary)
			}
		}
		.font(.footnote)
		.multilineTextAlignment(.leading)
		.padding(.vertical, 6)
		.padding(.leading, 12)
		.padding(.trailing, 10)
		.background(.fill.quaternary)
		.overlay(alignment: .leading) {
			Rectangle()
				.fill(event.map { Color.sender($0.sender) } ?? .secondary)
				.frame(width: 3)
		}
		.clipShape(.rect(cornerRadius: 6))
	}
}
