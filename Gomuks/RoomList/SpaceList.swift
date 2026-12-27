import GomuksKit
import SwiftUI

/// The sidebar for choosing which rooms are shown in the room list.
struct SpaceList: View {
	static let width = 280.0
	static let collapsedWidth = 64.0

	/// Whether only icons are shown, or nil if there isn't enough space for keeping the list visible.
	let isCollapsed: Binding<Bool>?
	@Environment(Session.self) private var session
	@State private var expandedSpaces: Set<String> = []

	var body: some View {
		if let isCollapsed {
			collapsibleList(isCollapsed)
		} else {
			list
				.navigationTitle("gomuks")
				.toolbar {
					ToolbarItem(placement: .primaryAction) { SettingsButton() }
				}
		}
	}

	/// The widths are fixed so that the content isn't laid out again while the width of the column is animated.
	private func collapsibleList(_ isCollapsed: Binding<Bool>) -> some View {
		ZStack(alignment: .leading) {
			if isCollapsed.wrappedValue {
				SpaceIconList(expandedSpaces: expandedSpaces).frame(width: Self.collapsedWidth)
			} else {
				list.frame(width: Self.width)
			}
		}
		.frame(minWidth: 0, maxWidth: .infinity, alignment: .leading)
		.safeAreaBar(edge: .top, alignment: .leading) { header(isCollapsed) }
		.toolbarVisibility(.hidden, for: .navigationBar)
	}

	/// The toolbar would hide the button in a menu when collapsed, and doesn't move its items in sync with the column.
	private func header(_ isCollapsed: Binding<Bool>) -> some View {
		HStack(spacing: 12) {
			Button {
				withAnimation(.smooth(duration: 0.35)) { isCollapsed.wrappedValue.toggle() }
			} label: {
				Image(systemName: "sidebar.leading")
					.font(.title3)
					.frame(width: 44, height: 44)
					.contentShape(.circle)
			}
			.glassEffect(.regular.interactive(), in: .circle)
			.accessibilityLabel(isCollapsed.wrappedValue ? "Expand sidebar" : "Collapse sidebar")
			if !isCollapsed.wrappedValue {
				Text("gomuks").font(.headline).accessibilityAddTraits(.isHeader)
				Spacer()
				SettingsButton(isInToolbar: false)
			}
		}
		.buttonStyle(.plain)
		.dynamicTypeSize(...DynamicTypeSize.xLarge)
		.padding(.horizontal, (Self.collapsedWidth - 44) / 2)
		.frame(width: isCollapsed.wrappedValue ? Self.collapsedWidth : Self.width, height: 46, alignment: .leading)
		.padding(.bottom, 8)
	}

