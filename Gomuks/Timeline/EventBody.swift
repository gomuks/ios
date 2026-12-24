import GomuksKit
import SwiftUI

struct EventBody: View {
	let item: TimelineItem
	let room: RoomStore

	private var event: Event { item.event }

	var body: some View {
		switch item.kind {
		case .text:
			TextBody(event: event, room: room)
		case .media:
			if let media = MediaContent(event.content, isSticker: event.type == EventType.sticker) {
				MediaMessageView(media: media, roomID: room.roomID)
				if MediaContent.hasCaption(event.content) {
					TextBody(event: event, room: room)
				}
			}
		case .gallery:
			GalleryBody(event: event, room: room)
		case .location:
			LocationBody(event: event)
		case .poll:
			PollBody(event: event)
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

	var body: some View {
		let content = RichTextView(
			text: RichTextCache.text(event), roomID: room.roomID,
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

private struct GalleryBody: View {
	let event: Event
	let room: RoomStore

	var body: some View {
		let items = (event.content["items"] ?? event.content["itemtypes"])?.array ?? []
		ForEach(Array(items.enumerated()), id: \.offset) { _, item in
			if let media = MediaContent(item) {
				MediaMessageView(media: media, roomID: room.roomID)
			} else {
				Text("{ \"msgtype\": \"\((item["msgtype"] ?? item["itemtype"])?.string ?? "")\" }")
					.font(.footnote.monospaced())
			}
		}
		if event.content["body"]?.nonEmptyString != nil {
			TextBody(event: event, room: room)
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

private struct LocationBody: View {
	let event: Event

	private var url: URL? {
		let coordinates = event.content["geo_uri"]?.string?
			.dropFirst("geo:".count).split(separator: ";").first?.split(separator: ",").compactMap { Double($0) }
		guard let coordinates, coordinates.count >= 2, abs(coordinates[0]) <= 90, abs(coordinates[1]) <= 180 else {
			return nil
		}
		return URL(string: "https://maps.apple.com/?ll=\(coordinates[0]),\(coordinates[1])&q=\(coordinates[0]),\(coordinates[1])")
	}

	var body: some View {
		let description = event.content["org.matrix.msc3488.location"]?["description"]?.nonEmptyString
			?? event.content["body"]?.nonEmptyString ?? "Location"
		if let url {
			Link(destination: url) {
				Label(description, systemImage: "mappin.and.ellipse").multilineTextAlignment(.leading)
			}
		} else {
			Label(description, systemImage: "mappin.slash")
		}
	}
}

private struct PollBody: View {
	let event: Event

	var body: some View {
		let poll = event.content["org.matrix.msc3381.poll.start"] ?? event.content["m.poll"]
		VStack(alignment: .leading, spacing: 6) {
			Label(Self.text(poll?["question"]) ?? "Poll", systemImage: "chart.bar.xaxis").font(.headline)
			ForEach(Array((poll?["answers"]?.array ?? []).enumerated()), id: \.offset) { _, answer in
				Label(Self.text(answer) ?? "", systemImage: "circle")
			}
			Text("Voting in polls isn't supported yet").font(.caption).foregroundStyle(.secondary)
		}
		.padding(12)
		.background(.fill.quaternary, in: .rect(cornerRadius: 12))
	}

	private static func text(_ content: JSONValue?) -> String? {
		(content?["org.matrix.msc1767.text"] ?? content?["body"])?.nonEmptyString
			?? content?["m.text"]?.array?.first?["body"]?.nonEmptyString
	}
}
