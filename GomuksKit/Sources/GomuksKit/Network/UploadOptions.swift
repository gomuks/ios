import CoreGraphics
import Foundation

/// How a file should be processed by the backend before it's uploaded to the homeserver.
public struct UploadOptions: Sendable, Equatable {
	public enum Kind: Sendable {
		case image, video, audio, file
	}

	/// Conversions supported by the backend.
	public enum Encoding: String, Sendable {
		case webp = "image/webp"
		case jpeg = "image/jpeg"
		case png = "image/png"
		case gif = "image/gif"
		case webm = "video/webm"
		case mp4 = "video/mp4"
		case animatedWebP = "image/webp+anim"
		case opus = "audio/ogg; codecs=opus"
		case mp3 = "audio/mpeg"
		case m4a = "audio/mp4"

		public var title: String {
			switch self {
			case .webp: "WebP"
			case .jpeg: "JPEG"
			case .png: "PNG"
			case .gif: "GIF"
			case .webm: "WebM"
			case .mp4: "MP4"
			case .animatedWebP: "Animated WebP"
			case .opus: "Ogg Opus"
			case .mp3: "MP3"
			case .m4a: "M4A"
			}
		}

		public var hasQuality: Bool { self == .webp || self == .jpeg }

		fileprivate var fileExtension: String {
			switch self {
			case .webp, .animatedWebP: "webp"
			case .jpeg: "jpg"
			case .png: "png"
			case .gif: "gif"
			case .webm: "webm"
			case .mp4: "mp4"
			case .opus: "ogg"
			case .mp3: "mp3"
			case .m4a: "m4a"
			}
		}
	}

	private static let imageEncodings: [Encoding] = [.webp, .jpeg, .png, .gif]
	/// Formats that most other clients can't show.
	private static let nonPortableImages = ["image/bmp", "image/tiff", "image/heif", "image/heic"]
	private static let defaultQuality = 80

	public let mimeType: String
	public let isVoice: Bool
	private let originalExtension: String

	public var filename: String
	public var encrypt = false
	public var sendAsFile = false
	/// The format to convert the file to, or nil to upload it as is. The extension of the filename is kept up to date.
	public var encoding: Encoding? {
		didSet {
			replaceExtension(of: oldValue)
			if encoding == nil {
				resizePercent = 100
			}
		}
	}
	/// The quality of lossy images from 1 to 100. The highest value makes WebP images lossless.
	public var quality = Self.defaultQuality
	/// The new size of an image or video. Resizing requires converting, so it chooses a format if there isn't one yet.
	public var resizePercent = 100 {
		didSet {
			if resizePercent < 100, encoding == nil {
				encoding = resizingEncoding
			}
		}
	}
	/// The original size in pixels, if it's known.
	public var dimensions: CGSize?

	public init(filename: String, mimeType: String, isVoice: Bool = false) {
		self.filename = filename
		self.mimeType = mimeType
		self.isVoice = isVoice
		originalExtension = (filename as NSString).pathExtension
		encoding = defaultEncoding
		replaceExtension(of: nil)
	}

	public var kind: Kind {
		switch mimeType.prefix(while: { $0 != "/" }) {
		case "image": .image
		case "video": .video
		case "audio": .audio
		default: .file
		}
	}

	public var availableEncodings: [Encoding] {
		switch kind {
		case .image:
			Encoding(rawValue: mimeType) != nil || Self.nonPortableImages.contains(mimeType) ? Self.imageEncodings : []
		case .video: [.webm, .mp4, .animatedWebP]
		case .audio: isVoice ? [.opus] : [.opus, .mp3, .m4a]
		case .file: []
		}
	}

	/// The backend needs the exact size for resizing videos.
	public var canResize: Bool {
		!availableEncodings.isEmpty && (kind == .image || (kind == .video && dimensions != nil))
	}

	public var resizedDimensions: CGSize? {
		guard let dimensions, resizePercent < 100 else {
			return dimensions
		}
		// Most video encoders only support even sizes.
		let step = kind == .video ? 2.0 : 1.0
		func resize(_ length: Double) -> Double {
			max(step, (length * Double(resizePercent) / 100 / step).rounded(.down) * step)
		}
		return CGSize(width: resize(dimensions.width), height: resize(dimensions.height))
	}

	/// Whether the uploaded file will look different from the original one.
	public var changesAppearance: Bool {
		encoding != defaultEncoding || resizePercent < 100 || (encoding?.hasQuality == true && quality != Self.defaultQuality)
	}

	var query: [String: String] {
		var query = ["encrypt": String(encrypt), "filename": filename]
		if isVoice {
			query["voice_message"] = "true"
		}
		if sendAsFile {
			query["force_file"] = "true"
		}
		guard let encoding else {
			return query
		}
		query["encode_to"] = encoding.rawValue
		if encoding.hasQuality {
			query["quality"] = String(quality)
		}
		if resizePercent < 100 {
			query["resize_percent"] = String(resizePercent)
			if let size = resizedDimensions {
				query["resize_width"] = String(Int(size.width))
				query["resize_height"] = String(Int(size.height))
			}
		}
		return query
	}

	private var defaultEncoding: Encoding? {
		isVoice ? .opus : Self.nonPortableImages.contains(mimeType) ? .jpeg : nil
	}

	private var resizingEncoding: Encoding? {
		let original = Encoding(rawValue: mimeType).flatMap { availableEncodings.contains($0) ? $0 : nil }
		return original ?? (kind == .video ? .mp4 : .jpeg)
	}

	/// Names with an extension that was changed by the user are left as is.
	private mutating func replaceExtension(of oldEncoding: Encoding?) {
		let name = filename as NSString
		let oldExtension = oldEncoding?.fileExtension ?? originalExtension
		let newExtension = encoding?.fileExtension ?? originalExtension
		guard oldEncoding != encoding, name.pathExtension == oldExtension else {
			return
		}
		let base = name.deletingPathExtension
		filename = newExtension.isEmpty ? base : "\(base).\(newExtension)"
	}
}
