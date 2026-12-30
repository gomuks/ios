import AVFoundation
import CryptoKit
import LiveKit
import XCTest
import os

@testable import Gomuks
@testable import GomuksKit

/// Sends media between participants through real LiveKit servers, but with a fake backend.
///
/// Requires `GOMUKS_LIVEKIT_SERVERS` with the addresses of two servers started with `livekit-server --dev`.
@MainActor
final class CallMediaTests: XCTestCase {
	private var servers: [String] = []
	private var users: [User] = []

	private struct User {
		let client: Client
		let backend: CallBackend
		let session: CallSession
		let connections: () -> [LiveKitConnection]
	}

	private final class Connections {
		var all: [LiveKitConnection] = []
	}

	override func setUp() async throws {
		let value = ProcessInfo.processInfo.environment["GOMUKS_LIVEKIT_SERVERS"]
		servers = value?.split(separator: ",").map(String.init) ?? []
		try XCTSkipUnless(servers.count == 2, "No LiveKit servers configured")
		setenv("GOMUKS_SIMULATE_MICROPHONE", "1", 1)
	}

	override func tearDown() async throws {
		for user in users {
			await user.session.leave()
			await user.client.reset()
			user.client.storage.delete(keepingDevicePreferences: false)
		}
		users = []
	}

	private func wait(_ message: String, timeout: Duration = .seconds(20), until condition: () -> Bool) async throws {
		let deadline = ContinuousClock.now + timeout
		while !condition(), .now < deadline {
			try await Task.sleep(for: .milliseconds(50))
		}
		XCTAssertTrue(condition(), message)
	}

	private func addUser(_ name: String, to call: FakeCall, sfu: String, media: GomuksKit.LocalMedia) async throws -> User {
		let backend = CallBackend(userID: "@\(name):example.com", sfu: sfu, call: call)
		let client = Client(connection: backend, storage: BackendStorage(.random()))
		client.start()
		try await wait("\(name) isn't initialized") { client.isInitialized }
		let room = try XCTUnwrap(client.store.rooms[FakeCall.roomID])
		let connections = Connections()
		let session = CallSession(client: client, room: room, media: media) { options in
			let connection = LiveKitConnection(options: options)
			connections.all.append(connection)
			return connection
		}
		let user = User(client: client, backend: backend, session: session) { connections.all }
		users.append(user)
		await session.join()
		try await wait("\(name) isn't connected") { session.state == .connected }
		return user
	}

	private func camera(of other: User, for user: User) -> (any VideoTrack)? {
		user.session.others.first { $0.userID == other.client.userID }?.media.camera?.videoTrack
	}

	func testEncryptedMediaBetweenServers() async throws {
		let call = FakeCall()
		let media = GomuksKit.LocalMedia(microphone: true, camera: true)
		let alice = try await addUser("alice", to: call, sfu: servers[0], media: media)
		let bob = try await addUser("bob", to: call, sfu: servers[1], media: media)
		let carol = try await addUser("carol", to: call, sfu: servers[0], media: media)
		for user in [alice, bob, carol] {
			for other in [alice, bob, carol] where other.session !== user.session {
				try await wait("\(user.client.userID) has no video of \(other.client.userID)") {
					camera(of: other, for: user) != nil
				}
				let watcher = VideoWatcher()
				camera(of: other, for: user)?.add(videoRenderer: watcher)
				try await wait("\(user.client.userID) can't see \(other.client.userID)") { watcher.patternFrames > 5 }
			}
			XCTAssertEqual(user.connections().count, 2, "Members on the same server should share a connection")
			XCTAssertTrue(user.session.others.allSatisfy { !$0.media.isMuted })
		}

		await call.rotateKeys()
		let watcher = VideoWatcher()
		camera(of: bob, for: alice)?.add(videoRenderer: watcher)
		try await wait("Video stopped after changing keys") { watcher.patternFrames > 20 }

		bob.session.setCamera(false)
		bob.session.setMicrophone(false)
		try await wait("Camera is still on") {
			camera(of: bob, for: alice) == nil && alice.session.others.contains { $0.media.isMuted }
		}
		bob.session.setCamera(true)
		try await wait("Camera is still off") { camera(of: bob, for: alice) != nil }

		await bob.session.leave()
		try await wait("Bob is still in the call") { alice.session.others.count == 1 }
	}

