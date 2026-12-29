import GomuksKit
import XCTest

@testable import Gomuks

@MainActor
final class SharedContentTests: XCTestCase {
	private let (first, second) = (ShareConnection("first"), ShareConnection("second"))

	private func destination(_ connection: ShareConnection, _ roomID: String) -> ShareDestination {
		ShareDestination(
			backendID: BackendID(rawValue: connection.name), connection: connection,
			target: ShareTarget(id: roomID, name: roomID)
		)
	}

	private func content(files: Int = 1) throws -> SharedContent {
		let content = SharedContent(attachments: try (0..<files).map { index in
			let file = try Attachment.temporaryFile(named: "\(index).txt")
			try Data("test".utf8).write(to: file)
			return Attachment(file: file)
		})
		addTeardownBlock { @MainActor in content.discard() }
		return content
	}

	private func wait(until condition: () -> Bool, line: UInt = #line) async throws {
		for _ in 0..<500 where !condition() {
			try await Task.sleep(for: .milliseconds(10))
		}
		XCTAssertTrue(condition(), line: line)
	}

	private func assertCannotSend(_ content: SharedContent, to destination: ShareDestination) async {
		XCTAssertNil(content.uploads(for: destination))
		do {
			try await content.send(to: destination)
			XCTFail("Sent a file that was uploaded for another room")
		} catch {}
	}

	func testDoesNotSendUploadsForAnotherRoom() async throws {
		let content = try content()
		let (plain, encrypted) = (destination(first, "!plain"), destination(second, "!encrypted"))
		try await content.upload(to: plain)
		try await wait { content.uploads(for: plain) != nil }
		await assertCannotSend(content, to: encrypted)

		second.holdsLookups = true
		let upload = Task { try await content.upload(to: encrypted) }
		try await wait { second.heldLookups.count == 1 }
		await assertCannotSend(content, to: encrypted)
		await assertCannotSend(content, to: plain)
		second.finishLookups(.failure(BackendError.invalidResponse))
		let result = await upload.result
		XCTAssertThrowsError(try result.get())
		await assertCannotSend(content, to: encrypted)

		second.holdsLookups = false
		try await content.upload(to: encrypted)
		try await wait { content.uploads(for: encrypted) != nil }
		try await content.send(to: encrypted)
		XCTAssertEqual(first.sent, [])
		XCTAssertEqual(second.sent, ["second encrypted"])
	}

	func testIgnoresOldLookups() async throws {
		let content = try content()
		let (plain, encrypted) = (destination(first, "!plain"), destination(second, "!encrypted"))
		first.holdsLookups = true
		let upload = Task { try await content.upload(to: plain) }
		try await wait { first.heldLookups.count == 1 }
		try await content.upload(to: encrypted)
		first.finishLookups(.success(false))
		let result = await upload.result
		XCTAssertThrowsError(try result.get()) { XCTAssertTrue($0 is CancellationError) }
		try await wait { content.uploads(for: encrypted) != nil }
		XCTAssertEqual(first.uploadCount, 0)
		XCTAssertEqual(content.uploads(for: encrypted), ["second encrypted"])
	}

	func testIgnoresResultsOfCancelledUploads() async throws {
		let content = try content()
		let (plain, encrypted) = (destination(first, "!plain"), destination(second, "!encrypted"))
		first.holdsUploads = true
		second.holdsUploads = true
		try await content.upload(to: plain)
		try await wait { first.heldUploads.count == 1 }
		try await content.upload(to: encrypted)
		try await wait { second.heldUploads.count == 1 }
		first.finishUploads()
		try await Task.sleep(for: .milliseconds(100))
		XCTAssertNil(content.uploads(for: encrypted))
		second.finishUploads()
		try await wait { content.uploads(for: encrypted) != nil }
		XCTAssertEqual(content.uploads(for: encrypted), ["second encrypted"])
	}

	func testReusesUploadsForSimilarRooms() async throws {
		let content = try content()
		try await content.upload(to: destination(first, "!plain"))
		let other = destination(first, "!other")
		try await content.upload(to: other)
		try await wait { content.uploads(for: other) != nil }
		XCTAssertEqual(first.uploadCount, 1)
	}

