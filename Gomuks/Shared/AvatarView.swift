import GomuksKit
import SwiftUI

struct AvatarView: View, Hashable {
	/// The ID that determines the color of the fallback avatar.
	let id: String
	let name: String?
	let url: String?
	var isEncrypted = false
	var size = 40.0

	var request: ImageRequest? {
		ContentURI(url).map { ImageRequest(uri: $0, isEncrypted: isEncrypted, isAvatar: true, maxPixelSize: 256) }
	}

	var body: some View {
		RemoteImage(request: request, contentMode: .fill, animates: false) { _ in
			fallback
		}
		.frame(width: size, height: size)
		.clipShape(.circle)
		.accessibilityHidden(true)
	}

	var fallback: some View {
		Circle()
			.fill(Color.sender(id).opacity(0.2))
			.background(Color(.systemBackground), in: .circle)
			.overlay {
				Text(MatrixID.fallbackCharacter(name: name, id: id))
					.font(.system(size: size * 0.5, weight: .semibold))
					.foregroundStyle(Color.sender(id))
			}
	}
}

extension AvatarView {
	init(userID: String, profile: MemberProfile?, size: Double = 40) {
		self.init(
			id: userID, name: profile?.displayName, url: profile?.avatarURL,
			isEncrypted: profile?.avatarIsEncrypted ?? false, size: size
		)
	}

	init(room: RoomMeta, size: Double = 40) {
		self.init(id: room.dmUserID ?? room.roomID, name: room.name, url: room.avatar, size: size)
	}
}
