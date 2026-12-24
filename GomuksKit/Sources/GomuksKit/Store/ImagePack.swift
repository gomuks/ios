import Foundation

public struct CustomEmoji: Sendable, Hashable, Identifiable {
	public let shortcode: String
	public let url: String
	public let title: String
	public let info: JSONValue?

	public var id: String { "\(shortcode) \(url)" }
}

public struct ImagePack: Sendable, Hashable, Identifiable {
	public static let eventTypes = ["m.room.image_pack", "im.ponies.room_emotes"]

	public let id: String
	public let name: String
	public let emojis: [CustomEmoji]
	public let stickers: [CustomEmoji]

	init?(_ content: JSONValue, id: String, fallbackName: String) {
		guard let images = content["images"]?.object else {
			return nil
		}
		self.id = id
		name = content["pack"]?["display_name"]?.nonEmptyString ?? fallbackName
		let packUsage = content["pack"]?["usage"]?.stringArray ?? []
		var emojis: [CustomEmoji] = []
		var stickers: [CustomEmoji] = []
		for (shortcode, image) in images.sorted(by: { $0.key < $1.key }) {
			guard let url = image["url"]?.string, ContentURI(url) != nil else {
				continue
			}
			let emoji = CustomEmoji(
				shortcode: shortcode, url: url, title: image["body"]?.nonEmptyString ?? shortcode, info: image["info"]
			)
			let imageUsage = image["usage"]?.stringArray ?? []
			let usage = imageUsage.isEmpty ? packUsage : imageUsage
			if usage.isEmpty || usage.contains("emoticon") {
				emojis.append(emoji)
			}
			if usage.isEmpty || usage.contains("sticker") {
				stickers.append(emoji)
			}
		}
		self.emojis = emojis
		self.stickers = stickers
	}
}
