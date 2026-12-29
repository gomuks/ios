import Foundation
import Testing
@testable import GomuksKit

struct BackendProfileTests {
	private static let server = URL(string: "https://example.com")!

	@Test func keepsBackendFromOldVersion() {
		let credentials = Credentials(server: Self.server, username: "user", password: "password")
		let backends = BackendRegistry.resolve(saved: nil, original: credentials)
		#expect(backends == [BackendProfile(id: .original, location: .remote(server: Self.server))])
		#expect(backends.first?.connectionMode == .eager)
		#expect(BackendRegistry.resolve(saved: [], original: credentials).isEmpty)
		#expect(BackendRegistry.resolve(saved: nil, original: nil).isEmpty)
	}

	@Test func keepsOldStorageLocations() {
		let original = BackendStorage(.original)
		#expect(original.credentials.account == "backend")
		#expect(original.pushIdentity.account == "push")
		#expect(original.shareTargets.account == "share-targets")
		#expect(original.stateCache.lastPathComponent == "state-cache.db")
		#expect(original.cachesDirectory("media").lastPathComponent == "media")
		#expect(original.defaults === UserDefaults.standard)
	}

	@Test func separatesStorageOfOtherBackends() {
		let storages = [BackendStorage(.original), BackendStorage(.random()), BackendStorage(.random())]
		#expect(Set(storages.map(\.credentials.account)).count == 3)
		#expect(Set(storages.map(\.pushIdentity.account)).count == 3)
		#expect(Set(storages.map(\.shareTargets.account)).count == 3)
		#expect(Set(storages.map(\.unreadCount.account)).count == 3)
		#expect(Set(storages.map(\.stateCache)).count == 3)
		#expect(Set(storages.map { $0.cachesDirectory("media") }).count == 3)
	}

	@Test func onlyReusesOriginalIDWithoutOtherBackends() {
		#expect(BackendRegistry.newID(existing: []) == .original)
		let other = BackendProfile(id: .random(), location: .remote(server: Self.server))
		#expect(BackendRegistry.newID(existing: [other]) != .original)
	}

	@Test func roundTripsProfile() throws {
		var profile = BackendProfile(id: .random(), location: .remote(server: Self.server), connectionMode: .lazy)
		profile.user = .init(id: "@user:example.com", displayName: nil, avatarURL: nil)
		#expect(profile.title == "user")
		profile.name = "Work"
		#expect(profile.title == "Work")
		#expect(try JSONDecoder().decode(BackendProfile.self, from: JSONEncoder().encode(profile)) == profile)
	}

	@Test func roundTripsRoomReferences() {
		for id in [BackendID.original, .random()] {
			for roomID in ["!room:example.com", "!with/slash"] {
				let reference = RoomReference(backendID: id, roomID: roomID)
				#expect(RoomReference(conversationID: reference.conversationID) == reference)
			}
		}
		#expect(RoomReference(backendID: .original, roomID: "!a").conversationID == "!a")
	}
}

@MainActor
final class ClientTests {
	private let storages = [BackendStorage(.random()), BackendStorage(.random())]

	private func room(_ id: String) -> JSONValue {
		["server_timestamp": 1000, "rooms": .object([id: ["meta": ["room_id": .string(id), "name": "Room", "sorting_timestamp": 1]]])]
	}

	private func events(user: String, room roomID: String) -> [StreamMessage] {
		[
			StreamMessage(requestID: 0, command: "run_id", data: ["run_id": "run", "listener_id": 1]),
			StreamMessage(requestID: 0, command: "client_state", data: [
				"is_initialized": true, "is_logged_in": true, "is_verified": true, "user_id": .string(user),
			]),
			StreamMessage(requestID: -5, command: "sync_complete", data: room(roomID)),
			StreamMessage(requestID: -6, command: "init_complete", data: .object([:])),
		]
	}

	private func wait(until condition: () -> Bool) async throws {
		for _ in 0..<500 where !condition() {
			try await Task.sleep(for: .milliseconds(10))
		}
		#expect(condition())
	}

	private func cleanUp(_ clients: Client...) async {
		for client in clients {
			await client.reset()
			client.storage.delete(keepingDevicePreferences: false)
		}
	}

	@Test func onlyConnectsAfterStarting() async throws {
		let connection = FakeConnection(events(user: "@a:example.com", room: "!a"))
		let client = Client(connection: connection, storage: storages[0])
		try await Task.sleep(for: .milliseconds(50))
		#expect(client.status == .paused)
		#expect(await connection.positions.isEmpty)
		client.start()
		try await wait { client.status == .connected && client.isInitialized }
		#expect(client.status == .connected)
		await client.pause()
		#expect(client.status == .paused)
		#expect(client.store.room("!a") != nil)
		client.start()
		try await wait { client.status == .connected && client.isInitialized }
		#expect(await connection.positions.map(\.lastReceivedEvent) == [nil, -6])
		await cleanUp(client)
	}

