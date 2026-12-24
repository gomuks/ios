import GomuksKit
import SwiftUI

/// Loads an image through the media cache, showing a placeholder until it's available.
struct RemoteImage<Placeholder: View>: View {
	let request: ImageRequest?
	var contentMode = ContentMode.fit
	var animates = true
	@ViewBuilder let placeholder: (_ error: (any Error)?) -> Placeholder

	@Environment(Session.self) private var session
	@State private var loaded: (request: ImageRequest, image: LoadedImage)?
	@State private var error: (any Error)?

	private var image: LoadedImage? {
		guard let request else {
			return nil
		}
		if let loaded, loaded.request == request {
			return loaded.image
		}
		return session.media.cachedImage(request)
	}

	var body: some View {
		let image = image
		Group {
			if let image {
				if animates, let data = image.animationData {
					AnimatedImage(data: data, firstFrame: image.image, contentMode: contentMode)
				} else {
					Image(uiImage: image.image)
						.resizable()
						.aspectRatio(contentMode: contentMode)
				}
			} else {
				placeholder(error)
			}
		}
		.task(id: request) {
			// The image may have been cached after the body was evaluated, so this must not check the cache again.
			guard let request, image == nil else {
				return
			}
			error = nil
			do {
				loaded = (request, try await session.media.image(request))
			} catch is CancellationError {
			} catch {
				self.error = error
			}
		}
	}
}

/// Plays GIF, APNG and WebP animations while visible.
struct AnimatedImage: UIViewRepresentable {
	let data: Data
	let firstFrame: UIImage
	let contentMode: ContentMode

	func makeUIView(context: Context) -> AnimatedImageView {
		let view = AnimatedImageView()
		view.clipsToBounds = true
		view.setContentHuggingPriority(.defaultLow, for: .horizontal)
		view.setContentHuggingPriority(.defaultLow, for: .vertical)
		view.setContentCompressionResistancePriority(.defaultLow, for: .horizontal)
		view.setContentCompressionResistancePriority(.defaultLow, for: .vertical)
		return view
	}

	func updateUIView(_ view: AnimatedImageView, context: Context) {
		view.contentMode = contentMode == .fill ? .scaleAspectFill : .scaleAspectFit
		view.show(LoadedImage(image: firstFrame, animationData: data))
	}

	func sizeThatFits(_ proposal: ProposedViewSize, uiView: AnimatedImageView, context: Context) -> CGSize? {
		let size = proposal.replacingUnspecifiedDimensions(by: firstFrame.size)
		guard contentMode == .fit, firstFrame.size.width > 0, firstFrame.size.height > 0 else {
			return size
		}
		let scale = min(size.width / firstFrame.size.width, size.height / firstFrame.size.height)
		return CGSize(width: firstFrame.size.width * scale, height: firstFrame.size.height * scale)
	}
}

final class AnimatedImageView: UIImageView {
	private var data: Data?
	private var generation = 0

	func show(_ loaded: LoadedImage) {
		guard loaded.animationData == nil || data != loaded.animationData else {
			return
		}
		data = loaded.animationData
		image = loaded.image
		restart()
	}

	override func didMoveToWindow() {
		super.didMoveToWindow()
		restart()
	}

	private func restart() {
		generation += 1
		guard window != nil, let data, !UIAccessibility.isReduceMotionEnabled else {
			return
		}
		let current = generation
		CGAnimateImageDataWithBlock(data as CFData, nil) { [weak self] _, frame, stop in
			MainActor.assumeIsolated {
				guard let self, self.generation == current else {
					stop.pointee = true
					return
				}
				self.image = UIImage(cgImage: frame)
			}
		}
	}
}
