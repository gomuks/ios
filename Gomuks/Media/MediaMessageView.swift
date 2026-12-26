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
	/// Overrides the default size limit.
	var maxSize: CGSize?

	@Environment(Session.self) private var session
	@Environment(\.horizontalSizeClass) private var horizontalSizeClass
	@State private var isRevealed = false
	@State private var isPlayingGIF = false
	@State private var gifFailed = false
	@State private var video: PlayableVideo?

	private struct PlayableVideo: Identifiable {
		let url: URL
		var id: URL { url }
	}

	private var isHidden: Bool {
		!isRevealed && (media.isSpoiler || !session.preferences.bool(.showMediaPreviews, roomID: roomID))
	}

	private var size: CGSize {
		let defaultLimit = horizontalSizeClass == .compact ? 340.0 : 480.0
		return media.displaySize(fitting: maxSize ?? CGSize(width: defaultLimit, height: defaultLimit))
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
				if isHidden {
					BlurhashView(hash: media.blurhash)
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
		.accessibilityValue(isHidden && media.isSpoiler ? "Hidden spoiler" : "")
		.fullScreenCover(item: $video) { FullScreenVideo(media: media, url: $0.url) }
	}

	@ViewBuilder
	private var hiddenOverlay: some View {
		if media.isSpoiler {
			Color.black.opacity(0.3)
			SpoilerEffect(style: .media)
			if let reason = media.spoilerReason {
				hiddenLabel(reason, icon: "eye.slash")
			}
		} else {
			hiddenLabel("Show \(media.kind == .video ? "video" : "image")", icon: "eye")
		}
	}

	private func hiddenLabel(_ title: String, icon: String) -> some View {
		Group {
			if size.width > 160 {
				Label(title, systemImage: icon).lineLimit(2)
			} else {
				Image(systemName: icon)
			}
		}
		.font(.subheadline.weight(.medium))
		.padding(.horizontal, 14)
		.padding(.vertical, 8)
		.background(.regularMaterial, in: .capsule)
		.padding(8)
	}

	@ViewBuilder
	private var content: some View {
		if shouldPlayGIF, let uri = media.uri {
			BlurhashView(hash: media.blurhash)
			LoopingVideo(url: session.client.playableMediaURL(uri, isEncrypted: media.isEncrypted)) {
				gifFailed = true
			}
		} else if let imageRequest {
			RemoteImage(request: imageRequest) { error in
				ZStack {
					BlurhashView(hash: media.blurhash)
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
			}
			.frame(maxWidth: .infinity, maxHeight: .infinity)
		} else {
			BlurhashView(hash: media.blurhash)
		}
		if media.kind == .video, !shouldPlayGIF {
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
						.padding(.horizontal, 8)
						.padding(.vertical, 2)
						.background(.regularMaterial, in: .capsule)
						.fixedSize()
						.offset(y: 28)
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
			ImageViewer.present(media, session: session)
		}
	}
}
