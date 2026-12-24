import GomuksKit

/// One-line text descriptions of events for replies and lists.
@MainActor
enum EventSummary {
	static func text(_ event: Event, in room: RoomStore) -> String {
		if event.redactedBy != nil, !event.isViewingRedacted {
			return "Message deleted"
		} else if let preview = event.localContent?.previewText {
			return preview
		} else if let media = MediaContent(event.content, isSticker: event.type == EventType.sticker) {
			return MediaContent.hasCaption(event.content) ? event.content["body"]?.string ?? "" : describe(media)
		} else if let body = event.content["body"]?.nonEmptyString {
			return body.split(separator: "\n").first.map(String.init) ?? body
		} else if let description = StateDescription(event, in: room) {
			return description.text
		} else if event.type == EventType.encrypted {
			return "Encrypted message"
		}
		return "{ \"type\": \"\(event.type)\" }"
	}

	private static func describe(_ media: MediaContent) -> String {
		switch media.kind {
		case .image: "🖼️ \(media.filename)"
		case .video: "🎞️ \(media.filename)"
		case .audio: "🎵 \(media.filename)"
		case .voice: "🎤 Voice message"
		case .file: "📄 \(media.filename)"
		}
	}
}