	func testReceivesAudio() async throws {
		let call = FakeCall()
		let bob = try await addUser("bob", to: call, sfu: servers[0], media: GomuksKit.LocalMedia())
		// Has to be added last, as the outgoing audio is shared by everyone in the same process.
		let alice = try await addUser("alice", to: call, sfu: servers[0], media: GomuksKit.LocalMedia(microphone: true))
		let listener = AudioListener()
		var track: RemoteAudioTrack?
		try await wait("No audio track") {
			track = bob.connections().first?.room.remoteParticipants.values.first?.audioTracks.first?.track as? RemoteAudioTrack
			return track != nil
		}
		track?.add(audioRenderer: listener)
		try await wait("Bob can't hear Alice") { listener.toneBuffers > 20 }
		alice.session.setMicrophone(false)
		try await wait("Alice isn't muted") { bob.session.others.first?.media.isMuted == true }
	}

	func testMissingKeys() async throws {
		let call = FakeCall(sendsKeys: false)
		let media = GomuksKit.LocalMedia(microphone: true, camera: true)
		let alice = try await addUser("alice", to: call, sfu: servers[0], media: media)
		let bob = try await addUser("bob", to: call, sfu: servers[0], media: media)
		try await wait("No video track") { camera(of: alice, for: bob) != nil }
		let watcher = VideoWatcher()
		camera(of: alice, for: bob)?.add(videoRenderer: watcher)
		try await Task.sleep(for: .seconds(4))
		XCTAssertEqual(watcher.patternFrames, 0)
	}

	/// LiveKit replaces all publications when it reconnects this way.
	func testStopsMediaAfterFullReconnect() async throws {
		let call = FakeCall()
		let media = GomuksKit.LocalMedia(microphone: true, camera: true, screen: true)
		let alice = try await addUser("alice", to: call, sfu: servers[0], media: media)
		let bob = try await addUser("bob", to: call, sfu: servers[0], media: GomuksKit.LocalMedia())
		func received() -> ParticipantMedia? { bob.session.others.first?.media }
		func isSendingAll() -> Bool {
			received().map { $0.camera != nil && $0.screen != nil && !$0.isMuted } == true
		}
		try await wait("Alice isn't sending everything") { isSendingAll() }
		let room = try XCTUnwrap(alice.connections().first?.room)
		let publications = Set(room.localParticipant.trackPublications.keys)
		try await room.debug_simulate(scenario: .fullReconnect)
		try await wait("Alice didn't reconnect") {
			room.localParticipant.trackPublications.count == 3
				&& publications.isDisjoint(with: room.localParticipant.trackPublications.keys) && isSendingAll()
		}
		alice.session.setScreenShare(false)
		try await wait("Screen is still shared") { received()?.screen == nil }
		XCTAssertEqual(room.localParticipant.trackPublications.count, 2)

		alice.session.setScreenShare(true)
		try await wait("Screen isn't shared again") { isSendingAll() }
		try await room.debug_simulate(scenario: .fullReconnect)
		alice.session.setScreenShare(false)
		alice.session.setCamera(false)
		alice.session.setMicrophone(false)
		try await Task.sleep(for: .seconds(5))
		for publication in room.localParticipant.trackPublications.values {
			XCTAssertTrue(publication.isMuted, "\(publication.source) is still being sent")
		}
		XCTAssertNil(received()?.camera)
		XCTAssertNil(received()?.screen)
	}

