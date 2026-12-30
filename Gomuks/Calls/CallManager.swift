import AVFoundation
import CallKit
import CryptoKit
import GomuksKit
import Observation
import OSLog
import UIKit

private let log = Logger(subsystem: "app.gomuks.ios", category: "calls")

/// Owns the current call and the incoming ones of all backends.
@MainActor @Observable
final class CallManager {
	struct IncomingCall: Identifiable, Equatable {
		let id: UUID
		let room: RoomReference
		let inviteID: String
		let callerName: String
		let expiresAt: Date

		init(room: RoomReference, inviteID: String, callerName: String, expiresAt: Date) {
			id = Self.id(backendID: room.backendID, inviteID: inviteID)
			self.room = room
			self.inviteID = inviteID
			self.callerName = callerName
			self.expiresAt = expiresAt
		}

		/// The same invite can be received through both a push and the connection to the backend.
		static func id(backendID: BackendID, inviteID: String) -> UUID {
			let hash = SHA256.hash(data: Data("\(backendID.rawValue) \(inviteID)".utf8))
			return hash.withUnsafeBytes { UUID(uuid: $0.loadUnaligned(as: uuid_t.self)) }
		}
	}

	struct ActiveCall {
		let session: Session
		let call: CallSession
		let isOutgoing: Bool
		/// Whether the call is shown in the interface of the system.
		var usesSystem: Bool
	}

	private(set) var active: ActiveCall?
	/// Calls that are ringing.
	private(set) var incoming: [IncomingCall] = []
	/// Whether the call covers the entire screen instead of only being shown in the bar.
	var isExpanded = false
	/// Why the previous call ended, if it wasn't ended by the user.
	var message: String?
	let audio = CallAudio()
	let pictureInPicture = CallPictureInPicture()
	/// Whether the system shows incoming calls, so the app doesn't have to.
	var usesSystemInterface: Bool { system != nil }

	@ObservationIgnored private let sessions: SessionManager
	@ObservationIgnored private var system: SystemCalls?
	/// The connection that's used for sending media.
	@ObservationIgnored private weak var publisher: LiveKitConnection?
	/// An incoming call that was answered, but whose room isn't available yet.
	@ObservationIgnored private var answering: (id: UUID, backendID: BackendID, task: Task<Void, Never>)?
	/// Calls that shouldn't ring again, for example because they were declined.
	@ObservationIgnored private var handled: Set<UUID> = []
	/// Calls whose invite would be in the state of the room if they were still ringing.
	///
	/// Others were received in a push, but the connection to the backend may be behind it.
	@ObservationIgnored private var synced: Set<UUID> = []
	@ObservationIgnored private let syncTimeout: Duration
	/// How many requests are still being sent for ended calls.
	@ObservationIgnored private var leaving: [BackendID: Int] = [:]
	@ObservationIgnored private var observation: Task<Void, Never>?

	init(sessions: SessionManager, syncTimeout: Duration = .seconds(3)) {
		self.sessions = sessions
		self.syncTimeout = syncTimeout
		sessions.onSessionCreated = { [weak self] in self?.observeInvites($0) }
		sessions.sessions.values.forEach(observeInvites)
		sessions.onRemove = { [weak self] in await self?.endAll(of: $0) }
		pictureInPicture.onRestore = { [weak self] in self?.isExpanded = true }
		#if DEBUG
		guard ProcessInfo.processInfo.environment["XCTestBundlePath"] == nil else {
			return
		}
		#endif
		if SystemCalls.isAvailable {
			system = SystemCalls(calls: self)
		}
	}

	func isActive(in roomID: String, of session: Session) -> Bool {
		active.map { $0.session === session && $0.call.roomID == roomID } ?? false
	}

	// MARK: Starting

	/// Joins the call in a room, or starts one if there isn't one.
	func start(in room: RoomStore, of session: Session, hasVideo: Bool) {
		guard !isActive(in: room.roomID, of: session) else {
			isExpanded = true
			return
		}
		if let call = incoming.first(where: { $0.room == RoomReference(backendID: session.id, roomID: room.roomID) }) {
			answer(call.id, hasVideo: hasVideo)
			return
		}
		Task {
			await requestMicrophone()
			await endActive()
			let call = makeCall(id: UUID(), in: room, of: session, hasVideo: hasVideo)
			activate(call, session: session, isOutgoing: true, usesSystem: false)
			isExpanded = true
			if let system {
				do {
					try await system.start(call.id, name: room.meta.displayName, hasVideo: hasVideo)
					return
				} catch {
					log.error("Failed to start call using the system: \(error)")
				}
			}
			join(call)
		}
	}

	/// Asking before the call starts prevents the system from hiding the prompt behind its own interface.
	private func requestMicrophone() async {
		_ = await AVAudioApplication.requestRecordPermission()
	}

