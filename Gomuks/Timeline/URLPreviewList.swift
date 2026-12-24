import GomuksKit
import SwiftUI

struct URLPreviewList: View {
	let event: Event
	let room: RoomStore
	@Environment(Client.self) private var client

	var body: some View {
		let previews = (event.content["com.beeper.linkpreviews"] ?? event.content["m.url_previews"])?.array ?? []
		if !previews.isEmpty, client.preferences.bool(.renderURLPreviews, roomID: room.roomID) {
			ForEach(Array(previews.enumerated()), id: \.offset) { _, preview in
				URLPreviewView(preview: preview, showsImage: client.preferences.bool(.showMediaPreviews, roomID: room.roomID))
			}
		}
	}
}

struct URLPreviewView: View {
	let preview: JSONValue
	let showsImage: Bool
	@State private var isRevealed = false

	private var image: ImageRequest? {
		let encrypted = (preview["beeper:image:encryption"] ?? preview["matrix:image:encryption"])?["url"]?.string
		return ContentURI(encrypted ?? preview["og:image"]?.string).map {
			ImageRequest(uri: $0, isEncrypted: encrypted != nil, maxPixelSize: 960)
		}
	}

	var body: some View {
		let link = (preview["og:url"] ?? preview["matrix:matched_url"] ?? preview["matched_url"])?.nonEmptyString
		let title = preview["og:title"]?.nonEmptyString
		if title != nil || image != nil {
			VStack(alignment: .leading, spacing: 4) {
				if let link, let url = URL(string: link) {
					Link(title ?? link, destination: url).font(.subheadline.weight(.semibold)).lineLimit(2)
				} else if let title {
					Text(title).font(.subheadline.weight(.semibold)).lineLimit(2)
				}
				if let description = preview["og:description"]?.nonEmptyString {
					Text(description).font(.footnote).foregroundStyle(.secondary).lineLimit(3)
				}
				if let image {
					imageView(image)
				}
			}
			.multilineTextAlignment(.leading)
			.padding(10)
			.frame(maxWidth: 340, alignment: .leading)
			.background(.fill.quaternary, in: .rect(cornerRadius: 12))
		}
	}

	@ViewBuilder
	private func imageView(_ request: ImageRequest) -> some View {
		let width = preview["og:image:width"]?.double ?? 0, height = preview["og:image:height"]?.double ?? 0
		let ratio = width > 0 && height > 0 ? max(width / height, 0.75) : 16.0 / 9
		let blurhash = preview["matrix:image:blurhash"]?.nonEmptyString
		Group {
			if showsImage || isRevealed {
				RemoteImage(request: request) { _ in BlurhashView(hash: blurhash) }
			} else {
				Button {
					withAnimation { isRevealed = true }
				} label: {
					BlurhashView(hash: blurhash).overlay { Image(systemName: "eye").font(.title3) }
				}
				.buttonStyle(.plain)
				.accessibilityLabel("Show image")
			}
		}
		.aspectRatio(ratio, contentMode: .fit)
		.frame(maxHeight: 240)
		.clipShape(.rect(cornerRadius: 8))
	}
}
