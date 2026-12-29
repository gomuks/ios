import AVKit
import GomuksKit
import SwiftUI

/// A muted, looping video without controls.
struct LoopingVideo: UIViewRepresentable {
	let url: URL
	let onFailure: @MainActor @Sendable () -> Void

	func makeUIView(context: Context) -> LoopingPlayerView {
		LoopingPlayerView(url: url, onFailure: onFailure)
	}

	func updateUIView(_ view: LoopingPlayerView, context: Context) {}

	static func dismantleUIView(_ view: LoopingPlayerView, coordinator: ()) {
		view.stop()
	}

	final class LoopingPlayerView: UIView {
		private let player: AVPlayer
		private var statusObservation: NSKeyValueObservation?

		override static var layerClass: AnyClass { AVPlayerLayer.self }

		init(url: URL, onFailure: @escaping @MainActor @Sendable () -> Void) {
			player = AVPlayer(url: url)
			super.init(frame: .zero)
			player.actionAtItemEnd = .none
			NotificationCenter.default.addObserver(
				self, selector: #selector(rewind), name: AVPlayerItem.didPlayToEndTimeNotification, object: player.currentItem
			)
			player.isMuted = true
			player.preventsDisplaySleepDuringVideoPlayback = false
			(layer as? AVPlayerLayer)?.player = player
			statusObservation = player.observe(\.currentItem?.status) { player, _ in
				if player.currentItem?.status == .failed {
					Task { @MainActor in onFailure() }
				}
			}
		}

		@available(*, unavailable)
		required init?(coder: NSCoder) {
			fatalError("init(coder:) has not been implemented")
		}

		override func didMoveToWindow() {
			super.didMoveToWindow()
			if window == nil {
				player.pause()
			} else {
				player.play()
			}
		}

		func stop() {
			player.pause()
			statusObservation = nil
		}

		@objc
		private func rewind() {
			player.seek(to: .zero)
		}
	}
}

/// A full screen video player that streams from the backend.
struct FullScreenVideo: View {
	let media: MediaContent
	let url: URL
	@State private var player: AVPlayer?
	@State private var hasFailed = false
	@Environment(\.dismiss) private var dismiss

	var body: some View {
		NavigationStack {
			Group {
				if hasFailed {
					ContentUnavailableView {
						Label("Can't play video", systemImage: "play.slash")
					} description: {
						Text("This video format isn't supported on this device.")
					} actions: {
						ShareMediaButton(media: media)
							.buttonStyle(.glassProminent)
					}
				} else if let player {
					VideoPlayer(player: player)
						.ignoresSafeArea()
				} else {
					ProgressView()
				}
			}
			.frame(maxWidth: .infinity, maxHeight: .infinity)
			.dialogKeys(cancel: { dismiss() })
			.toolbar {
				ToolbarItem(placement: .cancellationAction) {
					Button(role: .close) { dismiss() }
				}
				ToolbarItem(placement: .primaryAction) {
					ShareMediaButton(media: media)
				}
			}
		}
		.task {
			if !CallAudio.isInUse {
				try? AVAudioSession.sharedInstance().setCategory(.playback, mode: .moviePlayback)
			}
			let asset = AVURLAsset(url: url)
			guard (try? await asset.load(.isPlayable)) == true else {
				hasFailed = !Task.isCancelled
				return
			}
			let item = AVPlayerItem(asset: asset)
			let player = AVPlayer(playerItem: item)
			if media.isLooping {
				player.actionAtItemEnd = .none
			}
			self.player = player
			player.play()
			for await status in item.publisher(for: \.status).values where status == .failed {
				hasFailed = true
			}
		}
		.onReceive(NotificationCenter.default.publisher(for: AVPlayerItem.didPlayToEndTimeNotification)) { notification in
			if media.isLooping, let player, notification.object as? AVPlayerItem == player.currentItem {
				player.seek(to: .zero)
			}
		}
		.onDisappear { player?.pause() }
	}
}

struct ShareMediaButton: View {
	let media: MediaContent
	var title = "Share"
	var icon = "square.and.arrow.up"
	@Environment(Session.self) private var session
	@State private var file: URL?
	@State private var isLoading = false

	var body: some View {
		if let file {
			ShareLink(item: file)
		} else {
			Button(title, systemImage: icon) {
				isLoading = true
				session.perform {
					defer { isLoading = false }
					let file = try await session.media.exportFile(media)
					self.file = file
					ShareSheet.present([file])
				}
			}
			.disabled(isLoading)
		}
	}
}

extension UIApplication {
	/// The view controller that can present other ones on top of everything that's currently visible.
	var topViewController: UIViewController? {
		let scene = connectedScenes.lazy.compactMap { $0 as? UIWindowScene }
			.first { $0.activationState == .foregroundActive }
		var top = scene?.keyWindow?.rootViewController
		while let presented = top?.presentedViewController {
			top = presented
		}
		return top
	}

	func presentFullScreen(@ViewBuilder _ content: (_ dismiss: @escaping () -> Void) -> some View) {
		guard let presenter = topViewController else {
			return
		}
		let controller = UIHostingController(
			rootView: content { [weak presenter] in presenter?.dismiss(animated: true) }
		)
		controller.view.backgroundColor = .clear
		controller.modalPresentationStyle = .overFullScreen
		controller.modalTransitionStyle = .crossDissolve
		presenter.present(controller, animated: true)
	}
}

enum ShareSheet {
	@MainActor
	static func present(_ items: [Any]) {
		guard let presenter = UIApplication.shared.topViewController else {
			return
		}
		let controller = UIActivityViewController(activityItems: items, applicationActivities: nil)
		controller.popoverPresentationController?.sourceView = presenter.view
		controller.popoverPresentationController?.sourceRect = CGRect(
			x: presenter.view.bounds.midX, y: presenter.view.bounds.midY, width: 0, height: 0
		)
		controller.popoverPresentationController?.permittedArrowDirections = []
		presenter.present(controller, animated: true)
	}
}