	private func makeCall(id: UUID, in room: RoomStore, of session: Session, hasVideo: Bool) -> CallSession {
		CallSession(
			id: id, client: session.client, room: room, media: LocalMedia(microphone: true, camera: hasVideo)
		) { [weak self] options in
			let connection = LiveKitConnection(options: options)
			if options.isPublisher {
				self?.publisher = connection
			}
			return connection
		}
	}

	private func activate(_ call: CallSession, session: Session, isOutgoing: Bool, usesSystem: Bool) {
		sessions.sessions.values.forEach { $0.audio.stop() }
		session.panel = nil
		message = nil
		active = ActiveCall(session: session, call: call, isOutgoing: isOutgoing, usesSystem: usesSystem)
		updateConnections()
	}

	private func join(_ call: CallSession) {
		audio.start(isControlledBySystem: active?.usesSystem == true, prefersSpeaker: call.localMedia.camera)
		observation?.cancel()
		observation = Task { [weak self] in await self?.observe(call) }
		pictureInPicture.start(call)
		Task { await call.join() }
	}

	func systemStarted(_ id: UUID) {
		guard let call = active?.call, call.id == id else {
			return
		}
		active?.usesSystem = true
		join(call)
	}

	private struct CallState: Equatable {
		let state: CallSession.State
		let isStarted: Bool
		let isMuted: Bool
	}

	private func observe(_ call: CallSession) async {
		var previous: CallState?
		let states = Observations { @MainActor in
			CallState(state: call.state, isStarted: call.startedAt != nil, isMuted: !call.localMedia.microphone)
		}
		for await state in states {
			guard let active, active.call === call else {
				return
			}
			if active.usesSystem, let system {
				if active.isOutgoing, state.isStarted, previous?.isStarted != true {
					system.reportConnected(call.id)
				}
				if !call.isEnded {
					system.setMuted(call.id, state.isMuted)
				}
			}
			if case .ended(let reason) = state.state {
				finish(active, reason)
				return
			}
			previous = state
		}
	}

	// MARK: Controls

	func setMuted(_ isMuted: Bool, id: UUID) {
		if let call = active?.call, call.id == id, call.localMedia.microphone == isMuted {
			call.setMicrophone(!isMuted)
		}
	}

	func toggleCamera() {
		guard let call = active?.call else {
			return
		}
		let isEnabled = !call.localMedia.camera
		call.setCamera(isEnabled)
		if isEnabled, audio.externalDevice == nil {
			audio.setSpeaker(true)
		}
	}

	func switchCamera() {
		Task {
			do {
				try await publisher?.switchCamera()
			} catch {
				active?.call.mediaError = error.localizedDescription
			}
		}
	}

	// MARK: Ending

	func hangUp() {
		guard let active else {
			return
		}
		end(active.call.id, usesSystem: active.usesSystem)
	}

	func decline(_ id: UUID) {
		end(id, usesSystem: true)
	}

	private func end(_ id: UUID, usesSystem: Bool) {
		guard usesSystem, let system else {
			endFromSystem(id)
			return
		}
		Task {
			do {
				try await system.end(id)
			} catch {
				log.error("Failed to end call using the system: \(error)")
				endFromSystem(id)
			}
		}
	}

	func endFromSystem(_ id: UUID) {
		if let active, active.call.id == id {
			self.active = nil
			finishAudio()
			keepRunning(active.session.id) { await active.call.leave() }
		} else if let answering, answering.id == id {
			answering.task.cancel()
			self.answering = nil
			updateConnections()
		} else if let call = removeIncoming(id), let session = sessions.session(for: call.room.backendID) {
			keepRunning(session.id) {
				do {
					try await session.client.declineCall(in: call.room.roomID, invite: call.inviteID)
				} catch {
					log.error("Failed to decline call: \(error)")
				}
			}
		}
	}

	/// Handles calls that ended without the user doing anything.
	private func finish(_ ended: ActiveCall, _ reason: CallSession.EndReason) {
		active = nil
		finishAudio()
		updateConnections()
		if ended.usesSystem {
			system?.reportEnded(ended.call.id, reason.systemReason)
		}
		message = reason.message(name: ended.call.room.meta.displayName)
	}

	private func finishAudio() {
		isExpanded = false
		publisher = nil
		pictureInPicture.stop()
		audio.stop()
	}

	private func endActive() async {
		guard let active else {
			return
		}
		if active.usesSystem {
			system?.reportEnded(active.call.id, .remoteEnded)
		}
		self.active = nil
		finishAudio()
		await active.call.leave()
		updateConnections()
	}

