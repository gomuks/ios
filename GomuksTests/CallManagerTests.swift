import SwiftUI
import XCTest

@testable import Gomuks
@testable import GomuksKit

/// Incoming calls without CallKit, which isn't available in simulators.
@MainActor
final class CallManagerTests: XCTestCase {
	private static let roomID = "!room"
	private let registry = BackendRegistry(name: "test-\(UUID().uuidString)")
	private let suite = "test-\(UUID().uuidString)"
	private let profile = BackendProfile(
		id: .random(), location: .remote(server: URL(string: "https://example.com")!), connectionMode: .eager
	)
	private let backend = RingingBackend()
	private lazy var defaults = UserDefaults(suiteName: suite)!
	private lazy var sessions = SessionManager(
		registry: registry, defaults: defaults, donations: DonationStore(deleteAll: {}, deleteGroup: { _ in })
	) { _ in self.backend }
	private lazy var calls = CallManager(sessions: sessions)

	override func setUp() async throws {
		registry.save([profile])
		XCTAssertNil(calls.active)
		sessions.scenePhaseChanged(to: .active)
		try await wait { client?.isInitialized == true && client?.store.room(Self.roomID) != nil }
	}

	override func tearDown() async throws {
		calls.hangUp()
		sessions.scenePhaseChanged(to: .background)
		await client?.reset()
		registry.delete()
		defaults.removePersistentDomain(forName: suite)
		BackendStorage(profile.id).delete(keepingDevicePreferences: false)
	}

	private var client: Client? { sessions.sessions[profile.id]?.client }

	private func wait(line: UInt = #line, until condition: () async -> Bool) async throws {
		for _ in 0..<500 where await !condition() {
			try await Task.sleep(for: .milliseconds(10))
		}
		let isMet = await condition()
		XCTAssertTrue(isMet, line: line)
	}

	private func sendInvite(_ id: String?, rings: Bool = true, duration: TimeInterval = 60, members: [JSONValue] = []) async {
		var rtc: JSONValue = ["slot_open": true, "encrypted": true, "members": .array(members)]
		if let id {
			rtc = rtc.setting("invite", [
				"room_id": .string(Self.roomID), "event_id": .string(id), "sender": "@alice:example.com",
				"expires_at": .int(Int64((Date.now.timeIntervalSince1970 + duration) * 1000)), "rings": .bool(rings),
			])
		}
		await backend.emit("sync_complete", ["rooms": [Self.roomID: ["rtc": rtc]]])
	}

	func testRingsUntilWithdrawn() async throws {
		await sendInvite("$group", rings: false)
		try await wait { client?.store.room(Self.roomID)?.rtc?.invite != nil }
		XCTAssertTrue(calls.incoming.isEmpty)

		await sendInvite("$call")
		try await wait { calls.incoming.count == 1 }
		XCTAssertEqual(calls.incoming.first?.callerName, "Alice")
		await sendInvite("$call")
		await sendInvite(nil)
		try await wait { calls.incoming.isEmpty }
		XCTAssertNil(calls.message)
	}

	func testStopsRingingWhenExpired() async throws {
		await sendInvite("$call", duration: 0.5)
		try await wait { calls.incoming.count == 1 }
		try await wait { calls.incoming.isEmpty }
		await sendInvite("$late", duration: -1)
		try await wait { client?.store.room(Self.roomID)?.rtc?.invite?.eventID == "$late" }
		XCTAssertTrue(calls.incoming.isEmpty)
	}

	func testDecliningSendsDecline() async throws {
		await sendInvite("$call")
		try await wait { calls.incoming.count == 1 }
		calls.decline(try XCTUnwrap(calls.incoming.first).id)
		XCTAssertTrue(calls.incoming.isEmpty)
		try await wait { await backend.requests["rtc_decline"]?["event_id"] == "$call" }
		await sendInvite("$call")
		try await Task.sleep(for: .milliseconds(100))
		XCTAssertTrue(calls.incoming.isEmpty, "Declined calls shouldn't ring again")
	}

	func testStaysConnectedInBackground() async throws {
		await sendInvite("$call")
		try await wait { calls.incoming.count == 1 }
		sessions.scenePhaseChanged(to: .background)
		try await Task.sleep(for: .milliseconds(200))
		XCTAssertEqual(client?.status, .connected)

		calls.answer(try XCTUnwrap(calls.incoming.first).id)
		try await wait { calls.active != nil }
		XCTAssertTrue(calls.isExpanded)
		XCTAssertTrue(CallAudio.isInUse)
		XCTAssertEqual(sessions.current?.selectedRoomID, Self.roomID)
		try await wait { await backend.requests["rtc_join"] != nil }
		XCTAssertEqual(client?.status, .connected)

		calls.hangUp()
		XCTAssertNil(calls.active)
		XCTAssertFalse(CallAudio.isInUse)
		try await wait { await backend.requests["rtc_leave"]?["member_id"] == "member" }
		try await wait { client?.status == .paused }
	}

	func testUnreadablePushDoesNotRing() {
		var isCompleted = false
		calls.receivePush(["invalid": true]) { isCompleted = true }
		XCTAssertTrue(isCompleted)
		XCTAssertTrue(calls.incoming.isEmpty)
	}
}

private actor RingingBackend: BackendConnection {
	private(set) var requests: [String: JSONValue] = [:]
	private var stream: AsyncThrowingStream<StreamMessage, any Error>.Continuation?

	nonisolated var webAddress: URL? { nil }

	func emit(_ command: String, _ data: JSONValue) {
		stream?.yield(StreamMessage(requestID: 0, command: command, data: data))
	}

	func authenticate() async throws {}

	func execute(_ command: String, _ data: JSONValue, stream: StreamPosition?) async throws -> JSONValue {
		if data["member_id"] != "" {
			requests[command] = data
		}
		return command == "rtc_join"
			? ["member_id": "member", "url": "ws://127.0.0.1:1", "token": "token", "encrypted": true] : .null
	}

	func openEventStream(
		position: StreamPosition, serverTimestamp: Int?
	) -> AsyncThrowingStream<StreamMessage, any Error> {
		let (stream, continuation) = AsyncThrowingStream.makeStream(of: StreamMessage.self)
		self.stream = continuation
		emit("run_id", ["run_id": "run", "listener_id": 1])
		emit("client_state", [
			"is_initialized": true, "is_logged_in": true, "is_verified": true, "user_id": "@me:example.com",
		])
		emit("sync_complete", ["rooms": ["!room": [
			"meta": ["room_id": "!room", "name": "Alice", "sorting_timestamp": 1, "dm_user_id": "@alice:example.com"],
		]]])
		emit("init_complete", .object([:]))
		return stream
	}

	func ping(_ position: StreamPosition) async throws -> PingResult { .ok }

	func download(_ uri: ContentURI, isEncrypted: Bool, isAvatar: Bool) async throws -> URL {
		throw BackendError.invalidResponse
	}

	func upload(
		file: URL, options: UploadOptions, onProgress: @escaping @Sendable (Double) -> Void
	) async throws -> JSONValue { throw BackendError.invalidResponse }

	func mediaDetails(_ uri: ContentURI) async throws -> MediaContent { throw BackendError.invalidResponse }

	nonisolated func playableURL(_ uri: ContentURI, isEncrypted: Bool, authToken: String?) -> URL {
		URL(filePath: "/dev/null")
	}

	func codeTheme(_ name: String) async throws -> String { throw BackendError.invalidResponse }

	func urlPreview(_ link: String, encrypt: Bool) async throws -> JSONValue { throw BackendError.invalidResponse }
}