	/// Someone who isn't in the call receives everything without decrypting it.
	func testNothingIsSentUnencrypted() async throws {
		let call = FakeCall()
		let sniffer = Sniffer()
		let room = Room(delegate: sniffer)
		try await room.connect(
			url: servers[0], token: DevelopmentToken.make(identity: "sniffer"),
			roomOptions: RoomOptions(adaptiveStream: false)
		)
		let alice = try await addUser(
			"alice", to: call, sfu: servers[0], media: GomuksKit.LocalMedia(microphone: true, camera: true)
		)
		try await wait("Nothing was sent") { room.remoteParticipants.values.first?.trackPublications.count == 2 }
		try await wait("Alice's camera isn't on") {
			alice.session.participants.first(where: \.isLocal)?.media.camera != nil
		}
		try await Task.sleep(for: .seconds(5))
		alice.session.setCamera(false)
		alice.session.setCamera(true)
		try await Task.sleep(for: .seconds(3))
		print("Sniffed", sniffer.video.frames, sniffer.video.patternFrames, sniffer.audio.buffers, sniffer.audio.toneBuffers)
		XCTAssertGreaterThan(sniffer.audio.buffers, 0)
		XCTAssertEqual(sniffer.video.patternFrames, 0)
		XCTAssertEqual(sniffer.audio.toneBuffers, 0)
		XCTAssertTrue(alice.session.others.isEmpty, "Unknown participants must not be shown")
		await room.disconnect()
	}

	/// Makes sure that the previous test would notice unencrypted media.
	func testUnencryptedCall() async throws {
		let call = FakeCall(isEncrypted: false)
		let sniffer = Sniffer()
		let room = Room(delegate: sniffer)
		try await room.connect(url: servers[0], token: DevelopmentToken.make(identity: "sniffer"))
		_ = try await addUser(
			"alice", to: call, sfu: servers[0], media: GomuksKit.LocalMedia(microphone: true, camera: true)
		)
		try await wait("Nothing was sent") { sniffer.video.patternFrames > 5 && sniffer.audio.toneBuffers > 20 }
		await room.disconnect()
	}

	func testUnencryptedMediaIsIgnored() async throws {
		let call = FakeCall()
		let alice = try await addUser("alice", to: call, sfu: servers[0], media: GomuksKit.LocalMedia())
		let identity = RTCMember.identity(userID: "@mallory:example.com", memberID: "mallory")
		await call.join(userID: "@mallory:example.com", memberID: "mallory", sfu: servers[0])
		let room = Room()
		try await room.connect(url: servers[0], token: DevelopmentToken.make(identity: identity))
		let track = await LocalVideoTrack.createBufferTrack(name: Track.cameraName, source: .camera)
		let pattern = TestPattern(track)
		_ = try await room.localParticipant.publish(videoTrack: track)
		try await wait("Mallory isn't in the call") { alice.session.others.count == 1 }
		try await Task.sleep(for: .seconds(2))
		XCTAssertEqual(alice.connections().first?.room.remoteParticipants.values.first?.videoTracks.count, 1)
		XCTAssertNil(alice.session.others.first?.media.camera)
		pattern.stop()
		await room.disconnect()
	}
}

// MARK: - Media

private final class VideoWatcher: NSObject, VideoRenderer {
	private let counts = OSAllocatedUnfairLock(initialState: (all: 0, pattern: 0))
	var frames: Int { counts.withLock(\.all) }
	var patternFrames: Int { counts.withLock(\.pattern) }

	@MainActor var isAdaptiveStreamEnabled: Bool { true }
	@MainActor var adaptiveStreamSize: CGSize { CGSize(width: 480, height: 640) }

	nonisolated func render(frame: VideoFrame) {
		let isTestPattern = Self.isTestPattern(frame)
		counts.withLock {
			$0.all += 1
			$0.pattern += isTestPattern ? 1 : 0
		}
	}

