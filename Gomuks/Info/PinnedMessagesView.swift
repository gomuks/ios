import GomuksKit
import SwiftUI

struct PinnedMessagesView: View {
	let context: RoomContext
	@Environment(Session.self) private var session

	private var room: RoomStore { context.room }

	var body: some View {
		let pinned = room.pinnedEvents.reversed().map(\.self)
		List(pinned, id: \.self) { eventID in
			if let event = room.event(eventID) {
				StandaloneEvent(event: event, context: context)
					.swipeActions { unpinButton(eventID) }
					.contextMenu {
						Button("Go to Message", systemImage: "arrow.right") { session.openRoom(room.roomID, eventID: eventID) }
						unpinButton(eventID)
					}
			} else {
				HStack {
					Text("Loading message…").foregroundStyle(.secondary)
					Spacer()
					ProgressView()
				}
				.task { session.client.requestEvent(eventID, in: room) }
			}
		}
		.listStyle(.plain)
		.overlay {
			if pinned.isEmpty {
				ContentUnavailableView("No pinned messages", systemImage: "pin.slash")
			}
		}
		.navigationTitle("Pinned messages")
		.task { try? await session.client.loadRoomState(room) }
	}

	@ViewBuilder
	private func unpinButton(_ eventID: String) -> some View {
		let powerLevels = room.powerLevels
		if powerLevels.level(of: session.client.userID) >= powerLevels.level(forEvent: EventType.pinnedEvents, state: true) {
			Button("Unpin", systemImage: "pin.slash") {
				session.perform { try await session.client.setPinned(eventID, false, in: room) }
			}
			.tint(.orange)
		}
	}
}

/// An event shown outside of the timeline.
struct StandaloneEvent: View {
	let event: Event
	let context: RoomContext
	var changes: RichText?

	@Environment(Session.self) private var session

	var body: some View {
		let item = TimelineBuilder(room: context.room, preferences: session.preferences).buildStandalone(event)
		EventRow(item: item, context: context, showsReceipts: false, changes: changes)
	}
}
