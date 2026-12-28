import GomuksKit
import SwiftUI

/// The sidebar for choosing which rooms are shown in the room list.
struct SpaceList: View {
	/// Whether only icons are shown, or nil if there isn't enough space for keeping the list visible.
	let isCollapsed: Binding<Bool>?
	@Environment(Session.self) private var session
	@State private var expandedSpaces: Set<String> = []

	var body: some View {
		if let isCollapsed {
			CollapsibleSpaceList(isCollapsed: isCollapsed, expandedSpaces: $expandedSpaces)
		} else {
			list
				.navigationTitle("gomuks")
				.toolbar {
					ToolbarItem(placement: .primaryAction) { SettingsButton() }
				}
		}
	}

	private var list: some View {
		let filters = session.preferences.visibleFilters
		// The system deselects the row when returning to this list on small screens, so that it can be tapped again.
		let selection = Binding { session.filter.map { _ in session.visibleFilter } } set: { session.filter = $0 }
		return List(selection: selection) {
			if !filters.isEmpty {
				Section {
					ForEach(filters, id: \.self) { FilterRow(filter: $0) }
				}
			}
			if !session.store.topLevelSpaces.isEmpty {
				Section("Spaces") {
					ForEach(session.store.topLevelSpaces, id: \.self) {
						SpaceRow(spaceID: $0, ancestors: [], expandedSpaces: $expandedSpaces)
					}
				}
			}
		}
	}
}

private struct FilterRow: View {
	let filter: RoomFilter
	@Environment(Session.self) private var session
	@Environment(\.backgroundProminence) private var backgroundProminence

	var body: some View {
		let counts = session.store.unreadCounts(filter)
		Label(filter.title(in: session.store), systemImage: filter.icon)
			.badge(UnreadBadgeText(counts: counts, accent: backgroundProminence.accent).text)
	}
}

private extension BackgroundProminence {
	/// The selected row is filled with the accent color while the list has keyboard focus, which is common on Macs.
	var accent: AnyShapeStyle { self == .increased ? AnyShapeStyle(.white) : AnyShapeStyle(.tint) }
}

private struct SpaceRow: View {
	let spaceID: String
	/// Spaces can contain each other, so parents have to be tracked to not show them again.
	let ancestors: Set<String>
	@Binding var expandedSpaces: Set<String>
	@Environment(Session.self) private var session
	@Environment(\.backgroundProminence) private var backgroundProminence

	var body: some View {
		let children = session.store.childSpaces(of: spaceID, excluding: ancestors)
		let counts = session.store.unreadCounts(.space(spaceID))
		// A DisclosureGroup would expand instead of opening the space when tapping anywhere on the row.
		HStack {
			label
			Spacer()
			UnreadBadgeText(counts: counts, accent: backgroundProminence.accent).text?.foregroundStyle(.secondary)
			if !children.isEmpty {
				SpaceExpandButton(spaceID: spaceID, expandedSpaces: $expandedSpaces)
			}
		}
		.listRowInsets(.leading, 16 + Double(ancestors.count) * 24)
		.tag(RoomFilter.space(spaceID))
		.modifier(SpaceMenu(spaceID: spaceID))
		if expandedSpaces.contains(spaceID) {
			ForEach(children, id: \.self) {
				SpaceRow(spaceID: $0, ancestors: ancestors.union([spaceID]), expandedSpaces: $expandedSpaces)
			}
		}
	}

	private var label: some View {
		Label {
			Text(RoomFilter.space(spaceID).title(in: session.store)).lineLimit(1)
		} icon: {
			SpaceAvatar(spaceID: spaceID, size: 28)
		}
	}
}

struct SpaceExpandButton: View {
	let spaceID: String
	@Binding var expandedSpaces: Set<String>

	var body: some View {
		let isExpanded = expandedSpaces.contains(spaceID)
		Button {
			withAnimation { expandedSpaces.formSymmetricDifference([spaceID]) }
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
}

struct SpaceMenu: ViewModifier {
	let spaceID: String
	@Environment(Session.self) private var session

	func body(content: Content) -> some View {
		content.contextMenu {
			Button("Space Info", systemImage: "info.circle") { session.panel = .room(spaceID) }
		}
	}
}

struct SpaceAvatar: View {
	let spaceID: String
	let size: Double
	@Environment(Session.self) private var session

	var body: some View {
		if let meta = session.store.room(spaceID)?.meta {
			AvatarView(room: meta, size: size)
		}
	}
}

extension StateStore {
	func childSpaces(of spaceID: String, excluding ancestors: Set<String>) -> [String] {
		childSpaces(of: spaceID).filter { !ancestors.contains($0) && $0 != spaceID }
	}
}

private struct UnreadBadgeText {
	let counts: UnreadCounts
	let accent: AnyShapeStyle

	var text: Text? {
		if counts.highlights > 0 {
			Text(counts.highlights, format: .number).foregroundStyle(.red).bold()
		} else if counts.notifications > 0 {
			Text(counts.notifications, format: .number).foregroundStyle(accent).bold()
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
	var isInToolbar = true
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
				let avatar = AvatarView(
					id: state.userID, name: state.displayName, url: state.avatarURL, size: isInToolbar ? 32 : 36
				)
				if isInToolbar, Platform.isMac {
					ToolbarAvatar(avatar: avatar, showsDot: sessions.hasUnreadElsewhere)
				} else {
					avatar
				}
			} else {
				Image(systemName: "gearshape")
			}
		}
		.modifier(UnreadDot(isVisible: sessions.hasUnreadElsewhere))
	}
}
