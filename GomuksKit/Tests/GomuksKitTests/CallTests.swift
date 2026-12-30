import Foundation
import Testing
@testable import GomuksKit

@MainActor
@Suite(.timeLimit(.minutes(1)))
final class CallTests {
	private static let ownIdentity = RTCMember.identity(userID: "@me:example.com", memberID: "own")
	private let storage: BackendStorage
	private let backend = CallBackend()
	private let client: Client
	private var connections: [FakeMedia] = []
	private var connectErrors = 0

	init() {
		storage = BackendStorage(BackendID(rawValue: "test-\(UUID().uuidString)"))
		client = Client(connection: backend, storage: storage)
	}

	private func wait(until condition: () async -> Bool) async throws {
		for _ in 0..<500 where await !condition() {
			try await Task.sleep(for: .milliseconds(10))
		}
		#expect(await condition())
	}

	private func member(_ name: String, sfu: String = "wss://own", user: String? = nil) -> JSONValue {
		let own = name == "own"
		return [
			"user_id": .string(user ?? (own ? "@me:example.com" : "@\(name):example.com")), "member_id": .string(name),
			"event_id": .string("$\(name)"), "identity": .string(own ? Self.ownIdentity : name), "joined_at": 1000,
			"transport": ["type": "m.livekit", "url": .string(sfu), "server_name": "example.com"],
		]
	}

	private func rtc(_ members: [JSONValue], _ extra: [String: JSONValue] = [:]) -> JSONValue {
		JSONValue.object(["slot_open": true, "encrypted": true, "members": .array(members)]).merging(extra)
	}

	private func sync(_ rtc: JSONValue) async {
		await backend.emit("sync_complete", ["rooms": ["!a": ["rtc": rtc]]])
	}

	private func key(_ identity: String, _ index: Int, use: Bool = false, room: String = "!a") -> JSONValue {
		[
			"room_id": .string(room), "identity": .string(identity), "index": .int(Int64(index)),
			"key": .string(Data([UInt8(index)]).base64EncodedString()), "use": .bool(use),
		]
	}

	private func start(isDirect: Bool = false) async throws -> CallSession {
		var meta: JSONValue = ["room_id": "!a", "name": "Room", "sorting_timestamp": 1]
		if isDirect {
			meta = meta.setting("dm_user_id", "@you:example.com")
		}
		await backend.setInitialEvents([
			("run_id", ["run_id": "run", "listener_id": 5]), ("client_state", ["user_id": "@me:example.com"]),
			("sync_complete", ["rooms": ["!a": ["meta": meta]]]), ("init_complete", .object([:])),
		])
		client.start()
		try await wait { client.isInitialized }
		let room = try #require(client.store.rooms["!a"])
		return CallSession(
			client: client, room: room, media: LocalMedia(microphone: true),
			timing: .init(answerTimeout: .milliseconds(300), retryInterval: .milliseconds(5), maxPublisherFailures: 3)
		) { [unowned self] options in
			let connection = FakeMedia(options)
			if connectErrors > 0 {
				connectErrors -= 1
				connection.connectError = URLError(.cannotConnectToHost)
			}
			connections.append(connection)
			return connection
		}
	}

	private func cleanUp() async {
		await client.reset()
		storage.delete(keepingDevicePreferences: false)
	}

