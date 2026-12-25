import GomuksKit
import ImageIO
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
	private var playback: Task<Void, Never>?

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
		playback?.cancel()
		guard window != nil, let data, !UIAccessibility.isReduceMotionEnabled else {
			return
		}
		playback = Task { [weak self] in
			let decoder = AnimationDecoder(data)
			let clock = ContinuousClock()
			var nextFrame = clock.now
			while let frame = await decoder.nextFrame() {
				try? await clock.sleep(until: nextFrame)
				guard !Task.isCancelled, let self else {
					return
				}
				image = frame.image
				nextFrame = max(nextFrame, clock.now) + frame.duration
			}
		}
	}
}

/// Decodes animations in the background. ImageIO's own animation function would do it on the main thread.
private actor AnimationDecoder {
	private let source: CGImageSource?
	private let frameCount: Int
	private var remainingLoops: Int
	private var index = 0

	private static var formats: [(CFString, CFString, CFString)] { [
		(kCGImagePropertyGIFDictionary, kCGImagePropertyGIFUnclampedDelayTime, kCGImagePropertyGIFLoopCount),
		(kCGImagePropertyPNGDictionary, kCGImagePropertyAPNGUnclampedDelayTime, kCGImagePropertyAPNGLoopCount),
		(kCGImagePropertyWebPDictionary, kCGImagePropertyWebPUnclampedDelayTime, kCGImagePropertyWebPLoopCount),
		(kCGImagePropertyHEICSDictionary, kCGImagePropertyHEICSUnclampedDelayTime, kCGImagePropertyHEICSLoopCount),
	] }

	init(_ data: Data) {
		source = CGImageSourceCreateWithData(data as CFData, nil)
		frameCount = source.map(CGImageSourceGetCount) ?? 0
		let properties = source.flatMap { CGImageSourceCopyProperties($0, nil) } as? [CFString: Any]
		let loops = Self.formats.lazy.compactMap { format, _, loopCount in
			(properties?[format] as? [CFString: Any])?[loopCount] as? Int
		}.first ?? 0
		remainingLoops = loops == 0 ? .max : loops
	}

	/// Returns nil after the animation has been repeated enough times.
	func nextFrame() -> (image: UIImage, duration: Duration)? {
		if index == frameCount {
			index = 0
			remainingLoops -= 1
		}
		let options = [kCGImageSourceShouldCacheImmediately: true] as CFDictionary
		guard remainingLoops > 0, let source, let image = CGImageSourceCreateImageAtIndex(source, index, options) else {
			return nil
		}
		defer { index += 1 }
		return (UIImage(cgImage: image), duration(of: index, in: source))
	}

	private func duration(of index: Int, in source: CGImageSource) -> Duration {
		let properties = CGImageSourceCopyPropertiesAtIndex(source, index, nil) as? [CFString: Any]
		let delay = Self.formats.lazy.compactMap { format, delay, _ in
			(properties?[format] as? [CFString: Any])?[delay] as? Double
		}.first ?? 0
		// Browsers also slow down animations that don't have a sensible frame rate.
		return .seconds(delay > 0.01 ? delay : 0.1)
	}
}
