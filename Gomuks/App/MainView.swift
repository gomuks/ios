import GomuksKit
import SwiftUI

struct MainView: View {
	@Bindable var session: Session
	@Environment(\.horizontalSizeClass) private var horizontalSizeClass
	@State private var compactColumn: NavigationSplitViewColumn
	@Environment(SessionManager.self) private var sessions

	private var client: Client { session.client }

	init(session: Session) {
		self.session = session
		// The room is already selected when switching back to another backend or opening it from a notification.
		_compactColumn = State(initialValue: session.selectedRoomID == nil ? .content : .detail)
	}

	var body: some View {
		if let state = client.state, state.isInitialized, !(state.isLoggedIn && state.isVerified) {
			LoginIncompleteView(isLoggedIn: state.isLoggedIn)
		} else {
			splitView
		}
	}

	private var splitView: some View {
		NavigationSplitView(preferredCompactColumn: $compactColumn) {
			SpaceList()
		} content: {
			RoomListView(isCompact: horizontalSizeClass == .compact, filter: session.filter ?? .all)
		} detail: {
			// A stack is needed for the toolbar to be updated correctly when switching rooms.
			NavigationStack {
				detail
			}
		}
		.navigationSplitViewStyle(.balanced)
		.onChange(of: session.selectedRoomID) { _, roomID in
			if roomID != nil {
				compactColumn = .detail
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
				// Sheets presented from the split view don't inherit these on Macs.
				.environment(session)
				.environment(client)
				.environment(sessions)
		}
		.modifier(SessionAlert(isActive: session.panel == nil))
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
