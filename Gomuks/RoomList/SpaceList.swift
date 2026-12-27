import GomuksKit
import SwiftUI

/// The sidebar for choosing which rooms are shown in the room list.
struct SpaceList: View {
	/// Whether only icons are shown, or nil if there isn't enough space for keeping the list visible.
	let isCollapsed: Binding<Bool>?
	@Environment(Session.self) private var session

	private var store: StateStore { session.store }
	private var showsOnlyIcons: Bool { isCollapsed?.wrappedValue ?? false }

	var body: some View {
		@Bindable var session = session
		List(selection: $session.filter) {
			if showsOnlyIcons {
				SettingsButton(isInToolbar: false)
					.buttonStyle(.plain)
					.frame(maxWidth: .infinity)
					.listRowInsets(EdgeInsets())
			}
			Section {
				row(.all)
				row(.unread)
				row(.directChats)
				row(.orphans)
			}
			if !store.topLevelSpaces.isEmpty {
				Section {
					ForEach(store.topLevelSpaces, id: \.self) {
						SpaceRow(spaceID: $0, ancestors: [], showsOnlyIcons: showsOnlyIcons)
					}
				} header: {
					if !showsOnlyIcons {
						Text("Spaces").lineLimit(1)
					}
				}
			}
		}
		.navigationTitle(showsOnlyIcons ? "" : "gomuks")
		.toolbar(removing: isCollapsed == nil ? nil : .sidebarToggle)
		.toolbar {
			if !showsOnlyIcons {
				ToolbarItem(placement: .primaryAction) { SettingsButton() }
			}
			if let isCollapsed {
				ToolbarSpacer(.fixed, placement: .primaryAction)
				ToolbarItem(placement: .primaryAction) {
					Button(isCollapsed.wrappedValue ? "Expand sidebar" : "Collapse sidebar", systemImage: "sidebar.leading") {
						toggle(isCollapsed)
					}
				}
			}
		}
	}

	/// SwiftUI doesn't animate the widths of columns, so the change has to be applied inside a UIKit animation.
	private func toggle(_ isCollapsed: Binding<Bool>) {
		let windows = UIApplication.shared.connectedScenes.compactMap { ($0 as? UIWindowScene)?.keyWindow }
		UIView.animate(springDuration: 0.35, bounce: 0) {
			withAnimation(.smooth(duration: 0.35)) { isCollapsed.wrappedValue.toggle() }
			windows.forEach { $0.layoutIfNeeded() }
		}
	}

	@ViewBuilder
	private func row(_ filter: RoomFilter) -> some View {
		let counts = store.unreadCounts(filter)
		if showsOnlyIcons {
			Image(systemName: filter.icon)
				.font(.title3)
				.foregroundStyle(.tint)
				.modifier(IconRow(title: filter.title(in: store), counts: counts))
				.tag(filter)
		} else {
			Label(filter.title(in: store), systemImage: filter.icon)
				.badge(UnreadBadgeText(counts: counts).text)
				// The text would be wrapped into many lines at the start of the expand animation.
				.lineLimit(1)
				.tag(filter)
		}
	}
}

/// Displays an icon as the only content of a row in the collapsed list.
private struct IconRow: ViewModifier {
	let title: String
	let counts: UnreadCounts

	private var badge: (count: Int, color: Color)? {
		if counts.highlights > 0 {
			(counts.highlights, .red)
		} else if counts.notifications > 0 {
			(counts.notifications, .accentColor)
		} else if counts.messages > 0 {
			(counts.messages, .gray)
		} else {
			nil
		}
	}

	func body(content: Content) -> some View {
		content
			.frame(width: 36, height: 36)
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
			// The width of the column is fixed, and larger badges would cover the icons.
			.dynamicTypeSize(...DynamicTypeSize.xLarge)
			.frame(maxWidth: .infinity)
			.listRowInsets(EdgeInsets())
			.help(title)
			.accessibilityElement(children: .ignore)
			.accessibilityLabel(title)
			.accessibilityValue(badge.map { "\($0.count) unread" } ?? "")
	}
}

private struct SpaceRow: View {
	let spaceID: String
	/// Spaces can contain each other, so parents have to be tracked to not show them again.
	let ancestors: Set<String>
	let showsOnlyIcons: Bool
	@Environment(Session.self) private var session
	@State private var isExpanded = false

	var body: some View {
		let children = session.store.childSpaces(of: spaceID)
			.filter { !ancestors.contains($0) && $0 != spaceID }
		let counts = session.store.unreadCounts(.space(spaceID))
		// A DisclosureGroup would expand instead of opening the space when tapping anywhere on the row.
		Group {
			if showsOnlyIcons {
				avatar(size: ancestors.isEmpty ? 36 : 28).modifier(IconRow(title: title, counts: counts))
			} else {
				HStack {
					label
					Spacer()
					UnreadBadgeText(counts: counts).text?.foregroundStyle(.secondary)
					if !children.isEmpty {
						expandButton
					}
				}
				.listRowInsets(.leading, 16 + Double(ancestors.count) * 24)
			}
		}
		.tag(RoomFilter.space(spaceID))
		.contextMenu {
			Button("Space Info", systemImage: "info.circle") { session.panel = .room(spaceID) }
		}
		if isExpanded {
			ForEach(children, id: \.self) {
				SpaceRow(spaceID: $0, ancestors: ancestors.union([spaceID]), showsOnlyIcons: showsOnlyIcons)
			}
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

	private var title: String { RoomFilter.space(spaceID).title(in: session.store) }

	private var label: some View {
		Label {
			Text(title).lineLimit(1)
		} icon: {
			avatar(size: 28)
		}
	}

	@ViewBuilder
	private func avatar(size: Double) -> some View {
		if let meta = session.store.room(spaceID)?.meta {
			AvatarView(room: meta, size: size)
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
