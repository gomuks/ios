import GomuksKit
import SwiftUI

struct URLPreviewList: View {
	let event: Event
	let room: RoomStore
	@Environment(Client.self) private var client

	var body: some View {
		let previews = event.urlPreviews
		if !previews.isEmpty, client.preferences.bool(.renderURLPreviews, roomID: room.roomID) {
			ForEach(Array(previews.enumerated()), id: \.offset) { _, preview in
				URLPreviewView(preview: preview, showsImage: client.preferences.bool(.showMediaPreviews, roomID: room.roomID))
			}
		}
	}
}

extension Event {
	var urlPreviews: [JSONValue] {
		(content["m.url_previews"] ?? content["com.beeper.linkpreviews"])?.array ?? []
	}
}

struct URLPreviewView: View {
	let preview: JSONValue
	let showsImage: Bool
	var maxImageHeight = 240.0
	@Environment(Session.self) private var session
	@State private var isRevealed = false

	private var image: MediaContent? {
		let encrypted = (preview["beeper:image:encryption"] ?? preview["matrix:image:encryption"])?["url"]?.string
		guard let url = encrypted ?? preview["og:image"]?.string else {
			return nil
		}
		return .image(url: url, isEncrypted: encrypted != nil, name: "preview")
	}

	var body: some View {
		let link = (preview["og:url"] ?? preview["matrix:matched_url"] ?? preview["matched_url"])?.nonEmptyString
		let title = preview["og:title"]?.nonEmptyString
		if title != nil || image?.uri != nil {
			VStack(alignment: .leading, spacing: 4) {
				if let link, let url = URL(string: link) {
					Link(destination: url) {
						VStack(alignment: .leading, spacing: 4) {
							Text(title ?? link).font(.subheadline.weight(.semibold)).lineLimit(2)
							description
						}
						.multilineTextAlignment(.leading)
						.frame(maxWidth: .infinity, alignment: .leading)
						.contentShape(.rect)
					}
				} else {
					if let title {
						Text(title).font(.subheadline.weight(.semibold)).lineLimit(2)
					}
					description
				}
				if let image, let uri = image.uri {
					imageView(image, uri: uri)
				}
			}
			.multilineTextAlignment(.leading)
			.padding(10)
			.frame(maxWidth: 340, alignment: .leading)
			.background(.fill.quaternary, in: .rect(cornerRadius: 12))
		}
	}

	@ViewBuilder
	private var description: some View {
		if let description = preview["og:description"]?.nonEmptyString {
			Text(description).font(.footnote).foregroundStyle(Color.secondary).lineLimit(3)
		}
	}

	@ViewBuilder
	private func imageView(_ media: MediaContent, uri: ContentURI) -> some View {
		let width = preview["og:image:width"]?.double ?? 0, height = preview["og:image:height"]?.double ?? 0
		let ratio = width > 0 && height > 0 ? max(width / height, 0.75) : 16.0 / 9
		let blurhash = preview["matrix:image:blurhash"]?.nonEmptyString
		let isVisible = showsImage || isRevealed
		Button {
			if isVisible {
				ImageViewer.present(media, session: session)
			} else {
				withAnimation { isRevealed = true }
			}
		} label: {
			Group {
				if isVisible {
					RemoteImage(
						request: ImageRequest(uri: uri, isEncrypted: media.isEncrypted, maxPixelSize: 960)
					) { _ in BlurhashView(hash: blurhash) }
				} else {
					BlurhashView(hash: blurhash).overlay { Image(systemName: "eye").font(.title3) }
				}
			}
			.aspectRatio(ratio, contentMode: .fit)
			.frame(maxHeight: maxImageHeight)
			.clipShape(.rect(cornerRadius: 8))
			.contentShape(.rect(cornerRadius: 8))
		}
		.buttonStyle(.plain)
		.accessibilityLabel(isVisible ? "View preview image" : "Show image")
	}
}
