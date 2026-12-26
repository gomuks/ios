import GomuksKit
import Observation
import SwiftUI

/// Screens that are presented on top of the main navigation.
enum Panel: Hashable, Identifiable {
	case settings
	case createRoom
	case room(String)
	case members(String)
	case pinnedMessages(String)
	case search(String)
	/// All rooms are included if the room ID is nil.
	case notifications(String?)
	case user(String, roomID: String?)
	case roomPreview(String, via: [String])
	case thread(roomID: String, rootID: String)
	case source(roomID: String, EventRowID)
	case editHistory(roomID: String, EventRowID)
	case roomState(String)

	var id: Self { self }
}

/// Everything that belongs to one logged in account, including the navigation state.
@MainActor @Observable
final class Session {
	let client: Client
	let media: MediaLoader
	let audio = AudioController()
	let codeThemes: CodeThemeLoader

	var filter: RoomFilter? = .all
	var selectedRoomID: String? {
		didSet {
			client.store.activeRoomID = selectedRoomID
			if let selectedRoomID, selectedRoomID != oldValue {
				store.room(selectedRoomID)?.detached = nil
			}
		}
	}
	var panel: Panel?
	var errorMessage: String?
	/// An event that should be scrolled to once its room is open.
	var jumpTarget: (roomID: String, eventID: String)?

	/// Images of frequently used custom emoji, as menus can't load them on demand.
	@ObservationIgnored private(set) var reactionImages: [String: UIImage] = [:]
	@ObservationIgnored private var pauseTask: Task<Void, Never>?
	@ObservationIgnored private var roomContexts: [String: RoomContext] = [:]

	var store: StateStore { client.store }
	var preferences: PreferenceStore { client.preferences }

	init(connection: BackendConnection) {
		client = Client(connection: connection)
		media = MediaLoader(connection: connection)
		codeThemes = CodeThemeLoader(connection: connection)
	}

	func scenePhaseChanged(to phase: ScenePhase) {
		switch phase {
		case .active:
			let pausing = pauseTask
			pauseTask = nil
			Task {
				await pausing?.value
				client.start()
			}
		case .background:
			ShareSuggestions.save(client.store.roomList)
			// Without the background task the system could suspend the app before the cache has been saved.
			let identifier = UIApplication.shared.beginBackgroundTask()
			pauseTask = Task {
				await client.pause()
				UIApplication.shared.endBackgroundTask(identifier)
			}
		default:
			break
		}
	}

	func destroy() async {
		audio.stop()
		await client.reset()
		await media.clear()
		RoomContext.deleteDrafts()
	}

	/// Runs an action and shows an alert if it fails.
	func perform(_ action: @escaping @MainActor () async throws -> Void) {
		Task {
			do {
				try await action()
			} catch is CancellationError {
			} catch {
				errorMessage = error.localizedDescription
			}
		}
	}

	func loadReactionImages(_ keys: [String]) async {
		for key in keys where reactionImages[key] == nil {
			if let uri = ContentURI(key), let loaded = try? await media.image(.customEmoji(uri)) {
				reactionImages[key] = loaded.image
			}
		}
	}

	func context(for room: RoomStore) -> RoomContext {
		if let context = roomContexts[room.roomID], context.room === room {
			return context
		}
		let context = RoomContext(room: room, client: client)
		roomContexts[room.roomID] = context
		return context
	}

	// MARK: Navigation

	func openRoom(_ roomID: String, eventID: String? = nil) {
		panel = nil
		if let eventID {
			jumpTarget = (roomID, eventID)
		}
		selectedRoomID = roomID
	}

	func jump(to eventID: String, from context: RoomContext) {
		if context.threadEvents.contains(eventID) {
			context.highlight(eventID)
		} else {
			openRoom(context.room.roomID, eventID: eventID)
		}
	}

	func open(_ notification: MessageNotification) {
		openRoom(notification.roomID)
		Task {
			// The message can only be found after the app has reconnected.
			for _ in 0..<150 where selectedRoomID == notification.roomID {
				if store.room(notification.roomID)?.event(notification.eventID) != nil {
					jumpTarget = (notification.roomID, notification.eventID)
					return
				}
				try? await Task.sleep(for: .milliseconds(100))
			}
		}
	}

	/// Opens a Matrix or `mxc://` link inside the app. Returns false if the link should be opened elsewhere.
	@discardableResult
	func open(_ url: URL, from roomID: String? = nil) -> Bool {
		if let media = ContentURI(url.absoluteString) {
			MediaLinkViewer.present(media, session: self)
			return true
		}
		guard let uri = MatrixURI(url) else {
			return false
		}
		open(uri.identifier, eventID: uri.eventID, via: uri.via, from: roomID)
		return true
	}

	func open(_ identifier: String, eventID: String? = nil, via: [String], from roomID: String?) {
		if identifier.hasPrefix("@") {
			panel = .user(identifier, roomID: roomID)
		} else if let joined = store.roomID(for: identifier) {
			openRoom(joined, eventID: eventID)
		} else {
			panel = .roomPreview(identifier, via: via)
		}
	}

	// MARK: Commands

	/// Commands that need an interface which hasn't been implemented.
	static let unsupportedCommands: Set<String> = ["upgraderoom"]

	/// Handles commands that open something in the app. Returns false if the command should be sent to the backend.
	func runLocally(_ invocation: CommandInvocation, in context: RoomContext) async throws -> Bool {
		guard invocation.command.isInternal else {
			return false
		}
		switch invocation.command.name {
		case "join":
			let reference = invocation.arguments["room_reference"]?.string ?? ""
			if let url = URL(string: reference), open(url, from: context.room.roomID) {
				return true
			} else if reference.hasPrefix("$") {
				jump(to: reference, from: context)
			} else if let sigil = reference.first, "#!@".contains(sigil) {
				open(reference, via: invocation.arguments["via"]?.stringArray ?? [], from: context.room.roomID)
			} else {
				throw InvalidReferenceError(reference: reference)
			}
		case "devtools":
			panel = .roomState(context.room.roomID)
		default:
			return false
		}
		return true
	}
}

private struct InvalidReferenceError: LocalizedError {
	let reference: String
	var errorDescription: String? { "“\(reference)” isn't a valid room, user or message." }
}

extension StateStore {
	fileprivate func roomID(for identifier: String) -> String? {
		if identifier.hasPrefix("!") {
			return room(identifier) == nil ? nil : identifier
		}
		return roomList.lazy.compactMap { self.room($0.roomID) }.first { $0.meta.canonicalAlias == identifier }?.roomID
	}
}
