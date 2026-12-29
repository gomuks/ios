import AVKit
import GomuksKit
import LiveKit
import SwiftUI

/// Shows the video of another participant on top of other apps.
@MainActor
final class CallPictureInPicture: NSObject {
	var onRestore: (() -> Void)?

	private let content = AVPictureInPictureVideoCallViewController()
	private let videoView = VideoView()
	private var controller: AVPictureInPictureController?
	private weak var source: UIView?
	private var observation: Task<Void, Never>?
	private var video: CallVideo?

	func start(_ call: CallSession) {
		stop()
		guard AVPictureInPictureController.isPictureInPictureSupported() else {
			return
		}
		observation = Task { [weak self] in
			for await video in Observations({ @MainActor in Self.featuredVideo(in: call) }) {
				self?.show(video)
			}
		}
	}

	func stop() {
		observation?.cancel()
		observation = nil
		show(nil)
	}

	/// The view that turns into the picture when the app is closed.
	func setSource(_ view: UIView) {
		source = view
		updateController()
	}

	/// Prefers shared screens and people who are speaking.
	static func featuredVideo(in call: CallSession) -> CallVideo? {
		let others = call.others
		return others.lazy.compactMap(\.media.screen).first
			?? others.first { $0.media.isSpeaking && $0.media.camera != nil }?.media.camera
			?? others.lazy.compactMap(\.media.camera).first
	}

	private func show(_ newVideo: CallVideo?) {
		guard newVideo != video else {
			return
		}
		video?.videoTrack?.remove(delegate: self)
		video = newVideo
		let track = newVideo?.videoTrack
		track?.add(delegate: self)
		videoView.track = track
		updateSize(track?.dimensions)
		updateController()
	}

	private func updateSize(_ dimensions: Dimensions?) {
		if let dimensions, dimensions.width > 0, dimensions.height > 0 {
			content.preferredContentSize = CGSize(width: Int(dimensions.width), height: Int(dimensions.height))
		}
	}

	private func updateController() {
		guard video != nil, let source, source.window != nil else {
			if video == nil {
				controller?.stopPictureInPicture()
				controller = nil
			}
			return
		}
		if videoView.superview == nil {
			// Other renderers can't draw in the background.
			videoView.renderMode = .sampleBuffer
			videoView.layoutMode = .fit
			videoView.frame = content.view.bounds
			videoView.autoresizingMask = [.flexibleWidth, .flexibleHeight]
			content.view.addSubview(videoView)
		}
		let contentSource = AVPictureInPictureController.ContentSource(
			activeVideoCallSourceView: source, contentViewController: content
		)
		if let controller {
			controller.contentSource = contentSource
		} else {
			let controller = AVPictureInPictureController(contentSource: contentSource)
			controller.canStartPictureInPictureAutomaticallyFromInline = true
			controller.delegate = self
			self.controller = controller
		}
	}
}

extension CallPictureInPicture: @MainActor AVPictureInPictureControllerDelegate {
	func pictureInPictureController(
		_ controller: AVPictureInPictureController,
		restoreUserInterfaceForPictureInPictureStopWithCompletionHandler completionHandler: @escaping (Bool) -> Void
	) {
		onRestore?()
		completionHandler(true)
	}
}

extension CallPictureInPicture: TrackDelegate {
	nonisolated func track(_ track: any VideoTrack, didUpdateDimensions dimensions: Dimensions?) {
		Task { @MainActor in
			if video?.videoTrack === track {
				updateSize(dimensions)
			}
		}
	}
}

struct PictureInPictureSource: UIViewRepresentable {
	let controller: CallPictureInPicture

	func makeUIView(context: Context) -> SourceView {
		let view = SourceView()
		view.controller = controller
		view.isUserInteractionEnabled = false
		return view
	}

	func updateUIView(_ view: SourceView, context: Context) {}

	final class SourceView: UIView {
		weak var controller: CallPictureInPicture?

		override func didMoveToWindow() {
			super.didMoveToWindow()
			if window != nil {
				controller?.setSource(self)
			}
		}
	}
}
