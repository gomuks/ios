import AVFoundation
import GomuksKit
import LiveKit
import OSLog
#if canImport(ScreenCaptureKit)
import ScreenCaptureKit
#endif

private let log = Logger(subsystem: "app.gomuks.ios", category: "livekit")

/// A connection to a LiveKit server, with its own room and encryption keys.
@MainActor
final class LiveKitConnection: NSObject, MediaConnection {
	var onStateChange: ((MediaConnectionState) -> Void)?
	var onMediaChange: (([String: ParticipantMedia]) -> Void)?
	var onScreenShareEnd: (() -> Void)?

	private let options: MediaConnectionOptions
	let room = Room()
	private let keyProvider: BaseKeyProvider?
	private let gate: EncryptionGate?
	private var videoGates: [Track.Source: VideoEncryptionGate] = [:]
	private var identities: Set<String> = []
	/// What the user wants to send. LiveKit replaces the publications of these when it reconnects fully, and there are
	/// none until that's done, so stopping has to use the tracks.
	private var localTracks: [Track.Source: LocalTrack] = [:]
	#if DEBUG && targetEnvironment(simulator)
	private var testPatterns: [Track.Source: TestPattern] = [:]
	private var testTone: TestTone?
	#endif

	init(options: MediaConnectionOptions) {
		self.options = options
		keyProvider = options.isEncrypted
			? BaseKeyProvider(options: KeyProviderOptions(
				sharedKey: false, keyRingSize: 256, keyDerivationAlgorithm: .hkdf
			)) : nil
		gate = options.isEncrypted && options.isPublisher ? EncryptionGate() : nil
		super.init()
		room.add(delegate: self)
	}

	// MARK: Connecting

	func connect(url: String, token: String) async throws {
		if let gate {
			AudioManager.shared.capturePostProcessingDelegate = gate
		}
		try await room.connect(
			url: url, token: token,
			// Tracks are subscribed to manually, as the server may have participants who aren't in the call.
			connectOptions: ConnectOptions(autoSubscribe: false),
			roomOptions: RoomOptions(
				defaultCameraCaptureOptions: Self.cameraOptions,
				adaptiveStream: true, dynacast: true,
				suspendLocalVideoTracksInBackground: !AVCaptureSession().isMultitaskingCameraAccessSupported,
				encryptionOptions: keyProvider.map { EncryptionOptions(keyProvider: $0, encryptionType: .gcm) }
			)
		)
		updateSubscriptions()
		publishMediaChange()
	}

	func disconnect() async {
		#if DEBUG && targetEnvironment(simulator)
		testPatterns.values.forEach { $0.stop() }
		testTone?.stop()
		#endif
		await room.disconnect()
		if let gate, AudioManager.shared.capturePostProcessingDelegate === gate {
			AudioManager.shared.capturePostProcessingDelegate = nil
		}
	}

	// MARK: Encryption

	func install(_ key: RTCKey) {
		keyProvider?.setKey(keyData: key.key, participantId: key.identity, index: Int32(key.index))
	}

	func useKey(index: Int) {
		keyProvider?.setCurrentKeyIndex(Int32(index))
	}

	// MARK: Receiving

	func subscribe(to identities: Set<String>) {
		self.identities = identities
		updateSubscriptions()
	}

	private func updateSubscriptions() {
		guard room.connectionState == .connected else {
			return
		}
		for participant in room.remoteParticipants.values {
			let isAllowed = participant.identity.map { identities.contains($0.stringValue) } ?? false
			for case let track as RemoteTrackPublication in participant.trackPublications.values {
				let isWanted = isAllowed && canReceive(track)
				Task {
					do {
						try await track.set(subscribed: isWanted)
					} catch {
						log.error("Failed to change subscription: \(error)")
					}
				}
			}
		}
	}

	private func canReceive(_ track: RemoteTrackPublication) -> Bool {
		[.microphone, .camera, .screenShareVideo, .screenShareAudio].contains(track.source)
			&& options.isEncrypted == (track.encryptionType != .none)
	}

	private func publishMediaChange() {
		onMediaChange?(Dictionary(room.allParticipants.map { identity, participant in
			var media = ParticipantMedia()
			media.isMuted = !participant.isMicrophoneEnabled()
			media.isSpeaking = participant.isSpeaking
			media.camera = video(of: participant, .camera)
			media.screen = video(of: participant, .screenShareVideo)
			return (identity.stringValue, media)
		}) { first, _ in first })
	}

	private func video(of participant: Participant, _ source: Track.Source) -> CallVideo? {
		guard let publication = participant.publication(of: source), !publication.isMuted,
			let track = publication.track as? VideoTrack
		else {
			return nil
		}
		return CallVideo(track: track)
	}

	// MARK: Sending

	private static let cameraOptions = CameraCaptureOptions(position: .front)

