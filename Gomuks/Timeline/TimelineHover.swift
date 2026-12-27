import GomuksKit
import UIKit

/// Highlights the message under the pointer and shows buttons for the most common actions next to it.
///
/// There's only one set of buttons that's moved between messages, as they extend outside the cell of the message.
@MainActor
final class TimelineHover: NSObject {
	/// All frames are in the coordinates of the container.
	struct Target {
		let id: EventRowID
		let row: CGRect
		let visibleArea: CGRect
		/// Whether the message is on the trailing side, where the buttons would be on top of it.
		let isMirrored: Bool
		let menu: EventMenu
	}

	private let container: UIView
	private let targetAtLocation: (CGPoint) -> Target?
	private let targetForID: (EventRowID) -> Target?
	private let highlight = UIView()
	private let toolbar = UIVisualEffectView(effect: UIGlassEffect())
	private let stack = UIStackView()
	private var location: CGPoint?
	private var displayedID: EventRowID?
	private var isMenuOpen = false
	private var hideTask: Task<Void, Never>?

	private static let quickReactionCount = 3
	private static let buttonSize = CGSize(width: 34, height: 32)
	/// How far above the message the buttons extend.
	private static let overlap = 22.0
	private static let margin = 16.0

	/// The highlight is displayed behind the existing subviews of the container.
	init(
		in container: UIView, targetAtLocation: @escaping (CGPoint) -> Target?,
		targetForID: @escaping (EventRowID) -> Target?
	) {
		self.container = container
		self.targetAtLocation = targetAtLocation
		self.targetForID = targetForID
		super.init()
		highlight.backgroundColor = .quaternarySystemFill
		highlight.layer.cornerRadius = 10
		highlight.layer.cornerCurve = .continuous
		highlight.isUserInteractionEnabled = false
		container.insertSubview(highlight, at: 0)
		toolbar.cornerConfiguration = .capsule()
		toolbar.accessibilityIdentifier = "hover-actions"
		stack.distribution = .fillEqually
		toolbar.contentView.addSubview(stack)
		container.addSubview(toolbar)
		container.addGestureRecognizer(UIHoverGestureRecognizer(target: self, action: #selector(handleHover)))
		hide()
	}

	@objc
	private func handleHover(_ recognizer: UIHoverGestureRecognizer) {
		switch recognizer.state {
		case .began, .changed:
			location = recognizer.location(in: container)
		default:
			location = nil
		}
		refresh()
	}

	/// Must be called whenever messages may have moved. Reloading also updates the buttons of the current message.
	func refresh(reload: Bool = false) {
		guard !isMenuOpen else {
			return
		}
		// The buttons are partially on top of other messages, so they stay with the same one while the pointer is on them.
		if let location, toolbar.frame.contains(location), let target = displayedID.flatMap(targetForID) {
			if reload, !stack.arrangedSubviews.contains(where: { ($0 as? UIControl)?.isTracking == true }) {
				show(target.menu)
			}
			move(to: target)
			if toolbar.frame.contains(location) {
				cancelHiding()
				return
			}
		}
		guard let target = location.flatMap(targetAtLocation) else {
			hideAfterDelay()
			return
		}
		cancelHiding()
		if reload || displayedID != target.id {
			displayedID = target.id
			show(target.menu)
		}
		move(to: target)
	}

	/// The gesture can end and start again, or go through an empty area, when the pointer moves to the buttons quickly.
	/// Hiding them immediately would then display the buttons of the message underneath instead.
	private func hideAfterDelay() {
		guard let target = displayedID.flatMap(targetForID) else {
			hide()
			return
		}
		move(to: target)
		guard hideTask == nil else {
			return
		}
		hideTask = Task {
			try? await Task.sleep(for: .milliseconds(300))
			guard !Task.isCancelled else {
				return
			}
			hideTask = nil
			if !isMenuOpen {
				hide()
			}
		}
	}

	private func cancelHiding() {
		hideTask?.cancel()
		hideTask = nil
	}

	private func hide() {
		cancelHiding()
		displayedID = nil
		highlight.isHidden = true
		toolbar.isHidden = true
	}

	private func move(to target: Target) {
		let size = CGSize(
			width: Self.buttonSize.width * Double(stack.arrangedSubviews.count) + 8, height: Self.buttonSize.height
		)
		let area = target.visibleArea
		let isLeading = target.isMirrored != (container.effectiveUserInterfaceLayoutDirection == .rightToLeft)
		toolbar.frame = CGRect(
			x: isLeading ? area.minX + Self.margin : area.maxX - Self.margin - size.width,
			y: max(min(target.row.minY - Self.overlap, area.maxY - size.height), area.minY),
			width: size.width, height: size.height
		)
		stack.frame = CGRect(origin: .zero, size: size).insetBy(dx: 4, dy: 0)
		highlight.frame = target.row.insetBy(dx: 6, dy: 0)
		highlight.isHidden = false
		toolbar.isHidden = false
	}

	private func show(_ menu: EventMenu) {
		stack.arrangedSubviews.forEach { $0.removeFromSuperview() }
		for (emoji, isSelected) in menu.quickReactions(count: Self.quickReactionCount) {
			let button = button(isSelected ? "Remove \(emoji.title)" : "React with \(emoji.title)") { configuration in
				configuration.attributedTitle = AttributedString(
					emoji.key, attributes: AttributeContainer([.font: UIFont.systemFont(ofSize: 17)])
				)
				configuration.background.backgroundColor = isSelected ? .tintColor.withAlphaComponent(0.3) : .clear
			}
			button.addAction(UIAction { _ in menu.toggleReaction(emoji) }, for: .primaryActionTriggered)
			stack.addArrangedSubview(button)
		}
		for action in menu.hoverActions() {
			let button = button(action.title) { $0.image = action.image }
			button.addAction(action, for: .primaryActionTriggered)
			stack.addArrangedSubview(button)
		}
		let more = button("More") { $0.image = UIImage(systemName: "ellipsis") }
		more.menu = UIMenu(children: [UIDeferredMenuElement.uncached { $0(menu.build().children) }])
		more.showsMenuAsPrimaryAction = true
		more.preferredMenuElementOrder = .fixed
		more.onMenuChange = { [weak self] isOpen in
			self?.isMenuOpen = isOpen
			self?.refresh()
		}
		stack.addArrangedSubview(more)
	}

	private func button(_ title: String, configure: (inout UIButton.Configuration) -> Void) -> HoverButton {
		var configuration = UIButton.Configuration.plain()
		configuration.contentInsets = .zero
		configuration.cornerStyle = .capsule
		configuration.baseForegroundColor = .label
		configuration.preferredSymbolConfigurationForImage = UIImage.SymbolConfiguration(pointSize: 14, weight: .medium)
		configure(&configuration)
		let button = HoverButton(configuration: configuration)
		button.accessibilityLabel = title
		button.toolTip = title
		return button
	}
}

private final class HoverButton: UIButton {
	var onMenuChange: (Bool) -> Void = { _ in }

	override func contextMenuInteraction(
		_ interaction: UIContextMenuInteraction, willDisplayMenuFor configuration: UIContextMenuConfiguration,
		animator: (any UIContextMenuInteractionAnimating)?
	) {
		super.contextMenuInteraction(interaction, willDisplayMenuFor: configuration, animator: animator)
		onMenuChange(true)
	}

	override func contextMenuInteraction(
		_ interaction: UIContextMenuInteraction, willEndFor configuration: UIContextMenuConfiguration,
		animator: (any UIContextMenuInteractionAnimating)?
	) {
		super.contextMenuInteraction(interaction, willEndFor: configuration, animator: animator)
		onMenuChange(false)
	}
}
