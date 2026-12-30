import Foundation
import Observation
import OSLog

private let log = Logger(subsystem: "app.gomuks.ios", category: "call")

public struct CallParticipant: Sendable, Identifiable, Equatable {
	/// The LiveKit identity, which is different for each device of a user.
	public let id: String
	public let userID: String
	public let isLocal: Bool
	public let media: ParticipantMedia
}

/// A call that the user has joined on this device.
///
/// The backend handles all Matrix events and the exchange of keys, while `MediaConnection` handles the media.
@MainActor @Observable
public final class CallSession: Identifiable {
	public enum State: Sendable, Equatable {
		case joining
		case connecting
		case connected
		case reconnecting
		case ended(EndReason)
	}

	public enum EndReason: Sendable, Equatable {
		case left
		case declined
		case unanswered
		/// The other user in a direct chat left.
		case otherLeft
		/// The backend or someone else ended the user's membership in the call.
		case removed
		case failed(String)
	}

	public private(set) var state = State.joining
	public private(set) var participants: [CallParticipant] = []
	/// What the user wants to send, even if it can't be sent yet.
	public private(set) var localMedia: LocalMedia
	/// When media was first connected after somebody else had joined.
	public private(set) var startedAt: Date?
	/// Why the microphone, camera or screen couldn't be used.
	public var mediaError: String?

	public nonisolated let id: UUID
	public nonisolated let roomID: String
	public let client: Client
	/// The store may replace the room when reconnecting.
	public var room: RoomStore { client.store.room(roomID) ?? originalRoom }

	/// Whether this is a call with one other user, which ends when they leave.
	public var isDirect: Bool { room.meta.dmUserID != nil }
	public var isEnded: Bool {
		if case .ended = state { true } else { false }
	}
	public var others: [CallParticipant] { participants.filter { !$0.isLocal } }
	/// Whether the user is waiting for somebody to answer.
	public var isWaiting: Bool { startedAt == nil && others.isEmpty }

	public typealias ConnectionFactory = @MainActor (MediaConnectionOptions) -> any MediaConnection

	/// One SFU used by the members of the call.
	private final class SFU {
		let url: String
		var transport: RTCTransport?
		var connection: (any MediaConnection)?
		var isConnected = false
		var media: [String: ParticipantMedia] = [:]
		var task: Task<Void, Never>?
		var failures = 0
		var connectedAt = Date.distantPast

		init(url: String) {
			self.url = url
		}
	}

	@ObservationIgnored private let originalRoom: RoomStore
	@ObservationIgnored private var members: [RTCMember] = []
	@ObservationIgnored private let makeConnection: ConnectionFactory
	@ObservationIgnored private let timing: Timing
	@ObservationIgnored private var joined: RTCJoinResponse?
	@ObservationIgnored private var ownIdentity = ""
	@ObservationIgnored private var keys = CallKeys()
	@ObservationIgnored private var keyUses = 0
	@ObservationIgnored private var sfus: [String: SFU] = [:]
	@ObservationIgnored private var sentMedia = LocalMedia()
	/// Changing one type of media can take long, for example while choosing what to share, and mustn't delay muting.
	@ObservationIgnored private var publishTasks: [LocalMedia.Kind: Task<Void, Never>] = [:]
	@ObservationIgnored private var videoStateTask: Task<Void, Never>?
	@ObservationIgnored private var sentVideoState: Bool
	@ObservationIgnored private var timeout: Task<Void, Never>?
	@ObservationIgnored private var resumeTask: Task<Void, Never>?
	@ObservationIgnored private var hasSeenOwnMembership = false
	@ObservationIgnored private var hasSeenOthers = false
	/// The previous call may have been declined moments ago, which must not end this one.
	@ObservationIgnored private var canBeDeclined: Bool

	struct Timing {
		/// How long invites are active for.
		var answerTimeout: Duration = .seconds(90)
		var retryInterval: Duration = .seconds(1)
		var maxPublisherFailures = 6
	}

	public convenience init(
		id: UUID = UUID(), client: Client, room: RoomStore, media: LocalMedia, connect: @escaping ConnectionFactory
	) {
		self.init(id: id, client: client, room: room, media: media, timing: Timing(), connect: connect)
	}

