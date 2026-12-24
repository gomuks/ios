import GomuksKit
import SwiftUI

struct MainView: View {
	@Bindable var session: Session
	@Environment(Account.self) private var account
	@Environment(\.horizontalSizeClass) private var horizontalSizeClass
	@State private var compactColumn = NavigationSplitViewColumn.content

	private var client: Client { session.client }

	var body: some View {
		if let state = client.state, state.isInitialized, !(state.isLoggedIn && state.isVerified) {
			LoginIncompleteView(isLoggedIn: state.isLoggedIn)
		} else {
			splitView
				.onChange(of: client.isInitialized, initial: true) { _, isInitialized in
					if isInitialized {
						ShareSuggestions.save(client.store.roomList)
						Task { await account.connected() }
					}
				}
				.onChange(of: UnreadNotifications(client), initial: true) { _, unread in
					if let unread {
						Task { await account.push.update(unread) }
					}
				}
		}
	}

	private var splitView: some View {
		NavigationSplitView(preferredCompactColumn: $compactColumn) {
			SpaceList()
		} content: {
			RoomListView(showsSettingsButton: horizontalSizeClass == .compact, filter: session.filter ?? .all)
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
	@Environment(Account.self) private var account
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
			Link("Open gomuks web", destination: client.connection.server)
				.buttonStyle(.glassProminent)
			Button("Log out of gomuks backend") {
				Task { await account.logOut() }
			}
		}
	}
}
