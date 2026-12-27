import GomuksKit
import SwiftUI

/// Focuses the search field when the view appears on a Mac, where that doesn't open a software keyboard.
struct SearchAutofocus: ViewModifier {
	@FocusState private var isFocused: Bool

	func body(content: Content) -> some View {
		content
			.searchFocused($isFocused)
			.onAppear {
				if Platform.isMac {
					isFocused = true
				}
			}
	}
}
