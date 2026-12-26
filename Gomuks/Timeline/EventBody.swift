import GomuksKit
import SwiftUI

struct EventBody: View {
	let item: TimelineItem
	let room: RoomStore
	var changes: RichText?

	private var event: Event { item.event }

	var body: some View {
		switch item.kind {
		case .text:
			TextBody(event: event, room: room, changes: changes).flightAnchor(.text, for: event)
		case .media:
			if let media = MediaContent(event.content, isSticker: event.type == EventType.sticker) {
				MediaMessageView(media: media, roomID: room.roomID).flightAnchor(.media, for: event)
				if MediaContent.hasCaption(event.content) {
					TextBody(event: event, room: room, changes: changes).flightAnchor(.text, for: event)
				}
			}
		case .gallery:
			GalleryView(event: event, room: room, changes: changes)
		case .location:
			LocationView(event: event)
		case .poll:
			PollView(event: event, room: room)
		case .redacted:
			RedactedBody(event: event, room: room)
		case .encrypted:
			EncryptedBody(event: event)
		case .unknownMessage:
			Text("{ \"type\": \"\(event.type)\", \"content\": { \"msgtype\": \"\(event.messageType ?? "")\" } }")
				.font(.footnote.monospaced())
		case .state, .hidden:
			EmptyView()
		}
	}
}

/// Views are updated much more often than the content of messages, so parsed messages are kept in memory.
@MainActor
private enum RichTextCache {
	private final class Entry {
		let text: RichText
		init(_ text: RichText) { self.text = text }
	}

	private static let cache = {
		let cache = NSCache<NSString, Entry>()
		cache.countLimit = 1000
		return cache
	}()

	static func text(_ event: Event) -> RichText {
		let key = "\(event.roomID) \(event.rowID) \(event.revision)" as NSString
		if let entry = cache.object(forKey: key) {
			return entry.text
		}
		let text = RichText(event.localContent, fallback: event.content["body"]?.string ?? "")
		cache.setObject(Entry(text), forKey: key)
		return text
	}
}

struct TextBody: View {
	let event: Event
	let room: RoomStore
	var changes: RichText?

	var body: some View {
		let content = RichTextView(
			text: changes ?? RichTextCache.text(event), roomID: room.roomID,
			bigEmoji: event.localContent?.bigEmoji ?? false
		)
		switch event.messageType {
		case "m.emote":
			HStack(alignment: .firstTextBaseline, spacing: 4) {
				Text("* \(room.displayName(event.sender))").foregroundStyle(Color.sender(event.sender))
				content
			}
			.italic()
		case "m.notice":
			content.foregroundStyle(.secondary)
		default:
			content
		}
	}
}

private struct RedactedBody: View {
	let event: Event
	let room: RoomStore
	@Environment(Client.self) private var client

	private var details: String {
		guard let redaction = event.redactedBy.flatMap(room.event) else {
			let isBanned = room.stateEvent(EventType.member, event.sender)?
				.content["org.matrix.msc4293.redact_events"]?.bool ?? false
			return isBanned ? " via ban event" : ""
		}
		var output = redaction.sender == event.sender ? "" : " by \(room.displayName(redaction.sender))"
		if let reason = redaction.content["reason"]?.nonEmptyString, redaction.redactedBy == nil {
			output += " for \(reason.count > 120 ? reason.prefix(100) + "[…]" : reason)"
		}
		return output
	}

	var body: some View {
		Label("Message deleted\(details)", systemImage: "trash")
			.font(.subheadline)
			.foregroundStyle(.secondary)
			.task(id: event.redactedBy) {
				if let redactedBy = event.redactedBy {
					client.requestEvent(redactedBy, in: room)
				}
			}
	}
}

private struct EncryptedBody: View {
	let event: Event

	private var description: String {
		guard let error = event.lastEditDecryptionError ?? event.decryptionError else {
			return "Message decryption hasn't been attempted yet"
		}
		if error.hasPrefix("failed to decrypt megolm event: no session with given ID found") {
			return "Waiting for message"
		}
		let duplicateIndexPrefix = "duplicate megolm message index"
		if error.hasPrefix(duplicateIndexPrefix) {
			let index = error.dropFirst(duplicateIndexPrefix.count).trimmingCharacters(in: .whitespaces)
			return """
				Failed to decrypt: Duplicate message index \(index). \
				This is likely a disk rollback or other bug on the sender's client.
				"""
		}
		return "Failed to decrypt: \(error)"
	}

	var body: some View {
		Label(description, systemImage: "lock")
			.font(.subheadline)
			.foregroundStyle(.secondary)
	}
}
