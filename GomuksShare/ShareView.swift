import GomuksKit
import SwiftUI

/// A backend that messages can be shared with.
struct ShareBackend: Identifiable {
	let profile: BackendProfile
	let storage: BackendStorage
	let connection: any BackendConnection
	let destinations: [ShareDestination]

	var id: BackendID { profile.id }

	static func all() -> [ShareBackend] {
		BackendRegistry().load().compactMap { profile in
			let storage = BackendStorage(profile.id)
			guard let connection = storage.connect(to: profile.location), let targets = storage.shareTargets.load(),
				!targets.isEmpty
			else {
				return nil
			}
			return ShareBackend(profile: profile, storage: storage, connection: connection, destinations: targets.map {
				ShareDestination(backendID: profile.id, connection: connection, target: $0)
			})
		}
	}

	/// Returns nil if the permissions couldn't be checked.
	func loadReadOnlyRooms() async -> Set<String>? {
		guard let userID = profile.user?.id,
			let rooms = try? await connection.readOnlyRooms(in: destinations.map(\.target), userID: userID)
		else {
			return nil
		}
		storage.readOnlyRooms.save(rooms)
		return rooms
	}
}

struct ShareView: View {
	@State private var path: [ShareDestination]
	@State private var query = ""
	/// Starts with the results of the previous check, so that rooms don't usually disappear while choosing one.
	@State private var readOnlyRooms: [BackendID: Set<String>]
	let content: SharedContent
	let onFinish: (_ isSent: Bool) -> Void

	private let backends: [ShareBackend]

	init(content: SharedContent, suggestedRoom: RoomReference?, onFinish: @escaping (_ isSent: Bool) -> Void) {
		self.content = content
		self.onFinish = onFinish
		let backends = ShareBackend.all()
		self.backends = backends
		_readOnlyRooms = State(initialValue: Dictionary(uniqueKeysWithValues: backends.map {
			($0.id, $0.storage.readOnlyRooms.load() ?? [])
		}))
		_path = State(initialValue: backends.flatMap(\.destinations).filter { $0.id == suggestedRoom })
	}

	var body: some View {
		NavigationStack(path: $path) {
			Group {
				if backends.isEmpty {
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
			.navigationDestination(for: ShareDestination.self) { destination in
				ShareComposer(content: content, destination: destination, isReadOnly: isReadOnly(destination)) {
					onFinish(true)
				}
			}
		}
		.task { await checkPermissions() }
		.tint(Color("AccentColor"))
	}

	private func isReadOnly(_ destination: ShareDestination) -> Bool {
		readOnlyRooms[destination.backendID]?.contains(destination.target.id) ?? false
	}

	private func checkPermissions() async {
		await withTaskGroup { group in
			for backend in backends {
				group.addTask { (backend.id, await backend.loadReadOnlyRooms()) }
			}
			for await (id, rooms) in group {
				if let rooms {
					withAnimation { readOnlyRooms[id] = rooms }
				}
			}
		}
	}

	private var roomList: some View {
		let searchable = query.searchable
		let matches = backends.map { backend in
			(backend.profile, backend.destinations.filter { $0.target.matches(searchable) && !isReadOnly($0) })
		}.filter { !$0.1.isEmpty }
		return List {
			ForEach(matches, id: \.0.id) { profile, destinations in
				if backends.count > 1 {
					Section(profile.title) { rows(destinations) }
				} else {
					rows(destinations)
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

	private func rows(_ destinations: [ShareDestination]) -> some View {
		ForEach(destinations) { destination in
			NavigationLink(value: destination) {
				HStack(spacing: 12) {
					ShareAvatar(destination: destination)
					Text(destination.target.name).lineLimit(1)
				}
			}
		}
	}
}

private struct ShareComposer: View {
	@Bindable var content: SharedContent
	let destination: ShareDestination
	let isReadOnly: Bool
	let onSent: () -> Void

	@State private var isSending = false
	@State private var error: String?

	private var canSend: Bool {
		!isReadOnly && !content.isLoading && !isSending && content.uploads(for: destination).map {
			!$0.isEmpty || !content.text.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
		} ?? false
	}

	private var hasFailedUploads: Bool {
		content.attachments.contains { if case .failed = $0.state { true } else { false } }
	}

	var body: some View {
		Form {
			if isReadOnly {
				Text("You don't have permission to send messages in this room").foregroundStyle(.secondary)
			}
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
			if hasFailedUploads || (error != nil && content.uploads(for: destination) == nil) {
				Button("Retry") { Task { await upload() } }
			}
		}
		.disabled(isSending)
		.navigationTitle(destination.target.name)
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
		.navigationBarBackButtonHidden(isSending)
		.task(id: content.isLoading) {
			if !content.isLoading {
				await upload()
			}
		}
	}

	private func upload() async {
		error = nil
		do {
			try await content.upload(to: destination)
		} catch is CancellationError {
		} catch {
			self.error = error.localizedDescription
		}
	}

	private func send() {
		isSending = true
		error = nil
		Task {
			do {
				try await content.send(to: destination)
				onSent()
			} catch is CancellationError {
				isSending = false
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
	let destination: ShareDestination
	@State private var image: UIImage?

	private static let size = 36.0

	private var target: ShareTarget { destination.target }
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
		guard image == nil, let uri = ContentURI(target.avatar) else {
			return
		}
		guard let file = try? await destination.connection.download(uri, isEncrypted: false, isAvatar: true) else {
			return
		}
		defer { try? FileManager.default.removeItem(at: file) }
		let size = CGSize(width: Self.size * 3, height: Self.size * 3)
		image = await UIImage(contentsOfFile: file.path)?.byPreparingThumbnail(ofSize: size)
	}
}