	@Test func reloadsPacksAfterCatchup() async throws {
		@Sendable func pack(_ rowID: Int64, _ names: [String]) -> JSONValue {
			let images = names.map { ($0, ["url": .string("mxc://example.com/\($0)")] as JSONValue) }
			return [
				"rowid": .int(rowID), "event_id": .string("$\(rowID)"), "room_id": "!a", "sender": "@a:example.com",
				"type": "m.room.image_pack", "state_key": "",
				"content": ["images": .object(Dictionary(uniqueKeysWithValues: images))],
			]
		}
		let connection = FakeConnection([
			StreamMessage(requestID: -5, command: "sync_complete", data: ["catchup": true, "server_timestamp": 2000]),
			StreamMessage(requestID: -6, command: "init_complete", data: .object([:])),
		]) { _, data in
			let types = data["keys"]?.array?.compactMap { $0["type"]?.string } ?? []
			return types.contains("m.room.image_pack") ? [pack(2, ["cat", "dog"])] : []
		}
		let client = Client(connection: connection, storage: storages[0])
		client.store.applySync(SyncComplete([
			"account_data": ["m.image_pack.rooms": ["content": ["rooms": ["!a": ["": [:]]]]]],
			"rooms": ["!a": [
				"meta": ["room_id": "!a", "name": "A"],
				"events": [pack(1, ["cat"])], "state": ["m.room.image_pack": ["": 1]],
			]],
		]))
		let room = try #require(client.store.room("!a"))
		#expect(client.store.imagePacks(in: room).map(\.emojis.count) == [1])
		client.start()
		try await wait { client.store.imagePacks(in: room).map(\.emojis.count) == [2] }
		await cleanUp(client)
	}

	@Test func survivesQuickSwitching() async throws {
		let connection = FakeConnection(events(user: "@a:example.com", room: "!a"))
		let client = Client(connection: connection, storage: storages[0])
		for _ in 0..<5 {
			client.start()
			await client.pause()
		}
		client.start()
		try await wait { client.status == .connected && client.isInitialized }
		#expect(client.store.roomList.map(\.roomID) == ["!a"])
		await cleanUp(client)
	}

	@Test func separatesSimultaneousClients() async throws {
		let clients = zip(storages, ["a", "b"]).map { storage, name in
			Client(connection: FakeConnection(events(user: "@\(name):example.com", room: "!\(name)")), storage: storage)
		}
		clients.forEach { $0.start() }
		try await wait { clients.allSatisfy(\.isInitialized) }
		#expect(clients.map(\.userID) == ["@a:example.com", "@b:example.com"])
		#expect(clients.map { $0.store.roomList.map(\.roomID) } == [["!a"], ["!b"]])
		try await clients[0].setPreference(.showDateSeparators, false, at: .device)
		#expect(clients[1].preferences.bool(.showDateSeparators))

		await clients[0].pause()
		await clients[1].pause()
		await clients[0].reset()
		#expect(!FileManager.default.fileExists(atPath: storages[0].stateCache.path))
		let reopened = Client(connection: FakeConnection([]), storage: storages[1])
		reopened.start()
		try await wait { !reopened.store.roomList.isEmpty }
		#expect(reopened.store.roomList.map(\.roomID) == ["!b"])
		await cleanUp(clients[0], clients[1], reopened)
	}
}

/// Sends the same events to every new stream.
actor FakeConnection: BackendConnection {
	private let events: [StreamMessage]
	private let respond: @Sendable (String, JSONValue) throws -> JSONValue
	private(set) var positions: [StreamPosition] = []
	private(set) var commands: [String] = []

	nonisolated var webAddress: URL? { nil }

	init(
		_ events: [StreamMessage],
		respond: @escaping @Sendable (String, JSONValue) throws -> JSONValue = { _, _ in [] }
	) {
		self.events = events
		self.respond = respond
	}

	func authenticate() async throws {}

	func execute(_ command: String, _ data: JSONValue, stream: StreamPosition?) async throws -> JSONValue {
		commands.append(command)
		return try respond(command, data)
	}

	func openEventStream(
		position: StreamPosition, serverTimestamp: Int?
	) -> AsyncThrowingStream<StreamMessage, any Error> {
		positions.append(position)
		let (stream, continuation) = AsyncThrowingStream.makeStream(of: StreamMessage.self)
		events.forEach { continuation.yield($0) }
		return stream
	}

	func ping(_ position: StreamPosition) async throws -> PingResult { .ok }

	func download(_ uri: ContentURI, isEncrypted: Bool, isAvatar: Bool) async throws -> URL {
		throw BackendError.invalidResponse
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