	private func endAll(of backendID: BackendID) async {
		for call in incoming where call.room.backendID == backendID {
			stopRinging(call.id, .failed)
		}
		if answering?.backendID == backendID {
			answering?.task.cancel()
			answering = nil
		}
		if active?.session.id == backendID {
			await endActive()
		}
	}

	func systemReset() {
		incoming = []
		if let active {
			endFromSystem(active.call.id)
		}
	}

	/// The system could suspend the app before the backend has been told that the user left.
	private func keepRunning(_ backendID: BackendID, _ action: @escaping @MainActor () async -> Void) {
		leaving[backendID, default: 0] += 1
		updateConnections()
		let identifier = UIApplication.shared.beginBackgroundTask()
		Task {
			await action()
			leaving[backendID, default: 1] -= 1
			updateConnections()
			UIApplication.shared.endBackgroundTask(identifier)
		}
	}

	/// Calls must keep the connection to their backend even if the app is in the background.
	private func updateConnections() {
		var backends = Set(incoming.map(\.room.backendID))
		backends.formUnion([active?.session.id, answering?.backendID].compactMap(\.self))
		backends.formUnion(leaving.filter { $0.value > 0 }.keys)
		sessions.backendsWithCalls = backends
	}

	// MARK: Ringing

	func updatePushToken(_ token: Data?) async {
		await sessions.push.setVoIPToken(token)
	}

	func receivePush(_ userInfo: [AnyHashable: Any], completion: @escaping () -> Void) {
		let call: IncomingCall
		do {
			let (backend, payload) = try sessions.decryptPush(userInfo)
			guard let message = payload.message else {
				throw CocoaError(.coderValueNotFound)
			}
			call = IncomingCall(
				room: RoomReference(backendID: backend.id, roomID: message.roomID), inviteID: message.eventID,
				callerName: message.isDM ? message.sender.name : message.roomName,
				expiresAt: message.call?.expiresAt ?? .distantPast
			)
		} catch {
			log.error("Failed to decrypt call: \(error)")
			call = IncomingCall(
				room: RoomReference(backendID: .original, roomID: ""), inviteID: UUID().uuidString, callerName: "gomuks",
				expiresAt: .distantPast
			)
		}
		ring(call, isPush: true, completion: completion)
	}

	private func observeInvites(_ session: Session) {
		session.client.onCallChange = { [weak self, weak session] room in
			if let self, let session {
				inviteChanged(in: room, of: session)
			}
		}
	}

	private func inviteChanged(in room: RoomStore, of session: Session) {
		guard let invite = room.rtc?.invite else {
			return
		}
		synced.insert(IncomingCall.id(backendID: session.id, inviteID: invite.eventID))
		guard invite.rings, !session.store.mutedRooms.contains(room.roomID) else {
			return
		}
		let isAllowed = sessions.backend(session.id)?.allowsNotifications == true
		if isAllowed {
			ring(IncomingCall(
				room: RoomReference(backendID: session.id, roomID: room.roomID), inviteID: invite.eventID,
				callerName: room.meta.displayName, expiresAt: invite.expiresAt
			), isPush: false)
		}
	}

	/// Pushes must always be reported to the system, even if the call can't be answered.
	func ring(_ call: IncomingCall, isPush: Bool, completion: @escaping () -> Void = {}) {
		let isKnown = incoming.contains { $0.id == call.id } || answering?.id == call.id || active?.call.id == call.id
		let isOver = call.expiresAt < .now || handled.contains(call.id)
		guard isPush || (!isKnown && !isOver) else {
			return
		}
		if !isKnown, !isOver {
			incoming.append(call)
			waitForSync(of: call)
			updateConnections()
			Task { await stopWhenOver(call) }
		}
		guard let system else {
			completion()
			return
		}
		system.reportIncoming(call) { [weak self] isRinging in
			completion()
			if isOver, !isKnown {
				system.reportEnded(call.id, .unanswered)
			} else if !isRinging, self?.incoming.contains(where: { $0.id == call.id }) == true {
				self?.stopRinging(call.id, .failed)
			}
		}
	}

	private func waitForSync(of call: IncomingCall) {
		let client = sessions.sessions[call.room.backendID]?.client
		guard let client, client.status == .connected || client.status == .connecting else {
			// Connections that are started after the push can't be behind it.
			synced.insert(call.id)
			return
		}
		Task {
			try? await Task.sleep(for: syncTimeout)
			if synced.insert(call.id).inserted, client.status == .connected {
				client.reconnect()
			}
		}
	}

	private enum InviteState {
		case unknown
		case ringing(RoomStore)
		case over(CXCallEndedReason)
	}

