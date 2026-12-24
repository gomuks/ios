import GomuksKit
import SwiftUI

/// Renders avatars into plain images, as menus can't contain custom views.
struct SpaceIcons: ViewModifier {
	@Binding var icons: [String: UIImage]
	@Environment(Session.self) private var session
	@Environment(\.colorScheme) private var colorScheme
	@Environment(\.displayScale) private var displayScale

	private struct Source: Hashable {
		let avatars: [AvatarView]
		let colorScheme: ColorScheme
	}

	private var source: Source {
		let spaces = session.store.topLevelSpaces.compactMap { session.store.room($0)?.meta }
		return Source(avatars: spaces.map { AvatarView(room: $0, size: 24) }, colorScheme: colorScheme)
	}

	func body(content: Content) -> some View {
		content.task(id: source) {
			for avatar in source.avatars {
				icons[avatar.id] = render(avatar, nil)
			}
			for avatar in source.avatars {
				if let request = avatar.request, let loaded = try? await session.media.image(request) {
					icons[avatar.id] = render(avatar, loaded.image)
				}
			}
		}
	}

	private func render(_ avatar: AvatarView, _ image: UIImage?) -> UIImage? {
		let renderer = ImageRenderer(content: Group {
			if let image {
				Image(uiImage: image)
					.resizable()
					.scaledToFill()
					.frame(width: avatar.size, height: avatar.size)
					.clipShape(.circle)
			} else {
				avatar.fallback.frame(width: avatar.size, height: avatar.size)
			}
		}.environment(\.colorScheme, colorScheme))
		renderer.scale = displayScale
		return renderer.uiImage?.withRenderingMode(.alwaysOriginal)
	}
}
