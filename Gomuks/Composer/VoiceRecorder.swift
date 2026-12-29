import AVFoundation
import Observation

@MainActor @Observable
final class VoiceRecorder {
	enum RecordingError: LocalizedError {
		case permissionDenied
		case callActive
		case failed

		var errorDescription: String? {
			switch self {
			case .permissionDenied: "Allow microphone access for gomuks in the Settings app to record voice messages."
			case .callActive: "Voice messages can't be recorded during calls."
			case .failed: "Couldn't start recording."
			}
		}
	}

	private(set) var duration = 0.0
	private(set) var levels: [Double] = []
	private(set) var isRecording = false
	@ObservationIgnored private var recorder: AVAudioRecorder?
	@ObservationIgnored private var meterTask: Task<Void, Never>?

	private static let visibleLevels = 40

	func start() async throws {
		guard !isRecording else {
			return
		}
		guard !CallAudio.isInUse else {
			throw RecordingError.callActive
		}
		guard await AVAudioApplication.requestRecordPermission() else {
			throw RecordingError.permissionDenied
		}
		try await Self.activateSession()
		let recorder = try AVAudioRecorder(
			url: Attachment.temporaryFile(named: "voice.m4a"),
			settings: [
				AVFormatIDKey: kAudioFormatMPEG4AAC,
				AVSampleRateKey: 48000,
				AVNumberOfChannelsKey: 1,
				AVEncoderBitRateKey: 96000,
			]
		)
		recorder.isMeteringEnabled = true
		guard recorder.record() else {
			throw RecordingError.failed
		}
		self.recorder = recorder
		duration = 0
		levels = []
		isRecording = true
		meterTask = Task { [weak self] in
			while !Task.isCancelled {
				self?.updateMeter()
				try? await Task.sleep(for: .milliseconds(100))
			}
		}
	}

	func finish() -> URL? {
		let file = recorder?.url
		stop()
		return file
	}

	func cancel() {
		let file = recorder?.url
		stop()
		if let file {
			try? FileManager.default.removeItem(at: file.deletingLastPathComponent())
		}
	}

	private func stop() {
		guard isRecording else {
			return
		}
		meterTask?.cancel()
		recorder?.stop()
		recorder = nil
		isRecording = false
		if !CallAudio.isInUse {
			Task { await Self.deactivateSession() }
		}
	}

	private func updateMeter() {
		guard let recorder else {
			return
		}
		recorder.updateMeters()
		duration = recorder.currentTime
		let decibels = Double(recorder.averagePower(forChannel: 0))
		levels = (levels + [max(0, 1 + decibels / 50)]).suffix(Self.visibleLevels)
	}

	@concurrent
	private nonisolated static func activateSession() async throws {
		try AVAudioSession.sharedInstance().setCategory(.playAndRecord, mode: .default, options: .defaultToSpeaker)
		try AVAudioSession.sharedInstance().setActive(true)
	}

	@concurrent
	private nonisolated static func deactivateSession() async {
		try? AVAudioSession.sharedInstance().setActive(false, options: .notifyOthersOnDeactivation)
	}
}
