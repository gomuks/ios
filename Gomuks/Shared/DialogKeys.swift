import GomuksKit
import SwiftUI

extension View {
	/// Handles the escape key, and optionally return, in a screen that's presented on top of others.
	///
	/// Shortcuts of toolbar buttons don't work in sheets.
	func dialogKeys(cancel: @escaping () -> Void, confirm: (() -> Void)? = nil) -> some View {
		background {
			ZStack {
				Button("Close", action: cancel).keyboardShortcut(.cancelAction)
				if let confirm {
					Button("Confirm", action: confirm).keyboardShortcut(.defaultAction)
				}
				if Platform.isMac {
					DialogKeyResponder(cancel: cancel, confirm: confirm)
				}
			}
			.opacity(0)
			.allowsHitTesting(false)
			.accessibilityHidden(true)
		}
	}
}

/// SwiftUI only handles shortcuts while something in the sheet is focused, so this is focused if nothing else is.
private struct DialogKeyResponder: UIViewRepresentable {
	let cancel: () -> Void
	let confirm: (() -> Void)?

	func makeUIView(context: Context) -> ResponderView {
		ResponderView()
	}

	func updateUIView(_ view: ResponderView, context: Context) {
		view.cancel = cancel
		view.confirm = confirm
	}

	final class ResponderView: UIView {
		var cancel: () -> Void = {}
		var confirm: (() -> Void)?

		override var canBecomeFirstResponder: Bool { true }

		override var keyCommands: [UIKeyCommand]? {
			var commands = [UIKeyCommand(action: #selector(handleCancel), input: UIKeyCommand.inputEscape)]
			if confirm != nil {
				commands.append(UIKeyCommand(action: #selector(handleConfirm), input: "\r"))
			}
			return commands
		}

		override func didMoveToWindow() {
			super.didMoveToWindow()
			guard window != nil else {
				return
			}
			Task {
				// The previous first responder is only resigned once the screen is being presented.
				for _ in 0..<5 where window != nil && screen?.firstResponder == nil {
					becomeFirstResponder()
					try? await Task.sleep(for: .milliseconds(200))
				}
			}
		}

		/// The root view of the presented screen, which is in the same window as the screens below it.
		private var screen: UIView? {
			var controller = sequence(first: self as UIResponder, next: \.next).lazy.compactMap { $0 as? UIViewController }.first
			while let parent = controller?.parent {
				controller = parent
			}
			return controller?.view
		}

		@objc
		private func handleCancel() { cancel() }

		@objc
		private func handleConfirm() { confirm?() }
	}
}

extension UIView {
	fileprivate var firstResponder: UIView? {
		isFirstResponder ? self : subviews.lazy.compactMap(\.firstResponder).first
	}
}
