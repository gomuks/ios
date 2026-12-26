import Foundation

/// A version of a message in its edit history.
public struct EventRevision: Sendable, Identifiable {
	public let event: Event
	/// The text of this revision with the changes from the previous readable one marked.
	public let changes: RichText?

	public var id: EventRowID { event.id }

	@concurrent
	static func history(of event: Event, edits: [Event]) async -> [EventRevision] {
		var previous: RichText?
		return ([Event(event.raw)].compactMap(\.self) + edits.map(\.asRevision)).map { event in
			var event = event
			event.reactions = [:]
			event.ownReactions = [:]
			guard event.redactedBy == nil, event.messageType != nil else {
				return EventRevision(event: event, changes: nil)
			}
			let text = event.revisionText
			defer { previous = text }
			return EventRevision(event: event, changes: previous.map { RichTextDiff.compare($0, text) })
		}
	}
}

extension Event {
	fileprivate var asRevision: Event {
		var revision = self
		revision.content = content["m.new_content"] ?? content
		// Edits are hidden in the timeline based on the relation.
		revision.relationType = nil
		return revision
	}

	/// Only includes the caption for media, as the body is just the file name otherwise.
	fileprivate var revisionText: RichText {
		if MediaContent(content) != nil, !MediaContent.hasCaption(content) {
			return RichText(blocks: [])
		}
		return RichText(localContent, fallback: content["body"]?.string ?? "")
	}
}
