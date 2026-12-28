import GomuksKit
import SwiftUI

/// A sheet with its own navigation, where panels can link to other panels.
struct PanelView: View {
	let root: Panel
	@State private var path: [Panel] = []
	@Environment(Session.self) private var session
	@Environment(\.dismiss) private var dismiss

	var body: some View {
		Group {
			if root == .createRoom {
				CreateRoomView()
			} else {
				navigation
			}
		}
		.modifier(Themed(roomID: root.roomID))
	}

	private var navigation: some View {
		NavigationStack(path: $path) {
			destination(root)
				.navigationDestination(for: Panel.self) { destination($0) }
		}
		.environment(\.openURL, OpenURLAction { url in
			if let uri = MatrixURI(url), uri.identifier.hasPrefix("@") {
				path.append(.user(uri.identifier, roomID: nil))
				return .handled
			}
			return session.open(url) ? .handled : .systemAction
		})
	}

	private func destination(_ panel: Panel) -> some View {
		content(panel)
			.navigationBarTitleDisplayMode(.inline)
			.dialogKeys(cancel: { dismiss() })
			.toolbar {
				ToolbarItem(placement: .topBarTrailing) {
					Button(role: .close) { dismiss() }
				}
			}
			.modifier(Themed(roomID: panel.roomID))
	}

	@ViewBuilder
	private func content(_ panel: Panel) -> some View {
		switch panel {
		case .settings:
			SettingsView()
		case .createRoom:
			CreateRoomView()
		case .room(let roomID):
			withRoom(roomID) { RoomInfoView(room: $0) }
		case .members(let roomID):
			withRoom(roomID) { MemberListView(room: $0) }
		case .pinnedMessages(let roomID):
			withRoom(roomID) { PinnedMessagesView(context: session.context(for: $0)) }
		case .search(let roomID):
			withRoom(roomID) { MessageSearchView(context: session.context(for: $0)) }
		case .notifications(let roomID):
			if let roomID {
				withRoom(roomID) { NotificationsView(room: $0) }
			} else {
				NotificationsView(room: nil)
			}
		case .user(let userID, let roomID):
			UserView(userID: userID, room: roomID.flatMap(session.store.room))
		case .roomPreview(let identifier, let via):
			RoomPreviewView(roomIDOrAlias: identifier, via: via, invite: session.store.invites[identifier])
		case .thread(let roomID, let rootID):
			withRoom(roomID) { ThreadView(context: session.context(for: $0), rootID: rootID) }
		case .source(let roomID, let rowID):
			withRoom(roomID) { room in
				if let event = room.event(rowID: rowID) {
					EventSourceView(event: event, room: room)
				}
			}
		case .editHistory(let roomID, let rowID):
			withRoom(roomID) { room in
				if let event = room.event(rowID: rowID) {
					EditHistoryView(context: session.context(for: room), event: event)
				}
			}
		case .reactions(let roomID, let rowID):
			withRoom(roomID) { room in
				if let event = room.event(rowID: rowID) {
					ReactionDetailsView(room: room, event: event)
				}
			}
		case .roomState(let roomID):
			withRoom(roomID) { RoomStateView(room: $0) }
		case .stateEvent(let roomID, let type, let stateKey):
			withRoom(roomID) { StateEventView(room: $0, type: type, stateKey: stateKey) }
		case .accountData(let roomID):
			if let roomID {
				withRoom(roomID) { AccountDataView(room: $0) }
			} else {
				AccountDataView(room: nil)
			}
		case .accountDataContent(let roomID, let type):
			if let roomID {
				withRoom(roomID) { AccountDataContentView(room: $0, type: type) }
			} else {
				AccountDataContentView(room: nil, type: type)
			}
		}
	}

	@ViewBuilder
	private func withRoom(_ roomID: String, @ViewBuilder _ content: (RoomStore) -> some View) -> some View {
		if let room = session.store.room(roomID) {
			content(room)
		} else {
			ContentUnavailableView("Room not found", systemImage: "questionmark.bubble")
		}
	}
}
