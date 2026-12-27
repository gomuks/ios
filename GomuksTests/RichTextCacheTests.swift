import SwiftUI
import XCTest

@testable import Gomuks
@testable import GomuksKit

/// Displays different messages that have the same room, row ID and revision.
@MainActor
final class RichTextCacheTests: XCTestCase {
	private static let roomID = "!room:example.com"

	private let storage = BackendStorage(.random())

	override func tearDown() async throws {
		storage.delete(keepingDevicePreferences: false)
	}

	private func makeSession() -> Session {
		Session(connection: RemoteConnection(credentials: Credentials(
			server: URL(string: "http://localhost:1")!, username: "", password: ""
		)), storage: storage)
	}

	private func receive(_ text: String, in session: Session) throws -> Event {
		session.client.store.applySync(SyncComplete(["rooms": [Self.roomID: [
			"meta": ["room_id": .string(Self.roomID), "name": "Room", "sorting_timestamp": 1],
			"events": [[
				"rowid": 1, "timeline_rowid": 1, "room_id": .string(Self.roomID), "event_id": "$1", "timestamp": 1,
				"sender": "@alice:example.com", "type": "m.room.message",
				"content": ["msgtype": "m.text", "body": .string(text)],
			]],
			"timeline": [["timeline_rowid": 1, "event_rowid": 1]],
		]]]))
		return try XCTUnwrap(session.client.store.rooms[Self.roomID]?.timeline.first)
	}

	private func width(of event: Event, in session: Session) throws -> Double {
		let room = try XCTUnwrap(session.client.store.rooms[Self.roomID])
		return UIHostingController(
			rootView: TextBody(event: event, room: room).environment(session).environment(session.client)
		).sizeThatFits(in: CGSize(width: 400, height: 1000)).width
	}

	private func assertSameIdentity(_ first: Event, _ second: Event) {
		XCTAssertEqual(first.roomID, second.roomID)
		XCTAssertEqual(first.rowID, second.rowID)
		XCTAssertEqual(first.revision, second.revision)
	}

	func testLoggingInAgain() async throws {
		let oldSession = makeSession()
		let old = try receive("Short", in: oldSession)
		let oldWidth = try width(of: old, in: oldSession)
		await oldSession.destroy()

		let newSession = makeSession()
		XCTAssertEqual(newSession.id, oldSession.id)
		let new = try receive("Message of another account", in: newSession)
		assertSameIdentity(old, new)
		XCTAssertGreaterThan(try width(of: new, in: newSession), oldWidth * 2)
	}

	/// The backend can be logged into another account while the app is connected to it.
	func testChangingAccountOfBackend() throws {
		let session = makeSession()
		let old = try receive("Short", in: session)
		let oldWidth = try width(of: old, in: session)
		session.client.store.clear()
		let new = try receive("Message of another account", in: session)
		assertSameIdentity(old, new)
		XCTAssertGreaterThan(try width(of: new, in: session), oldWidth * 2)
	}
}
