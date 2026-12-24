import Foundation

public struct Emoji: Sendable, Hashable, Identifiable {
	/// The unicode emoji, or an `mxc://` URI for custom emoji.
	public let key: String
	public let title: String
	public let name: String
	let searchTerms: [String]

	public var id: String { key }
	public var customURI: ContentURI? { key.hasPrefix("mxc://") ? ContentURI(key) : nil }

	init(key: String, title: String, name: String, searchTerms: [String]) {
		self.key = key
		self.title = title
		self.name = name
		self.searchTerms = searchTerms
	}

	public init(_ custom: CustomEmoji) {
		self.init(
			key: custom.url, title: custom.title, name: custom.shortcode,
			searchTerms: [custom.shortcode.searchable, custom.title.searchable]
		)
	}

	/// Any text can be used as a reaction, not only emoji.
	public init(freeform text: String) {
		self.init(key: text, title: text, name: text, searchTerms: [])
	}

	public func matches(_ searchableQuery: String) -> Bool {
		key == searchableQuery || searchTerms.contains { $0.contains(searchableQuery) }
	}
}

public struct EmojiCategory: Sendable, Identifiable {
	public let name: String
	public let emoji: [Emoji]

	public var id: String { name }

	public static let standard: [EmojiCategory] = {
		struct Data: Decodable {
			struct Item: Decodable {
				let u: String
				let c: Int
				let t: String
				let n: String
				let s: [String]
			}

			let e: [Item]
			let c: [String]
		}
		guard let url = Bundle.module.url(forResource: "emoji", withExtension: "json"),
			let content = try? Foundation.Data(contentsOf: url),
			let data = try? JSONDecoder().decode(Data.self, from: content)
		else {
			return []
		}
		let displayOrder = [
			"Smileys & Emotion", "People & Body", "Animals & Nature", "Food & Drink", "Travel & Places", "Activities",
			"Objects", "Symbols", "Flags",
		]
		let grouped = Dictionary(grouping: data.e) { data.c[$0.c] }
		return displayOrder.compactMap { name in
			grouped[name].map { items in
				EmojiCategory(name: name, emoji: items.map {
					Emoji(key: $0.u, title: $0.t, name: $0.n, searchTerms: $0.s + [$0.t.searchable])
				})
			}
		}
	}()
}
