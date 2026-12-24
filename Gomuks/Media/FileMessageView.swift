import GomuksKit
import QuickLook
import SwiftUI

struct FileMessageView: View {
	let media: MediaContent
	var note: String?
	@Environment(Session.self) private var session
	@State private var isDownloading = false
	@State private var preview: URL?

	private var details: String {
		[media.byteCount.map { Int64($0).formatted(.byteCount(style: .file)) }, note]
			.compactMap(\.self).joined(separator: " · ")
	}

	var body: some View {
		Button(action: open) {
			HStack(spacing: 12) {
				Group {
					if isDownloading {
						ProgressView()
					} else {
						Image(systemName: "doc.fill").font(.title2).foregroundStyle(.tint)
					}
				}
				.frame(width: 36, height: 36)
				VStack(alignment: .leading, spacing: 2) {
					Text(media.filename).font(.subheadline.weight(.medium)).lineLimit(2)
					if !details.isEmpty {
						Text(details).font(.caption).foregroundStyle(.secondary)
					}
				}
			}
			.multilineTextAlignment(.leading)
			.padding(.vertical, 10)
			.padding(.leading, 10)
			.padding(.trailing, 16)
			.background(.fill.tertiary, in: .rect(cornerRadius: 16))
		}
		.buttonStyle(.plain)
		.disabled(isDownloading || media.uri == nil)
		.quickLookPreview($preview)
	}

	private func open() {
		isDownloading = true
		session.perform {
			defer { isDownloading = false }
			preview = try await session.media.exportFile(media)
		}
	}
}
