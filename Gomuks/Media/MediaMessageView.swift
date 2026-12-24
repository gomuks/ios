import GomuksKit
import QuickLook
import SwiftUI

struct MediaMessageView: View {
	let media: MediaContent
	let roomID: String

	var body: some View {
		switch media.kind {
		case .image, .video: VisualMediaView(media: media, roomID: roomID)
		case .audio, .voice: AudioMessageView(media: media)
		case .file: FileMessageView(media: media)
		}
	}
}

/// An image or video thumbnail that opens in full screen.
struct VisualMediaView: View {
	let media: MediaContent
	let roomID: String

	@Environment(Session.self) private var session
	@Environment(\.horizontalSizeClass) private var horizontalSizeClass
	@State private var isRevealed = false
	@State private var isPlayingGIF = false
	@State private var gifFailed = false
	@State private var isOpening = false
	@State private var preview: URL?
	@State private var video: PlayableVideo?

	private struct PlayableVideo: Identifiable {
		let url: URL
		var id: URL { url }
	}

	private var isHidden: Bool {
		!isRevealed && (media.contentWarning != nil || !session.preferences.bool(.showMediaPreviews, roomID: roomID))
	}

	private var size: CGSize {
		let maxSize = horizontalSizeClass == .compact ? 340.0 : 480.0
		return media.displaySize(fitting: CGSize(width: maxSize, height: maxSize))
	}

	private var imageRequest: ImageRequest? {
		if media.kind == .video {
			media.thumbnailURI.map { ImageRequest(uri: $0, isEncrypted: media.isThumbnailEncrypted) }
		} else {
			media.uri.map { ImageRequest(uri: $0, isEncrypted: media.isEncrypted) }
		}
	}

	private var shouldPlayGIF: Bool {
		media.isGIF && !gifFailed
			&& (isPlayingGIF || session.preferences.bool(.autoplayGIFs, roomID: roomID))
	}

	var body: some View {
		Button(action: tapped) {
			ZStack {
				BlurhashView(hash: media.blurhash)
				if isHidden {
					hiddenOverlay
				} else {
					content
				}
			}
			.frame(maxWidth: size.width, maxHeight: size.height)
			.aspectRatio(size.width / size.height, contentMode: .fit)
			.clipShape(.rect(cornerRadius: 12))
			.contentShape(.rect(cornerRadius: 12))
		}
		.buttonStyle(.plain)
		.disabled(media.uri == nil)
		.accessibilityLabel(media.filename)
		.quickLookPreview($preview)
		.fullScreenCover(item: $video) { FullScreenVideo(media: media, url: $0.url) }
	}

	private var hiddenOverlay: some View {
		let icon = media.contentWarning == nil ? "eye" : "eye.slash"
		return Group {
			if size.width > 160 {
				Label(media.contentWarning ?? "Show \(media.kind == .video ? "video" : "image")", systemImage: icon)
			} else {
				Image(systemName: icon)
			}
		}
		.fixedSize()
		.font(.subheadline.weight(.medium))
		.padding(.horizontal, 14)
		.padding(.vertical, 8)
		.background(.regularMaterial, in: .capsule)
		.padding(8)
	}

	@ViewBuilder
	private var content: some View {
		if shouldPlayGIF, let uri = media.uri {
			LoopingVideo(url: session.client.playableMediaURL(uri, isEncrypted: media.isEncrypted)) {
				gifFailed = true
			}
		} else if let imageRequest {
			RemoteImage(request: imageRequest) { error in
				if let error {
					VStack {
						Image(systemName: "photo.badge.exclamationmark").font(.title2)
						Text(error.localizedDescription).font(.caption)
					}
					.foregroundStyle(.secondary)
					.padding(8)
				} else {
					ProgressView()
				}
			}
			.frame(maxWidth: .infinity, maxHeight: .infinity)
		}
		if isOpening {
			ProgressView()
				.padding(12)
				.background(.regularMaterial, in: .circle)
		} else if media.kind == .video, !shouldPlayGIF {
			Group {
				if media.isGIF, !gifFailed {
					Text("GIF").font(.headline)
				} else {
					Image(systemName: "play.fill").font(.title2)
				}
			}
			.frame(width: 52, height: 52)
			.background(.regularMaterial, in: .circle)
			.overlay(alignment: .bottom) {
				if let duration = media.duration, !media.isGIF {
					Text(duration.durationDescription)
						.font(.caption.monospacedDigit())
						.fixedSize()
						.offset(y: 22)
				}
			}
		}
	}

	private func tapped() {
		guard let uri = media.uri else {
			return
		}
		if isHidden {
			withAnimation { isRevealed = true }
		} else if media.isGIF, !gifFailed, !shouldPlayGIF {
			isPlayingGIF = true
		} else if media.kind == .video {
			session.audio.stop()
			video = PlayableVideo(url: session.client.playableMediaURL(uri, isEncrypted: media.isEncrypted))
		} else {
			isOpening = true
			session.perform {
				defer { isOpening = false }
				preview = try await session.media.exportFile(media)
			}
		}
	}
}
