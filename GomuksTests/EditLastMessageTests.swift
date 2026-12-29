import SwiftUI
import XCTest

@testable import Gomuks
@testable import GomuksKit

/// Makes sure that the message to edit is chosen from the ones that are displayed.
@MainActor
final class EditLastMessageTests: XCTestCase {
	private static let ownUserID = "@me:example.com", otherUserID = "@alice:example.com"

	private let storage = BackendStorage(.random())
	private let roomID = "!room:example.com"
	private let connection = ThreadConnection()
	private var session: Session!
	private var window: UIWindow!

	private var room: RoomStore { session.client.store.rooms[roomID]! }

	override func setUp() async throws {
		session = Session(connection: connection, storage: storage)
		session.client.store.userID = Self.ownUserID
	}

	override func tearDown() async throws {
		window?.isHidden = true
		window = nil
		session = nil
		storage.delete(keepingDevicePreferences: false)
	}

	private func message(
		_ id: Int64, _ text: String, from sender: String = ownUserID, thread: String? = nil,
		_ extra: [String: JSONValue] = [:]
	) -> JSONValue {
		var content: [String: JSONValue] = ["msgtype": "m.text", "body": .string(text)]
		if let thread {
			content["m.relates_to"] = ["rel_type": "m.thread", "event_id": .string(thread)]
		}
		return JSONValue.object([
			"rowid": .int(id), "timeline_rowid": .int(id), "room_id": .string(roomID), "event_id": .string("$\(id)"),
			"sender": .string(sender), "type": .string(EventType.message), "timestamp": .int(1_700_000_000_000 + id * 1000),
			"content": .object(content),
		]).merging(extra)
	}

	private func sync(_ events: [JSONValue]) {
		session.client.store.applySync(SyncComplete(["rooms": .object([roomID: [
			"meta": ["room_id": .string(roomID), "name": "Room", "sorting_timestamp": 1], "events": .array(events),
			"timeline": .array(events.map { ["timeline_rowid": $0["rowid"]!, "event_rowid": $0["rowid"]!] }),
		]])]))
	}

	private func detach(_ events: [JSONValue]) {
		let events = events.compactMap(Event.init)
		room.applyDetached(events: events, related: [])
		room.detached = DetachedTimeline(rowIDs: events.map(\.rowID), olderToken: nil, newerToken: "newer")
	}

	private func composers(in view: UIView) -> [PastingTextView] {
		(view as? PastingTextView).map { [$0] } ?? view.subviews.flatMap(composers)
	}

	/// Returns the text in the composer after pressing up.
	private func editLast(in view: some View) async throws -> String {
		window = UIWindow(windowScene: UIApplication.shared.connectedScenes.lazy.compactMap { $0 as? UIWindowScene }.first!)
		window.rootViewController = UIHostingController(
			rootView: NavigationStack { view }.environment(session).environment(session.client)
				.environment(CallManager(sessions: SessionManager()))
		)
		window.isHidden = false
		try await Task.sleep(for: .seconds(1))
		let composer = try XCTUnwrap(composers(in: window).first)
		composer.actions?.editLast()
		try await Task.sleep(for: .seconds(0.5))
		return composer.text
	}

	private func editLastInThread() async throws -> String {
		try await editLast(in: ThreadView(context: RoomContext(room: room, client: session.client), rootID: "$1"))
	}

	func testRoom() async throws {
		sync([
			message(1, "Older"), message(2, "Newest"), message(3, "Redacted", ["redacted_by": "$9"]),
			message(4, "Other", from: Self.otherUserID),
		])
		let text = try await editLast(in: RoomView(context: RoomContext(room: room, client: session.client)))
		XCTAssertEqual(text, "Newest")
	}

	func testDetachedTimeline() async throws {
		sync([message(20, "Live")])
		detach([message(10, "Detached"), message(11, "Other", from: Self.otherUserID)])
		let text = try await editLast(in: RoomView(context: RoomContext(room: room, client: session.client)))
		XCTAssertEqual(text, "Detached")
	}

	func testThreadThatIsOnlyLoadedInThreadView() async throws {
		sync([message(20, "Outside thread")])
		connection.thread = [
			message(1, "Root", from: Self.otherUserID), message(2, "In thread", thread: "$1"),
			message(3, "Other", from: Self.otherUserID, thread: "$1"),
		]
		let text = try await editLastInThread()
		XCTAssertEqual(text, "In thread")
	}

	func testThreadWhileRoomIsDetached() async throws {
		let older = message(2, "Older in thread", thread: "$1"), newer = message(20, "Newer in thread", thread: "$1")
		sync([newer])
		detach([older])
		connection.thread = [message(1, "Root", from: Self.otherUserID), older]
		let text = try await editLastInThread()
		XCTAssertEqual(text, "Newer in thread")
	}
}

@MainActor
private final class ThreadConnection: BackendConnection {
	/// Starting from the oldest message.
	var thread: [JSONValue] = []

	nonisolated var webAddress: URL? { nil }

	func authenticate() async throws {}

	func execute(_ command: String, _ data: JSONValue, stream: StreamPosition?) async throws -> JSONValue {
		guard command == "paginate_manual", data["thread_root"] != nil else {
			// The room would leave the detached timeline if there weren't any newer messages.
			throw BackendError.invalidResponse
		}
		return ["events": .array(thread.reversed())]
	}

	func upload(
		file: URL, options: UploadOptions, onProgress: @escaping @Sendable (Double) -> Void
	) async throws -> JSONValue { throw BackendError.invalidResponse }

	func openEventStream(
		position: StreamPosition, serverTimestamp: Int?
	) -> AsyncThrowingStream<StreamMessage, any Error> {
		AsyncThrowingStream { $0.finish() }
	}

	func ping(_ position: StreamPosition) async throws -> PingResult { .ok }

	func download(_ uri: ContentURI, isEncrypted: Bool, isAvatar: Bool) async throws -> URL {
		throw BackendError.invalidResponse
	}

	func mediaDetails(_ uri: ContentURI) async throws -> MediaContent { throw BackendError.invalidResponse }

	nonisolated func playableURL(_ uri: ContentURI, isEncrypted: Bool, authToken: String?) -> URL {
		URL(filePath: "/dev/null")
	}

	func codeTheme(_ name: String) async throws -> String { throw BackendError.invalidResponse }

	func urlPreview(_ link: String, encrypt: Bool) async throws -> JSONValue { throw BackendError.invalidResponse }
}