	@Test func calculatesIdentity() {
		#expect(
			RTCMember.identity(userID: "@me:example.com", memberID: "member")
				== "k2MLUKCMtF8LYpylCQ0a/+mvHQL/5lSAh7BjILhYRyY"
		)
		#expect(
			RTCMember.identity(userID: "@a\"b/\\:example.com", memberID: "é")
				== "9EZGLHpNFimk03ogid0+xrjincsqaGQ4r2XaIZLd7EU"
		)
	}

	@Test func appliesCallsFromSyncsWithoutMetadata() async throws {
		_ = try await start()
		let room = try #require(client.store.rooms["!a"])
		var changes = 0
		client.onCallChange = { _ in changes += 1 }
		await sync(rtc([member("a")], ["invite": [
			"room_id": "!a", "event_id": "$invite", "sender": "@a:example.com", "expires_at": 5000, "rings": true,
		]]))
		try await wait { room.rtc?.members.count == 1 }
		#expect(room.rtc?.invite?.rings == true)
		#expect(room.rtc?.invite?.expiresAt == Date(timeIntervalSince1970: 5))
		await backend.emit("events_decrypted", ["room_id": "!a", "events": [], "rtc": rtc([])])
		try await wait { room.rtc?.members.isEmpty == true }
		#expect(room.rtc?.invite == nil)
		#expect(changes == 2)
		await backend.emit("sync_complete", ["rooms": ["!unknown": ["rtc": rtc([])]]])
		await cleanUp()
	}

	@Test func allowsCallsIfHomeserverSupportsThem() async throws {
		_ = try await start()
		let room = try #require(client.store.rooms["!a"])
		await sync(rtc([]))
		try await wait { room.rtc?.isSlotOpen == true && client.canCall(in: room) }
		await cleanUp()
	}

	@Test(arguments: [
		([:], false),
		(["org.matrix.msc4354": true, "org.matrix.msc4140": true, "org.matrix.msc4143": true], true),
		(["org.matrix.msc4354": true, "org.matrix.msc4140.stable": true, "org.matrix.msc4143.stable": true], true),
		(["org.matrix.msc4354": false, "org.matrix.msc4140": true, "org.matrix.msc4143": true], false),
		(["org.matrix.msc4354": true, "org.matrix.msc4143": true], false),
		(["org.matrix.msc4354": true, "org.matrix.msc4140": true], false),
	] as [([String: JSONValue], Bool)])
	func checksServerFeatures(_ features: [String: JSONValue], _ expected: Bool) {
		#expect(ServerVersions(["unstable_features": .object(features)]).supportsCalls == expected)
	}

	@Test func joinsWithStreamPositionAndWaitsForKey() async throws {
		let call = try await start()
		await call.join()
		try await wait { call.state == .connected }
		let join = try #require(await backend.requests.first { $0.command == "rtc_join" })
		#expect(join.stream?.runID == "run")
		#expect(join.stream?.listenerID == 5)
		#expect(join.data == ["room_id": "!a", "video": false])
		let media = try #require(connections.first)
		#expect(media.options == .init(isEncrypted: true, isPublisher: true))
		#expect(media.url == "wss://own")
		#expect(media.token == "own-token")
		try await Task.sleep(for: .milliseconds(30))
		#expect(media.calls.isEmpty)

		await backend.emit("rtc_key", key(Self.ownIdentity, 0))
		try await wait { media.keys.count == 1 }
		#expect(media.calls.isEmpty)
		await backend.emit("rtc_key", key(Self.ownIdentity, 0, use: true))
		try await wait { media.calls == ["microphone true"] }
		#expect(media.currentKey == 0)
		await call.leave()
		#expect(call.state == .ended(.left))
		#expect(media.isDisconnected)
		#expect(await backend.requests.last?.data == ["member_id": "own"])
		await cleanUp()
	}

	@Test func usesKeysReceivedBeforeJoinResponse() async throws {
		let call = try await start()
		await backend.setEventsBeforeJoin([
			("rtc_key", key("a", 3)), ("rtc_key", key(Self.ownIdentity, 0, use: true)),
			("rtc_key", key("a", 4, room: "!other")),
		])
		await call.join()
		try await wait { connections.first?.calls == ["microphone true"] }
		#expect(connections[0].keys.map(\.index) == [3, 0])
		#expect(connections[0].currentKey == 0)
		await cleanUp()
	}

	@Test func sharesConnectionsBetweenMembersOfSameSFU() async throws {
		let call = try await start()
		await call.join()
		await backend.emit("rtc_key", key(Self.ownIdentity, 7, use: true))
		await sync(rtc([
			member("own"), member("a"), member("b", sfu: "wss://other"), member("c", sfu: "wss://other"),
		]))
		try await wait { connections.count == 2 && connections[1].url != nil }
		let own = connections[0], other = connections[1]
		#expect(own.identities == ["a"])
		#expect(other.identities == ["b", "c"])
		#expect(other.options == .init(isEncrypted: true, isPublisher: false))
		#expect(other.token == "token for wss://other")
		#expect(other.keys.map(\.index) == [7])
		#expect(other.calls.isEmpty)
		await backend.emit("rtc_key", key("b", 1))
		try await wait { own.keys.count == 2 && other.keys.count == 2 }

		// Members are only shown with the media from their own SFU.
		var talking = ParticipantMedia()
		talking.isMuted = false
		own.onMediaChange?(["a": talking, "b": talking, "stranger": talking])
		#expect(call.participants.map(\.id) == ["a", "b", "c", Self.ownIdentity])
		#expect(call.participants.map(\.media.isMuted) == [false, true, true, true])

		await sync(rtc([member("own"), member("a"), member("c", sfu: "wss://other")]))
		try await wait { other.identities == ["c"] }
		await sync(rtc([member("own"), member("a")]))
		try await wait { other.isDisconnected }
		#expect(!own.isDisconnected)
		#expect(connections.count == 2)
		await cleanUp()
	}

	@Test func resumesAfterReconnecting() async throws {
		let call = try await start()
		await call.join()
		await backend.emit("rtc_key", key(Self.ownIdentity, 0, use: true))
		try await wait { connections.first?.currentKey == 0 }
		await backend.setResumedKeys([key("a", 2), key(Self.ownIdentity, 1, use: true)])
		await backend.setInitialEvents([("run_id", ["run_id": "run", "listener_id": 6])])
		client.reconnect()
		try await wait { connections[0].currentKey == 1 }
		let resume = try #require(await backend.requests.first { $0.command == "rtc_resume" })
		#expect(resume.stream?.listenerID == 6)
		#expect(resume.data == ["member_id": "own"])
		#expect(await backend.positions.last?.listenerID == 5)
		#expect(call.state == .connected)

		await backend.setResumedKeys(nil)
		client.reconnect()
		try await wait { call.isEnded }
		#expect(call.state == .ended(.removed))
		await cleanUp()
	}

	@Test func reconnectsToSFUWithNewToken() async throws {
		let call = try await start()
		await call.join()
		await backend.emit("rtc_key", key(Self.ownIdentity, 0, use: true))
		await sync(rtc([member("own"), member("a")]))
		try await wait { connections.first?.calls == ["microphone true"] }
		connections[0].onStateChange?(.reconnecting)
		#expect(call.state == .reconnecting)
		connections[0].onStateChange?(.connected)
		#expect(call.state == .connected)

		connectErrors = 1
		connections[0].onStateChange?(.disconnected)
		#expect(call.state == .reconnecting)
		try await wait { connections.count == 3 }
		try #require(connections.count == 3)
		try await wait { connections[2].calls == ["microphone true"] }
		#expect(connections[2].token == "token for wss://own")
		#expect(connections[2].currentKey == 0)
		#expect(call.state == .connected)

		connectErrors = 10
		connections[2].onStateChange?(.disconnected)
		try await wait { call.isEnded }
		guard case .ended(.failed) = call.state else {
			Issue.record("Unexpected state \(call.state)")
			return
		}
		#expect(await backend.requests.last?.command == "rtc_leave")
		await cleanUp()
	}

	@Test func endsWhenOwnMembershipEnds() async throws {
		let call = try await start()
		await call.join()
		await sync(rtc([member("a")]))
		try await wait { call.others.count == 1 }
		#expect(!call.isEnded)
		await sync(rtc([member("own"), member("a")]))
		await sync(rtc([member("a")]))
		try await wait { call.isEnded }
		#expect(call.state == .ended(.removed))
		await cleanUp()
	}

	@Test(arguments: [false, true]) func endsWhenRoomIsLeft(whileDisconnected: Bool) async throws {
		let call = try await start()
		await call.join()
		await sync(rtc([member("own"), member("a")]))
		try await wait { call.others.count == 1 && call.state == .connected }
		if whileDisconnected {
			await backend.setInitialEvents([
				("run_id", ["run_id": "other", "listener_id": 6]), ("sync_complete", ["clear_state": true]),
				("init_complete", .object([:])),
			])
			client.reconnect()
		} else {
			await backend.emit("sync_complete", ["left_rooms": ["!a"]])
		}
		try await wait { call.isEnded && connections[0].isDisconnected }
		#expect(call.state == .ended(.removed))
		#expect(client.store.rooms["!a"] == nil)
		try await wait { await backend.requests.last?.command == "rtc_leave" }
		await cleanUp()
	}

	@Test func endsDirectCalls() async throws {
		let call = try await start(isDirect: true)
		await call.join()
		await sync(rtc([member("own"), member("you")]))
		try await wait { call.startedAt != nil }
		// The answer timeout must not apply anymore.
		try await Task.sleep(for: .milliseconds(350))
		#expect(!call.isEnded)
		await sync(rtc([member("own")]))
		try await wait { call.isEnded }
		#expect(call.state == .ended(.otherLeft))

		let unanswered = makeAnother(call)
		await unanswered.join()
		await sync(rtc([member("own")]))
		try await wait { unanswered.isEnded }
		#expect(unanswered.state == .ended(.unanswered))
		await cleanUp()
	}

	private func makeAnother(_ call: CallSession) -> CallSession {
		CallSession(
			client: client, room: call.room, media: LocalMedia(microphone: true),
			timing: .init(answerTimeout: .milliseconds(300))
		) { FakeMedia($0) }
	}

	@Test func ignoresDeclineOfPreviousCall() async throws {
		let first = try await start(isDirect: true)
		await first.join()
		await sync(rtc([member("own")]))
		await sync(rtc([member("own")], ["declined": true]))
		try await wait { first.isEnded }
		#expect(first.state == .ended(.declined))

		let second = makeAnother(first)
		await second.join()
		await sync(rtc([member("own")], ["declined": true]))
		try await Task.sleep(for: .milliseconds(50))
		#expect(!second.isEnded)
		await sync(rtc([member("own")]))
		await sync(rtc([member("own")], ["declined": true]))
		try await wait { second.isEnded }
		#expect(second.state == .ended(.declined))
		await cleanUp()
	}

	@Test func updatesVideoStateAndReportsMediaErrors() async throws {
		let call = try await start()
		await call.join()
		await backend.emit("rtc_key", key(Self.ownIdentity, 0, use: true))
		try await wait { connections.first?.calls == ["microphone true"] }
		call.setCamera(true)
		try await wait { await backend.requests.last?.command == "rtc_set_video" }
		#expect(await backend.requests.last?.data == ["member_id": "own", "video": true])
		connections[0].mediaError = BackendError.command("No screen")
		call.setScreenShare(true)
		try await wait { call.mediaError == "No screen" }
		#expect(!call.localMedia.screen)
		#expect(call.localMedia.camera)
		#expect(!call.isEnded)
		await cleanUp()
	}

	@Test func mutesWhileOtherChangesAreWaiting() async throws {
		let call = try await start()
		await call.join()
		await backend.emit("rtc_key", key(Self.ownIdentity, 0, use: true))
		try await wait { connections.first?.calls == ["microphone true"] }
		let media = connections[0]
		media.isChoosingScreen = true
		call.setScreenShare(true)
		await backend.setVideoStateDelay(.seconds(30))
		call.setCamera(true)
		try await wait { await backend.requests.last?.command == "rtc_set_video" }
		call.setMicrophone(false)
		try await wait { media.calls == ["microphone true", "camera true", "microphone false"] }
		media.isChoosingScreen = false
		try await wait { media.calls.last == "screen true" }
		await cleanUp()
	}

	@Test func onlyStopsMediaWhileReconnecting() async throws {
		let call = try await start()
		await call.join()
		await backend.emit("rtc_key", key(Self.ownIdentity, 0, use: true))
		try await wait { connections.first?.calls == ["microphone true"] }
		let media = connections[0]
		media.onStateChange?(.reconnecting)
		call.setCamera(true)
		call.setMicrophone(false)
		try await wait { media.calls.last == "microphone false" }
		#expect(media.calls == ["microphone true", "microphone false"])
		media.onStateChange?(.connected)
		try await wait { media.calls.last == "camera true" }
		await cleanUp()
	}

	@Test func leavesIfEndedWhileJoining() async throws {
		let call = try await start()
		await backend.setJoinDelay(.milliseconds(50))
		async let join: Void = call.join()
		try await Task.sleep(for: .milliseconds(10))
		await call.leave()
		await join
		#expect(connections.isEmpty)
		#expect(await backend.requests.last?.command == "rtc_leave")
		await cleanUp()
	}

	@Test func describesCallEvents() throws {
		func event(_ type: String, _ content: JSONValue, _ local: JSONValue = .object([:])) throws -> Event {
			try #require(Event([
				"rowid": 1, "event_id": "$a", "sender": "@a:example.com", "type": "m.room.encrypted",
				"decrypted_type": .string(type), "decrypted": content, "local_content": local,
			]))
		}
		let join: JSONValue = ["member": ["id": "a", "membership": "join"], "application": ["intent": "m.video"]]
		#expect(CallEvent(try event(EventType.callMember, join, ["rtc_start": true])) == .started(isVideo: true))
		#expect(CallEvent(try event(EventType.callMember, join)) == .joined)
		#expect(CallEvent(try event(EventType.callMember, join, ["rtc_renewal": true])) == nil)
		#expect(CallEvent(try event(EventType.callMember, ["member": ["membership": "leave"]])) == .left)
		#expect(CallEvent(try event(EventType.callDecline, .object([:]))) == .declined)
		let invite = try event(EventType.callInvite, ["slot_id": "m.call#room"])
		#expect(BodyKind(invite, isRedacted: false) == .hidden)
		#expect(BodyKind(try event(EventType.callMember, join), isRedacted: false) == .state)
	}
}

