import GomuksKit
import SwiftUI

/// An avatar that opens in the full screen image viewer when tapped.
struct AvatarButton: View {
	let avatar: AvatarView

	@Environment(Session.self) private var session

	var body: some View {
		if let url = avatar.url, let media = MediaContent.image(url: url, isEncrypted: avatar.isEncrypted, name: "avatar") {
			Button {
				ImageViewer.present(media, session: session)
			} label: {
				avatar
			}
			.buttonStyle(.plain)
			.accessibilityLabel("View avatar")
		} else {
			avatar
		}
	}
}
