import GomuksKit
import SwiftUI

struct RoomListView: View {
	let showsSettingsButton: Bool
	let filter: RoomFilter
	@Environment(Session.self) private var session
	@State private var query = ""
	@State private var spaceIcons: [String: UIImage] = [:]

	private var client: Client { session.client }

	var body: some View {
		@Bindable var session = session
		let rooms = session.store.rooms(filter: filter, query: query)
		List(rooms, selection: $session.selectedRoomID) { room in
			RoomRow(room: room)
				.modifier(RoomActions(entry: room))
		}
		.listStyle(.plain)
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
			if showsSettingsButton {
				ToolbarItem(placement: .primaryAction) { SettingsButton() }
			}
			DefaultToolbarItem(kind: .search, placement: .bottomBar)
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