@MainActor
private final class FakeMedia: MediaConnection {
	var onStateChange: ((MediaConnectionState) -> Void)?
	var onMediaChange: (([String: ParticipantMedia]) -> Void)?
	var onScreenShareEnd: (() -> Void)?
	let options: MediaConnectionOptions
	var connectError: (any Error)?
	var mediaError: (any Error)?
	var isChoosingScreen = false
	private(set) var url: String?
	private(set) var token: String?
	private(set) var keys: [RTCKey] = []
	private(set) var currentKey: Int?
	private(set) var identities: Set<String> = []
	private(set) var calls: [String] = []
	private(set) var isDisconnected = false

	init(_ options: MediaConnectionOptions) {
		self.options = options
	}

	func connect(url: String, token: String) async throws {
		if let connectError {
			throw connectError
		}
		(self.url, self.token) = (url, token)
	}

	func disconnect() async { isDisconnected = true }
	func install(_ key: RTCKey) { keys.append(key) }
	func useKey(index: Int) { currentKey = index }
	func subscribe(to identities: Set<String>) { self.identities = identities }
	func setMicrophone(enabled: Bool) async throws { try change("microphone \(enabled)") }
	func setCamera(enabled: Bool) async throws { try change("camera \(enabled)") }
	func setScreenShare(enabled: Bool) async throws {
		while isChoosingScreen {
			try await Task.sleep(for: .milliseconds(5))
		}
		try change("screen \(enabled)")
	}

