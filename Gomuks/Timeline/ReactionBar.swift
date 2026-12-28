import GomuksKit
import SwiftUI

/// The row of quick reactions next to a message whose context menu is open.
struct ReactionBar: View {
	enum Edge {
		case top, bottom
	}

	@MainActor @Observable
	final class Model {
		enum Choice: Hashable {
			case emoji(Emoji)
			case more
		}

		let choices: [Choice]
		let selected: Set<String>
		/// The choice under a finger that was moved to the bar without lifting it after opening the menu.
		var highlighted: Choice?
		@ObservationIgnored private let onSelect: (Choice) -> Void
		@ObservationIgnored private var hasSelected = false

		init(emoji: [Emoji], selected: Set<String>, onSelect: @escaping (Choice) -> Void) {
			choices = emoji.map(Choice.emoji) + [.more]
			self.selected = selected
			self.onSelect = onSelect
		}

		func select(_ choice: Choice) {
			guard !hasSelected else {
				return
			}
			hasSelected = true
			onSelect(choice)
		}
	}

	static let height = 52.0
	/// The distance between the bar and the message.
	static let spacing = 8.0
	static let maxWidth = 320.0
	fileprivate static let padding = 6.0

	let model: Model

	var body: some View {
		HStack(spacing: 0) {
			ForEach(model.choices, id: \.self) { choice in
				Button { model.select(choice) } label: {
					icon(choice).frame(maxWidth: .infinity, maxHeight: .infinity)
				}
				.buttonStyle(ReactionBarButtonStyle(isHighlighted: model.highlighted == choice))
			}
		}
		.padding(.horizontal, Self.padding)
		.frame(height: Self.height)
		.glassEffect(.regular.interactive(), in: .capsule)
		.sensoryFeedback(.selection, trigger: model.highlighted) { $1 != nil }
	}

	@ViewBuilder
	private func icon(_ choice: Model.Choice) -> some View {
		switch choice {
		case .emoji(let emoji):
			let isSelected = model.selected.contains(emoji.key)
			EmojiView(emoji: emoji, size: 30)
				.frame(width: 40, height: 40)
				.background(isSelected ? AnyShapeStyle(.tint.opacity(0.3)) : AnyShapeStyle(.clear), in: .circle)
				.accessibilityLabel(emoji.title)
				.accessibilityAddTraits(isSelected ? .isSelected : [])
		case .more:
			Image(systemName: "face.dashed")
				.font(.system(size: 24))
				.foregroundStyle(.secondary)
				.accessibilityLabel("More reactions")
		}
	}
}

private struct ReactionBarButtonStyle: ButtonStyle {
	let isHighlighted: Bool

	func makeBody(configuration: Configuration) -> some View {
		let isActive = isHighlighted || configuration.isPressed
		configuration.label
			.contentShape(.rect)
			.scaleEffect(isActive ? 1.3 : 1)
			.animation(.snappy(duration: 0.15), value: isActive)
	}
}

/// Displays a `ReactionBar` on top of a system context menu, which can't contain custom views.
///
/// The preview of the menu has to include empty space for the bar, so that the system leaves room for it.
@MainActor
final class ReactionBarOverlay {
	private let model: ReactionBar.Model
	private let host: UIHostingController<AnyView>
	private let window: UIWindow
	private var touchObserver: TouchObserver?
	private var touchStart: CGPoint?
	private var isHidden = false

	init(_ model: ReactionBar.Model, session: Session, roomID: String, in window: UIWindow) {
		self.model = model
		self.window = window
		host = UIHostingController(
			rootView: AnyView(
				ReactionBar(model: model)
					.modifier(Themed(roomID: roomID))
					.environment(session)
					.environment(session.client)
			)
		)
		host.safeAreaRegions = []
		host.view.backgroundColor = .clear
		// The touch that opened the menu is cancelled in the timeline, but it's still delivered to the window.
		let touchObserver = TouchObserver { [weak self] in self?.handleTouch($0, at: $1) }
		window.addGestureRecognizer(touchObserver)
		self.touchObserver = touchObserver
	}

	isolated deinit {
		touchObserver.map { window.removeGestureRecognizer($0) }
		host.view.removeFromSuperview()
	}

