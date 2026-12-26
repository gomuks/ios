import GomuksKit
import SwiftUI

struct GalleryView: View {
	let event: Event
	let room: RoomStore
	var changes: RichText?

	@Environment(\.isInBubble) private var isInBubble

	private var maxItemSize: CGSize { CGSize(width: isInBubble ? 220 : 280, height: 150) }

	private enum Row {
		case visual([MediaContent])
		case other(MediaContent)
		case unknown(String)
	}

	/// Consecutive images and videos are placed next to each other.
	private var rows: [Row] {
		let items = (event.content["items"] ?? event.content["itemtypes"])?.array ?? []
		return items.reduce(into: []) { rows, item in
			guard let media = MediaContent(item) else {
				rows.append(.unknown((item["msgtype"] ?? item["itemtype"])?.string ?? ""))
				return
			}
			guard media.isVisual else {
				rows.append(.other(media))
				return
			}
			if case .visual(let previous)? = rows.last {
				rows[rows.count - 1] = .visual(previous + [media])
			} else {
				rows.append(.visual([media]))
			}
		}
	}

	var body: some View {
		ForEach(Array(rows.enumerated()), id: \.offset) { _, row in
			switch row {
			case .visual(let items):
				FlowLayout(spacing: 4) {
					ForEach(Array(items.enumerated()), id: \.offset) { _, media in
						let size = media.displaySize(fitting: maxItemSize)
						VisualMediaView(media: media, roomID: room.roomID, maxSize: maxItemSize)
							.frame(width: size.width, height: size.height)
					}
				}
			case .other(let media):
				MediaMessageView(media: media, roomID: room.roomID)
			case .unknown(let type):
				Text("{ \"msgtype\": \"\(type)\" }").font(.footnote.monospaced())
			}
		}
		if event.content["body"]?.nonEmptyString != nil {
			TextBody(event: event, room: room, changes: changes)
		}
	}
}
