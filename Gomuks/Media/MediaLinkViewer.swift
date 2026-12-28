import GomuksKit
import SwiftUI

/// Opens an `mxc://` link in full screen. The type of the file is only known after asking the backend.
struct MediaLinkViewer: View {
	let uri: ContentURI
	let dismiss: () -> Void

	@Environment(Session.self) private var session
	@State private var media: MediaContent?
	@State private var error: (any Error)?

	static func present(_ uri: ContentURI, session: Session) {
		UIApplication.shared.presentFullScreen { dismiss in
			MediaLinkViewer(uri: uri, dismiss: dismiss).modifier(Themed()).environment(session)
		}
	}

	var body: some View {
		switch media?.kind {
		case .image:
			if let media {
				ImageViewer(media: media, dismiss: dismiss)
			}
		case .video:
			if let media {
				FullScreenVideo(media: media, url: session.client.playableMediaURL(uri, isEncrypted: false))
					.onAppear { session.audio.stop() }
			}
		case .audio, .voice, .file, nil:
			details
		}
	}

	private var details: some View {
		ZStack {
			Color.black.ignoresSafeArea()
			if let media {
				ContentUnavailableView {
					Label(media.filename, systemImage: media.kind == .file ? "doc" : "waveform")
				} description: {
					if let size = media.byteCount {
						Text(Int64(size), format: .byteCount(style: .file))
					}
				} actions: {
					ShareMediaButton(media: media, title: "Download", icon: "arrow.down.circle")
						.buttonStyle(.glassProminent)
				}
			} else if let error {
				ContentUnavailableView(
					"Can't open file", systemImage: "exclamationmark.triangle", description: Text(error.localizedDescription)
				)
			} else {
				ProgressView()
			}
		}
		.overlay(alignment: .topLeading) {
			Button("Close", systemImage: "xmark", action: dismiss)
				.labelStyle(.iconOnly)
				.buttonStyle(.glass)
				.buttonBorderShape(.circle)
				.controlSize(.large)
				.padding(.horizontal)
		}
		.environment(\.colorScheme, .dark)
		.accessibilityAction(.escape, dismiss)
		.dialogKeys(cancel: dismiss)
		.task {
			do {
				media = try await session.client.connection.mediaDetails(uri)
			} catch {
				self.error = error
			}
		}
	}
}
