import AVFoundation
import LiveKit
import Observation
import OSLog
import UIKit

private let log = Logger(subsystem: "app.gomuks.ios", category: "call-audio")

/// The audio session and output of calls.
@MainActor @Observable
final class CallAudio {
	/// Whether a call is using the audio session, which means that nothing else may change or deactivate it.
	private(set) static var isInUse = false

	private(set) var isSpeaker = false
	/// The name of the headphones or other external device that's being used.
	private(set) var externalDevice: String?
	/// Whether there's something other than the speaker and receiver to choose from.
	private(set) var hasExternalDevices = false

	/// Only phones have a receiver that can be used instead of the speaker.
	static var hasReceiver: Bool { UIDevice.current.userInterfaceIdiom == .phone }

	@ObservationIgnored private var prefersSpeaker = false
	@ObservationIgnored private var isControlledBySystem = false
	/// Whether the system has activated the audio session, which can happen before the call is ready to use it.
	@ObservationIgnored private var isActivated = false
	@ObservationIgnored private var routeChanges: Task<Void, Never>?

	/// Must be called before connecting to the call. If the system controls the audio session, audio only starts once
	/// it has been activated.
	func start(isControlledBySystem: Bool, prefersSpeaker: Bool) {
		self.isControlledBySystem = isControlledBySystem
		self.prefersSpeaker = prefersSpeaker || !Self.hasReceiver
		Self.isInUse = true
		let manager = AudioManager.shared
		manager.audioSession.isAutomaticConfigurationEnabled = !isControlledBySystem
		manager.audioSession.isSpeakerOutputPreferred = self.prefersSpeaker
		if isControlledBySystem, !isActivated {
			setEngineAvailability(.none)
		} else {
			startEngine()
		}
		routeChanges?.cancel()
		routeChanges = Task { [weak self] in
			for await _ in NotificationCenter.default.notifications(named: AVAudioSession.routeChangeNotification) {
				self?.updateRoute()
			}
		}
		updateRoute()
	}

	/// Called when CallKit has activated the audio session.
	func activate() {
		isActivated = true
		if Self.isInUse {
			startEngine()
			updateRoute()
		}
	}

	func deactivate() {
		isActivated = false
		setEngineAvailability(.none)
	}

	private func startEngine() {
		if isControlledBySystem {
			do {
				try configure()
			} catch {
				log.error("Failed to configure audio session: \(error)")
			}
		}
		setEngineAvailability(.default)
	}

	func stop() {
		routeChanges?.cancel()
		routeChanges = nil
		Self.isInUse = false
		UIDevice.current.isProximityMonitoringEnabled = false
	}

	func setSpeaker(_ isSpeaker: Bool) {
		prefersSpeaker = isSpeaker
		do {
			if isControlledBySystem {
				try configure()
			} else {
				AudioManager.shared.audioSession.isSpeakerOutputPreferred = isSpeaker
			}
		} catch {
			log.error("Failed to change audio output: \(error)")
		}
		updateRoute()
	}

	private func configure() throws {
		let session = AVAudioSession.sharedInstance()
		// The video chat mode uses the speaker unless something else is connected.
		try session.setCategory(
			.playAndRecord, mode: prefersSpeaker ? .videoChat : .voiceChat, options: [.allowBluetoothHFP]
		)
	}

	private func setEngineAvailability(_ availability: AudioEngineAvailability) {
		do {
			try AudioManager.shared.setEngineAvailability(availability)
		} catch {
			log.error("Failed to change availability of audio: \(error)")
		}
	}

	private func updateRoute() {
		let session = AVAudioSession.sharedInstance()
		let builtIn: [AVAudioSession.Port] = [.builtInSpeaker, .builtInReceiver]
		let outputs = session.currentRoute.outputs
		isSpeaker = outputs.contains { $0.portType == .builtInSpeaker }
		externalDevice = outputs.first { !builtIn.contains($0.portType) }?.portName
		hasExternalDevices = externalDevice != nil
			|| session.availableInputs?.contains { $0.portType != .builtInMic } == true
		UIDevice.current.isProximityMonitoringEnabled = Self.isInUse
			&& outputs.contains { $0.portType == .builtInReceiver }
	}
}
