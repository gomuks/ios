import GomuksKit
import SwiftUI

/// Shows an image in full screen with zooming. Swiping up or down closes it.
struct ImageViewer: View {
	let media: MediaContent
	let dismiss: () -> Void

	@Environment(Session.self) private var session
	@State private var image: LoadedImage?
	@State private var error: (any Error)?
	@State private var showsControls = true
	@State private var dragOffset = 0.0

	private static let maxPixelSize = 4096.0
	private static let fadeDistance = 400.0

	/// Presented outside of SwiftUI, as the message that opened the viewer can be scrolled off the screen while it's open.
	static func present(_ media: MediaContent, session: Session) {
		guard let presenter = UIApplication.shared.topViewController else {
			return
		}
		let viewer = ImageViewer(media: media) { [weak presenter] in presenter?.dismiss(animated: true) }
		let controller = UIHostingController(rootView: viewer.environment(session))
		controller.view.backgroundColor = .clear
		controller.modalPresentationStyle = .overFullScreen
		controller.modalTransitionStyle = .crossDissolve
		presenter.present(controller, animated: true)
	}

	var body: some View {
		ZStack {
			Color.black
				.opacity(1 - min(abs(dragOffset) / Self.fadeDistance, 0.7))
				.ignoresSafeArea()
			content
		}
		.overlay(alignment: .top) {
			if showsControls, dragOffset == 0 {
				controls.transition(.opacity)
			}
		}
		.statusBarHidden(!showsControls)
		.environment(\.colorScheme, .dark)
		.accessibilityAction(.escape, dismiss)
		.task { await load() }
	}

	@ViewBuilder
	private var content: some View {
		if let image {
			ZoomableImage(
				image: image, label: media.filename, dragOffset: $dragOffset,
				onTap: { withAnimation { showsControls.toggle() } }, onDismiss: dismiss
			)
			.ignoresSafeArea()
		} else if let error {
			ContentUnavailableView(
				"Can't show image", systemImage: "photo.badge.exclamationmark", description: Text(error.localizedDescription)
			)
		} else {
			ProgressView()
		}
	}

	private var controls: some View {
		HStack {
			Button("Close", systemImage: "xmark", action: dismiss)
			Spacer()
			ShareMediaButton(media: media)
		}
		.labelStyle(.iconOnly)
		.buttonStyle(.glass)
		.buttonBorderShape(.circle)
		.controlSize(.large)
		.padding(.horizontal)
	}

	private func load() async {
		guard let uri = media.uri else {
			return
		}
		image = session.media.cachedImage(ImageRequest(uri: uri, isEncrypted: media.isEncrypted))
		do {
			image = try await session.media.image(
				ImageRequest(uri: uri, isEncrypted: media.isEncrypted, maxPixelSize: Self.maxPixelSize)
			)
		} catch {
			self.error = error
		}
	}
}

private struct ZoomableImage: UIViewRepresentable {
	let image: LoadedImage
	let label: String
	@Binding var dragOffset: Double
	let onTap: () -> Void
	let onDismiss: () -> Void

	func makeCoordinator() -> Coordinator {
		Coordinator(self)
	}

