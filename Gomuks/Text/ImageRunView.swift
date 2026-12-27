import GomuksKit
import SwiftUI

/// Displays hundreds of custom emojis much faster than text can.
struct ImageRunView: View {
	let run: ImageRun

	@Environment(Session.self) private var session
	@Environment(\.richTextOptions) private var options
	@ScaledMetric(relativeTo: .body) private var emojiSize = 20.0
	@State private var images = InlineImages()

	private var label: String {
		let names = run.images.map(\.alt).filter { !$0.isEmpty }
		return names.isEmpty ? "\(run.images.count) images" : names.joined(separator: " ")
	}

	var body: some View {
		let height = options.imageHeight(emojiSize: emojiSize)
		let states = Dictionary(run.images.map { ($0.uri, $0) }) { first, _ in first }.mapValues { image in
			images.state(of: image.uri, height: height, in: session.inlineImages)
		}
		ImageLayers(run: run, states: states, height: height)
			.loadImages(run.images.map(\.uri), height: height, into: images)
			.accessibilityElement()
			.accessibilityLabel(label)
			.accessibilityAddTraits(.isImage)
	}
}

private struct ImageLayers: UIViewRepresentable {
	let run: ImageRun
	let states: [ContentURI: InlineImages.State]
	let height: Double

	func makeUIView(context: Context) -> ImageLayerView {
		let view = ImageLayerView()
		view.isUserInteractionEnabled = false
		return view
	}

	func updateUIView(_ view: ImageLayerView, context: Context) {
		view.content = self
	}

	func sizeThatFits(_ proposal: ProposedViewSize, uiView: ImageLayerView, context: Context) -> CGSize? {
		layout(width: proposal.width ?? .infinity).size
	}

	func layout(width: Double) -> ImageRun.Layout {
		run.layout(maxWidth: width, lineHeight: height, spaceWidth: height / 5) { image in
			if case .loaded(let image) = states[image.uri] { image.size.width } else { height }
		}
	}
}

private final class ImageLayerView: UIView {
	var content: ImageLayers? {
		didSet { setNeedsLayout() }
	}
	private var imageLayers: [CALayer] = []

	override init(frame: CGRect) {
		super.init(frame: frame)
		registerForTraitChanges([UITraitUserInterfaceStyle.self]) { (view: Self, _) in view.setNeedsLayout() }
	}

	required init?(coder: NSCoder) { fatalError("init(coder:) is not supported") }

	override func layoutSubviews() {
		super.layoutSubviews()
		guard let content else {
			return
		}
		CATransaction.begin()
		CATransaction.setDisableActions(true)
		defer { CATransaction.commit() }
		let frames = content.layout(width: bounds.width).frames
		while imageLayers.count > frames.count {
			imageLayers.removeLast().removeFromSuperlayer()
		}
		while imageLayers.count < frames.count {
			let imageLayer = CALayer()
			imageLayer.contentsGravity = .resizeAspect
			layer.addSublayer(imageLayer)
			imageLayers.append(imageLayer)
		}
		let failedColor = UIColor.secondarySystemFill.resolvedColor(with: traitCollection).cgColor
		for (index, image) in content.run.images.enumerated() {
			let imageLayer = imageLayers[index]
			imageLayer.frame = frames[index]
			switch content.states[image.uri] {
			case .loaded(let image):
				imageLayer.contents = image.cgImage
				imageLayer.backgroundColor = nil
			case .failed:
				imageLayer.contents = nil
				imageLayer.backgroundColor = failedColor
			case .loading, nil:
				imageLayer.contents = nil
				imageLayer.backgroundColor = nil
			}
		}
	}
}
