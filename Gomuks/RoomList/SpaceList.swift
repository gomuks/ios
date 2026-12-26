import GomuksKit
import SwiftUI

/// The sidebar for choosing which rooms are shown in the room list.
struct SpaceList: View {
	@Environment(Session.self) private var session

	private var store: StateStore { session.store }

	var body: some View {
		@Bindable var session = session
		List(selection: $session.filter) {
			Section {
				row(.all)
				row(.unread)
				row(.directChats)
				row(.orphans)
			}
			if !store.topLevelSpaces.isEmpty {
				Section("Spaces") {
					ForEach(store.topLevelSpaces, id: \.self) { SpaceRow(spaceID: $0, ancestors: []) }
				}
			}
		}
		.navigationTitle("gomuks")
		.toolbar {
			ToolbarItem(placement: .primaryAction) { SettingsButton() }
		}
	}

	private func row(_ filter: RoomFilter) -> some View {
		Label(filter.title(in: store), systemImage: filter.icon)
			.badge(UnreadBadgeText(counts: store.unreadCounts(filter)).text)
			.tag(filter)
	}
}

private struct SpaceRow: View {
	let spaceID: String
	/// Spaces can contain each other, so parents have to be tracked to not show them again.
	let ancestors: Set<String>
	@Environment(Session.self) private var session
	@State private var isExpanded = false

	var body: some View {
		let children = session.store.childSpaces(of: spaceID)
			.filter { !ancestors.contains($0) && $0 != spaceID }
		// A DisclosureGroup would expand instead of opening the space when tapping anywhere on the row.
		HStack {
			label
			Spacer()
			UnreadBadgeText(counts: session.store.unreadCounts(.space(spaceID))).text?.foregroundStyle(.secondary)
			if !children.isEmpty {
				expandButton
			}
		}
		.tag(RoomFilter.space(spaceID))
		.listRowInsets(.leading, 16 + Double(ancestors.count) * 24)
		.contextMenu {
			Button("Space Info", systemImage: "info.circle") { session.panel = .room(spaceID) }
		}
		if isExpanded {
			ForEach(children, id: \.self) { SpaceRow(spaceID: $0, ancestors: ancestors.union([spaceID])) }
		}
	}

	private var expandButton: some View {
		Button {
			withAnimation { isExpanded.toggle() }
		} label: {
			Image(systemName: "chevron.right")
				.font(.footnote.weight(.semibold))
				.rotationEffect(.degrees(isExpanded ? 90 : 0))
				.frame(width: 44, height: 28)
				.contentShape(.rect.inset(by: -8))
		}
		.buttonStyle(.borderless)
		.accessibilityLabel(isExpanded ? "Hide subspaces" : "Show subspaces")
	}

	private var label: some View {
		Label {
			Text(RoomFilter.space(spaceID).title(in: session.store)).lineLimit(1)
		} icon: {
			if let meta = session.store.room(spaceID)?.meta {
				AvatarView(room: meta, size: 28)
			}
		}
	}
}

private struct UnreadBadgeText {
	let counts: UnreadCounts

	var text: Text? {
		if counts.highlights > 0 {
			Text(counts.highlights, format: .number).foregroundStyle(.red).bold()
		} else if counts.notifications > 0 {
			Text(counts.notifications, format: .number).foregroundStyle(.tint).bold()
		} else if counts.messages > 0 {
			Text(counts.messages, format: .number)
		} else {
			nil
		}
	}
}

extension RoomFilter {
	@MainActor
	func title(in store: StateStore) -> String {
		switch self {
		case .all: "All Rooms"
		case .unread: "Unread"
		case .directChats: "Direct Chats"
		case .orphans: "Other Rooms"
		case .space(let id): store.room(id)?.meta.displayName ?? "Space"
		}
	}

	var icon: String {
		switch self {
		case .all: "tray.full"
		case .unread: "app.badge"
		case .directChats: "person.2"
		case .orphans: "tray"
		case .space: "square.grid.2x2"
		}
	}
}

struct SettingsButton: View {
	@Environment(Session.self) private var session
	@Environment(SessionManager.self) private var sessions

	var body: some View {
		Group {
			if sessions.backends.count > 1 {
				Menu {
					BackendPicker()
				} label: {
					label
				} primaryAction: {
					session.panel = .settings
				}
			} else {
				Button { session.panel = .settings } label: { label }
			}
		}
		.accessibilityLabel("Settings")
		.accessibilityValue(sessions.hasUnreadElsewhere ? "Unread notifications in another backend" : "")
		.accessibilityIdentifier("settings")
	}

	private var label: some View {
		Group {
			if let state = session.client.state {
				AvatarView(id: state.userID, name: state.displayName, url: state.avatarURL, size: 32)
			} else {
				Image(systemName: "gearshape")
			}
		}
		.overlay(alignment: .topTrailing) {
			if sessions.hasUnreadElsewhere {
				Circle().fill(.red).frame(width: 10, height: 10)
			}
		}
	}
}
