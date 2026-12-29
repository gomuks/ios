import GomuksKit
import XCTest

@testable import Gomuks

@MainActor
final class SessionManagerTests: XCTestCase {
	private let registry = BackendRegistry(name: "test-\(UUID().uuidString)")
	private let suite = "test-\(UUID().uuidString)"
	private var connections: [BackendID: FakeConnection] = [:]
	private var profiles: [BackendProfile] = []

	private var deletedDonations: [String] = []

	private lazy var defaults = UserDefaults(suiteName: suite)!

	override func tearDown() async throws {
		registry.delete()
		defaults.removePersistentDomain(forName: suite)
		for profile in profiles {
			BackendStorage(profile.id).delete(keepingDevicePreferences: false)
		}
	}

	private func profile(_ name: String, _ mode: BackendProfile.ConnectionMode) -> BackendProfile {
		let server = URL(string: "https://\(name).example.com")!
		let profile = BackendProfile(id: .random(), location: .remote(server: server), connectionMode: mode)
		profiles.append(profile)
		connections[profile.id] = FakeConnection(userID: "@\(name):example.com")
		return profile
	}

	private func manager(_ backends: [BackendProfile]) -> SessionManager {
		registry.save(backends)
		return reload()
	}

	private func reload() -> SessionManager {
		let donations = DonationStore(
			deleteAll: { self.deletedDonations.append("all") },
			deleteGroup: { self.deletedDonations.append($0) }
		)
		return SessionManager(registry: registry, defaults: defaults, donations: donations) { self.connections[$0.id] }
	}

	private func wait(until condition: () -> Bool, line: UInt = #line) async throws {
		for _ in 0..<500 where !condition() {
			try await Task.sleep(for: .milliseconds(10))
		}
		XCTAssertTrue(condition(), line: line)
	}

	private func isConnected(_ manager: SessionManager, _ backend: BackendProfile) -> Bool {
		let client = manager.sessions[backend.id]?.client
		return client?.status == .connected && client?.isInitialized == true
	}

	func testConnectsLazyBackendsOnlyWhileSelected() async throws {
		let (eager, lazy) = (profile("eager", .eager), profile("lazy", .lazy))
		let manager = manager([eager, lazy])
		XCTAssertEqual(manager.current?.id, eager.id)
		manager.scenePhaseChanged(to: .active)
		try await wait { isConnected(manager, eager) }
		XCTAssertNil(manager.sessions[lazy.id])
		let connection = try XCTUnwrap(connections[lazy.id])
		var streams = await connection.streamCount
		XCTAssertEqual(streams, 0)

		manager.select(lazy.id)
		try await wait { isConnected(manager, lazy) }
		XCTAssertTrue(isConnected(manager, eager))

		manager.select(eager.id)
		try await wait { manager.sessions[lazy.id]?.client.status == .paused }
		XCTAssertTrue(isConnected(manager, eager))
		streams = await connection.streamCount
		XCTAssertEqual(streams, 1)
	}

	func testPausesAllInBackground() async throws {
		let backends = [profile("a", .eager), profile("b", .eager), profile("c", .lazy)]
		let manager = manager(backends)
		manager.scenePhaseChanged(to: .active)
		try await wait { isConnected(manager, backends[0]) && isConnected(manager, backends[1]) }
		manager.scenePhaseChanged(to: .background)
		try await wait { manager.sessions.values.allSatisfy { $0.client.status == .paused } }
		// Opening a session for a notification action doesn't connect to it.
		XCTAssertNotNil(manager.session(for: backends[2].id))
		XCTAssertEqual(manager.sessions[backends[2].id]?.isConnected, false)
		manager.scenePhaseChanged(to: .active)
		try await wait { isConnected(manager, backends[0]) && isConnected(manager, backends[1]) }
		XCTAssertEqual(manager.sessions[backends[2].id]?.client.status, .paused)
	}

	func testChangingConnectionMode() async throws {
		let (first, second) = (profile("a", .eager), profile("b", .lazy))
		let manager = manager([first, second])
		manager.scenePhaseChanged(to: .active)
		manager.setConnectionMode(.eager, for: second.id)
		try await wait { isConnected(manager, second) }
		manager.setConnectionMode(.lazy, for: second.id)
		try await wait { manager.sessions[second.id]?.client.status == .paused }
		manager.setConnectionMode(.lazy, for: first.id)
		try await wait { isConnected(manager, first) }
		XCTAssertEqual(registry.load().map(\.connectionMode), [.lazy, .lazy])
	}

