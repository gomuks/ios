import SwiftUI

/// Shimmering dust that covers hidden content.
struct SpoilerEffect: UIViewRepresentable {
	enum Style {
		case text, media
	}

	let style: Style
	@Environment(\.accessibilityReduceMotion) private var reduceMotion

	func makeUIView(context: Context) -> SpoilerEffectView {
		SpoilerEffectView(style: style)
	}

	func updateUIView(_ view: SpoilerEffectView, context: Context) {
		view.isMoving = !reduceMotion
	}
}

/// Core Animation renders the particles outside the app's process, so they don't affect scrolling performance.
final class SpoilerEffectView: UIView {
	private let style: SpoilerEffect.Style
	private var emitterSize = CGSize.zero

	var isMoving = true {
		didSet {
			if isMoving != oldValue {
				updateEmitter()
			}
		}
	}

	override static var layerClass: AnyClass { CAEmitterLayer.self }

	private static let particle = UIGraphicsImageRenderer(size: CGSize(width: 4, height: 4)).image { context in
		UIColor.white.setFill()
		context.cgContext.fillEllipse(in: CGRect(x: 0, y: 0, width: 4, height: 4))
	}.cgImage

	init(style: SpoilerEffect.Style) {
		self.style = style
		super.init(frame: .zero)
		clipsToBounds = true
		isUserInteractionEnabled = false
		registerForTraitChanges([UITraitUserInterfaceStyle.self]) { (view: Self, _) in view.updateEmitter() }
	}

	@available(*, unavailable)
	required init?(coder: NSCoder) {
		fatalError("init(coder:) has not been implemented")
	}

	override func layoutSubviews() {
		super.layoutSubviews()
		if emitterSize != bounds.size {
			emitterSize = bounds.size
			updateEmitter()
		}
	}

	private func updateEmitter() {
		guard let emitter = layer as? CAEmitterLayer else {
			return
		}
		emitter.emitterShape = .rectangle
		emitter.emitterMode = .surface
		emitter.emitterPosition = CGPoint(x: bounds.midX, y: bounds.midY)
		emitter.emitterSize = bounds.size
		emitter.emitterCells = [makeCell()]
	}

	private func makeCell() -> CAEmitterCell {
		let area = Double(bounds.width * bounds.height)
		let color: UIColor = style == .text ? .label : .white
		let cell = CAEmitterCell()
		cell.contents = Self.particle
		cell.contentsScale = UITraitCollection.current.displayScale
		cell.color = color.resolvedColor(with: traitCollection).cgColor
		cell.lifetime = 1.2
		cell.lifetimeRange = 0.6
		cell.birthRate = Float(style == .text ? area * 0.3 : min(area * 0.07, 8000))
		cell.scale = style == .text ? 0.22 : 0.3
		cell.scaleRange = 0.12
		cell.alphaRange = 0.6
		cell.alphaSpeed = -0.6
		cell.emissionRange = .pi * 2
		cell.velocity = isMoving ? 8 : 0
		cell.velocityRange = isMoving ? 8 : 0
		return cell
	}
}
