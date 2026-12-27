import GomuksKit
import SwiftUI

struct ReactionDetailsView: View {
	let room: RoomStore
	let event: Event
	@Environment(Session.self) private var session
	@State private var groups: [ReactionGroup]?
	@State private var removalTarget: ReactionGroup.Sender?

	var body: some View {
		let powerLevels = room.powerLevels
		List(groups ?? []) { group in
			Section {
				ForEach(group.senders) { sender in
					let canRemove = powerLevels.canRedact(session.client.userID, eventFrom: sender.userID)
					NavigationLink(value: Panel.user(sender.userID, roomID: room.roomID)) {
						ReactionSenderRow(sender: sender, room: room)
					}
					.swipeActions(allowsFullSwipe: false) {
						if canRemove {
							removeButton(sender)
						}
					}
					.contextMenu {
						if canRemove {
							removeButton(sender)
						}
					}
				}
			} header: {
				ReactionGroupHeader(group: group)
			}
		}
		.overlay {
			if groups == nil {
				ProgressView()
			} else if groups?.isEmpty == true {
				ContentUnavailableView("No reactions", systemImage: "face.smiling")
			}
		}
		.accessibilityIdentifier("reactions")
		.navigationTitle("Reactions")
		.alert(
			"Remove reaction?",
			isPresented: Binding { removalTarget != nil } set: { if !$0 { removalTarget = nil } },
			presenting: removalTarget
		) { sender in
			Button("Remove", role: .destructive) { remove(sender) }
			Button("Cancel", role: .cancel) {}
		} message: { sender in
			Text("This removes the reaction from \(room.displayName(sender.userID)) for everyone.")
		}
		.task(id: event.reactions) {
			do {
				groups = try await session.client.getReactions(to: event, in: room)
			} catch {
				guard !Task.isCancelled else {
					return
				}
				groups = groups ?? []
				session.errorMessage = error.localizedDescription
			}
		}
	}

	private func removeButton(_ sender: ReactionGroup.Sender) -> some View {
		Button("Remove", systemImage: "trash") {
			if sender.userID == session.client.userID {
				remove(sender)
			} else {
				removalTarget = sender
			}
		}
		.tint(.red)
	}

	private func remove(_ sender: ReactionGroup.Sender) {
		guard let eventID = sender.eventIDs.first else {
			return
		}
		session.perform {
			try await session.client.redact(eventID, in: room, reason: "")
			withAnimation { groups = groups?.removing(eventID) }
		}
	}
}

private struct ReactionGroupHeader: View {
	let group: ReactionGroup
	@ScaledMetric(relativeTo: .title2) private var imageHeight = 28.0

	var body: some View {
		HStack {
			if group.key.hasPrefix("mxc://"), let uri = ContentURI(group.key) {
				RemoteImage(request: ImageRequest(uri: uri, maxPixelSize: 256)) { _ in Color.clear }
					.frame(height: imageHeight)
					.frame(maxWidth: imageHeight * 3)
					.fixedSize()
					.accessibilityLabel(group.shortcode ?? "Custom emoji")
				if let shortcode = group.shortcode {
					Text(":\(shortcode):").font(.subheadline).foregroundStyle(Color.secondary).lineLimit(1)
				}
			} else {
				Text(group.key)
					.font(group.key.count > 1 ? .headline : .title2)
					.foregroundStyle(Color.primary)
					.lineLimit(3)
			}
			Spacer()
			Text(group.count, format: .number).font(.subheadline).monospacedDigit().foregroundStyle(Color.secondary)
		}
		.textCase(nil)
		.accessibilityElement(children: .combine)
	}
}

private struct ReactionSenderRow: View {
	let sender: ReactionGroup.Sender
	let room: RoomStore
	@Environment(Client.self) private var client

	var body: some View {
		HStack(spacing: 12) {
			AvatarView(userID: sender.userID, profile: room.member(sender.userID), size: 32)
			Text(room.displayName(sender.userID)).lineLimit(1)
			if sender.eventIDs.count > 1 {
				Text("×\(sender.eventIDs.count)").foregroundStyle(.secondary)
			}
			Spacer()
			Text(sender.date.listDescription).font(.subheadline).foregroundStyle(.secondary)
		}
		.task { client.requestMember(sender.userID, in: room) }
	}
}