	/// The test pattern has the same color everywhere except in the middle. The replacement frames don't have any color,
	/// and decoding encrypted frames can produce random ones.
	private static func isTestPattern(_ frame: VideoFrame) -> Bool {
		guard let buffer = frame.toI420() else {
			return false
		}
		let width = Int(buffer.chromaWidth), height = Int(buffer.chromaHeight)
		let rows = [height / 10, height / 5, height * 4 / 5, height * 9 / 10]
		let planes = [(buffer.dataU, Int(buffer.strideU)), (buffer.dataV, Int(buffer.strideV))].map { data, stride in
			rows.flatMap { row in (4..<width - 4).map { Int(data[row * stride + $0]) } }
		}
		return planes.allSatisfy { ($0.max() ?? 0) - ($0.min() ?? 0) < 20 }
			&& planes.contains { abs($0[0] - 128) > 15 }
	}
}

/// Counts the buffers that contain the test tone, as opposed to silence or the noise from decoding encrypted audio.
private final class AudioListener: NSObject, AudioRenderer {
	private let counts = OSAllocatedUnfairLock(initialState: (all: 0, tone: 0))
	var buffers: Int { counts.withLock(\.all) }
	var toneBuffers: Int { counts.withLock(\.tone) }

	func render(pcmBuffer: AVAudioPCMBuffer) {
		guard let samples = pcmBuffer.int16ChannelData?[0], pcmBuffer.frameLength > 0 else {
			return
		}
		let count = Int(pcmBuffer.frameLength), stride = pcmBuffer.stride
		var energy = 0.0, sine = 0.0, cosine = 0.0
		for index in 0..<count {
			let sample = Double(samples[index * stride]) / 32768
			let phase = Double(index) * TestTone.frequency * 2 * .pi / pcmBuffer.format.sampleRate
			energy += sample * sample
			sine += sample * sin(phase)
			cosine += sample * cos(phase)
		}
		let toneEnergy = (sine * sine + cosine * cosine) * 2 / Double(count)
		let isTone = energy / Double(count) > 0.0001 && toneEnergy > energy * 0.7
		counts.withLock {
			$0.all += 1
			$0.tone += isTone ? 1 : 0
		}
	}
}

private final class Sniffer: NSObject, RoomDelegate {
	let video = VideoWatcher()
	let audio = AudioListener()

	func room(_ room: Room, participant: RemoteParticipant, didSubscribeTrack publication: RemoteTrackPublication) {
		(publication.track as? RemoteVideoTrack)?.add(videoRenderer: video)
		(publication.track as? RemoteAudioTrack)?.add(audioRenderer: audio)
	}
}

// MARK: - Backend

private enum DevelopmentToken {
	/// Uses the credentials that are built into the development mode of the server.
	static func make(identity: String) -> String {
		let now = Int(Date.now.timeIntervalSince1970)
		let payload: JSONValue = [
			"iss": "devkey", "sub": .string(identity), "nbf": .int(Int64(now - 10)), "exp": .int(Int64(now + 600)),
			"video": ["roomJoin": true, "room": "test", "canPublish": true, "canSubscribe": true],
		]
		let parts = [JSONValue.object(["alg": "HS256", "typ": "JWT"]), payload].map { encode($0.serialized()) }
		let signed = parts.joined(separator: ".")
		let key = SymmetricKey(data: Data("secret".utf8))
		return signed + "." + encode(Data(HMAC<SHA256>.authenticationCode(for: Data(signed.utf8), using: key)))
	}

	private static func encode(_ data: Data) -> String {
		data.base64EncodedString().replacing("+", with: "-").replacing("/", with: "_").replacing("=", with: "")
	}
}