	private func change(_ call: String) throws {
		if let mediaError {
			throw mediaError
		}
		calls.append(call)
	}
}

private actor CallBackend: BackendConnection {
	typealias Message = (command: String, data: JSONValue)
	private(set) var requests: [(command: String, data: JSONValue, stream: StreamPosition?)] = []
	private(set) var positions: [StreamPosition] = []
	private var initialEvents: [Message] = []
	private var eventsBeforeJoin: [Message] = []
	private var resumedKeys: [JSONValue]? = []
	private var joinDelay = Duration.zero
	private var videoStateDelay = Duration.zero
	private var stream: AsyncThrowingStream<StreamMessage, any Error>.Continuation?

	nonisolated var webAddress: URL? { nil }

	func setInitialEvents(_ events: [Message]) { initialEvents = events }
	func setEventsBeforeJoin(_ events: [Message]) { eventsBeforeJoin = events }
	func setResumedKeys(_ keys: [JSONValue]?) { resumedKeys = keys }
	func setVideoStateDelay(_ delay: Duration) { videoStateDelay = delay }
	func setJoinDelay(_ delay: Duration) { joinDelay = delay }

	func emit(_ command: String, _ data: JSONValue) {
		stream?.yield(StreamMessage(requestID: 0, command: command, data: data))
	}

	func authenticate() async throws {}

	func execute(_ command: String, _ data: JSONValue, stream: StreamPosition?) async throws -> JSONValue {
		if command.hasPrefix("rtc_"), data["member_id"] != "" {
			requests.append((command, data, stream))
		}
		switch command {
		case "rtc_join":
			for (command, data) in eventsBeforeJoin {
				emit(command, data)
			}
			try await Task.sleep(for: joinDelay + .milliseconds(5))
			return ["member_id": "own", "url": "wss://own", "token": "own-token", "encrypted": true]
		case "rtc_set_video":
			try await Task.sleep(for: videoStateDelay)
			return .null
		case "rtc_resume":
			guard let resumedKeys else {
				throw BackendError.command("the call has ended")
			}
			return ["keys": .array(resumedKeys)]
		case "get_versions":
			return ["unstable_features": [
				"org.matrix.msc4354": true, "org.matrix.msc4140": true, "org.matrix.msc4143": true,
			]]
		case "rtc_subscribe":
			return ["jwt": .string("token for \(data["transport"]?["url"]?.string ?? "")")]
		default:
			return .null
		}
	}

	func openEventStream(
		position: StreamPosition, serverTimestamp: Int?
	) -> AsyncThrowingStream<StreamMessage, any Error> {
		positions.append(position)
		let (stream, continuation) = AsyncThrowingStream.makeStream(of: StreamMessage.self)
		self.stream = continuation
		for (command, data) in initialEvents {
			emit(command, data)
		}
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
