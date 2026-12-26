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

	/// Where the system would place the center of the preview to fit the given menu between it and the bottom of the window.
	///
	/// This needs to match the layout of the system: if it moves the preview any further, it does that with a separate
	/// animation, and the two don't look smooth together.
	func center(above menu: UIMenu) -> Double {
		let margin = 16.0
		let safeArea = window.bounds.inset(by: window.safeAreaInsets).insetBy(dx: margin, dy: margin)
		let height = size.height * min(safeArea.width / size.width, 1)
		let menuHeight = min(estimatedHeight(of: menu), window.bounds.height * 0.6)
		let lowest = safeArea.maxY - menuHeight - margin - height / 2
		// Menus are placed above previews whose center is in the lower half of the window.
		return max(min(lowest, window.bounds.midY - 20), safeArea.minY + height / 2)
	}

	/// The height of a menu with a title and inline sections, as there's no API for measuring it.
	private func estimatedHeight(of menu: UIMenu) -> Double {
		let traits = window.traitCollection
		let metrics = UIFontMetrics(forTextStyle: .body)
		func scaled(_ value: Double) -> Double { metrics.scaledValue(for: value, compatibleWith: traits) }
		let font = UIFont.preferredFont(forTextStyle: .body, compatibleWith: traits)
		let hasIcons = !traits.preferredContentSizeCategory.isAccessibilityCategory
		let textWidth = hasIcons ? 161.0 : window.bounds.width - 80
		let sections = menu.children.compactMap { ($0 as? UIMenu)?.children }.filter { !$0.isEmpty }
		let rows = sections.joined().map { row in
			let bounds = (row.title as NSString).boundingRect(
				with: CGSize(width: textWidth, height: .infinity), options: .usesLineFragmentOrigin,
				attributes: [.font: font], context: nil
			)
			return bounds.height + scaled(21.7)
		}
		return rows.reduce(0, +) + scaled(60.3) + scaled(21) * Double(sections.count - 1)
	}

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
		// While the menu is opening, the system displays a copy that follows the actual preview and menu. Moving both
		// would move the copy twice. The container of the actual ones also has an effect view for dimming the background.
		let copies = Set(containers).filter { !$0.subviews.contains { $0 is UIVisualEffectView } }
		for view in copies.flatMap(\.subviews) {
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
