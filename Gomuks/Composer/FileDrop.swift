import GomuksKit
import SwiftUI
import UniformTypeIdentifiers

extension NSItemProvider {
	/// The type to load when attaching the item, or nil if it's text or a link that should be inserted instead.
	var attachmentType: UTType? {
		let types = registeredTypeIdentifiers.compactMap(UTType.init)
		guard let fileURL = types.first(where: { $0.conforms(to: .fileURL) }) else {
			if let mediaType {
				return mediaType
			}
			let isText = types.contains { $0.conforms(to: .url) || $0.conforms(to: .text) }
			// Macs don't provide the names of files before they're dropped, but text always includes a UTF-8 version.
			let isFile = suggestedName != nil || Platform.isMac && !types.contains(.utf8PlainText)
			return isText && !isFile || types.contains { $0.conforms(to: .url) } ? nil : types.first(where: \.isFile)
		}
		// Files can also include their name as text and their icon as an image.
		let content = types.filter { $0.isFile && !$0.conforms(to: .icns) }
		return content.first { $0.conforms(to: .image) || $0.conforms(to: .movie) }
			?? content.first { !$0.conforms(to: .plainText) } ?? fileURL
	}

	/// The type to load when pasting the item, or nil if it should be pasted as text.
	var pastedType: UTType? { Platform.isMac ? attachmentType : mediaType }

	/// Copies the item to a temporary file. Items that were dropped can only be loaded before the drop handler returns.
	func loadAttachment(
		_ type: UTType, fallbackName: String? = nil, completion: @escaping @Sendable (Result<URL, any Error>) -> Void
	) {
		guard type.conforms(to: .fileURL) else {
			loadTemporaryFile(type, fallbackName: fallbackName, completion: completion)
			return
		}
		_ = loadObject(ofClass: URL.self) { url, error in
			completion(Result {
				guard let url else {
					throw error ?? CocoaError(.fileReadUnknown)
				}
				let isScoped = url.startAccessingSecurityScopedResource()
				defer {
					if isScoped {
						url.stopAccessingSecurityScopedResource()
					}
				}
				guard try url.resourceValues(forKeys: [.isDirectoryKey]).isDirectory != true else {
					throw FolderError()
				}
				return try Attachment.temporaryCopy(of: url)
			})
		}
	}

	@MainActor
	func attachment(_ type: UTType, fallbackName: String? = nil) async throws -> URL {
		try await withCheckedThrowingContinuation { continuation in
			loadAttachment(type, fallbackName: fallbackName) { continuation.resume(with: $0) }
		}
	}
}

private struct FolderError: LocalizedError {
	var errorDescription: String? { "Folders can't be attached." }
}

extension UTType {
	fileprivate var isFile: Bool { conforms(to: .data) && !conforms(to: .url) && !conforms(to: .directory) }
}

extension RoomContext {
	/// Attaches the first file, as messages can't have more than one.
	func drop(_ providers: [NSItemProvider], session: Session) {
		let item = providers.lazy.compactMap { provider in provider.attachmentType.map { (provider, $0) } }.first
		guard let (provider, type) = item else {
			return
		}
		provider.loadAttachment(type) { result in
			Task { @MainActor in
				switch result {
				case .success(let file): self.droppedFile = file
				case .failure(let error): session.errorMessage = error.localizedDescription
				}
			}
		}
	}
}

/// Makes it possible to attach files by dropping them anywhere in a room or thread.
struct FileDropTarget: ViewModifier {
	let context: RoomContext
	@Environment(Session.self) private var session
	@State private var isTargeted = false

	func body(content: Content) -> some View {
		content
			.overlay {
				if isTargeted {
					indicator.transition(.opacity)
				}
			}
			.animation(.easeOut(duration: 0.15), value: isTargeted)
			.onDrop(of: [.item], delegate: Delegate(context: context, session: session, isTargeted: $isTargeted))
	}

	private var indicator: some View {
		Label("Drop to attach", systemImage: "arrow.down.doc")
			.font(.headline)
			.padding(.horizontal, 20)
			.padding(.vertical, 14)
			.glassEffect()
			.frame(maxWidth: .infinity, maxHeight: .infinity)
			.background(.tint.opacity(0.1), in: .rect(cornerRadius: 20))
			.overlay {
				RoundedRectangle(cornerRadius: 20).strokeBorder(.tint, style: StrokeStyle(lineWidth: 2, dash: [8, 6]))
			}
			.padding(8)
			.allowsHitTesting(false)
			.accessibilityIdentifier("drop-indicator")
	}

	private struct Delegate: DropDelegate {
		let context: RoomContext
		let session: Session
		@Binding var isTargeted: Bool

		func validateDrop(info: DropInfo) -> Bool {
			context.canAttach && info.itemProviders(for: [.item]).contains { $0.attachmentType != nil }
		}

		func dropEntered(info: DropInfo) { isTargeted = true }
		func dropExited(info: DropInfo) { isTargeted = false }
		func dropUpdated(info: DropInfo) -> DropProposal? { DropProposal(operation: .copy) }

		func performDrop(info: DropInfo) -> Bool {
			isTargeted = false
			guard context.canAttach else {
				return false
			}
			context.drop(info.itemProviders(for: [.item]), session: session)
			return true
		}
	}
}