	func testRemembersSelectionAndUsers() async throws {
		let (first, second) = (profile("a", .eager), profile("b", .lazy))
		let manager = manager([first, second])
		manager.scenePhaseChanged(to: .active)
		manager.select(second.id)
		try await wait { manager.backends.allSatisfy { $0.user != nil } }
		XCTAssertEqual(manager.backends.map(\.title), ["a", "b"])
		manager.setName(" Work ", for: second.id)

		let reloaded = reload()
		XCTAssertEqual(reloaded.current?.id, second.id)
		XCTAssertEqual(reloaded.backends.map(\.title), ["a", "Work"])
		XCTAssertEqual(reloaded.backends.map { $0.user?.id }, ["@a:example.com", "@b:example.com"])
	}

	func testCachesAvatarForShowingWithoutConnection() async throws {
		let backend = profile("a", .lazy)
		let storage = BackendStorage(backend.id)
		addTeardownBlock { try? FileManager.default.removeItem(at: storage.cachesDirectory("media")) }
		let manager = manager([backend])
		let request = try XCTUnwrap(AvatarView(id: "", name: nil, url: FakeConnection.avatarURL).request)
		var image = await MediaLoader.diskCachedImage(request, in: storage)
		XCTAssertNil(image)

		manager.scenePhaseChanged(to: .active)
		for _ in 0..<500 where image == nil {
			try await Task.sleep(for: .milliseconds(10))
			image = await MediaLoader.diskCachedImage(request, in: storage)
		}
		XCTAssertNotNil(image)
		XCTAssertEqual(reload().backends.first?.user?.avatarURL, FakeConnection.avatarURL)
	}

	func testSeparatesRoomsAndDrafts() async throws {
		let backends = [profile("a", .eager), profile("b", .eager)]
		let manager = manager(backends)
		manager.scenePhaseChanged(to: .active)
		try await wait { backends.allSatisfy { isConnected(manager, $0) } }
		let sessions = backends.compactMap { manager.sessions[$0.id] }
		let contexts = try sessions.map { $0.context(for: try XCTUnwrap($0.store.room(FakeConnection.roomID))) }
		contexts[0].draft = "secret"
		let copy = RoomContext(room: contexts[1].room, client: sessions[1].client)
		XCTAssertEqual(copy.draft, "")
		XCTAssertEqual(sessions.map(\.client.userID), ["@a:example.com", "@b:example.com"])

		sessions[0].selectedRoomID = FakeConnection.roomID
		XCTAssertNil(sessions[1].selectedRoomID)
		XCTAssertEqual(manager.current?.selectedRoom, RoomReference(backendID: backends[0].id, roomID: FakeConnection.roomID))
	}

	func testRemovingOnlyAffectsOneBackend() async throws {
		let backends = [profile("a", .eager), profile("b", .lazy)]
		for backend in backends {
			BackendStorage(backend.id).saveLogin(
				Credentials(server: URL(string: backend.address)!, username: "user", password: "password")
			)
		}
		let manager = manager(backends)
		manager.scenePhaseChanged(to: .active)
		try await wait { isConnected(manager, backends[0]) && manager.unreadCounts[backends[0].id] == 3 }
		await manager.remove(backends[0].id)
		XCTAssertEqual(manager.current?.id, backends[1].id)
		try await wait { isConnected(manager, backends[1]) }
		XCTAssertEqual(registry.load().map(\.id), [backends[1].id])
		XCTAssertNil(BackendStorage(backends[0].id).credentials.load())
		XCTAssertNil(BackendStorage(backends[0].id).unreadCount.load())
		XCTAssertNotNil(BackendStorage(backends[1].id).credentials.load())
		await manager.remove(backends[1].id)
		XCTAssertNil(manager.current)
		XCTAssertTrue(registry.load().isEmpty)
		XCTAssertEqual(deletedDonations, [backends[0].id.rawValue, "all"])
	}

	func testRemovingOriginalBackendKeepsOtherDonations() async {
		let donations = DonationStore(
			deleteAll: { self.deletedDonations.append("all") },
			deleteGroup: { self.deletedDonations.append($0) }
		)
		await ShareSuggestions.clear(.original, from: donations, isLast: false)
		XCTAssertEqual(deletedDonations, [BackendID.original.rawValue])
	}

	private func add(
		_ username: String, to manager: SessionManager, _ server: AuthServer, allowsNotifications: Bool = true
	) async throws -> BackendProfile {
		try await manager.add(
			server: server.url, username: username, password: "password", connectionMode: .lazy,
			allowsNotifications: allowsNotifications
		)
		let backend = try XCTUnwrap(manager.backends.last)
		profiles.append(backend)
		return backend
	}

	func testDeletesLegacyDonationsBeforeAddingSecondBackend() async throws {
		let server = try await AuthServer()
		let original = BackendProfile(
			id: .original, location: .remote(server: URL(string: "https://original.example.com")!), connectionMode: .lazy
		)
		connections[.original] = FakeConnection(userID: "@original:example.com")
		let manager = manager([original])
		let second = try await add("second", to: manager, server)
		XCTAssertEqual(deletedDonations, ["all"])
		XCTAssertEqual(BackendStorage(second.id).credentials.load()?.token, "token-1")
		_ = try await add("third", to: manager, server)
		XCTAssertEqual(deletedDonations, ["all"])
		do {
			_ = try await add("second", to: manager, server)
			XCTFail("Added the same backend twice")
		} catch {}
		XCTAssertEqual(manager.backends.count, 3)
	}

