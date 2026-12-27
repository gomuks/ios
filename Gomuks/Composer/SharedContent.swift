import GomuksKit
import Observation
import UniformTypeIdentifiers
import UIKit

/// A room of any backend that something can be shared to.
struct ShareDestination: Identifiable, Hashable {
	let backendID: BackendID
	let connection: any BackendConnection
	let target: ShareTarget

	var id: RoomReference { RoomReference(backendID: backendID, roomID: target.id) }

	static func == (left: Self, right: Self) -> Bool { left.id == right.id }
	func hash(into hasher: inout Hasher) { hasher.combine(id) }
}

/// The text and files that are being shared.
@MainActor @Observable
final class SharedContent {
	var text = ""
	private(set) var attachments: [Attachment] = []
	private(set) var isLoading = true
	private(set) var error: String?
	/// What the attachments have been uploaded for.
	private var uploadTarget: (backendID: BackendID, isEncrypted: Bool)?
	/// The room that `uploadTarget` is known to be correct for. Nil while checking if a room is encrypted.
	private var checkedRoom: RoomReference?
	/// Incremented to ignore the results of older checks.
	@ObservationIgnored private var checkID = 0

	/// Uploaded files that can be sent to the room, or nil if they aren't ready or were uploaded for another room.
	func uploads(for destination: ShareDestination) -> [JSONValue]? {
		guard attachments.isEmpty || checkedRoom == destination.id else {
			return nil
		}
		let contents = attachments.compactMap { attachment -> JSONValue? in
			if case .ready(let content) = attachment.state { content } else { nil }
		}
		return contents.count == attachments.count ? contents : nil
	}

	init(attachments: [Attachment]) {
		self.attachments = attachments
		isLoading = false
	}

	init(_ context: NSExtensionContext?) {
		let items = (context?.inputItems ?? []).compactMap { $0 as? NSExtensionItem }
		Task {
			do {
				for provider in items.flatMap({ $0.attachments ?? [] }) {
					try await load(provider)
				}
				if text.isEmpty, attachments.isEmpty {
					text = items.compactMap(\.attributedContentText?.string).joined(separator: "\n")
				}
			} catch {
				self.error = error.localizedDescription
			}
			isLoading = false
		}
	}

	private func load(_ provider: NSItemProvider) async throws {
		let types = provider.registeredTypeIdentifiers.compactMap(UTType.init)
		let isFile = types.contains { $0.conforms(to: .fileURL) }
		if let type = provider.mediaType {
			attachments.append(Attachment(file: try await provider.temporaryFile(type)))
		} else if !isFile, types.contains(where: { $0.conforms(to: .url) }) {
			append(try await provider.loadString(NSURL.self) { $0.absoluteString ?? "" })
		} else if !isFile, types.contains(where: { $0.conforms(to: .plainText) }) {
			append(try await provider.loadString(NSString.self) { $0 as String })
		} else if let type = types.first(where: { $0.conforms(to: .data) && !$0.conforms(to: .url) }) {
			attachments.append(Attachment(file: try await provider.temporaryFile(type)))
		}
	}

	private func append(_ newText: String?) {
		if let newText, !newText.isEmpty {
			text += text.isEmpty ? newText : "\n\(newText)"
		}
	}

	func upload(to destination: ShareDestination) async throws {
		checkID += 1
		checkedRoom = nil
		guard !attachments.isEmpty else {
			return
		}
		startUploads(for: destination, isEncrypted: try await checkEncryption(of: destination))
	}

	private func checkEncryption(of destination: ShareDestination) async throws -> Bool {
		let id = checkID
		let isEncrypted = try await destination.connection.isEncrypted(destination.target)
		// Another room may have been chosen in the meantime.
		guard id == checkID else {
			throw CancellationError()
		}
		return isEncrypted
	}

	/// Uploads that are finished or in progress are only kept if they're for the same backend and type of room.
	private func startUploads(for destination: ShareDestination, isEncrypted: Bool) {
		let isReusable = uploadTarget.map { $0 == (destination.backendID, isEncrypted) } ?? false
		for attachment in attachments {
			if case .failed = attachment.state {} else if isReusable {
				continue
			}
			attachment.options?.encrypt = isEncrypted
			attachment.upload(with: destination.connection)
		}
		uploadTarget = (destination.backendID, isEncrypted)
		checkedRoom = destination.id
	}

	func send(to destination: ShareDestination) async throws {
		guard let uploads = uploads(for: destination) else {
			throw CancellationError()
		}
		guard !uploads.isEmpty else {
			try await destination.connection.send(text, to: destination.target)
			return
		}
		// Encryption may have been enabled while writing the message.
		let isEncrypted = try await checkEncryption(of: destination)
		guard let uploadTarget, uploadTarget == (destination.backendID, isEncrypted) else {
			startUploads(for: destination, isEncrypted: isEncrypted)
			throw EncryptionChangedError()
		}
		while let attachment = attachments.first {
			guard checkedRoom == destination.id, case .ready(let content) = attachment.state else {
				throw CancellationError()
			}
			try await destination.connection.send(text, content: content, to: destination.target)
			// If sending fails, trying again must not resend the files that were already sent.
			attachments.removeAll { $0 === attachment }
			attachment.discard()
			text = ""
		}
	}

	func discard() {
		attachments.forEach { $0.discard() }
	}
}

struct EncryptionChangedError: LocalizedError {
	let errorDescription: String? = """
		The encryption settings of the room have changed, so the files are being uploaded again. \
		Try sending again when they're ready.
		"""
}

extension NSItemProvider {
	@MainActor
	fileprivate func loadString<Value: NSItemProviderReading & SendableMetatype>(
		_ type: Value.Type, convert: @escaping @Sendable (Value) -> String
	) async throws -> String? {
		try await withCheckedThrowingContinuation { continuation in
			_ = loadObject(ofClass: type) { value, error in
				if let error {
					continuation.resume(throwing: error)
				} else {
					continuation.resume(returning: (value as? Value).map(convert))
				}
			}
		}
	}
}
