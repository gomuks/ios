import GomuksKit
import SwiftUI

struct RoomListView: View {
	let showsSettingsButton: Bool
	let filter: RoomFilter
	@Environment(Session.self) private var session
	@State private var query = ""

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
		.searchable(text: $query, prompt: "Search rooms")
		.autocorrectionDisabled()
		.textInputAutocapitalization(.never)
		.toolbar {
			if showsSettingsButton {
				ToolbarItem(placement: .primaryAction) { SettingsButton() }
			}
			DefaultToolbarItem(kind: .search, placement: .bottomBar)
		}
	}

	private func filterButton(_ filter: RoomFilter) -> some View {
		Button(filter.title(in: session.store), systemImage: filter.icon) { session.filter = filter }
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
