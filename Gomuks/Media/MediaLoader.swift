import CryptoKit
import GomuksKit
import ImageIO
import UIKit
import UniformTypeIdentifiers

struct ImageRequest: Hashable, Sendable {
	let uri: ContentURI
	var isEncrypted = false
	/// Whether to use the small thumbnail that the backend generates for avatars.
	var isAvatar = false
	var maxPixelSize = 1600.0
}

final class LoadedImage: Sendable {
	let image: UIImage
	/// The original file if it has more than one frame.
	let animationData: Data?

	init(image: UIImage, animationData: Data?) {
		self.image = image
		self.animationData = animationData
	}
}

struct UnsupportedImageError: LocalizedError {
	let errorDescription: String? = "This image format isn't supported"
}

/// Downloads media from the backend, with an in-memory cache for images and a size-limited disk cache for all files.
actor MediaLoader {
	private static let maxDiskSize = 500 * 1024 * 1024

	private let connection: any BackendConnection
	private let directory: URL
	private let exportDirectory: URL
	private nonisolated(unsafe) let memoryCache = NSCache<NSString, LoadedImage>()
	private var downloads: [String: Task<URL, any Error>] = [:]
	private var failedUntil: [String: Date] = [:]

	init(connection: any BackendConnection, storage: BackendStorage) {
		self.connection = connection
		directory = Self.directory(in: storage)
		exportDirectory = storage.temporaryDirectory("export")
		memoryCache.totalCostLimit = 128 * 1024 * 1024
		Task.detached(priority: .background) { [directory, exportDirectory] in
			try? FileManager.default.removeItem(at: exportDirectory)
			Self.pruneDiskCache(directory)
		}
	}

	private static func memoryKey(_ request: ImageRequest) -> NSString {
		"\(request.uri.string) \(request.isAvatar) \(request.maxPixelSize)" as NSString
	}

	nonisolated func cachedImage(_ request: ImageRequest) -> LoadedImage? {
		memoryCache.object(forKey: Self.memoryKey(request))
	}

	func image(_ request: ImageRequest) async throws -> LoadedImage {
		if let cached = cachedImage(request) {
			return cached
		}
		let file = try await file(request.uri, isEncrypted: request.isEncrypted, isAvatar: request.isAvatar)
		return try await cache(file, as: request)
	}

	/// Decodes a local file and keeps it in memory as the result of the request.
	@discardableResult
	func cache(_ file: URL, as request: ImageRequest) async throws -> LoadedImage {
		let image = try await Self.decode(file, maxPixelSize: request.maxPixelSize)
		let pixels = image.image.size.width * image.image.size.height
		memoryCache.setObject(
			image, forKey: Self.memoryKey(request), cost: Int(pixels) * 4 + (image.animationData?.count ?? 0)
		)
		return image
	}

	private static func directory(in storage: BackendStorage) -> URL {
		storage.cachesDirectory("media")
	}

	private static func fileName(_ uri: ContentURI, isAvatar: Bool) -> String {
		SHA256.hash(data: Data("\(uri.string) \(isAvatar)".utf8)).map { String(format: "%02x", $0) }.joined()
	}

	/// Returns whether the file exists, and if it does, protects it from being pruned before less recently used ones.
	private static func markUsed(_ file: URL) -> Bool {
		guard FileManager.default.fileExists(atPath: file.path) else {
			return false
		}
		try? FileManager.default.setAttributes([.modificationDate: Date.now], ofItemAtPath: file.path)
		return true
	}

	/// Loads an image from the disk cache of a backend that may not have a session. Never downloads anything.
	@concurrent
	static func diskCachedImage(_ request: ImageRequest, in storage: BackendStorage) async -> LoadedImage? {
		let file = directory(in: storage).appending(path: fileName(request.uri, isAvatar: request.isAvatar))
		return markUsed(file) ? try? await decode(file, maxPixelSize: request.maxPixelSize) : nil
	}

	/// Returns the location of the file in the disk cache, downloading it first if necessary.
	@discardableResult
	func file(_ uri: ContentURI, isEncrypted: Bool, isAvatar: Bool = false) async throws -> URL {
		let name = Self.fileName(uri, isAvatar: isAvatar)
		let destination = directory.appending(path: name)
		if Self.markUsed(destination) {
			return destination
		}
		if let download = downloads[name] {
			return try await download.value
		}
		if let retryAt = failedUntil[name], retryAt > .now {
			throw URLError(.resourceUnavailable)
		}
		let download = Task {
			let temporary = try await connection.download(uri, isEncrypted: isEncrypted, isAvatar: isAvatar)
			try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
			try? FileManager.default.removeItem(at: destination)
			try FileManager.default.moveItem(at: temporary, to: destination)
			return destination
		}
		downloads[name] = download
		defer { downloads[name] = nil }
		do {
			return try await download.value
		} catch BackendError.unexpectedStatus(let status, let message) {
			failedUntil[name] = .now.addingTimeInterval(5 * 60)
			throw BackendError.unexpectedStatus(status, message)
		}
	}

	/// Returns a copy of the file with its original name, for previewing and sharing it.
	func exportFile(_ media: MediaContent) async throws -> URL {
		guard let uri = media.uri else {
			throw URLError(.badURL)
		}
		let file = try await file(uri, isEncrypted: media.isEncrypted)
		let directory = exportDirectory.appending(path: file.lastPathComponent)
		try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
		var destination = directory.appending(path: media.safeFilename)
		if destination.pathExtension.isEmpty, let source = CGImageSourceCreateWithURL(file as CFURL, nil),
			let type = CGImageSourceGetType(source).flatMap({ UTType($0 as String) }) {
			destination.appendPathExtension(for: type)
		}
		if !FileManager.default.fileExists(atPath: destination.path) {
			try FileManager.default.copyItem(at: file, to: destination)
		}
		return destination
	}

	func clear() {
		memoryCache.removeAllObjects()
		try? FileManager.default.removeItem(at: directory)
		try? FileManager.default.removeItem(at: exportDirectory)
	}

	@concurrent
	private static func decode(_ file: URL, maxPixelSize: Double) async throws -> LoadedImage {
		try await decode(try Data(contentsOf: file, options: .mappedIfSafe), maxPixelSize: maxPixelSize)
	}

	@concurrent
	static func decode(_ data: Data, maxPixelSize: Double) async throws -> LoadedImage {
		guard let source = CGImageSourceCreateWithData(data as CFData, nil) else {
			throw UnsupportedImageError()
		}
		let options: [CFString: Any] = [
			kCGImageSourceCreateThumbnailFromImageAlways: true,
			kCGImageSourceCreateThumbnailWithTransform: true,
			kCGImageSourceShouldCacheImmediately: true,
			kCGImageSourceThumbnailMaxPixelSize: maxPixelSize,
		]
		guard let image = CGImageSourceCreateThumbnailAtIndex(source, 0, options as CFDictionary) else {
			throw UnsupportedImageError()
		}
		return LoadedImage(
			image: UIImage(cgImage: image), animationData: CGImageSourceGetCount(source) > 1 ? data : nil
		)
	}

	private static func pruneDiskCache(_ directory: URL) {
		let keys: Set<URLResourceKey> = [.fileSizeKey, .contentModificationDateKey]
		let files = (try? FileManager.default.contentsOfDirectory(
			at: directory, includingPropertiesForKeys: Array(keys)
		)) ?? []
		let newestFirst = files.compactMap { url -> (url: URL, size: Int, date: Date)? in
			guard let values = try? url.resourceValues(forKeys: keys) else {
				return nil
			}
			return (url, values.fileSize ?? 0, values.contentModificationDate ?? .distantPast)
		}.sorted { $0.date > $1.date }
		var total = 0
		for file in newestFirst {
			total += file.size
			if total > maxDiskSize {
				try? FileManager.default.removeItem(at: file.url)
			}
		}
	}
}

extension MediaContent {
	fileprivate var safeFilename: String {
		let name = filename.replacing("/", with: "_")
		return name.hasPrefix(".") ? "_" + name : name
	}
}
