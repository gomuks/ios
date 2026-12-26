import GomuksKit
import SwiftUI

/// Parts of the composer whose content moves into the timeline when sending a message.
@MainActor
final class ComposerAnchors {
	weak var textView: UITextView?
	/// In the coordinates of the window.
	var thumbnailFrame = CGRect.zero
}

/// The transition of a message from the composer to its place in the timeline.
///
/// The row of the message is moved to where the text was in the composer and animated to its final position from there.
/// It's behind the composer at first, so copies of the text and thumbnail are moved along with it on top of everything.
@MainActor
final class MessageFlight {
	private struct Part {
		let image: UIImage
		/// Everything is in the coordinates of the window.
		let frame: CGRect
	}

	let itemID: EventRowID
	private var text: (part: Part, origin: CGPoint)?
	private var thumbnail: Part?

	/// Has to be created before clearing the composer. Returns nil if there's nothing to move.
	init?(itemID: EventRowID, from anchors: ComposerAnchors, image: UIImage?) {
		guard !UIAccessibility.isReduceMotionEnabled else {
			return nil
		}
		self.itemID = itemID
		if let textView = anchors.textView, textView.window != nil, textView.hasText {
			let inset = textView.textContainerInset
			let part = Part(image: Self.drawText(of: textView), frame: textView.convert(textView.bounds, to: nil))
			text = (part, textView.convert(CGPoint(x: inset.left, y: inset.top), to: nil))
		}
		if let image {
			thumbnail = Part(image: image, frame: anchors.thumbnailFrame)
		}
		if text == nil, thumbnail == nil {
			return nil
		}
	}

	/// Draws only the text, as a snapshot of the view would include the cursor, selection and spelling errors.
	private static func drawText(of textView: UITextView) -> UIImage {
		UIGraphicsImageRenderer(bounds: textView.bounds).image { context in
			textView.traitCollection.performAsCurrent {
				guard let layoutManager = textView.textLayoutManager else {
					return
				}
				let inset = textView.textContainerInset
				let start = layoutManager.documentRange.location
				layoutManager.enumerateTextLayoutFragments(from: start, options: .ensuresLayout) { fragment in
					let origin = fragment.layoutFragmentFrame.origin
					fragment.draw(at: CGPoint(x: origin.x + inset.left, y: origin.y + inset.top), in: context.cgContext)
					return true
				}
			}
		}
	}

	/// Starts moving the message.
	///
	/// - Parameters:
	///   - row: The view to move, which has already been laid out in its final position.
	///   - scrollDistance: How far the timeline will move down on the screen during the animation.
	func start(row: UIView, scrollDistance: Double) {
		guard let window = row.window else {
			return
		}
		let anchors = FlightAnchor.views(in: row)
		func target(_ kind: FlightAnchor.Kind) -> CGRect? {
			anchors[kind].map { $0.convert($0.bounds, to: nil) }
		}
		let textTarget = target(.text)
		let mediaTarget = target(.media)
		let distance: CGPoint
		if let text, let textTarget {
			distance = CGPoint(x: text.origin.x - textTarget.minX, y: text.origin.y - textTarget.minY)
		} else if let thumbnail, let mediaTarget {
			distance = CGPoint(x: 0, y: thumbnail.frame.maxY - mediaTarget.maxY)
		} else {
			return
		}

		UIView.performWithoutAnimation {
			// The timeline is flipped, so the vertical direction is too.
			row.transform = CGAffineTransform(translationX: distance.x, y: -(distance.y + scrollDistance))
			row.alpha = 0
		}
		Self.move { row.transform = .identity }
		// Media is much larger in the timeline than in the composer, so it would cover the previous messages at first.
		let delay = mediaTarget == nil ? 0 : thumbnail == nil ? 0.15 : 0.25
		let duration = mediaTarget == nil ? 0.15 : 0.1
		UIView.animate(withDuration: duration, delay: delay) { row.alpha = 1 }

		if let thumbnail, let mediaTarget {
			let view = Self.overlay(thumbnail, in: window)
			view.contentMode = .scaleAspectFill
			view.clipsToBounds = true
			view.layer.cornerRadius = 8
			view.layer.cornerCurve = .continuous
			Self.move {
				view.frame = mediaTarget
				view.layer.cornerRadius = 12
			} completion: {
				UIView.animate(withDuration: 0.15) { view.alpha = 0 } completion: { _ in view.removeFromSuperview() }
			}
		}
		if let text {
			let view = Self.overlay(text.part, in: window)
			Self.move {
				view.frame = view.frame.offsetBy(dx: -distance.x, dy: -distance.y)
			} completion: {
				view.removeFromSuperview()
			}
			UIView.animate(withDuration: duration, delay: delay) { view.alpha = 0 }
		}
	}

	private static func overlay(_ part: Part, in window: UIWindow) -> UIImageView {
		let view = UIImageView(image: part.image)
		UIView.performWithoutAnimation {
			view.frame = part.frame
			window.addSubview(view)
		}
		return view
	}

	/// Uses the same animation as the composer and timeline, so that their movements add up to a straight line.
	private static func move(_ animations: @escaping () -> Void, completion: @escaping () -> Void = {}) {
		UIView.animate(
			springDuration: Animation.keyboardDuration, bounce: 0, options: .allowUserInteraction, animations: animations
		) { _ in completion() }
	}
}

/// An invisible view for finding out where SwiftUI has placed something.
struct FlightAnchor: UIViewRepresentable {
	enum Kind {
		case text, media
	}

	final class AnchorView: UIView {
		let kind: Kind

		init(kind: Kind) {
			self.kind = kind
			super.init(frame: .zero)
			isUserInteractionEnabled = false
		}

		@available(*, unavailable)
		required init?(coder: NSCoder) {
			fatalError("init(coder:) has not been implemented")
		}
	}

	let kind: Kind

	func makeUIView(context: Context) -> AnchorView { AnchorView(kind: kind) }
	func updateUIView(_ view: AnchorView, context: Context) {}

	static func views(in view: UIView) -> [Kind: UIView] {
		if let anchor = view as? AnchorView {
			return [anchor.kind: anchor]
		}
		return view.subviews.reduce(into: [:]) { $0.merge(views(in: $1)) { first, _ in first } }
	}
}

extension View {
	/// Marks a part of the message as the destination of the same part in the composer.
	func flightAnchor(_ kind: FlightAnchor.Kind, for event: Event) -> some View {
		background {
			if event.isPlaceholder {
				FlightAnchor(kind: kind)
			}
		}
	}
}
