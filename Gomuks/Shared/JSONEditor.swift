import GomuksKit
import SwiftUI

/// A multiline text field for JSON, which doesn't replace quotes and dashes with typographic ones.
///
/// Wrapping a `UITextView` would be simpler, but it stops receiving touches when other rows of a form move it.
struct JSONEditor: View {
	let label: String
	@Binding var text: String

	var body: some View {
		TextField(label, text: $text, axis: .vertical)
			.font(.callout.monospaced())
			.textInputAutocapitalization(.never)
			.autocorrectionDisabled()
			.accessibilityLabel(label)
			.onReceive(NotificationCenter.default.publisher(for: UITextView.textDidBeginEditingNotification)) { event in
				if let view = event.object as? UITextView, view.text == text {
					view.smartQuotesType = .no
					view.smartDashesType = .no
					view.reloadInputViews()
				}
			}
	}
}

struct InvalidJSONLabel: View {
	let text: String

	var body: some View {
		if !EventDraft.isValidJSON(text) {
			Text("Not a valid JSON object").foregroundStyle(.red)
		}
	}
}

extension View {
	func identifierInput() -> some View {
		textInputAutocapitalization(.never).autocorrectionDisabled()
	}
}