	private var list: some View {
		@Bindable var session = session
		return List(selection: $session.filter) {
			Section {
				ForEach(RoomFilter.general, id: \.self) { FilterRow(filter: $0) }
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

/// The collapsed version of the sidebar.
///
/// This isn't a list, as those draw an oval selection and a rectangular focus ring in such a narrow column.
private struct SpaceIconList: View {
	let expandedSpaces: Set<String>
	@Environment(Session.self) private var session

	var body: some View {
		ScrollView {
			VStack(spacing: 16) {
				SettingsButton(isInToolbar: false)
				ForEach(RoomFilter.general, id: \.self) { filter in
					IconButton(filter: filter) {
						Image(systemName: filter.icon).font(.title3).foregroundStyle(.tint)
					}
				}
				ForEach(session.store.topLevelSpaces, id: \.self) {
					SpaceIcon(spaceID: $0, ancestors: [], expandedSpaces: expandedSpaces)
				}
			}
			.buttonStyle(.plain)
			.padding(.vertical, 8)
			.frame(maxWidth: .infinity)
			// The width of the column is fixed, and larger badges would cover the icons.
			.dynamicTypeSize(...DynamicTypeSize.xLarge)
		}
		.scrollIndicators(.hidden)
	}
}

private struct IconButton<Icon: View>: View {
	let filter: RoomFilter
	@ViewBuilder let icon: Icon
	@Environment(Session.self) private var session

	private var badge: (count: Int, color: Color)? {
		let counts = session.store.unreadCounts(filter)
		return if counts.highlights > 0 {
			(counts.highlights, .red)
		} else if counts.notifications > 0 {
			(counts.notifications, .accentColor)
		} else if counts.messages > 0 {
			(counts.messages, .gray)
		} else {
			nil
		}
	}

	var body: some View {
		let title = filter.title(in: session.store)
		let badge = badge
		let isSelected = session.filter == filter
		Button { session.filter = filter } label: {
			icon
				.frame(width: 36, height: 36)
				.background {
					if isSelected {
						Circle().fill(Color(.secondarySystemFill)).padding(-5)
					}
				}
				.overlay(alignment: .topTrailing) {
					if let badge {
						Text(badge.count > 99 ? "99+" : "\(badge.count)")
							.font(.caption2.bold().monospacedDigit())
							.foregroundStyle(.white)
							.padding(.horizontal, 5)
							.padding(.vertical, 1)
							.background(badge.color, in: .capsule)
							.fixedSize()
							.offset(x: 8, y: -3)
					}
				}
				.contentShape(.rect.inset(by: -8))
		}
		.help(title)
		.accessibilityLabel(title)
		.accessibilityValue(badge.map { "\($0.count) unread" } ?? "")
		.accessibilityAddTraits(isSelected ? .isSelected : [])
	}
}

private struct SpaceIcon: View {
	let spaceID: String
	let ancestors: Set<String>
	let expandedSpaces: Set<String>
	@Environment(Session.self) private var session

	var body: some View {
		IconButton(filter: .space(spaceID)) {
			SpaceAvatar(spaceID: spaceID, size: ancestors.isEmpty ? 36 : 28)
		}
		.modifier(SpaceMenu(spaceID: spaceID))
		if expandedSpaces.contains(spaceID) {
			ForEach(session.store.childSpaces(of: spaceID, excluding: ancestors), id: \.self) {
				SpaceIcon(spaceID: $0, ancestors: ancestors.union([spaceID]), expandedSpaces: expandedSpaces)
			}
		}
	}
}

private struct SpaceRow: View {
	let spaceID: String
	/// Spaces can contain each other, so parents have to be tracked to not show them again.
	let ancestors: Set<String>
	@Binding var expandedSpaces: Set<String>
	@Environment(Session.self) private var session
	@Environment(\.backgroundProminence) private var backgroundProminence

	private var isExpanded: Bool { expandedSpaces.contains(spaceID) }

	var body: some View {
		let children = session.store.childSpaces(of: spaceID, excluding: ancestors)
		let counts = session.store.unreadCounts(.space(spaceID))
		// A DisclosureGroup would expand instead of opening the space when tapping anywhere on the row.
		HStack {
			label
			Spacer()
			UnreadBadgeText(counts: counts, accent: backgroundProminence.accent).text?.foregroundStyle(.secondary)
			if !children.isEmpty {
				expandButton
			}
		}
		.listRowInsets(.leading, 16 + Double(ancestors.count) * 24)
		.tag(RoomFilter.space(spaceID))
		.modifier(SpaceMenu(spaceID: spaceID))
		if isExpanded {
			ForEach(children, id: \.self) {
				SpaceRow(spaceID: $0, ancestors: ancestors.union([spaceID]), expandedSpaces: $expandedSpaces)
			}
		}
	}

	private var expandButton: some View {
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

	private var label: some View {
		Label {
			Text(RoomFilter.space(spaceID).title(in: session.store)).lineLimit(1)
		} icon: {
			SpaceAvatar(spaceID: spaceID, size: 28)
		}
	}
}

private struct SpaceMenu: ViewModifier {
	let spaceID: String
	@Environment(Session.self) private var session

	func body(content: Content) -> some View {
		content.contextMenu {
			Button("Space Info", systemImage: "info.circle") { session.panel = .room(spaceID) }
		}
	}
}

private struct SpaceAvatar: View {
	let spaceID: String
	let size: Double
	@Environment(Session.self) private var session

	var body: some View {
		if let meta = session.store.room(spaceID)?.meta {
			AvatarView(room: meta, size: size)
		}
	}
}

private extension StateStore {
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
	fileprivate static let general: [Self] = [.all, .unread, .directChats, .orphans]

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
