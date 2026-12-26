import Foundation

extension MediaContent {
	/// An image that isn't from a media message, like an avatar or the image in a URL preview.
	public static func image(url: String, isEncrypted: Bool = false, name: String) -> MediaContent? {
		var content: [String: JSONValue] = ["msgtype": "m.image", "body": .string(name)]
		if isEncrypted {
			content["file"] = ["url": .string(url)]
		} else {
			content["url"] = .string(url)
		}
		return MediaContent(.object(content))
	}

	/// Media that only has an `mxc://` URI, described by the headers of the response for downloading it.
	init?(_ uri: ContentURI, response: HTTPURLResponse) {
		let mimeType = response.mimeType ?? "application/octet-stream"
		let messageType = switch mimeType.split(separator: "/").first {
		// SVGs can't be decoded by the system.
		case "image" where mimeType != "image/svg+xml": "m.image"
		case "video": "m.video"
		case "audio": "m.audio"
		default: "m.file"
		}
		var info: [String: JSONValue] = ["mimetype": .string(mimeType)]
		if let size = response.value(forHTTPHeaderField: "Content-Length").flatMap(Int64.init) {
			info["size"] = .int(size)
		}
		self.init([
			"msgtype": .string(messageType),
			"body": .string(response.suggestedFilename ?? uri.mediaID),
			"url": .string(uri.string),
			"info": .object(info),
		])
	}
}

public struct MediaContent: Sendable, Hashable {
	public enum Kind: Sendable, Hashable {
		case image, video, audio, voice, file
	}

	public let kind: Kind
	public let uri: ContentURI?
	public let isEncrypted: Bool
	public let thumbnailURI: ContentURI?
	public let isThumbnailEncrypted: Bool
	public let filename: String
	public let mimeType: String?
	public let byteCount: Int?
	public let duration: TimeInterval?
	public let width: Double?
	public let height: Double?
	public let blurhash: String?
	/// Amplitudes between 0 and 1.
	public let waveform: [Double]
	/// GIFs converted to videos by bridges and other clients.
	public let isGIF: Bool
	public let isLooping: Bool
	/// Whether the sender wants the media to be hidden until tapped.
	public let isSpoiler: Bool
	public let spoilerReason: String?

	public init?(_ content: JSONValue, isSticker: Bool = false) {
		switch content["msgtype"]?.string ?? content["itemtype"]?.string {
		case "m.image": kind = .image
		case "m.video": kind = .video
		case "m.audio": kind = content["org.matrix.msc3245.voice"] != nil ? .voice : .audio
		case "m.file": kind = .file
		default:
			guard isSticker else {
				return nil
			}
			kind = .image
		}
		let info = content["info"]
		let encryptedURL = content["file"]?["url"]?.string
		uri = ContentURI(encryptedURL ?? content["url"]?.string)
		isEncrypted = encryptedURL != nil
		let encryptedThumbnail = info?["thumbnail_file"]?["url"]?.string
		thumbnailURI = ContentURI(encryptedThumbnail ?? info?["thumbnail_url"]?.string)
		isThumbnailEncrypted = encryptedThumbnail != nil
		filename = content["filename"]?.nonEmptyString ?? content["body"]?.nonEmptyString ?? "Unnamed file"
		mimeType = info?["mimetype"]?.nonEmptyString
		byteCount = info?["size"]?.int
		let audio = content["org.matrix.msc1767.audio"]
		duration = (info?["duration"]?.double ?? audio?["duration"]?.double).map { $0 / 1000 }
		width = info?["w"]?.double.flatMap { $0 > 0 ? $0 : nil }
		height = info?["h"]?.double.flatMap { $0 > 0 ? $0 : nil }
		blurhash = info?["xyz.amorgan.blurhash"]?.nonEmptyString
			?? info?["thumbnail_info"]?["xyz.amorgan.blurhash"]?.nonEmptyString
		let samples = audio?["waveform"]?.array?.compactMap(\.double) ?? []
		let peak = max(samples.max() ?? 0, 256)
		waveform = samples.map { max(0, $0) / peak }
		isGIF = kind == .video && (info?["fi.mau.gif"]?.bool ?? false
			|| (info?["fi.mau.hide_controls"]?.bool ?? false && info?["fi.mau.loop"]?.bool ?? false))
		isLooping = isGIF || info?["fi.mau.loop"]?.bool ?? false
		if content[SpoilerKey.spoiler]?.bool ?? false {
			isSpoiler = true
			spoilerReason = content[SpoilerKey.reason]?.nonEmptyString
		} else {
			let warning = content[SpoilerKey.contentWarning]
			isSpoiler = warning != nil
			spoilerReason = warning?["description"]?.nonEmptyString
		}
	}

	public var isVisual: Bool { kind == .image || kind == .video }

	/// The size the media should be displayed at. The dimensions set by the sender are always trusted,
	/// so that nothing has to move after the media is loaded.
	public func displaySize(fitting container: CGSize) -> CGSize {
		guard let width, let height else {
			let width = min(320, container.width)
			return CGSize(width: width, height: width * 3 / 4)
		}
		let scale = min(1, container.width / width, container.height / height)
		return CGSize(
			width: min(max(width * scale, 40), container.width),
			height: min(max(height * scale, 40), max(container.height, 40))
		)
	}

	public static func hasCaption(_ content: JSONValue) -> Bool {
		guard let filename = content["filename"]?.nonEmptyString, let body = content["body"]?.nonEmptyString else {
			return false
		}
		return filename != body
	}
}

enum SpoilerKey {
	static let spoiler = "page.codeberg.everypizza.msc4193.spoiler"
	static let reason = "page.codeberg.everypizza.msc4193.spoiler.reason"
	static let contentWarning = "town.robin.msc3725.content_warning"
	static let all = [spoiler, reason, contentWarning]
}

extension JSONValue {
	/// Marks media content as a spoiler or removes the mark. The existing reason is kept if nothing changes.
	public func settingSpoiler(_ isSpoiler: Bool) -> JSONValue {
		guard isSpoiler != MediaContent(self)?.isSpoiler else {
			return self
		}
		guard isSpoiler else {
			return SpoilerKey.all.reduce(self) { $0.setting($1, nil) }
		}
		return merging([
			SpoilerKey.spoiler: true, SpoilerKey.contentWarning: ["type": "town.robin.msc3725.spoiler"],
		])
	}
}
