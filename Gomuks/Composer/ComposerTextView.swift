import SwiftUI
import UniformTypeIdentifiers

/// A growing text field that also accepts pasted images and videos, which SwiftUI's own text field doesn't support.
struct ComposerTextView: UIViewRepresentable {
	@Binding var text: String
	@Binding var isFocused: Bool
	let placeholder: String
	let anchors: ComposerAnchors
	let onSubmit: () -> Void
	let onPaste: (NSItemProvider) -> Void

	private static let maxLines = 8.0

	func makeCoordinator() -> Coordinator {
		Coordinator(self)
	}

	func makeUIView(context: Context) -> PastingTextView {
		let view = PastingTextView()
		view.delegate = context.coordinator
		view.font = .preferredFont(forTextStyle: .body)
		view.adjustsFontForContentSizeCategory = true
		view.backgroundColor = .clear
		view.textContainer.lineFragmentPadding = 0
		view.textContainerInset = UIEdgeInsets(top: 11, left: 16, bottom: 11, right: 4)
		view.showsVerticalScrollIndicator = false
		view.keyboardDismissMode = .interactive
		view.alwaysBounceVertical = true
		view.accessibilityIdentifier = "composer"
		return view
	}

	func updateUIView(_ view: PastingTextView, context: Context) {
		context.coordinator.parent = self
		anchors.textView = view
		view.onSubmit = onSubmit
		view.onPasteMedia = onPaste
		view.placeholder = placeholder
		if view.text != text {
			view.text = text
			if text.isEmpty {
				view.fadeInPlaceholder()
			}
		}
		view.updatePlaceholder()
		context.coordinator.setFocused(isFocused, view)
	}

	func sizeThatFits(_ proposal: ProposedViewSize, uiView view: PastingTextView, context: Context) -> CGSize? {
		guard let width = proposal.width, width.isFinite, width > 0, let font = view.font else {
			return nil
		}
		let insets = view.textContainerInset.top + view.textContainerInset.bottom
		let maxHeight = font.lineHeight * Self.maxLines + insets
		let height = view.sizeThatFits(CGSize(width: width, height: .greatestFiniteMagnitude)).height
		return CGSize(width: width, height: min(height, maxHeight).rounded(.up))
	}

	@MainActor
	final class Coordinator: NSObject, UITextViewDelegate {
		var parent: ComposerTextView
		private var isFocused = false

		init(_ parent: ComposerTextView) {
			self.parent = parent
		}

		func setFocused(_ focused: Bool, _ view: UITextView) {
			guard focused != isFocused else {
				return
			}
			isFocused = focused
			// The view may not be in a window yet, and the first responder can't be changed during a view update.
			Task {
				if isFocused {
					view.becomeFirstResponder()
				} else {
					view.resignFirstResponder()
				}
			}
		}

		func textViewDidChange(_ view: UITextView) {
			parent.text = view.text
			(view as? PastingTextView)?.updatePlaceholder()
		}

		/// Bouncing is only enabled for closing the keyboard by swiping down, so text that fits shouldn't move.
		func scrollViewDidScroll(_ view: UIScrollView) {
			if view.contentSize.height <= view.bounds.height, view.contentOffset.y != 0 {
				view.contentOffset.y = 0
			}
		}

		func textViewDidBeginEditing(_ view: UITextView) {
			isFocused = true
			parent.isFocused = true
		}

		func textViewDidEndEditing(_ view: UITextView) {
			isFocused = false
			parent.isFocused = false
		}
	}
}

final class PastingTextView: UITextView {
	var onSubmit: () -> Void = {}
	var onPasteMedia: (NSItemProvider) -> Void = { _ in }
	private let placeholderLabel = UILabel()

	var placeholder: String {
		get { placeholderLabel.text ?? "" }
		set {
			placeholderLabel.text = newValue
			accessibilityLabel = newValue
		}
	}

	init() {
		super.init(frame: .zero, textContainer: nil)
		placeholderLabel.font = .preferredFont(forTextStyle: .body)
		placeholderLabel.adjustsFontForContentSizeCategory = true
		placeholderLabel.textColor = .placeholderText
		placeholderLabel.isAccessibilityElement = false
		addSubview(placeholderLabel)
	}

	@available(*, unavailable)
	required init?(coder: NSCoder) {
		fatalError("init(coder:) has not been implemented")
	}

	/// Keeps the placeholder from overlapping with a sent message that's still moving out of the composer.
	func fadeInPlaceholder() {
		UIView.performWithoutAnimation { placeholderLabel.alpha = 0 }
		UIView.animate(withDuration: 0.2, delay: 0.1) { self.placeholderLabel.alpha = 1 }
	}

	func updatePlaceholder() {
		placeholderLabel.isHidden = !text.isEmpty
	}

	override func layoutSubviews() {
		super.layoutSubviews()
		let insets = textContainerInset
		placeholderLabel.frame = CGRect(
			x: insets.left, y: insets.top, width: bounds.width - insets.left - insets.right,
			height: placeholderLabel.intrinsicContentSize.height
		)
	}

	override var keyCommands: [UIKeyCommand]? {
		let submit = UIKeyCommand(title: "Send", action: #selector(submit), input: "\r", modifierFlags: .command)
		submit.wantsPriorityOverSystemBehavior = true
		return (super.keyCommands ?? []) + [submit]
	}

	@objc
	private func submit() {
		onSubmit()
	}

	override func canPerformAction(_ action: Selector, withSender sender: Any?) -> Bool {
		if action == #selector(paste(_:)), isEditable, UIPasteboard.general.hasImages {
			return true
		}
		return super.canPerformAction(action, withSender: sender)
	}

	override func paste(_ sender: Any?) {
		if let provider = UIPasteboard.general.itemProviders.first(where: { $0.mediaType != nil }) {
			onPasteMedia(provider)
		} else {
			super.paste(sender)
		}
	}
}
