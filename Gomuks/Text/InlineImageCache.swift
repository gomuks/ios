import GomuksKit
import SwiftUI

/// Custom emojis that have been scaled to the size they have in text, so that messages can include them immediately.
@MainActor
final class InlineImageCache {
	private let media: MediaLoader
	private let cache = {
		let cache = NSCache<NSString, UIImage>()
		cache.totalCostLimit = 32 * 1024 * 1024
		return cache
	}()

	init(media: MediaLoader) {
		self.media = media
	}

	private static func key(_ uri: ContentURI, _ height: Double) -> NSString { "\(height) \(uri.string)" as NSString }

	func cachedImage(_ uri: ContentURI, height: Double) -> UIImage? {
		cache.object(forKey: Self.key(uri, height))
	}

	func image(_ uri: ContentURI, height: Double) async throws -> UIImage {
		if let cached = cachedImage(uri, height: height) {
			return cached
		}
		let loaded = try await media.image(ImageRequest(uri: uri, maxPixelSize: 256))
		let image = await Self.scale(loaded.image, height: height)
		let cost = image.cgImage.map { $0.bytesPerRow * $0.height } ?? 0
		cache.setObject(image, forKey: Self.key(uri, height), cost: cost)
		return image
	}

	@concurrent
	private static func scale(_ image: UIImage, height: Double) async -> UIImage {
		let original = image.size
		let scale = min(height / max(original.height, 1), height * 4 / max(original.width, 1))
		let size = CGSize(width: original.width * scale, height: original.height * scale)
		return UIGraphicsImageRenderer(size: size).image { _ in
			image.draw(in: CGRect(origin: .zero, size: size))
		}
	}
}

/// The images of one paragraph.
@MainActor @Observable
final class InlineImages {
	enum State {
		case loading
		case loaded(UIImage)
		case failed
	}

	private struct Key: Hashable {
		let uri: ContentURI
		let height: Double
	}

	private static let maxDownloads = 8
	/// Each update lays out the entire paragraph again, which is slow if there are hundreds of images.
	private static let updateInterval = Duration.milliseconds(500)

	/// Reading images from the shared cache adds them here without causing an update.
	@ObservationIgnored private var states: [Key: State] = [:]
	@ObservationIgnored private var hasChanges = false
	private var updateCount = 0

	func state(of uri: ContentURI, height: Double, in cache: InlineImageCache) -> State {
		_ = updateCount
		let key = Key(uri: uri, height: height)
		if let state = states[key] {
			return state
		}
		guard let cached = cache.cachedImage(uri, height: height) else {
			return .loading
		}
		states[key] = .loaded(cached)
		return .loaded(cached)
	}

	func load(_ uris: Set<ContentURI>, height: Double, from cache: InlineImageCache) async {
		let missing = uris.filter { uri in
			if case .loaded = states[Key(uri: uri, height: height)] { false } else { true }
		}
		guard !missing.isEmpty else {
			return
		}
		let updates = Task { try await updatePeriodically() }
		defer { updates.cancel() }
		await withTaskGroup(of: Void.self) { group in
			for (index, uri) in missing.enumerated() {
				if index >= Self.maxDownloads {
					await group.next()
				}
				guard !Task.isCancelled else {
					return
				}
				group.addTask { await self.load(uri, height: height, from: cache) }
			}
		}
		if !Task.isCancelled {
			update()
		}
	}

	private func load(_ uri: ContentURI, height: Double, from cache: InlineImageCache) async {
		let image = try? await cache.image(uri, height: height)
		if !Task.isCancelled {
			states[Key(uri: uri, height: height)] = image.map(State.loaded) ?? .failed
			hasChanges = true
		}
	}

	private func updatePeriodically() async throws {
		while true {
			try await Task.sleep(for: Self.updateInterval)
			update()
		}
	}

	private func update() {
		if hasChanges {
			hasChanges = false
			updateCount += 1
		}
	}
}

private struct ImageLoad: Hashable {
	let uris: [ContentURI]
	let height: Double
}

private struct ImageLoadModifier: ViewModifier {
	let load: ImageLoad
	let images: InlineImages
	@Environment(Session.self) private var session

	func body(content: Content) -> some View {
		content.task(id: load) {
			await images.load(Set(load.uris), height: load.height, from: session.inlineImages)
		}
	}
}

extension View {
	func loadImages(_ uris: [ContentURI], height: Double, into images: InlineImages) -> some View {
		modifier(ImageLoadModifier(load: ImageLoad(uris: uris, height: height), images: images))
	}
}
