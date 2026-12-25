import GomuksKit
import SwiftUI

struct ShareView: View {
	@State private var path: [ShareTarget]
	@State private var query = ""
	let content: SharedContent
	let onFinish: (_ isSent: Bool) -> Void

	private let targets: [ShareTarget]
	private let connection: BackendConnection?

	init(content: SharedContent, suggestedRoomID: String?, onFinish: @escaping (_ isSent: Bool) -> Void) {
		self.content = content
		self.onFinish = onFinish
		connection = KeychainItem.credentials.load().map { credentials in
			BackendConnection(credentials: credentials) { KeychainItem.credentials.save($0) }
		}
		targets = KeychainItem.shareTargets.load() ?? []
		_path = State(initialValue: targets.filter { $0.id == suggestedRoomID })
	}

	var body: some View {
		NavigationStack(path: $path) {
			Group {
				if connection == nil || targets.isEmpty {
					ContentUnavailableView(
						"Open gomuks first", systemImage: "bubble.left.and.bubble.right",
						description: Text("You need to log in and load the room list in the app before sharing.")
					)
				} else {
					roomList
				}
			}
			.navigationTitle("Share to")
			.navigationBarTitleDisplayMode(.inline)
			.toolbar {
				ToolbarItem(placement: .cancellationAction) {
					Button(role: .close) { onFinish(false) }
				}
			}
			.navigationDestination(for: ShareTarget.self) { target in
				if let connection {
					ShareComposer(content: content, target: target, connection: connection) { onFinish(true) }
				}
			}
		}
		.tint(Color("AccentColor"))
	}

	private var roomList: some View {
		let searchable = query.searchable
		let matches = targets.filter { $0.matches(searchable) }
		return List(matches) { target in
			NavigationLink(value: target) {
				HStack(spacing: 12) {
					ShareAvatar(target: target, connection: connection)
					Text(target.name).lineLimit(1)
				}
			}
		}
		.listStyle(.plain)
		.overlay {
			if matches.isEmpty {
				ContentUnavailableView.search(text: query)
			}
		}
		.searchable(text: $query, placement: .navigationBarDrawer(displayMode: .always), prompt: "Search recent rooms")
	}
}

private struct ShareComposer: View {
	@Bindable var content: SharedContent
	let target: ShareTarget
	let connection: BackendConnection
	let onSent: () -> Void

	@State private var isSending = false
	@State private var error: String?

	private var canSend: Bool {
		!content.isLoading && !isSending && content.uploads.map {
			!$0.isEmpty || !content.text.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
		} ?? false
	}

	private var hasFailedUploads: Bool {
		content.attachments.contains { if case .failed = $0.state { true } else { false } }
	}

	var body: some View {
		Form {
			if content.isLoading {
				ProgressView()
			}
			if !content.attachments.isEmpty {
				Section {
					ForEach(content.attachments, id: \.file) { AttachmentRow(attachment: $0) }
				}
			}
			Section {
				TextField(content.attachments.isEmpty ? "Message" : "Caption", text: $content.text, axis: .vertical)
					.lineLimit(3...12)
			}
			if let error = error ?? content.error {
				Text(error).foregroundStyle(.red)
			}
			if hasFailedUploads || (error != nil && content.uploads == nil) {
				Button("Retry") { Task { await upload() } }
			}
		}
		.disabled(isSending)
		.navigationTitle(target.name)
		.toolbar {
			ToolbarItem(placement: .confirmationAction) {
				if isSending {
					ProgressView()
				} else {
					Button("Send", systemImage: "arrow.up", action: send).disabled(!canSend)
				}
			}
		}
		.interactiveDismissDisabled(isSending)
		.task(id: content.isLoading) {
			if !content.isLoading {
				await upload()
			}
		}
	}

	private func upload() async {
		error = nil
		do {
			try await content.upload(to: target, with: connection)
		} catch {
			self.error = error.localizedDescription
		}
	}

	private func send() {
		isSending = true
		error = nil
		Task {
			do {
				try await content.send(to: target, with: connection)
				onSent()
			} catch {
				self.error = error.localizedDescription
				isSending = false
			}
		}
	}
}

private struct AttachmentRow: View {
	let attachment: Attachment
	@State private var thumbnail: UIImage?

	private static let thumbnailSize = 44.0

	var body: some View {
		HStack(spacing: 12) {
			Group {
				if let thumbnail {
					Image(uiImage: thumbnail).resizable().scaledToFill()
				} else {
					Image(systemName: "doc").foregroundStyle(.secondary)
				}
			}
			.frame(width: Self.thumbnailSize, height: Self.thumbnailSize)
			.background(.fill.tertiary)
			.clipShape(.rect(cornerRadius: 8))
			VStack(alignment: .leading, spacing: 4) {
				Text(attachment.name).lineLimit(1).truncationMode(.middle)
				switch attachment.state {
				case .uploading(let progress): ProgressView(value: progress)
				case .ready: Text("Uploaded").font(.caption).foregroundStyle(.secondary)
				case .failed(let error): Text(error).font(.caption).foregroundStyle(.red)
				}
			}
		}
		.task {
			guard let file = attachment.file else {
				return
			}
			// Decoding whole images could exceed the memory limit of extensions.
			let scaled = Self.thumbnailSize * 3
			thumbnail = await Self.loadThumbnail(file, size: scaled)
		}
	}

	@concurrent
	private static func loadThumbnail(_ file: URL, size: Double) async -> UIImage? {
		let options = [
			kCGImageSourceCreateThumbnailFromImageAlways: true,
			kCGImageSourceCreateThumbnailWithTransform: true,
			kCGImageSourceThumbnailMaxPixelSize: size,
		] as CFDictionary
		return CGImageSourceCreateWithURL(file as CFURL, nil)
			.flatMap { CGImageSourceCreateThumbnailAtIndex($0, 0, options) }
			.map { UIImage(cgImage: $0) }
	}
}

private struct ShareAvatar: View {
	let target: ShareTarget
	let connection: BackendConnection?
	@State private var image: UIImage?

	private static let size = 36.0

	private var id: String { target.dmUserID ?? target.id }

	var body: some View {
		Circle()
			.fill(Color.sender(id).opacity(0.2))
			.overlay {
				if let image {
					Image(uiImage: image).resizable().scaledToFill()
				} else {
					Text(MatrixID.fallbackCharacter(name: target.name, id: id))
						.font(.system(size: Self.size / 2, weight: .semibold))
						.foregroundStyle(Color.sender(id))
				}
			}
			.clipShape(.circle)
			.frame(width: Self.size, height: Self.size)
			.accessibilityHidden(true)
			.task { await load() }
	}

	private func load() async {
		guard image == nil, let connection, let uri = ContentURI(target.avatar) else {
			return
		}
		let request = URLRequest(url: connection.mediaURL(uri, isAvatar: true))
		guard let (data, response) = try? await connection.data(for: request), response.statusCode == 200 else {
			return
		}
		image = await UIImage(data: data)?.byPreparingThumbnail(ofSize: CGSize(width: Self.size * 3, height: Self.size * 3))
	}
}