	func setMicrophone(enabled: Bool) async throws {
		guard enabled else {
			try await localTracks[.microphone]?.mute()
			return
		}
		guard await AVAudioApplication.requestRecordPermission() else {
			throw MediaPermissionError.microphone
		}
		try prepareMicrophone()
		if let track = publishedTrack(.microphone) {
			try await track.unmute()
		} else {
			let track = await LocalAudioTrack.createTrack()
			localTracks[.microphone] = track
			_ = try await room.localParticipant.publish(audioTrack: track)
		}
		try checkEncryption(of: .microphone)
	}

	private func prepareMicrophone() throws {
		#if DEBUG && targetEnvironment(simulator)
		if testTone == nil, TestTone.isEnabled {
			testTone = try TestTone()
		}
		#else
		guard AVAudioSession.sharedInstance().isInputAvailable else {
			throw MediaPermissionError.noMicrophone
		}
		#endif
	}

	func setCamera(enabled: Bool) async throws {
		guard enabled else {
			try await localTracks[.camera]?.mute()
			return
		}
		if let track = publishedTrack(.camera) {
			try await track.unmute()
		} else {
			let track = try await makeCameraTrack()
			track.capturer.processor = videoGate(for: .camera)
			localTracks[.camera] = track
			_ = try await room.localParticipant.publish(videoTrack: track)
			allowMultitasking(track)
		}
		try checkEncryption(of: .camera)
	}

	private func publishedTrack(_ source: Track.Source) -> LocalTrack? {
		localTracks[source].flatMap { publication(of: $0) == nil ? nil : $0 }
	}

	private func publication(of track: LocalTrack) -> LocalTrackPublication? {
		room.localParticipant.trackPublications.values.first { $0.track === track } as? LocalTrackPublication
	}

	private func makeCameraTrack() async throws -> LocalVideoTrack {
		#if DEBUG && targetEnvironment(simulator)
		return await makeTestTrack(name: Track.cameraName, source: .camera)
		#else
		guard await AVCaptureDevice.requestAccess(for: .video) else {
			throw MediaPermissionError.camera
		}
		return await LocalVideoTrack.createCameraTrack(options: Self.cameraOptions)
		#endif
	}

	#if DEBUG && targetEnvironment(simulator)
	private func makeTestTrack(name: String, source: Track.Source) async -> LocalVideoTrack {
		let track = await LocalVideoTrack.createBufferTrack(name: name, source: source)
		testPatterns[source]?.stop()
		testPatterns[source] = TestPattern(track)
		return track
	}
	#endif

	/// Keeps the camera running in split screen and picture in picture on devices that support it.
	private func allowMultitasking(_ track: LocalVideoTrack) {
		if let capturer = track.capturer as? CameraCapturer, capturer.isMultitaskingAccessSupported {
			capturer.isMultitaskingAccessEnabled = true
		}
	}

	func switchCamera() async throws {
		let track = room.localParticipant.publication(of: .camera)?.track as? LocalVideoTrack
		_ = try await (track?.capturer as? CameraCapturer)?.switchCameraPosition()
	}

	func setScreenShare(enabled: Bool) async throws {
		if let track = localTracks.removeValue(forKey: .screenShareVideo) {
			try await stop(track)
		}
		guard enabled else {
			return
		}
		let track = await makeScreenTrack()
		track.capturer.processor = videoGate(for: .screenShareVideo)
		localTracks[.screenShareVideo] = track
		do {
			_ = try await room.localParticipant.publish(videoTrack: track)
		} catch let error as LiveKitError where error.type == .cancelled {
			throw CancellationError()
		}
		try checkEncryption(of: .screenShareVideo)
		track.capturer.add(delegate: self)
	}

	private func stop(_ track: LocalTrack) async throws {
		try? await track.stop()
		if let publication = publication(of: track) {
			try await room.localParticipant.unpublish(publication: publication)
		}
	}

	private func makeScreenTrack() async -> LocalVideoTrack {
		#if DEBUG && targetEnvironment(simulator)
		return await makeTestTrack(name: Track.screenShareVideoName, source: .screenShareVideo)
		#else
		#if canImport(ScreenCaptureKit)
		if #available(iOS 27, *), SCContentSharingPicker.shared.isAvailable {
			return await LocalVideoTrack.createIOSScreenShareTrack()
		}
		#endif
		// This only captures the app itself.
		return await LocalVideoTrack.createInAppScreenShareTrack()
		#endif
	}

	private func screenCaptureStopped(_ capturer: VideoCapturer) {
		guard let track = localTracks[.screenShareVideo] as? LocalVideoTrack, track.capturer === capturer else {
			return
		}
		localTracks[.screenShareVideo] = nil
		onScreenShareEnd?()
		Task { try? await stop(track) }
	}

	/// Tracks that were stopped or replaced while LiveKit was publishing them again must not stay published.
	private func trackPublished(_ publication: LocalTrackPublication) {
		if publication.track !== localTracks[publication.source] {
			Task { try? await room.localParticipant.unpublish(publication: publication) }
		}
		publishMediaChange()
	}

	private func videoGate(for source: Track.Source) -> VideoEncryptionGate? {
		if videoGates[source] == nil, let gate {
			videoGates[source] = VideoEncryptionGate(gate, source: source)
		}
		return videoGates[source]
	}

	/// The gate would never open without encryption, so the user would think that they're sending something.
	private func checkEncryption(of source: Track.Source) throws {
		if options.isEncrypted, let track = room.localParticipant.publication(of: source) as? LocalTrackPublication,
			track.encryptionType == .none {
			Task { try? await room.localParticipant.unpublish(publication: track) }
			throw LiveKitError(.encryptionFailed, message: "The media couldn't be encrypted")
		}
	}
}