	func testKeepsDonationsOfOtherBackendsWhenAdding() async throws {
		let manager = manager([profile("a", .lazy)])
		_ = try await add("second", to: manager, try await AuthServer())
		XCTAssertEqual(deletedDonations, [])
	}

	func testAddsBackendWithoutNotifications() async throws {
		let manager = manager([profile("a", .lazy)])
		let server = try await AuthServer()
		let muted = try await add("muted", to: manager, server, allowsNotifications: false)
		XCTAssertFalse(muted.allowsNotifications)
		let unmuted = try await add("unmuted", to: manager, server)
		XCTAssertTrue(unmuted.allowsNotifications)
		XCTAssertEqual(registry.load().map(\.allowsNotifications), [true, false, true])
	}

	func testCountsUnreadOfAllBackends() async throws {
		let backends = [profile("a", .eager), profile("b", .eager), profile("c", .lazy)]
		BackendStorage(backends[2].id).unreadCount.save(5)
		let manager = manager(backends)
		XCTAssertTrue(manager.hasUnreadElsewhere)
		XCTAssertEqual(manager.displayedUnreadCount(of: backends[2]), 5)
		manager.scenePhaseChanged(to: .active)
		try await wait { registry.totalUnread() == 3 + 3 + 5 }
		await manager.setAllowsNotifications(false, for: backends[2].id)
		XCTAssertEqual(registry.totalUnread(), 6)
		XCTAssertNil(manager.displayedUnreadCount(of: manager.backends[2]))
		await manager.setAllowsNotifications(false, for: backends[1].id)
		XCTAssertEqual(registry.totalUnread(), 3)
		XCTAssertFalse(manager.hasUnreadElsewhere)
		XCTAssertEqual(manager.displayedUnreadCount(of: manager.backends[1]), 3)
		XCTAssertTrue(connections[backends[2].id] != nil && manager.sessions[backends[2].id]?.isConnected != true)
	}
}

/// A backend with a single room.
private actor FakeConnection: BackendConnection {
	static let roomID = "!shared"
	static let avatarURL = "mxc://example.com/avatar"

	private let userID: String
	private(set) var streamCount = 0

	nonisolated var webAddress: URL? { nil }

	init(userID: String) {
		self.userID = userID
	}

	func authenticate() async throws {}

	func execute(_ command: String, _ data: JSONValue, stream: StreamPosition?) async throws -> JSONValue { .array([]) }

	func openEventStream(
		position: StreamPosition, serverTimestamp: Int?
	) -> AsyncThrowingStream<StreamMessage, any Error> {
		streamCount += 1
		let (stream, continuation) = AsyncThrowingStream.makeStream(of: StreamMessage.self)
		continuation.yield(StreamMessage(requestID: 0, command: "client_state", data: [
			"is_initialized": true, "is_logged_in": true, "is_verified": true, "user_id": .string(userID),
			"avatar_url": .string(Self.avatarURL),
		]))
		continuation.yield(StreamMessage(requestID: 0, command: "sync_complete", data: ["rooms": .object([
			Self.roomID: ["meta": [
				"room_id": .string(Self.roomID), "name": "Room", "sorting_timestamp": 1, "unread_notifications": 3,
			]],
		])]))
		continuation.yield(StreamMessage(requestID: 0, command: "init_complete", data: .object([:])))
		return stream
	}

	func ping(_ position: StreamPosition) async throws -> PingResult { .ok }

	func download(_ uri: ContentURI, isEncrypted: Bool, isAvatar: Bool) async throws -> URL {
		let file = URL.temporaryDirectory.appending(path: UUID().uuidString)
		let image = UIGraphicsImageRenderer(size: CGSize(width: 8, height: 8)).pngData { $0.fill($0.format.bounds) }
		try image.write(to: file)
		return file
	}

	func upload(
		file: URL, options: UploadOptions, onProgress: @escaping @Sendable (Double) -> Void
	) async throws -> JSONValue {
		throw BackendError.invalidResponse
	}

	func mediaDetails(_ uri: ContentURI) async throws -> MediaContent { throw BackendError.invalidResponse }

	nonisolated func playableURL(_ uri: ContentURI, isEncrypted: Bool, authToken: String?) -> URL {
		URL(filePath: "/dev/null")
	}

	func codeTheme(_ name: String) async throws -> String { throw BackendError.invalidResponse }

	func urlPreview(_ link: String, encrypt: Bool) async throws -> JSONValue { throw BackendError.invalidResponse }
}
