import GomuksKit
import SwiftUI

struct MainView: View {
	@Bindable var session: Session
	@Environment(\.horizontalSizeClass) private var horizontalSizeClass
	@State private var compactColumn: NavigationSplitViewColumn
	@State private var columnVisibility = NavigationSplitViewVisibility.automatic
	/// Whether the room list is only visible because the room that was covering it was closed.
	@State private var hidesRoomListOnOpen = false
	@State private var width = 0.0
	/// Changes to `AppStorage` can't be animated, so it's only used for remembering the state.
	@State private var isSpaceListCollapsed: Bool
	@AppStorage("collapsed-space-list") private var savedCollapsedState = false
	@Environment(SessionManager.self) private var sessions
	@Environment(CallManager.self) private var calls

	private var client: Client { session.client }
	/// On smaller screens, the system hides the space list or displays it on top of the room.
	private var fitsAllColumns: Bool { horizontalSizeClass == .regular && width >= 1000 }
	private var canHideRoomList: Bool {
		!fitsAllColumns && (columnVisibility == .doubleColumn || columnVisibility == .all)
	}

	init(session: Session) {
		self.session = session
		// The room is already selected when switching back to another backend or opening it from a notification.
		_compactColumn = State(initialValue: session.selectedRoomID == nil ? .content : .detail)
		_isSpaceListCollapsed = State(initialValue: _savedCollapsedState.wrappedValue)
	}

	var body: some View {
		if let state = client.state, state.isInitialized, !(state.isLoggedIn && state.isVerified) {
			LoginIncompleteView(isLoggedIn: state.isLoggedIn)
		} else {
			splitView
		}
	}

	private var splitView: some View {
		NavigationSplitView(columnVisibility: $columnVisibility, preferredCompactColumn: $compactColumn) {
			SpaceList(isCollapsed: fitsAllColumns ? $isSpaceListCollapsed : nil)
				.modifier(AnimatedColumnWidth(
					width: fitsAllColumns && isSpaceListCollapsed
						? CollapsibleSpaceList.collapsedWidth : CollapsibleSpaceList.width
				))
		} content: {
			RoomListView(isCompact: horizontalSizeClass == .compact, filter: session.visibleFilter)
		} detail: {
			// A stack is needed for the toolbar to be updated correctly when switching rooms.
			NavigationStack {
				detail
					.toolbar { roomButtons }
			}
			.modifier(Themed(roomID: session.selectedRoomID))
		}
		.navigationSplitViewStyle(.balanced)
		.onGeometryChange(for: Double.self) { $0.size.width } action: { width = $0 }
		.onChange(of: isSpaceListCollapsed) { _, isCollapsed in savedCollapsedState = isCollapsed }
		.onChange(of: fitsAllColumns) { _, fitsAllColumns in
			columnVisibility = fitsAllColumns ? .all : .automatic
		}
		.onChange(of: columnVisibility) {
			// The system changes this when the window is resized. The list is only collapsed with the button in it.
			if fitsAllColumns {
				columnVisibility = .all
			}
		}
		.onChange(of: session.selectedRoomID) { _, roomID in
			if roomID != nil {
				compactColumn = .detail
				if hidesRoomListOnOpen, canHideRoomList {
					hideRoomList()
				}
				hidesRoomListOnOpen = false
			} else if compactColumn == .detail {
				compactColumn = .content
			}
		}
		.onChange(of: session.filter) { _, filter in
			if filter != nil {
				compactColumn = .content
			}
		}
		.sheet(item: $session.panel) { panel in
			PanelView(root: panel)
				.modifier(SessionAlert())
				.modifier(IncomingCallBanner())
				// Sheets presented from the split view don't inherit these on Macs.
				.environment(session)
				.environment(client)
				.environment(sessions)
				.environment(calls)
		}
		.modifier(SessionAlert(isActive: session.panel == nil))
	}

	/// The system only adds a back button when the columns are collapsed.
	@ToolbarContentBuilder
	private var roomButtons: some ToolbarContent {
		if horizontalSizeClass == .regular, session.selectedRoomID != nil {
			ToolbarItem(placement: .topBarLeading) {
				Button("Close room", systemImage: "chevron.backward", action: closeRoom)
					.keyboardShortcut(.cancelAction)
			}
			// The button of the system only switches between the room list and the space list.
			if canHideRoomList {
				ToolbarItem(placement: .topBarLeading) {
					Button("Hide room list", systemImage: "arrow.up.left.and.arrow.down.right", action: hideRoomList)
				}
			}
		}
	}

	private func closeRoom() {
		session.selectedRoomID = nil
		// The room list may be hidden on smaller screens, which would leave the screen empty.
		if !fitsAllColumns, !canHideRoomList {
			hidesRoomListOnOpen = true
			withAnimation { columnVisibility = .doubleColumn }
		}
	}

	private func hideRoomList() {
		withAnimation { columnVisibility = .detailOnly }
	}

	@ViewBuilder
	private var detail: some View {
		if let roomID = session.selectedRoomID {
			if let room = client.store.room(roomID) {
				RoomView(context: session.context(for: room))
					.id(roomID)
			} else if let invite = client.store.invites[roomID] {
				RoomPreviewView(roomIDOrAlias: roomID, via: [], invite: invite)
					.id(roomID)
			} else if !client.isInitialized {
				ProgressView()
			} else {
				ContentUnavailableView("Room not found", systemImage: "questionmark.bubble")
			}
		} else {
			ContentUnavailableView("No room selected", systemImage: "bubble.left.and.bubble.right")
		}
	}
}

/// The system applies changes to the width instantly, so every step of the animation has to be a separate change.
private struct AnimatedColumnWidth: ViewModifier, Animatable {
	var width: Double

	nonisolated var animatableData: Double {
		get { width }
		set { width = newValue }
	}

	func body(content: Content) -> some View {
		content.navigationSplitViewColumnWidth(width)
	}
}

private struct SessionAlert: ViewModifier {
	@Environment(Session.self) private var session
	var isActive = true

	func body(content: Content) -> some View {
		content.alert(
			"Something went wrong",
			isPresented: Binding { isActive && session.errorMessage != nil } set: { if !$0 { session.errorMessage = nil } }
		) {
		} message: {
			Text(session.errorMessage ?? "")
		}
	}
}

private struct LoginIncompleteView: View {
	@Environment(SessionManager.self) private var sessions
	@Environment(Client.self) private var client
	let isLoggedIn: Bool

	var body: some View {
		ContentUnavailableView {
			Label(
				isLoggedIn ? "Verify your session" : "Log into Matrix",
				systemImage: isLoggedIn ? "lock.shield" : "person.badge.key"
			)
		} description: {
			Text("""
				The backend isn't \(isLoggedIn ? "verified" : "logged into Matrix") yet. \
				Finish the setup in gomuks web, then come back here.
				""")
		} actions: {
			if let address = client.connection.webAddress {
				Link("Open gomuks web", destination: address)
					.buttonStyle(.glassProminent)
			}
			if sessions.backends.count > 1 {
				Menu("Switch backend") { BackendPicker() }
			}
			Button("Log out of gomuks backend") {
				Task { await sessions.remove(client.storage.id) }
			}
		}
	}
}