/// Does the same things as the backends and homeservers of everyone in the call.
private actor FakeCall {
	static let roomID = "!call"
	private struct Member {
		let userID: String
		let memberID: String
		let sfu: String
		let backend: CallBackend?
		var keyIndex = 0
		var key = Data((0..<32).map { _ in UInt8.random(in: 0...255) })

		var identity: String { RTCMember.identity(userID: userID, memberID: memberID) }
	}

	let isEncrypted: Bool
	private let sendsKeys: Bool
	private var members: [Member] = []

	init(isEncrypted: Bool = true, sendsKeys: Bool = true) {
		self.isEncrypted = isEncrypted
		self.sendsKeys = isEncrypted && sendsKeys
	}

	func join(userID: String, memberID: String, sfu: String, backend: CallBackend? = nil) async {
		let member = Member(userID: userID, memberID: memberID, sfu: sfu, backend: backend)
		members.append(member)
		await sync()
		if isEncrypted {
			await send(member, to: member, use: true)
		}
		for other in members where other.memberID != memberID && sendsKeys {
			await send(member, to: other)
			await send(other, to: member)
		}
	}

	func leave(_ memberID: String) async {
		members.removeAll { $0.memberID == memberID }
		await sync()
	}

	func rotateKeys() async {
		for index in members.indices {
			members[index].keyIndex += 1
			members[index].key = Data((0..<32).map { _ in UInt8.random(in: 0...255) })
			for member in members {
				await send(members[index], to: member)
			}
		}
		try? await Task.sleep(for: .seconds(1))
		for member in members {
			await send(member, to: member, use: true)
		}
	}

	private func send(_ key: Member, to receiver: Member, use: Bool = false) async {
		await receiver.backend?.emit("rtc_key", [
			"room_id": .string(Self.roomID), "identity": .string(key.identity), "index": .int(Int64(key.keyIndex)),
			"key": .string(key.key.base64EncodedString()), "use": .bool(use),
		])
	}

	private func sync() async {
		let rtc: JSONValue = ["slot_open": true, "encrypted": .bool(isEncrypted), "members": .array(members.map { [
			"user_id": .string($0.userID), "member_id": .string($0.memberID), "identity": .string($0.identity),
			"joined_at": 1000, "transport": ["type": "livekit", "url": .string($0.sfu)],
		] })]
		for member in members {
			await member.backend?.emit("sync_complete", ["rooms": [Self.roomID: ["rtc": rtc]]])
		}
	}
}

private actor CallBackend: BackendConnection {
	private let userID: String
	private let sfu: String
	private let call: FakeCall
	private let memberID = UUID().uuidString
	private var stream: AsyncThrowingStream<StreamMessage, any Error>.Continuation?

	nonisolated var webAddress: URL? { nil }

	init(userID: String, sfu: String, call: FakeCall) {
		self.userID = userID
		self.sfu = sfu
		self.call = call
	}

	func emit(_ command: String, _ data: JSONValue) {
		stream?.yield(StreamMessage(requestID: 0, command: command, data: data))
	}

	func authenticate() async throws {}

	func execute(_ command: String, _ data: JSONValue, stream: StreamPosition?) async throws -> JSONValue {
		switch command {
		case "rtc_join":
			await call.join(userID: userID, memberID: memberID, sfu: sfu, backend: self)
			return [
				"member_id": .string(memberID), "url": .string(sfu), "token": .string(token),
				"encrypted": .bool(call.isEncrypted),
			]
		case "rtc_subscribe":
			return ["jwt": .string(token)]
		case "rtc_leave" where data["member_id"] != "":
			await call.leave(memberID)
			return .null
		default:
			return .null
		}
	}

	private var token: String { DevelopmentToken.make(identity: RTCMember.identity(userID: userID, memberID: memberID)) }

	func openEventStream(
		position: StreamPosition, serverTimestamp: Int?
	) -> AsyncThrowingStream<StreamMessage, any Error> {
		let (stream, continuation) = AsyncThrowingStream.makeStream(of: StreamMessage.self)
		self.stream = continuation
		emit("run_id", ["run_id": "run", "listener_id": 1])
		emit("client_state", ["user_id": .string(userID)])
		emit("sync_complete", ["rooms": [
			FakeCall.roomID: ["meta": ["room_id": .string(FakeCall.roomID), "name": "Call", "sorting_timestamp": 1]],
		]])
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