	init(
		id: UUID = UUID(), client: Client, room: RoomStore, media: LocalMedia, timing: Timing,
		connect: @escaping ConnectionFactory
	) {
		self.id = id
		self.client = client
		roomID = room.roomID
		originalRoom = room
		self.timing = timing
		localMedia = media
		sentVideoState = media.hasVideo
		makeConnection = connect
		canBeDeclined = room.rtc?.isDeclined != true
	}

	// MARK: Joining and leaving

	/// Joins the call, or starts one if there isn't one yet.
	public func join() async {
		client.activeCall = self
		do {
			let response = try await client.joinCall(in: roomID, video: localMedia.hasVideo)
			guard !isEnded else {
				try await client.leaveCall(response.memberID)
				return
			}
			joined = response
			ownIdentity = RTCMember.identity(userID: client.userID, memberID: response.memberID)
			state = .connecting
			update(room.rtc)
			if isDirect, !hasSeenOthers {
				timeout = Task { [weak self, timing] in
					try? await Task.sleep(for: timing.answerTimeout)
					if !Task.isCancelled {
						await self?.end(.unanswered)
					}
				}
			}
		} catch {
			log.error("Failed to join call: \(error)")
			await end(.failed(error.localizedDescription))
		}
	}

	public func leave() async {
		await end(.left)
	}

	private func end(_ reason: EndReason) async {
		guard !isEnded else {
			return
		}
		log.info("Call ended: \(String(describing: reason))")
		state = .ended(reason)
		if client.activeCall === self {
			client.activeCall = nil
		}
		timeout?.cancel()
		resumeTask?.cancel()
		publishTasks.values.forEach { $0.cancel() }
		participants = []
		let connections = sfus.values.compactMap(\.connection)
		sfus.values.forEach { $0.task?.cancel() }
		sfus = [:]
		for connection in connections {
			connection.onStateChange = nil
			connection.onMediaChange = nil
			connection.onScreenShareEnd = nil
		}
		async let leaving: Void = leaveMembership()
		for connection in connections {
			await connection.disconnect()
		}
		await leaving
	}

	private func leaveMembership() async {
		guard let joined else {
			return
		}
		do {
			try await client.leaveCall(joined.memberID)
		} catch {
			// The backend leaves by itself when it stops receiving pings.
			log.error("Failed to leave call: \(error)")
		}
	}

	// MARK: Signalling

	/// Applies the latest members of the call.
	func update(_ rtc: RoomRTC?) {
		guard joined != nil, !isEnded else {
			return
		}
		members = rtc?.members ?? []
		if members.contains(where: { $0.identity == ownIdentity }) {
			hasSeenOwnMembership = true
		} else if hasSeenOwnMembership {
			endInBackground(.removed)
			return
		}
		let hasOthers = members.contains { $0.userID != client.userID }
		if hasOthers {
			hasSeenOthers = true
			timeout?.cancel()
		} else if isDirect, hasSeenOthers {
			endInBackground(.otherLeft)
			return
		}
		if rtc?.isDeclined != true {
			canBeDeclined = true
		} else if canBeDeclined, !hasSeenOthers {
			endInBackground(.declined)
			return
		}
		updateSFUs()
		updateParticipants()
	}

	/// Rooms are removed from the store when leaving them, so there's no update with the user's membership missing.
	func roomLeft() {
		endInBackground(.removed)
	}

	private func endInBackground(_ reason: EndReason) {
		Task { await end(reason) }
	}

	func receive(_ key: RTCKey) {
		guard key.roomID == roomID else {
			return
		}
		if key.use {
			keyUses += 1
		}
		install(key)
	}

	private func install(_ key: RTCKey) {
		keys.add(key)
		for connection in sfus.values.compactMap(\.connection) {
			connection.install(key)
			if key.use, key.identity == ownIdentity {
				connection.useKey(index: key.index)
			}
		}
		publish()
	}

	/// Moves the call to a new event stream, and gets the keys that may have been missed between the streams.
	func streamReconnected() {
		guard let joined, !isEnded else {
			return
		}
		resumeTask?.cancel()
		resumeTask = Task {
			let previousUses = keyUses
			do {
				let resumed = try await client.resumeCall(joined.memberID)
				guard !Task.isCancelled, !isEnded else {
					return
				}
				// A newer own key may have been taken into use while waiting for the response.
				let isOutdated = keyUses != previousUses
				for key in resumed where !(isOutdated && key.identity == ownIdentity) {
					install(key)
				}
			} catch BackendError.command(let message) {
				log.error("Failed to resume call: \(message)")
				await end(.removed)
			} catch {
				// Losing the connection again causes another attempt.
				log.error("Failed to resume call: \(error)")
			}
		}
	}

