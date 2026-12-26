import Observation
import SwiftUI

/// The state of the swipe-to-reply gesture on a single row.
@MainActor @Observable
final class ReplySwipe {
	private(set) var distance = 0.0
	private(set) var isTriggered = false

	private static let threshold = 56.0
	private static let resistance = 0.25

	fileprivate var progress: Double { min(distance / Self.threshold, 1) }

	func update(translation: Double) {
		let translation = max(-translation, 0)
		distance = min(translation, Self.threshold) + max(translation - Self.threshold, 0) * Self.resistance
		isTriggered = translation >= Self.threshold
	}

	func reset(animated: Bool) {
		withAnimation(animated ? .snappy : nil) {
			distance = 0
			isTriggered = false
		}
	}
}

struct ReplySwipeEffect: ViewModifier {
	let swipe: ReplySwipe?

	func body(content: Content) -> some View {
		content
			.offset(x: -(swipe?.distance ?? 0))
			.overlay(alignment: .trailing) {
				if let swipe, swipe.distance > 0 {
					Image(systemName: "arrowshape.turn.up.left.fill")
						.foregroundStyle(swipe.isTriggered ? AnyShapeStyle(.tint) : AnyShapeStyle(.secondary))
						.scaleEffect(0.5 + swipe.progress / 2)
						.opacity(swipe.progress)
						.padding(.trailing, 8)
						.accessibilityHidden(true)
				}
			}
			.sensoryFeedback(.impact, trigger: swipe?.isTriggered ?? false) { _, isTriggered in isTriggered }
	}
}