	/// Shows the bar in the empty space at one end of the preview, which has been created by the given view.
	func show(at edge: ReactionBar.Edge, ofPreview size: CGSize, from source: UIView) async {
		guard let view = host.view else {
			return
		}
		var displayed = previewFrame(size, from: source)
		// The menu is laid out slightly after it starts opening.
		for _ in 0..<20 where displayed == nil && !isHidden {
			try? await Task.sleep(for: .milliseconds(10))
			displayed = previewFrame(size, from: source)
		}
		guard !isHidden else {
			return
		}
		let safeArea = window.bounds.inset(by: window.safeAreaInsets).insetBy(dx: 8, dy: 0)
		let preview = displayed ?? safeArea
		let top = edge == .top ? preview.minY : preview.maxY - ReactionBar.height
		let width = min(ReactionBar.maxWidth, safeArea.width)
		// The ends of long messages can be outside the screen.
		view.frame = CGRect(
			x: max(min(preview.minX, safeArea.maxX - width), safeArea.minX),
			y: max(min(top, safeArea.maxY - ReactionBar.height), safeArea.minY),
			width: width, height: ReactionBar.height
		)
		window.addSubview(view)
		view.alpha = 0
		view.transform = Self.hiddenTransform
		UIView.animate(springDuration: 0.35, bounce: 0.25, options: .allowUserInteraction) {
			view.alpha = 1
			view.transform = .identity
		}
	}

	func hide() {
		isHidden = true
		touchObserver.map { window.removeGestureRecognizer($0) }
		host.view.isUserInteractionEnabled = false
		UIView.animate(withDuration: 0.15) { [host] in
			host.view.alpha = 0
			host.view.transform = Self.hiddenTransform
		} completion: { [host] _ in
			host.view.removeFromSuperview()
		}
	}

	/// Allows choosing a reaction by moving the finger to it without lifting it after opening the menu.
	private func handleTouch(_ phase: UITouch.Phase, at location: CGPoint) {
		let start = touchStart ?? location
		touchStart = start
		// The bar can appear under a finger that isn't moving.
		if model.highlighted != nil || hypot(location.x - start.x, location.y - start.y) > 10 {
			let choice = choice(at: location)
			if model.highlighted != choice {
				model.highlighted = choice
			}
		}
		if phase == .ended || phase == .cancelled {
			if phase == .ended, let choice = model.highlighted {
				model.select(choice)
			}
			model.highlighted = nil
			touchStart = nil
		}
	}

	/// The location is in the coordinates of the window.
	private func choice(at location: CGPoint) -> ReactionBar.Model.Choice? {
		guard let view = host.view, view.superview != nil, !isHidden else {
			return nil
		}
		let content = view.bounds.insetBy(dx: ReactionBar.padding, dy: 0)
		let point = view.convert(location, from: nil)
		guard content.contains(point) else {
			return nil
		}
		let index = Int((point.x - content.minX) / content.width * Double(model.choices.count))
		let isMirrored = view.effectiveUserInterfaceLayoutDirection == .rightToLeft
		return model.choices[isMirrored ? model.choices.count - 1 - index : index]
	}

	/// The system displays a scaled copy of the preview, which can only be recognized by its shape.
	private func previewFrame(_ size: CGSize, from source: UIView) -> CGRect? {
		// The first subview contains the app itself. There are also invisible copies of the preview, which are
		// either directly in the window or outside the screen.
		var queue = window.subviews.dropFirst().reversed()
			.filter { !source.isDescendant(of: $0) }
			.flatMap(\.subviews)
		while !queue.isEmpty {
			let view = queue.removeFirst()
			let frame = view.convert(view.bounds, to: window)
			let scale = frame.width / size.width
			if (0.5...1.1).contains(scale), abs(frame.height - size.height * scale) < 1, frame.intersects(window.bounds) {
				return frame
			}
			queue += view.subviews
		}
		return nil
	}

	private static var hiddenTransform: CGAffineTransform {
		UIAccessibility.isReduceMotionEnabled ? .identity : CGAffineTransform(scaleX: 0.7, y: 0.7)
	}
}

/// Observes one finger at a time without ever recognizing a gesture.
private final class TouchObserver: UIGestureRecognizer {
	/// The location is in the coordinates of the window.
	private let onChange: (UITouch.Phase, CGPoint) -> Void
	private weak var activeTouch: UITouch?

	init(onChange: @escaping (UITouch.Phase, CGPoint) -> Void) {
		self.onChange = onChange
		super.init(target: nil, action: nil)
		cancelsTouchesInView = false
		delaysTouchesEnded = false
	}

	override func canBePrevented(by recognizer: UIGestureRecognizer) -> Bool { false }

	private func handle(_ touches: Set<UITouch>) {
		guard let touch = activeTouch ?? touches.first, touches.contains(touch) else {
			return
		}
		let hasEnded = touch.phase == .ended || touch.phase == .cancelled
		activeTouch = hasEnded ? nil : touch
		onChange(touch.phase, touch.location(in: nil))
	}

	override func touchesBegan(_ touches: Set<UITouch>, with event: UIEvent) { handle(touches) }
	override func touchesMoved(_ touches: Set<UITouch>, with event: UIEvent) { handle(touches) }
	override func touchesEnded(_ touches: Set<UITouch>, with event: UIEvent) { handle(touches) }
	override func touchesCancelled(_ touches: Set<UITouch>, with event: UIEvent) { handle(touches) }
}
