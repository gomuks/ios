import Foundation
import GomuksKit

/// Views are updated much more often than the content of messages, so parsed messages are kept in memory.
@MainActor
final class RichTextCache {
	private final class Entry {
		let localContent: LocalContent?
		let body: String
		let text: RichText

		init(_ localContent: LocalContent?, body: String) {
			self.localContent = localContent
			self.body = body
			text = RichText(localContent, fallback: body)
		}
	}

	private let cache = {
		let cache = NSCache<NSString, Entry>()
		cache.countLimit = 1000
		return cache
	}()

	func text(_ event: Event) -> RichText {
		let key = "\(event.roomID) \(event.rowID) \(event.revision)" as NSString
		let body = event.content["body"]?.string ?? ""
		// Row IDs and revisions are reused if the room is cleared, for example when the account of the backend changes.
		if let entry = cache.object(forKey: key), entry.body == body, entry.localContent == event.localContent {
			return entry.text
		}
		let entry = Entry(event.localContent, body: body)
		cache.setObject(entry, forKey: key)
		return entry.text
	}
}
