import UIKit

/// The preview of an open system context menu.
@MainActor
struct MenuPreview {
	let size: CGSize
	/// The view that the preview was created in.
	let source: UIView
	let window: UIWindow
	/// The vertical center of the preview in the window before the menu was opened.
	let originalCenter: Double

	/// The views that the system uses to display the preview at different stages of the opening animation.
	///
	/// They contain scaled copies of the preview, which can only be recognized by their shape.
	var displayedViews: [UIView] {
		// There are also invisible copies of the preview, which are either directly in the window or outside the screen.
		var queue = window.subviews.reversed()
			.filter { !source.isDescendant(of: $0) }
			.flatMap(\.subviews)
		var result: [UIView] = []
		while !queue.isEmpty {
			let view = queue.removeFirst()
			let frame = view.convert(view.bounds, to: window)
			let scale = frame.width / size.width
			if (0.5...1.1).contains(scale), abs(frame.height - size.height * scale) < 1, frame.intersects(window.bounds) {
				result.append(view)
			} else {
				queue += view.subviews
			}
		}
		return result
	}

	/// Slides the preview and the menu from the given distance below the positions chosen by the system.
	func slide(from distance: Double) {
		let containers = displayedViews.compactMap { view in
			window.subviews.first { view.isDescendant(of: $0) }
		}
		// The effect view dims everything behind the menu.
		for view in Set(containers).flatMap(\.subviews) where !(view is UIVisualEffectView) {
			Self.slide(view, from: distance)
		}
	}

	/// Makes a view start from the given distance below its actual position, without affecting other animations of it.
	static func slide(_ view: UIView, from distance: Double) {
		guard distance != 0, !UIAccessibility.isReduceMotionEnabled else {
			return
		}
		let animation = CASpringAnimation(perceptualDuration: 0.4, bounce: 0.1)
		animation.keyPath = "position.y"
		animation.fromValue = distance
		animation.toValue = 0
		animation.isAdditive = true
		animation.duration = animation.settlingDuration
		view.layer.add(animation, forKey: "menuSlide")
	}
}
