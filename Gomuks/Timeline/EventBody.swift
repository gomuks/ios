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

	static func text(_ event: Event, from backend: BackendID) -> RichText {
		// Backends in the same room have different events with the same row ID.
		let key = "\(backend.rawValue) \(event.roomID) \(event.rowID) \(event.revision)" as NSString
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
	@Environment(Client.self) private var client

	var body: some View {
		let content = RichTextView(
			text: changes ?? RichTextCache.text(event, from: client.storage.id), roomID: room.roomID,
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

	private var description: RichText {
		let redaction = event.redactedBy.flatMap(room.event)
		var content: [Inline] = [.text("Message deleted\(source(redaction))", TextStyle())]
		if let reason = redaction.flatMap({ RedactionReason($0, in: room) }) {
			var style = TextStyle()
			style.spoiler = reason.isTrusted ? nil : 0
			content += [.text(" for ", TextStyle()), .text(reason.text, style)]
		}
		return RichText(blocks: [.paragraph(content)])
	}

	private func source(_ redaction: Event?) -> String {
		guard let redaction else {
			let isBanned = room.stateEvent(EventType.member, event.sender)?
				.content["org.matrix.msc4293.redact_events"]?.bool ?? false
			return isBanned ? " via ban event" : ""
		}
		return redaction.sender == event.sender ? "" : " by \(room.displayName(redaction.sender))"
	}

	var body: some View {
		Label {
			RichTextView(text: description, roomID: room.roomID, font: .subheadline)
		} icon: {
			Image(systemName: "trash")
		}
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
