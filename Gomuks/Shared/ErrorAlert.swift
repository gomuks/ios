import SwiftUI

extension View {
	/// Shows errors in sheets that are opened from other sheets, as the alert of the session can't be presented there.
	func errorAlert(_ message: Binding<String?>) -> some View {
		alert(
			"Something went wrong",
			isPresented: Binding { message.wrappedValue != nil } set: { if !$0 { message.wrappedValue = nil } }
		) {
		} message: {
			Text(message.wrappedValue ?? "")
		}
	}
}
