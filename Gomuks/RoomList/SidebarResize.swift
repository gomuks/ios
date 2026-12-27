import SwiftUI

/// Animates the other columns of a split view when the width of the sidebar changes.
///
/// SwiftUI doesn't animate the widths of columns, and animating the layout with UIKit makes text move while it wraps to
/// the new width. The layout changes instantly instead, and the columns slide from their old places without being resized.
@MainActor
struct SidebarResize {
	private static let duration = 0.35
	private static let fadeDuration = 0.15
	private static let sidebarKey = "sidebar-width"

	private let splitView: UISplitViewController
	private let sidebar: UIView
	private let content: UIView
	private let detail: UIView
	private let oldWidth: Double
	private let oldSidebar: UIView?
	private let oldContent: UIView?
	private let oldDetail: UIView?

	static func perform(_ change: () -> Void) {
		let resize = UIAccessibility.isReduceMotionEnabled ? nil : SidebarResize()
		change()
		resize?.animate()
	}

	private init?() {
		let windows = UIApplication.shared.connectedScenes.compactMap { ($0 as? UIWindowScene)?.keyWindow }
		guard let splitView = windows.lazy.compactMap({ $0.rootViewController.flatMap(Self.splitView) }).first,
			let sidebar = splitView.viewController(for: .primary)?.viewIfLoaded?.superview,
			let content = splitView.viewController(for: .supplementary)?.viewIfLoaded?.superview,
			let detail = splitView.viewController(for: .secondary)?.viewIfLoaded?.superview,
			sidebar.superview != nil, sidebar.superview === detail.superview else { return nil }
		self.splitView = splitView
		self.sidebar = sidebar
		self.content = content
		self.detail = detail
		oldWidth = sidebar.frame.width
		oldSidebar = sidebar.snapshotView(afterScreenUpdates: false)
		oldContent = content.snapshotView(afterScreenUpdates: false)
		oldDetail = detail.snapshotView(afterScreenUpdates: false)
	}

	private static func splitView(in controller: UIViewController) -> UISplitViewController? {
		controller as? UISplitViewController ?? controller.children.lazy.compactMap(splitView).first
	}

	private func animate() {
		UIView.performWithoutAnimation { splitView.view.window?.layoutIfNeeded() }
		let shift = oldWidth - sidebar.frame.width
		guard shift != 0, let container = sidebar.superview else { return }
		for view in container.subviews where view !== sidebar && view.frame.width < container.bounds.width {
			view.layer.add(Self.slide("position.x", by: shift), forKey: nil)
		}

		let isCollapsing = shift > 0
		if isCollapsing, let oldContent {
			// The room list extends below the sidebar, but only as far as its new width.
			oldContent.frame.origin.x = -shift
			content.insertSubview(oldContent, at: 0)
			DispatchQueue.main.asyncAfter(deadline: .now() + 2 * Self.duration) { oldContent.removeFromSuperview() }
		}
		if let oldDetail {
			detail.addSubview(oldDetail)
			// The old content is wide enough to fill the screen until the end when the detail column gets narrower.
			Self.fadeOut(oldDetail, after: isCollapsing ? 0 : Self.duration - Self.fadeDuration)
		}
		if let oldSidebar {
			let clip = UIView(frame: sidebar.frame)
			clip.isUserInteractionEnabled = false
			clip.clipsToBounds = true
			clip.layer.anchorPoint = .zero
			clip.layer.position = sidebar.frame.origin
			clip.addSubview(oldSidebar)
			container.insertSubview(clip, aboveSubview: sidebar)
			clip.layer.add(Self.slide("bounds.size.width", by: shift), forKey: nil)
			Self.fadeOut(clip, after: 0)
		}
		// A mask layer wouldn't affect the blurred background.
		sidebar.clipsToBounds = true
		CATransaction.begin()
		CATransaction.setCompletionBlock { [sidebar] in
			if sidebar.layer.animation(forKey: Self.sidebarKey) == nil {
				sidebar.clipsToBounds = false
			}
		}
		sidebar.layer.add(Self.slide("bounds.size.width", by: shift), forKey: Self.sidebarKey)
		sidebar.layer.add(Self.slide("position.x", by: shift / 2), forKey: nil)
		CATransaction.commit()
	}

	private static func fadeOut(_ view: UIView, after delay: Double) {
		UIView.animate(withDuration: fadeDuration, delay: delay) {
			view.alpha = 0
		} completion: { _ in
			view.removeFromSuperview()
		}
	}

	private static func slide(_ keyPath: String, by distance: Double) -> CAAnimation {
		let animation = CASpringAnimation(perceptualDuration: duration, bounce: 0)
		animation.keyPath = keyPath
		animation.isAdditive = true
		animation.fromValue = distance
		animation.toValue = 0
		animation.duration = animation.settlingDuration
		return animation
	}
}