extension Participant {
	fileprivate func publication(of source: Track.Source) -> TrackPublication? {
		trackPublications.values.first { $0.source == source }
	}
}

enum MediaPermissionError: LocalizedError {
	case camera, microphone, noMicrophone

	var errorDescription: String? {
		switch self {
		case .camera: "Allow camera access for gomuks in the Settings app to use video in calls."
		case .microphone: "Allow microphone access for gomuks in the Settings app to speak in calls."
		case .noMicrophone: "There's no microphone connected."
		}
	}
}

// MARK: - Delegates

extension LiveKitConnection: VideoCapturerDelegate {
	nonisolated func capturer(_ capturer: VideoCapturer, didUpdate state: VideoCapturer.CapturerState) {
		if state == .stopped {
			Task { @MainActor in screenCaptureStopped(capturer) }
		}
	}
}

extension LiveKitConnection: RoomDelegate {
	nonisolated func room(
		_ room: Room, didUpdateConnectionState state: ConnectionState, from oldState: ConnectionState
	) {
		Task { @MainActor in
			switch state {
			case .connected:
				onStateChange?(.connected)
				updateSubscriptions()
				publishMediaChange()
			case .reconnecting: onStateChange?(.reconnecting)
			case .disconnected: onStateChange?(.disconnected)
			default: break
			}
		}
	}

	/// Tracks are published again when reconnecting fully, so they aren't encrypted at first.
	nonisolated func room(_ room: Room, didStartReconnectWithMode mode: ReconnectMode) {
		if mode == .full {
			gate?.closeAll()
		}
	}

	nonisolated func room(_ room: Room, didUpdateReconnectMode mode: ReconnectMode) {
		if mode == .full {
			gate?.closeAll()
		}
	}

	nonisolated func room(_ room: Room, trackPublication: TrackPublication, didUpdateE2EEState state: E2EEState) {
		log.info("Encryption of \(trackPublication.source.rawValue) is now \(state.toString())")
		if state == .ok, trackPublication is LocalTrackPublication {
			gate?.open(trackPublication.source)
		}
	}

	nonisolated func room(
		_ room: Room, participant: LocalParticipant, didUnpublishTrack publication: LocalTrackPublication
	) {
		gate?.close(publication.source)
		mediaChanged()
	}

	nonisolated func room(
		_ room: Room, participant: LocalParticipant, didPublishTrack publication: LocalTrackPublication
	) {
		Task { @MainActor in trackPublished(publication) }
	}

	nonisolated func room(_ room: Room, participantDidConnect participant: RemoteParticipant) { participantsChanged() }

	nonisolated func room(_ room: Room, participantDidDisconnect participant: RemoteParticipant) { mediaChanged() }

	nonisolated func room(
		_ room: Room, participant: RemoteParticipant, didPublishTrack publication: RemoteTrackPublication
	) {
		participantsChanged()
	}

	nonisolated func room(
		_ room: Room, participant: RemoteParticipant, didSubscribeTrack publication: RemoteTrackPublication
	) {
		mediaChanged()
	}

	nonisolated func room(
		_ room: Room, participant: RemoteParticipant, didUnsubscribeTrack publication: RemoteTrackPublication
	) {
		mediaChanged()
	}

	nonisolated func room(
		_ room: Room, participant: RemoteParticipant, didUnpublishTrack publication: RemoteTrackPublication
	) {
		mediaChanged()
	}

	nonisolated func room(
		_ room: Room, participant: Participant, trackPublication: TrackPublication, didUpdateIsMuted isMuted: Bool
	) {
		mediaChanged()
	}

	nonisolated func room(_ room: Room, didUpdateSpeakingParticipants participants: [Participant]) { mediaChanged() }

	private nonisolated func mediaChanged() {
		Task { @MainActor in publishMediaChange() }
	}

	private nonisolated func participantsChanged() {
		Task { @MainActor in
			updateSubscriptions()
			publishMediaChange()
		}
	}
}
