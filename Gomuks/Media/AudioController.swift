import AVFoundation
import GomuksKit
import Observation

/// Plays one audio message at a time.
@MainActor @Observable
final class AudioController {
	private(set) var current: ContentURI?
	private(set) var isPlaying = false
	private(set) var position: TimeInterval = 0
	private(set) var duration: TimeInterval?
	/// Files that the system wasn't able to play.
	private(set) var failed: Set<ContentURI> = []

	@ObservationIgnored private var player: AVPlayer?
	@ObservationIgnored private var timeObserver: Any?
	@ObservationIgnored private var observationTask: Task<Void, Never>?

	func toggle(_ uri: ContentURI, file: @escaping () async throws -> URL) {
		if current == uri, let player {
			if isPlaying {
				player.pause()
			} else {
				if let duration, position >= duration - 0.1 {
					seek(to: 0)
				}
				player.play()
			}
			isPlaying.toggle()
			return
		}
		stop()
		current = uri
		observationTask = Task {
			do {
				let file = try await file()
				try await play(file)
			} catch is CancellationError {
			} catch {
				failed.insert(uri)
				stop()
			}
		}
	}

	private func play(_ file: URL) async throws {
		let asset = AVURLAsset(url: file)
		let (assetDuration, isPlayable) = try await asset.load(.duration, .isPlayable)
		try Task.checkCancellation()
		guard isPlayable else {
			throw AVError(.fileFormatNotRecognized)
		}
		if assetDuration.isNumeric {
			duration = assetDuration.seconds
		}
		if !CallAudio.isInUse {
			try await Self.activateSession()
		}
		try Task.checkCancellation()
		let item = AVPlayerItem(asset: asset)
		let player = AVPlayer(playerItem: item)
		self.player = player
		let interval = CMTime(seconds: 0.05, preferredTimescale: 600)
		timeObserver = player.addPeriodicTimeObserver(forInterval: interval, queue: .main) { [weak self] time in
			MainActor.assumeIsolated {
				self?.position = time.seconds
			}
		}
		player.play()
		isPlaying = true
		for await _ in NotificationCenter.default.notifications(named: AVPlayerItem.didPlayToEndTimeNotification, object: item) {
			isPlaying = false
			position = duration ?? position
		}
	}

	@concurrent
	private nonisolated static func activateSession() async throws {
		try AVAudioSession.sharedInstance().setCategory(.playback, mode: .spokenAudio)
		try AVAudioSession.sharedInstance().setActive(true)
	}

	@concurrent
	private nonisolated static func deactivateSession() async {
		try? AVAudioSession.sharedInstance().setActive(false, options: .notifyOthersOnDeactivation)
	}

	func seek(to time: TimeInterval) {
		position = time
		player?.seek(to: CMTime(seconds: time, preferredTimescale: 600), toleranceBefore: .zero, toleranceAfter: .zero)
	}

	func stop() {
		observationTask?.cancel()
		observationTask = nil
		if let timeObserver {
			player?.removeTimeObserver(timeObserver)
		}
		timeObserver = nil
		player?.pause()
		if player != nil, !CallAudio.isInUse {
			Task { await Self.deactivateSession() }
		}
		player = nil
		current = nil
		isPlaying = false
		position = 0
		duration = nil
	}
}
