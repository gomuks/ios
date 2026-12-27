import CoreTransferable
import GomuksKit
import Observation
import PhotosUI
import SwiftUI
import UniformTypeIdentifiers

/// Media for the next message or edit: either a file that's being uploaded or something that's already on the server.
@MainActor @Observable
final class Attachment: Identifiable {
	enum State {
		case uploading(Double)
		case ready(JSONValue)
		case failed(String)
	}

	/// The local file, or nil if the media was already on the server.
	let file: URL?
	/// How to upload the file, or nil if the media was already on the server.
	var options: UploadOptions?
	let isVoice: Bool
	/// Only has an effect if `canBeSpoiler` is true.
	var isSpoiler = false
	private(set) var state: State
	var thumbnail: UIImage?
	private let uploadedName: String
	@ObservationIgnored private var task: Task<Void, Never>?
	/// Changes when an upload is started or cancelled, as results of old ones may still arrive after that.
	@ObservationIgnored private var uploadID = UUID()

	init(file: URL, isVoice: Bool = false) {
		self.file = file
		self.isVoice = isVoice
		uploadedName = file.lastPathComponent
		let mimeType = UTType(filenameExtension: file.pathExtension)?.preferredMIMEType
		options = UploadOptions(
			filename: file.lastPathComponent, mimeType: mimeType ?? "application/octet-stream", isVoice: isVoice
		)
		state = .uploading(0)
	}

	init(content: JSONValue) {
		file = nil
		let media = MediaContent(content, isSticker: content["msgtype"] == "m.sticker")
		isVoice = media?.kind == .voice
		uploadedName = media?.filename ?? "Gallery"
		isSpoiler = media?.isSpoiler ?? false
		state = .ready(content)
	}

	var name: String { options?.filename ?? uploadedName }

	/// Only images and videos have a preview that can be hidden.
	var canBeSpoiler: Bool {
		if case .ready(let content) = state {
			let kind = MediaContent(content)?.kind
			return kind == .image || kind == .video
		}
		return options.map { !$0.sendAsFile && ($0.kind == .image || $0.kind == .video) } ?? false
	}

	/// The content to send, or nil if the file hasn't been uploaded yet.
	var content: JSONValue? {
		guard case .ready(let content) = state else {
			return nil
		}
		return canBeSpoiler ? content.settingSpoiler(isSpoiler) : content
	}

	func upload(with connection: any BackendConnection) {
		guard let file, let options else {
			return
		}
		cancel()
		let id = uploadID
		state = .uploading(0)
		task = Task {
			do {
				let content = try await connection.upload(file: file, options: options) { progress in
					Task { @MainActor in
						if id == self.uploadID, case .uploading(let previous) = self.state, progress > previous {
							self.state = .uploading(progress)
						}
					}
				}
				guard id == uploadID else {
					return
				}
				state = .ready(content)
			} catch {
				guard id == uploadID else {
					return
				}
				state = .failed(error.localizedDescription)
			}
		}
	}

	func cancel() {
		uploadID = UUID()
		task?.cancel()
	}

	func discard() {
		cancel()
		if let file {
			try? FileManager.default.removeItem(at: file.deletingLastPathComponent())
		}
	}

	/// Copies a file to its own temporary directory, so that it stays available with its original name.
	nonisolated static func temporaryCopy(of url: URL, named name: String? = nil) throws -> URL {
		let destination = try temporaryFile(named: name ?? url.lastPathComponent)
		try FileManager.default.copyItem(at: url, to: destination)
		return destination
	}

	nonisolated static func temporaryFile(named name: String) throws -> URL {
		let directory = URL.temporaryDirectory.appending(path: "upload/\(UUID().uuidString)")
		try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
		return directory.appending(path: name)
	}
}

extension NSItemProvider {
	/// The type of the image or video in the item, or nil if it's primarily text.
	var mediaType: UTType? {
		let types = registeredTypeIdentifiers.compactMap(UTType.init)
		guard !types.contains(where: { $0.conforms(to: .plainText) }) else {
			return nil
		}
		return types.first { $0.conforms(to: .gif) } ?? types.first { $0.conforms(to: .image) || $0.conforms(to: .movie) }
	}

	@MainActor
	func temporaryFile(_ type: UTType, fallbackName: String? = nil) async throws -> URL {
		try await withCheckedThrowingContinuation { continuation in
			loadTemporaryFile(type, fallbackName: fallbackName) { continuation.resume(with: $0) }
		}
	}

	/// Items that were dropped can only be loaded if this is called before the drop handler returns.
	func loadTemporaryFile(
		_ type: UTType, fallbackName: String? = nil, completion: @escaping @Sendable (Result<URL, any Error>) -> Void
	) {
		let suggestedName = suggestedName ?? fallbackName
		_ = loadFileRepresentation(for: type) { url, _, error in
			completion(Result {
				guard let url else {
					throw error ?? CocoaError(.fileReadUnknown)
				}
				var name = suggestedName ?? url.lastPathComponent
				let pathExtension = url.pathExtension.isEmpty ? type.preferredFilenameExtension ?? "" : url.pathExtension
				if (name as NSString).pathExtension.isEmpty, !pathExtension.isEmpty {
					name += "." + pathExtension
				}
				return try Attachment.temporaryCopy(of: url, named: name.replacing("/", with: "_"))
			})
		}
	}
}

/// A photo or video picked from the photo library.
struct PickedMedia: Transferable {
	let file: URL

	static var transferRepresentation: some TransferRepresentation {
		FileRepresentation(importedContentType: .movie) { try PickedMedia($0) }
		FileRepresentation(importedContentType: .image) { try PickedMedia($0) }
	}

	private init(_ received: ReceivedTransferredFile) throws {
		file = try Attachment.temporaryCopy(of: received.file)
	}
}