	private func inviteState(of call: IncomingCall, in client: Client) -> InviteState {
		guard client.status == .connected, client.isInitialized else {
			return .unknown
		}
		let room = client.store.room(call.room.roomID)
		if let room, room.rtc?.invite?.eventID == call.inviteID {
			return .ringing(room)
		}
		guard synced.contains(call.id) else {
			return .unknown
		}
		let members = room?.rtc?.members ?? []
		if members.contains(where: { $0.userID == client.userID }) {
			return .over(.answeredElsewhere)
		}
		return .over(members.isEmpty ? .remoteEnded : .declinedElsewhere)
	}

	/// There's no push when a call is withdrawn, or answered or declined on another device.
	private func stopWhenOver(_ call: IncomingCall) async {
		let session = sessions.session(for: call.room.backendID)
		while incoming.contains(where: { $0.id == call.id }) {
			if call.expiresAt < .now {
				stopRinging(call.id, .unanswered)
				return
			}
			if let client = session?.client, case .over(let reason) = inviteState(of: call, in: client) {
				stopRinging(call.id, reason)
				return
			}
			try? await Task.sleep(for: .milliseconds(250))
		}
	}

	private func stopRinging(_ id: UUID, _ reason: CXCallEndedReason) {
		if removeIncoming(id) != nil {
			system?.reportEnded(id, reason)
		}
	}

	private func removeIncoming(_ id: UUID) -> IncomingCall? {
		guard let index = incoming.firstIndex(where: { $0.id == id }) else {
			return nil
		}
		handled.insert(id)
		defer { updateConnections() }
		return incoming.remove(at: index)
	}

	// MARK: Answering

	func answer(_ id: UUID, hasVideo: Bool = false) {
		guard system != nil else {
			performAnswer(id, hasVideo: hasVideo, usesSystem: false)
			return
		}
		// The system would show its own interface until the call is answered through it.
		videoAnswer = hasVideo ? id : nil
		Task {
			do {
				try await CXCallController().request(CXTransaction(action: CXAnswerCallAction(call: id)))
			} catch {
				log.error("Failed to answer call using the system: \(error)")
				performAnswer(id, hasVideo: hasVideo, usesSystem: false)
			}
		}
	}

	/// The call that was answered using the button for video calls.
	@ObservationIgnored private var videoAnswer: UUID?

	func answerFromSystem(_ id: UUID) {
		performAnswer(id, hasVideo: videoAnswer == id, usesSystem: true)
		videoAnswer = nil
	}

	private func performAnswer(_ id: UUID, hasVideo: Bool, usesSystem: Bool) {
		guard let incoming = removeIncoming(id), let session = sessions.session(for: incoming.room.backendID) else {
			system?.reportEnded(id, .failed)
			return
		}
		let task = Task {
			await endActive()
			let state = await waitForInvite(of: incoming, in: session.client)
			guard !Task.isCancelled else {
				return
			}
			answering = nil
			guard case .ringing(let room) = state else {
				answerFailed(incoming, state)
				return
			}
			let call = makeCall(id: id, in: room, of: session, hasVideo: hasVideo)
			activate(call, session: session, isOutgoing: false, usesSystem: usesSystem)
			sessions.select(session.id)
			session.openRoom(room.roomID)
			isExpanded = true
			join(call)
		}
		answering = (id, incoming.room.backendID, task)
		updateConnections()
	}

	/// Joining after the caller has given up would start a new call, so the invite must be known to still be active.
	private func waitForInvite(of call: IncomingCall, in client: Client) async -> InviteState {
		for _ in 0..<200 where !Task.isCancelled {
			let state = inviteState(of: call, in: client)
			guard case .unknown = state else {
				return state
			}
			try? await Task.sleep(for: .milliseconds(100))
		}
		return .unknown
	}

	private func answerFailed(_ call: IncomingCall, _ state: InviteState) {
		let reason = if case .over(let reason) = state { reason } else { CXCallEndedReason.failed }
		system?.reportEnded(call.id, reason)
		updateConnections()
		message = switch reason {
		case .failed: "Couldn't connect to the backend to answer the call from \(call.callerName)."
		case .answeredElsewhere: "The call from \(call.callerName) was answered on another device."
		case .declinedElsewhere: "The call from \(call.callerName) was declined on another device."
		default: "The call from \(call.callerName) has already ended."
		}
	}
}

extension CallSession.EndReason {
	fileprivate var systemReason: CXCallEndedReason {
		switch self {
		case .left, .otherLeft, .removed: .remoteEnded
		case .declined, .unanswered: .unanswered
		case .failed: .failed
		}
	}

	fileprivate func message(name: String) -> String? {
		switch self {
		case .left, .otherLeft: nil
		case .declined: "\(name) declined the call."
		case .unanswered: "\(name) didn't answer."
		case .removed: "The call in \(name) has ended."
		case .failed(let error): "The call failed: \(error)"
		}
	}
}