	// MARK: Media connections

	private func updateSFUs() {
		guard let joined else {
			return
		}
		let others = members.filter { $0.identity != ownIdentity }
		let ownTransport = members.first { $0.identity == ownIdentity }?.transport
		let transports = Dictionary(others.compactMap { member in member.transport.map { ($0.url, $0) } }) { first, _ in
			first
		}
		let wanted = Set(transports.keys).union([joined.url])
		for url in sfus.keys where !wanted.contains(url) {
			if let sfu = sfus.removeValue(forKey: url) {
				sfu.task?.cancel()
				closeConnection(of: sfu)
			}
		}
		for url in wanted {
			let sfu = sfus[url] ?? SFU(url: url)
			sfu.transport = url == joined.url ? ownTransport ?? transports[url] : transports[url]
			if sfus.updateValue(sfu, forKey: url) == nil {
				connect(sfu)
			} else {
				sfu.connection?.subscribe(to: identities(on: url))
			}
		}
	}

	private func identities(on url: String) -> Set<String> {
		Set(members.filter { $0.transport?.url == url && $0.identity != ownIdentity }.map(\.identity))
	}

	private func isPublisher(_ sfu: SFU) -> Bool { sfu.url == joined?.url }

	private func closeConnection(of sfu: SFU) {
		sfu.isConnected = false
		sfu.media = [:]
		guard let connection = sfu.connection else {
			return
		}
		sfu.connection = nil
		connection.onStateChange = nil
		connection.onMediaChange = nil
		connection.onScreenShareEnd = nil
		Task { await connection.disconnect() }
	}

	/// Connects to an SFU, and tries again until it succeeds or the SFU isn't needed anymore.
	private func connect(_ sfu: SFU) {
		sfu.task = Task {
			while !Task.isCancelled, !isEnded {
				if sfu.failures > 0 {
					try? await Task.sleep(for: timing.retryInterval * (1 << min(sfu.failures - 1, 5)))
				}
				do {
					try Task.checkCancellation()
					try await attemptConnection(sfu)
					return
				} catch {
					guard !Task.isCancelled, !isEnded else {
						return
					}
					log.error("Failed to connect to SFU: \(error)")
					closeConnection(of: sfu)
					guard await addFailure(to: sfu, error.localizedDescription) else {
						return
					}
				}
			}
		}
	}

	/// Returns false if the call ended because the user's own SFU can't be used.
	private func addFailure(to sfu: SFU, _ message: String) async -> Bool {
		sfu.failures += 1
		guard isPublisher(sfu), sfu.failures >= timing.maxPublisherFailures else {
			return true
		}
		await end(.failed(message))
		return false
	}

	private func attemptConnection(_ sfu: SFU) async throws {
		guard let joined else {
			return
		}
		let isPublisher = isPublisher(sfu)
		let token: String
		if isPublisher, sfu.failures == 0 {
			token = joined.token
		} else if let transport = sfu.transport {
			token = try await client.subscribeToCall(in: roomID, transport: transport)
		} else {
			token = joined.token
		}
		try Task.checkCancellation()
		let connection = makeConnection(.init(isEncrypted: joined.isEncrypted, isPublisher: isPublisher))
		sfu.connection = connection
		keys.all.forEach(connection.install)
		if let index = keys.currentIndex(of: ownIdentity) {
			connection.useKey(index: index)
		}
		connection.subscribe(to: identities(on: sfu.url))
		connection.onStateChange = { [weak self, weak sfu] in
			if let self, let sfu {
				self.connectionChanged(sfu, $0)
			}
		}
		connection.onMediaChange = { [weak self, weak sfu] in
			sfu?.media = $0
			self?.updateParticipants()
		}
		connection.onScreenShareEnd = { [weak self] in
			self?.sentMedia.screen = false
			self?.localMedia.screen = false
			self?.publish()
		}
		try await connection.connect(url: sfu.url, token: token)
		try Task.checkCancellation()
		sfu.isConnected = true
		sfu.connectedAt = .now
		if isPublisher {
			state = .connected
			updateParticipants()
			publish()
		}
	}

