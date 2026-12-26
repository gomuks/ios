import CoreTransferable
import GomuksKit
import Observation
import PhotosUI
import SwiftUI
import UniformTypeIdentifiers

/// Media for the next message or edit: either a file that's being uploaded or something that's already on the server.
@MainActor @Observable
final class Attachment {
	enum State {
		case uploading(Double)
		case ready(JSONValue)
		case failed(String)
	}

	/// The local file, or nil if the media was already on the server.
	let file: URL?
	let name: String
	let isVoice: Bool
	private(set) var state: State
	var thumbnail: UIImage?
	@ObservationIgnored private var task: Task<Void, Never>?

	/// Formats that most other clients can't show, which the backend converts to JPEG like it does for gomuks web.
	private static let nonPortableImages: [UTType] = [.heic, .heif, .tiff, .bmp]

	init(file: URL, isVoice: Bool = false) {
		self.file = file
		self.isVoice = isVoice
		name = file.lastPathComponent
		state = .uploading(0)
	}

	init(content: JSONValue) {
		file = nil
		let media = MediaContent(content, isSticker: content["msgtype"] == "m.sticker")
		isVoice = media?.kind == .voice
		name = media?.filename ?? "Gallery"
		state = .ready(content)
	}

	/// Photos can contain their location, so `reencodeJPEG` should be used for removing the metadata from public images.
	func upload(with connection: BackendConnection, encrypt: Bool, reencodeJPEG: Bool = false) {
		guard let file else {
			return
		}
		let type = UTType(filenameExtension: file.pathExtension) ?? .data
		var query = ["encrypt": String(encrypt), "filename": name]
		if isVoice {
			query["voice_message"] = "true"
			query["encode_to"] = "audio/ogg; codecs=opus"
		} else if Self.nonPortableImages.contains(where: type.conforms) || (reencodeJPEG && type.conforms(to: .jpeg)) {
			query["encode_to"] = "image/jpeg"
			query["quality"] = "80"
			query["filename"] = file.deletingPathExtension().lastPathComponent + ".jpg"
		}
		let mimeType = type.preferredMIMEType ?? "application/octet-stream"
		state = .uploading(0)
		task = Task {
			do {
				let content = try await connection.upload(file: file, query: query, mimeType: mimeType) { progress in
					Task { @MainActor in
						if case .uploading(let previous) = self.state, progress > previous {
							self.state = .uploading(progress)
						}
					}
				}
				state = .ready(content)
			} catch {
				guard !Task.isCancelled else {
					return
				}
				state = .failed(error.localizedDescription)
			}
		}
	}

	func cancel() {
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
		let suggestedName = suggestedName ?? fallbackName
		return try await withCheckedThrowingContinuation { continuation in
			_ = loadFileRepresentation(for: type) { url, _, error in
				continuation.resume(with: Result {
					guard let url else {
						throw error ?? CocoaError(.fileReadUnknown)
					}
					var name = suggestedName ?? url.lastPathComponent
					if (name as NSString).pathExtension.isEmpty {
						name += "." + (url.pathExtension.isEmpty ? type.preferredFilenameExtension ?? "" : url.pathExtension)
					}
					return try Attachment.temporaryCopy(of: url, named: name.replacing("/", with: "_"))
				})
			}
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