	func makeUIView(context: Context) -> ZoomView {
		let view = ZoomView()
		let coordinator = context.coordinator
		view.delegate = coordinator
		let tap = UITapGestureRecognizer(target: coordinator, action: #selector(Coordinator.tapped))
		let doubleTap = UITapGestureRecognizer(target: coordinator, action: #selector(Coordinator.doubleTapped))
		doubleTap.numberOfTapsRequired = 2
		tap.require(toFail: doubleTap)
		let pan = UIPanGestureRecognizer(target: coordinator, action: #selector(Coordinator.dragged))
		pan.delegate = coordinator
		[tap, doubleTap, pan].forEach(view.addGestureRecognizer)
		return view
	}

	func updateUIView(_ view: ZoomView, context: Context) {
		context.coordinator.parent = self
		view.imageView.accessibilityLabel = label
		view.show(image)
	}

	@MainActor
	final class Coordinator: NSObject, UIScrollViewDelegate, UIGestureRecognizerDelegate {
		var parent: ZoomableImage

		private static let dismissDistance = 100.0
		private static let dismissVelocity = 800.0

		init(_ parent: ZoomableImage) {
			self.parent = parent
		}

		func viewForZooming(in scrollView: UIScrollView) -> UIView? {
			(scrollView as? ZoomView)?.imageView
		}

		func scrollViewDidZoom(_ scrollView: UIScrollView) {
			(scrollView as? ZoomView)?.centerImage()
		}

		func gestureRecognizerShouldBegin(_ recognizer: UIGestureRecognizer) -> Bool {
			guard let pan = recognizer as? UIPanGestureRecognizer, let view = pan.view as? ZoomView else {
				return true
			}
			let velocity = pan.velocity(in: view)
			return !view.isZoomedIn && abs(velocity.y) > abs(velocity.x)
		}

		@objc
		func tapped() {
			parent.onTap()
		}

		@objc
		func doubleTapped(_ recognizer: UITapGestureRecognizer) {
			(recognizer.view as? ZoomView)?.toggleZoom(at: recognizer)
		}

		@objc
		func dragged(_ recognizer: UIPanGestureRecognizer) {
			guard let view = recognizer.view as? ZoomView else {
				return
			}
			let translation = recognizer.translation(in: view).y
			switch recognizer.state {
			case .began, .changed:
				parent.dragOffset = translation
				view.imageView.transform = CGAffineTransform(translationX: 0, y: translation)
			case .ended where abs(translation) > Self.dismissDistance
				|| abs(recognizer.velocity(in: view).y) > Self.dismissVelocity:
				parent.onDismiss()
			default:
				withAnimation { parent.dragOffset = 0 }
				UIView.animate(withDuration: 0.25) { view.imageView.transform = .identity }
			}
		}
	}

	final class ZoomView: UIScrollView {
		let imageView = AnimatedImageView()
		private var layoutSize = CGSize.zero

		private static let doubleTapScale = 2.5

		var isZoomedIn: Bool { zoomScale > minimumZoomScale + 0.01 }

		init() {
			super.init(frame: .zero)
			maximumZoomScale = 8
			showsHorizontalScrollIndicator = false
			showsVerticalScrollIndicator = false
			contentInsetAdjustmentBehavior = .never
			imageView.contentMode = .scaleAspectFit
			imageView.isAccessibilityElement = true
			imageView.accessibilityTraits = .image
			addSubview(imageView)
		}

		@available(*, unavailable)
		required init?(coder: NSCoder) {
			fatalError("init(coder:) has not been implemented")
		}

		func show(_ image: LoadedImage) {
			imageView.show(image)
			setNeedsLayout()
		}

		override func layoutSubviews() {
			super.layoutSubviews()
			guard layoutSize != bounds.size, let size = imageView.image?.size, size.width > 0, size.height > 0 else {
				return
			}
			layoutSize = bounds.size
			zoomScale = 1
			let scale = min(bounds.width / size.width, bounds.height / size.height)
			imageView.frame = CGRect(x: 0, y: 0, width: size.width * scale, height: size.height * scale)
			contentSize = imageView.frame.size
			centerImage()
		}

		func centerImage() {
			let horizontal = max(0, (bounds.width - contentSize.width) / 2)
			let vertical = max(0, (bounds.height - contentSize.height) / 2)
			contentInset = UIEdgeInsets(top: vertical, left: horizontal, bottom: vertical, right: horizontal)
		}

		func toggleZoom(at recognizer: UITapGestureRecognizer) {
			guard !isZoomedIn else {
				setZoomScale(minimumZoomScale, animated: true)
				return
			}
			let point = recognizer.location(in: imageView)
			let size = CGSize(width: bounds.width / Self.doubleTapScale, height: bounds.height / Self.doubleTapScale)
			zoom(to: CGRect(
				x: point.x - size.width / 2, y: point.y - size.height / 2, width: size.width, height: size.height
			), animated: true)
		}
	}
}
