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
			.background { AvatarBackground() }
			.overlay {
				Text(MatrixID.fallbackCharacter(name: name, id: id))
					.font(.system(size: size * 0.5, weight: .semibold))
					.foregroundStyle(Color.sender(id))
			}
	}
}

private struct AvatarBackground: View {
	@Environment(\.theme) private var theme

	var body: some View {
		Circle().fill(theme.background ?? Color(.systemBackground))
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

extension AvatarView {
	/// Renders the avatar for places that only support plain images.
	func rendered(_ image: UIImage?, showsDot: Bool = false, colorScheme: ColorScheme, scale: Double) -> UIImage? {
		let renderer = ImageRenderer(content: Group {
			if let image {
				Image(uiImage: image)
					.resizable()
					.scaledToFill()
					.frame(width: size, height: size)
					.clipShape(.circle)
			} else {
				fallback.frame(width: size, height: size)
			}
		}.modifier(UnreadDot(isVisible: showsDot)).environment(\.colorScheme, colorScheme))
		renderer.scale = scale
		return renderer.uiImage?.withRenderingMode(.alwaysOriginal)
	}
}

struct UnreadDot: ViewModifier {
	let isVisible: Bool

	func body(content: Content) -> some View {
		content.overlay(alignment: .topTrailing) {
			if isVisible {
				Circle().fill(.red).frame(width: 10, height: 10)
			}
		}
	}
}

/// An avatar for toolbar buttons on Macs, which only display images and use the shape of other views as a template.
struct ToolbarAvatar: View {
	let avatar: AvatarView
	let showsDot: Bool
	@Environment(Session.self) private var session
	@Environment(\.colorScheme) private var colorScheme
	@Environment(\.displayScale) private var displayScale
	@State private var loaded: (request: ImageRequest, image: UIImage)?

	var body: some View {
		let request = avatar.request
		let image = request.flatMap { request in
			loaded?.request == request ? loaded?.image : session.media.cachedImage(request)?.image
		}
		Image(uiImage: avatar.rendered(
			image, showsDot: showsDot, colorScheme: colorScheme, scale: displayScale
		) ?? UIImage())
			.renderingMode(.original)
			.task(id: request) {
				if let request, image == nil, let result = try? await session.media.image(request) {
					loaded = (request, result.image)
				}
			}
	}
}