	func testUploadsAgainIfEncryptionWasEnabled() async throws {
		let content = try content()
		let room = destination(first, "!plain")
		try await content.upload(to: room)
		try await wait { content.uploads(for: room) != nil }
		first.encryptedRooms.insert("!plain")
		do {
			try await content.send(to: room)
			XCTFail("Sent an unencrypted file to an encrypted room")
		} catch {
			XCTAssertTrue(error is EncryptionChangedError)
		}
		try await wait { content.uploads(for: room) != nil }
		try await content.send(to: room)
		XCTAssertEqual(first.sent, ["first encrypted"])
	}

	func testStopsSendingIfRoomChanges() async throws {
		let content = try content(files: 2)
		let (plain, encrypted) = (destination(first, "!plain"), destination(second, "!encrypted"))
		try await content.upload(to: plain)
		try await wait { content.uploads(for: plain) != nil }
		first.onSend = { try? await content.upload(to: encrypted) }
		do {
			try await content.send(to: plain)
			XCTFail("Sent all files")
		} catch {
			XCTAssertTrue(error is CancellationError)
		}
		XCTAssertEqual(first.sent, ["first plain"])
		try await wait { content.uploads(for: encrypted)?.count == 1 }
	}

	func testSendsTextWithoutLookup() async throws {
		let content = SharedContent(attachments: [])
		content.text = "hello"
		let room = destination(first, "!plain")
		first.holdsLookups = true
		XCTAssertEqual(content.uploads(for: room), [])
		try await content.send(to: room)
		XCTAssertEqual(first.sent, ["hello"])
	}
}

/// Finishes requests when told to, even if they've been cancelled.
@MainActor
private final class ShareConnection: BackendConnection {
	nonisolated let name: String
	var encryptedRooms: Set = ["!encrypted"]
	var holdsLookups = false
	var holdsUploads = false
	var onSend: () async -> Void = {}
	private(set) var heldLookups: [CheckedContinuation<Bool, any Error>] = []
	private(set) var heldUploads: [CheckedContinuation<Void, Never>] = []
	private(set) var uploadCount = 0
	private(set) var sent: [JSONValue] = []

	nonisolated var webAddress: URL? { nil }

	init(_ name: String) {
		self.name = name
	}

	func finishLookups(_ result: Result<Bool, any Error>) {
		heldLookups.forEach { $0.resume(with: result) }
		heldLookups = []
	}

	func finishUploads() {
		heldUploads.forEach { $0.resume() }
		heldUploads = []
	}

	func authenticate() async throws {}

	func execute(_ command: String, _ data: JSONValue, stream: StreamPosition?) async throws -> JSONValue {
		guard command == "get_specific_room_state" else {
			sent.append(data["base_content"] ?? data["text"] ?? .null)
			await onSend()
			return .null
		}
		var isEncrypted = encryptedRooms.contains(data["keys"]?.array?.first?["room_id"]?.string ?? "")
		if holdsLookups {
			isEncrypted = try await withCheckedThrowingContinuation { heldLookups.append($0) }
		}
		return .array(isEncrypted ? ["event"] : [])
	}

	func upload(
		file: URL, options: UploadOptions, onProgress: @escaping @Sendable (Double) -> Void
	) async throws -> JSONValue {
		uploadCount += 1
		if holdsUploads {
			await withCheckedContinuation { heldUploads.append($0) }
		}
		return .string("\(name) \(options.encrypt ? "encrypted" : "plain")")
	}

	func openEventStream(
		position: StreamPosition, serverTimestamp: Int?
	) -> AsyncThrowingStream<StreamMessage, any Error> {
		AsyncThrowingStream { $0.finish() }
	}

	func ping(_ position: StreamPosition) async throws -> PingResult { .ok }

	func download(_ uri: ContentURI, isEncrypted: Bool, isAvatar: Bool) async throws -> URL {
		throw BackendError.invalidResponse
	}

	func mediaDetails(_ uri: ContentURI) async throws -> MediaContent { throw BackendError.invalidResponse }

	nonisolated func playableURL(_ uri: ContentURI, isEncrypted: Bool, authToken: String?) -> URL {
		URL(filePath: "/dev/null")
	}

	func codeTheme(_ name: String) async throws -> String { throw BackendError.invalidResponse }

	func urlPreview(_ link: String, encrypt: Bool) async throws -> JSONValue { throw BackendError.invalidResponse }
}
