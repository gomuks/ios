import SwiftUI

/// A cancel button for sheets, which asks for confirmation if there are unsaved changes.
///
/// This uses a menu, because buttons in a `confirmationDialog` only run their action after the dialog has finished its
/// closing animation, which delays closing the sheet by over a second.
struct DiscardButton: View {
	let title: String
	let hasChanges: Bool
	@Environment(\.dismiss) private var dismiss

	var body: some View {
		if hasChanges {
			Menu("Cancel", systemImage: "xmark") {
				Button(title, systemImage: "trash", role: .destructive) { dismiss() }
			}
		} else {
			Button(role: .cancel) { dismiss() }
		}
	}
}
