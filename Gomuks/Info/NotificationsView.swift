import GomuksKit
import SwiftUI

/// Messages from one or all rooms that caused a notification, from newest to oldest.
struct NotificationsView: View {
	let room: RoomStore?

	@Environment(Session.self) private var session
	@State private var onlyMentions = true
	@State private var events: [Event] = []
	@State private var nextTimestamp: Int?
	@State private var hasLoaded = false
	@State private var error: String?

	var body: some View {
		List {
			ForEach(events, id: \.rowID) { event in
				if let room = session.store.room(event.roomID) {
					row(room.event(rowID: event.rowID) ?? event, in: room)
				}
			}
			if let nextTimestamp {
				ProgressView()
					.frame(maxWidth: .infinity)
					.id(nextTimestamp)
					.task { await load(before: nextTimestamp) }
			}
		}
		.listStyle(.plain)
		.overlay { status }
		.navigationTitle(onlyMentions ? "Mentions" : "Notifications")
		.navigationSubtitle(room?.meta.displayName ?? "")
		.toolbar {
			ToolbarItem(placement: .topBarTrailing) {
				Menu("Options", systemImage: "line.3.horizontal.decrease") {
					Picker("Show", selection: $onlyMentions) {
						Text("Mentions").tag(true)
						Text("All notifications").tag(false)
					}
				}
			}
		}
		.refreshable { await load() }
		.task(id: onlyMentions) {
			events = []
			nextTimestamp = nil
			hasLoaded = false
			await load()
		}
	}

	private func row(_ event: Event, in eventRoom: RoomStore) -> some View {
		VStack(alignment: .leading, spacing: 0) {
			Button {
				session.openRoom(eventRoom.roomID, eventID: event.eventID)
			} label: {
				HStack(spacing: 6) {
					if room == nil {
						AvatarView(room: eventRoom.meta, size: 20)
						Text(eventRoom.meta.displayName).fontWeight(.semibold).lineLimit(1)
					}
					Spacer()
					Text(event.date, format: .dateTime.day().month().year())
					Image(systemName: "chevron.right").imageScale(.small)
				}
				.font(.footnote)
				.foregroundStyle(.secondary)
				.contentShape(.rect)
			}
			.buttonStyle(.plain)
			.accessibilityHint("Jumps to the message")
			StandaloneEvent(event: event, context: session.context(for: eventRoom))
		}
		.contentShape(.rect)
		.onTapGesture { session.openRoom(eventRoom.roomID, eventID: event.eventID) }
	}

	@ViewBuilder
	private var status: some View {
		if events.isEmpty {
			if let error {
				ContentUnavailableView(
					"Can't load notifications", systemImage: "exclamationmark.triangle", description: Text(error)
				)
			} else if !hasLoaded {
				ProgressView()
			} else if nextTimestamp == nil {
				ContentUnavailableView(onlyMentions ? "No mentions" : "No notifications", systemImage: "bell")
			}
		}
	}

	private func load(before timestamp: Int? = nil) async {
		do {
			let page = try await session.client.loadNotifications(
				onlyMentions ? .highlight : [.highlight, .notify], in: room, before: timestamp
			)
			guard !Task.isCancelled else {
				return
			}
			let known = timestamp == nil ? [] : events
			let knownIDs = Set(known.map(\.rowID))
			events = known + page.events.filter { !knownIDs.contains($0.rowID) }
			nextTimestamp = page.nextTimestamp
			error = nil
		} catch {
			guard !Task.isCancelled else {
				return
			}
			nextTimestamp = nil
			self.error = error.localizedDescription
			if !events.isEmpty {
				session.errorMessage = error.localizedDescription
			}
		}
		hasLoaded = true
	}
}
