import GomuksKit
import SwiftUI

/// Renders the avatars of spaces into plain images, as menus can't contain custom views.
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
				icons[avatar.id] = avatar.rendered(nil, colorScheme: colorScheme, scale: displayScale)
			}
			for avatar in source.avatars {
				if let request = avatar.request, let loaded = try? await session.media.image(request) {
					icons[avatar.id] = avatar.rendered(loaded.image, colorScheme: colorScheme, scale: displayScale)
				}
			}
		}
	}
}