	private func connectionChanged(_ sfu: SFU, _ newState: MediaConnectionState) {
		guard sfu.isConnected else {
			// Errors from the initial connection are thrown instead.
			return
		}
		let isPublisher = isPublisher(sfu)
		switch newState {
		case .connected:
			if isPublisher {
				state = .connected
				publish()
			}
		case .reconnecting:
			if isPublisher {
				state = .reconnecting
			}
		case .disconnected:
			if sfu.connectedAt.timeIntervalSinceNow < -30 {
				sfu.failures = 0
			}
			closeConnection(of: sfu)
			if isPublisher {
				state = .reconnecting
				sentMedia = LocalMedia()
			}
			updateParticipants()
			sfu.task = Task {
				if await addFailure(to: sfu, "Lost the connection to the call") {
					connect(sfu)
				}
			}
		}
	}

	private func updateParticipants() {
		guard let joined, !isEnded else {
			return
		}
		var updated = members.filter { $0.identity != ownIdentity }.map { member in
			CallParticipant(
				id: member.identity, userID: member.userID, isLocal: false,
				// The SFU can't be trusted to only have the members who are supposed to be using it.
				media: member.transport.flatMap { sfus[$0.url]?.media[member.identity] } ?? ParticipantMedia()
			)
		}
		updated.append(CallParticipant(
			id: ownIdentity, userID: client.userID, isLocal: true,
			media: sfus[joined.url]?.media[ownIdentity] ?? ParticipantMedia()
		))
		if updated != participants {
			participants = updated
		}
		if startedAt == nil, state == .connected, !others.isEmpty {
			startedAt = .now
		}
	}

	// MARK: Sending media

	public func setMicrophone(_ enabled: Bool) {
		localMedia.microphone = enabled
		publish()
	}

	public func setCamera(_ enabled: Bool) {
		localMedia.camera = enabled
		publish()
	}

	public func setScreenShare(_ enabled: Bool) {
		localMedia.screen = enabled
		publish()
	}

	/// The connection to the user's own SFU.
	private var publisher: (any MediaConnection)? {
		guard let joined, let sfu = sfus[joined.url], sfu.isConnected else {
			return nil
		}
		return sfu.connection
	}

	/// Whether there's a working connection, and a key if the media has to be encrypted.
	private var canSend: Bool {
		state == .connected && (joined?.isEncrypted == false || keys.currentIndex(of: ownIdentity) != nil)
	}

	/// Media can be stopped at any time, as it may still be sent while reconnecting.
	private func canChange(_ kind: LocalMedia.Kind) -> Bool {
		sentMedia[kind] != localMedia[kind] && (canSend || !localMedia[kind])
	}

	/// Changes what's being sent until it matches what the user wants.
	private func publish() {
		for kind in LocalMedia.Kind.allCases where publishTasks[kind] == nil && publisher != nil && canChange(kind) {
			publishTasks[kind] = Task {
				while !Task.isCancelled, let publisher, canChange(kind) {
					await change(kind, on: publisher)
				}
				publishTasks[kind] = nil
				updateVideoState()
			}
		}
		updateVideoState()
	}

	private func change(_ kind: LocalMedia.Kind, on connection: any MediaConnection) async {
		let isEnabled = localMedia[kind]
		do {
			switch kind {
			case .microphone: try await connection.setMicrophone(enabled: isEnabled)
			case .camera: try await connection.setCamera(enabled: isEnabled)
			case .screen: try await connection.setScreenShare(enabled: isEnabled)
			}
			if publisher === connection {
				sentMedia[kind] = isEnabled
			}
		} catch {
			guard publisher === connection, state == .connected || !isEnabled else {
				// Sending is tried again after reconnecting.
				return
			}
			log.error("Failed to change local media: \(error)")
			sentMedia[kind] = false
			localMedia[kind] = false
			if isEnabled, !(error is CancellationError) {
				mediaError = error.localizedDescription
			}
		}
	}

	/// Video that's only missing because it's still being started or reconnected doesn't count as turned off.
	private var hasVideo: Bool { sentMedia.hasVideo || (localMedia.hasVideo && sentVideoState) }

	private func updateVideoState() {
		guard videoStateTask == nil, let joined else {
			return
		}
		videoStateTask = Task {
			while !isEnded, hasVideo != sentVideoState {
				sentVideoState = hasVideo
				do {
					try await client.setCallVideo(joined.memberID, sentVideoState)
				} catch {
					log.error("Failed to update video state: \(error)")
				}
			}
			videoStateTask = nil
		}
	}
}
