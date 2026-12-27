import GomuksKit
import SwiftUI

struct RoomListView: View {
	let isCompact: Bool
	let filter: RoomFilter
	@Environment(Session.self) private var session
	@State private var query = ""
	@State private var spaceIcons: [String: UIImage] = [:]
	@State private var leavingRoom: RoomListEntry?
	/// The rooms that keep being shown while scrolling or while another screen is covering the list.
	@State private var frozen: FrozenRooms?

	private var client: Client { session.client }

	private struct FrozenRooms {
		let filter: RoomFilter
		let query: String
		let rooms: [RoomListEntry]
	}

	/// Updating the list is slow enough to make scrolling and the screen covering the list stutter.
	private var rooms: [RoomListEntry] {
		if let frozen, frozen.filter == filter, frozen.query == query {
			frozen.rooms
		} else {
			session.store.rooms(filter: filter, query: query)
		}
	}

	var body: some View {
		@Bindable var session = session
		let rooms = rooms
		List(rooms, selection: $session.selectedRoomID) { room in
			RoomRow(room: room)
				.modifier(RoomActions(entry: room) { leavingRoom = room })
				// The default margin is missing next to the sidebar on iOS 27.3.
				.listRowInsets(.leading, isCompact ? nil : 16)
		}
		.listStyle(.plain)
		// The list extends below the sidebar, where the background of the selected room would be visible.
		.mask { Rectangle().ignoresSafeArea(edges: .vertical) }
		.onAppear { frozen = nil }
		.onDisappear { frozen = FrozenRooms(filter: filter, query: query, rooms: rooms) }
		.onScrollPhaseChange { _, phase in
			frozen = phase.isScrolling ? FrozenRooms(filter: filter, query: query, rooms: rooms) : nil
		}
		.alert(
			"Leave \(leavingRoom?.name ?? "room")?",
			isPresented: Binding { leavingRoom != nil } set: { if !$0 { leavingRoom = nil } },
			presenting: leavingRoom
		) { room in
			Button("Leave", role: .destructive) {
				session.perform { try await client.leaveRoom(room.roomID) }
			}
			Button("Cancel", role: .cancel) {}
		}
		.overlay {
			if rooms.isEmpty {
				emptyState
			}
		}
		.navigationTitle(filter.title(in: session.store))
		.navigationSubtitle(statusText ?? "")
		.toolbarTitleDisplayMode(.inlineLarge)
		.toolbarTitleMenu {
			filterButton(.all)
			filterButton(.unread)
			filterButton(.directChats)
			filterButton(.orphans)
			Divider()
			ForEach(session.store.topLevelSpaces, id: \.self) { filterButton(.space($0)) }
		}
		.modifier(SpaceIcons(icons: $spaceIcons))
		.searchable(text: $query, prompt: "Search rooms")
		.autocorrectionDisabled()
		.textInputAutocapitalization(.never)
		.toolbar {
			ToolbarItem(placement: .primaryAction) {
				Button("Notifications", systemImage: "bell") { session.panel = .notifications(nil) }
			}
			if isCompact {
				ToolbarItem(placement: .primaryAction) { SettingsButton() }
			}
			DefaultToolbarItem(kind: .search, placement: .bottomBar)
			// The search field is at the top on iPad, so the button needs to be pushed to the edge.
			ToolbarSpacer(isCompact ? .fixed : .flexible, placement: .bottomBar)
			ToolbarItem(placement: .bottomBar) {
				Button("Create room", systemImage: "plus") { session.panel = .createRoom }
			}
		}
	}

	private func filterButton(_ filter: RoomFilter) -> some View {
		Button {
			session.filter = filter
		} label: {
			Label {
				Text(filter.title(in: session.store))
			} icon: {
				if case .space(let id) = filter, let icon = spaceIcons[id] {
					Image(uiImage: icon)
				} else {
					Image(systemName: filter.icon)
				}
			}
		}
	}

	private var statusText: String? {
		switch client.status {
		// The status may still be visible in the app switcher after pausing.
		case .paused: nil
		case .connecting: "Connecting…"
		case .connected where !client.isInitialized: "Loading…"
		case .connected where client.syncStatus?.isFailing == true: "Homeserver sync failing"
		case .connected: nil
		case .disconnected: "Disconnected, retrying…"
		case .failed: "Disconnected"
		}
	}

	@ViewBuilder
	private var emptyState: some View {
		if !query.isEmpty {
			ContentUnavailableView.search(text: query)
		} else if case .disconnected(let error, _) = client.status {
			ContentUnavailableView("Can't connect", systemImage: "wifi.exclamationmark", description: Text(error))
		} else if case .failed(let error) = client.status {
			ContentUnavailableView {
				Label("Can't connect", systemImage: "wifi.exclamationmark")
			} description: {
				Text(error)
			} actions: {
				Button("Open settings") { session.panel = .settings }
			}
		} else if !client.isInitialized {
			ProgressView()
		} else {
			ContentUnavailableView("No rooms", systemImage: "tray")
		}
	}
}
