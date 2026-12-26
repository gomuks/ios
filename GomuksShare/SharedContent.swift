import GomuksKit
import Observation
import UniformTypeIdentifiers
import UIKit

/// The text and files that are being shared.
@MainActor @Observable
final class SharedContent {
	var text = ""
	private(set) var attachments: [Attachment] = []
	private(set) var isLoading = true
	private(set) var error: String?
	/// Where the attachments have been uploaded for.
	private var uploadTarget: (backendID: BackendID, isEncrypted: Bool)?

	/// Uploaded files that can be sent, or nil if some haven't been uploaded yet.
	var uploads: [JSONValue]? {
		let contents = attachments.compactMap { attachment -> JSONValue? in
			if case .ready(let content) = attachment.state { content } else { nil }
		}
		return contents.count == attachments.count ? contents : nil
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
		guard !attachments.isEmpty else {
			return
		}
		let encrypt = try await destination.connection.isEncrypted(destination.target)
		for attachment in attachments {
			if case .failed = attachment.state {
				attachment.options?.encrypt = encrypt
				attachment.upload(with: destination.connection)
			} else if uploadTarget.map({ $0 != (destination.backendID, encrypt) }) ?? true {
				attachment.cancel()
				attachment.options?.encrypt = encrypt
				attachment.upload(with: destination.connection)
			}
		}
		uploadTarget = (destination.backendID, encrypt)
	}

	func send(to destination: ShareDestination) async throws {
		guard let uploads else {
			return
		}
		guard !uploads.isEmpty else {
			try await destination.connection.send(text, to: destination.target)
			return
		}
		for upload in uploads {
			try await destination.connection.send(text, content: upload, to: destination.target)
			// If sending fails, trying again must not resend the files that were already sent.
			attachments.removeFirst().discard()
			text = ""
		}
	}

	func discard() {
		attachments.forEach { $0.discard() }
	}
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
