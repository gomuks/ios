import GomuksKit
import SwiftUI
import UniformTypeIdentifiers

struct ComposerTextActions {
	let submit: () -> Void
	let paste: (NSItemProvider) -> Void
	let drop: (NSItemProvider) -> Void
	let canDrop: () -> Bool
	/// These return nil if there's nothing to do.
	let acceptSuggestion: () -> (() -> Void)?
	let cancel: () -> (() -> Void)?
	let editLast: () -> Void
}

/// A growing text field that also accepts pasted images and videos, which SwiftUI's own text field doesn't support.
struct ComposerTextView: UIViewRepresentable {
	@Binding var text: String
	@Binding var isFocused: Bool
	let placeholder: String
	let anchors: ComposerAnchors
	/// Whether the return key sends the message instead of adding a new line.
	let sendsOnReturn: Bool
	let actions: ComposerTextActions

	private static let maxLines = 8.0

	func makeCoordinator() -> Coordinator {
		Coordinator(self)
	}

	func makeUIView(context: Context) -> PastingTextView {
		let view = PastingTextView()
		view.delegate = context.coordinator
		view.textDropDelegate = context.coordinator
		view.font = .preferredFont(forTextStyle: .body)
		view.adjustsFontForContentSizeCategory = true
		view.backgroundColor = .clear
		view.textContainer.lineFragmentPadding = 0
		view.textContainerInset = UIEdgeInsets(top: 11, left: 16, bottom: 11, right: 4)
		view.showsVerticalScrollIndicator = false
		view.keyboardDismissMode = Platform.isMac ? .none : .interactive
		view.alwaysBounceVertical = true
		view.accessibilityIdentifier = "composer"
		return view
	}

	func updateUIView(_ view: PastingTextView, context: Context) {
		context.coordinator.parent = self
		anchors.textView = view
		view.tintColor = UIColor(context.environment.theme.accent)
		view.actions = actions
		let returnKeyType: UIReturnKeyType = sendsOnReturn ? .send : .default
		if view.returnKeyType != returnKeyType {
			view.returnKeyType = returnKeyType
			view.reloadInputViews()
		}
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
	final class Coordinator: NSObject, UITextViewDelegate, UITextDropDelegate {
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

		/// Input methods don't insert a line break when return is used for confirming the text being composed.
		func textView(
			_ view: UITextView, shouldChangeTextInRanges ranges: [NSValue], replacementText text: String
		) -> Bool {
			guard text == "\n", parent.sendsOnReturn, (view as? PastingTextView)?.isInsertingNewline != true else {
				return true
			}
			(parent.actions.acceptSuggestion() ?? parent.actions.submit)()
			return false
		}

		func textDroppableView(
			_ view: any UIView & UITextDroppable, proposalForDrop drop: any UITextDropRequest
		) -> UITextDropProposal {
			guard drop.dropSession.items.contains(where: { $0.itemProvider.attachmentType != nil }) else {
				return drop.suggestedProposal
			}
			let proposal = UITextDropProposal(operation: parent.actions.canDrop() ? .copy : .forbidden)
			proposal.dropPerformer = .delegate
			return proposal
		}

		func textDroppableView(_ view: any UIView & UITextDroppable, willPerformDrop drop: any UITextDropRequest) {
			let provider = drop.dropSession.items.lazy.map(\.itemProvider).first { $0.attachmentType != nil }
			if let provider, parent.actions.canDrop() {
				parent.actions.drop(provider)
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
	var actions: ComposerTextActions?
	/// Whether a line break is being added with a key that never sends the message.
	private(set) var isInsertingNewline = false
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
		var commands = [
			command("Send", #selector(submit), "\r", .command),
			command("Send", #selector(submit), "\r", .control),
		]
		// The keys are needed by the input method while composing text.
		if returnKeyType == .send, markedTextRange == nil {
			commands.append(command("New Line", #selector(insertNewline), "\r", .shift))
			commands.append(command("New Line", #selector(insertNewline), "\r", .alternate))
		}
		if markedTextRange == nil, actions?.cancel() != nil {
			commands.append(command("Cancel", #selector(cancelContext), UIKeyCommand.inputEscape))
		}
		if Platform.isMac, markedTextRange == nil {
			if actions?.acceptSuggestion() != nil {
				commands.append(command("Accept Suggestion", #selector(acceptSuggestion), "\t"))
			}
			if text.isEmpty {
				commands.append(command("Edit Last Message", #selector(editLast), UIKeyCommand.inputUpArrow))
			}
		}
		return (super.keyCommands ?? []) + commands
	}

	private func command(
		_ title: String, _ action: Selector, _ input: String, _ modifiers: UIKeyModifierFlags = []
	) -> UIKeyCommand {
		let command = UIKeyCommand(title: title, action: action, input: input, modifierFlags: modifiers)
		command.wantsPriorityOverSystemBehavior = true
		return command
	}

	@objc
	private func submit() {
		actions?.submit()
	}

	@objc
	private func insertNewline() {
		isInsertingNewline = true
		insertText("\n")
		isInsertingNewline = false
	}

	@objc
	private func acceptSuggestion() {
		actions?.acceptSuggestion()?()
	}

	@objc
	private func cancelContext() {
		actions?.cancel()?()
	}

	@objc
	private func editLast() {
		actions?.editLast()
	}

	override func canPerformAction(_ action: Selector, withSender sender: Any?) -> Bool {
		if action == #selector(paste(_:)), isEditable,
			UIPasteboard.general.hasImages
				|| (Platform.isMac && UIPasteboard.general.itemProviders.contains { $0.pastedType != nil }) {
			return true
		}
		return super.canPerformAction(action, withSender: sender)
	}

	override func paste(_ sender: Any?) {
		if let provider = UIPasteboard.general.itemProviders.first(where: { $0.pastedType != nil }) {
			actions?.paste(provider)
		} else {
			super.paste(sender)
		}
	}
}
