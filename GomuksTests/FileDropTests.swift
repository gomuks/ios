import SwiftUI
import UniformTypeIdentifiers
import XCTest

@testable import Gomuks
@testable import GomuksKit

/// Drops items on the views without the system's drag and drop session, which UI tests can't start from another app.
@MainActor
final class FileDropTests: XCTestCase {
	private let storage = BackendStorage(.random())
	private let roomID = "!room:example.com"
	private var session: Session!
	private var window: UIWindow!
	private var files: [URL] = []

	override func setUp() async throws {
		session = Session(connection: RemoteConnection(credentials: Credentials(
			server: URL(string: "http://localhost:1")!, username: "", password: ""
		)), storage: storage)
		session.client.store.userID = "@me:example.com"
		session.client.store.applySync(SyncComplete(["rooms": [
			roomID: ["meta": ["room_id": .string(roomID), "name": "Room", "sorting_timestamp": 1]],
		]]))
	}

	override func tearDown() async throws {
		window?.isHidden = true
		window = nil
		session = nil
		storage.delete(keepingDevicePreferences: false)
		files.forEach { try? FileManager.default.removeItem(at: $0) }
	}

	private func provider(_ types: [UTType], name: String? = nil) -> NSItemProvider {
		let provider = NSItemProvider()
		provider.suggestedName = name
		for type in types {
			provider.registerDataRepresentation(for: type, visibility: .all) { completion in
				completion(Data("content".utf8), nil)
				return nil
			}
		}
		return provider
	}

	func testAttachmentTypes() {
		XCTAssertEqual(provider([.png]).attachmentType, .png)
		XCTAssertEqual(provider([.pdf]).attachmentType, .pdf)
		XCTAssertEqual(provider([.png, .url]).attachmentType, .png)
		XCTAssertEqual(provider([.plainText], name: "notes.txt").attachmentType, .plainText)
		XCTAssertEqual(provider([.fileURL]).attachmentType, .fileURL)
		XCTAssertEqual(provider([.fileURL, .utf8PlainText]).attachmentType, .fileURL)
		XCTAssertEqual(provider([.icns, .utf8PlainText, .fileURL, .jpeg]).attachmentType, .jpeg)
		XCTAssertEqual(provider([.folder, .fileURL]).attachmentType, .fileURL)
		XCTAssertNil(provider([.utf8PlainText]).attachmentType)
		XCTAssertNil(provider([.utf8PlainText, .html]).attachmentType)
		XCTAssertNil(provider([.url, .utf8PlainText], name: "Example").attachmentType)
	}

	/// Needs `TEST_RUNNER_GOMUKS_SIMULATE_MAC`. Names are only available after dropping the files there.
	func testUnnamedTextFiles() throws {
		try XCTSkipUnless(Platform.isMac)
		XCTAssertEqual(provider([.plainText]).attachmentType, .plainText)
		XCTAssertEqual(provider([.swiftSource]).attachmentType, .swiftSource)
		XCTAssertNil(provider([.utf8PlainText, .html]).attachmentType)
		XCTAssertNil(provider([.url]).attachmentType)
		XCTAssertNil(provider([.folder]).attachmentType)
	}

	private func load(_ provider: NSItemProvider) async throws -> URL {
		let file = try await provider.attachment(try XCTUnwrap(provider.attachmentType))
		files.append(file.deletingLastPathComponent())
		return file
	}

	func testLoadingFiles() async throws {
		let named = try await load(provider([.pdf], name: "document"))
		XCTAssertEqual(named.lastPathComponent, "document.pdf")
		XCTAssertEqual(try String(contentsOf: named, encoding: .utf8), "content")

		let source = try Attachment.temporaryFile(named: "file.xyz")
		files.append(source.deletingLastPathComponent())
		try Data("original".utf8).write(to: source)
		let copy = try await load(NSItemProvider(object: source as NSURL))
		XCTAssertNotEqual(copy, source)
		XCTAssertEqual(copy.lastPathComponent, "file.xyz")
		XCTAssertEqual(try String(contentsOf: copy, encoding: .utf8), "original")

		do {
			_ = try await load(NSItemProvider(object: source.deletingLastPathComponent() as NSURL))
			XCTFail("Folders can't be attached")
		} catch {
			XCTAssertEqual(error.localizedDescription, "Folders can't be attached.")
		}
	}

	private func views<View: UIView>(_ type: View.Type, in view: UIView) -> [View] {
		(view as? View).map { [$0] } ?? view.subviews.flatMap { views(type, in: $0) }
	}

	private func showRoom(_ context: RoomContext) async throws -> PastingTextView {
		try await session.client.setPreference(.uploadDialog, false, at: .device)
		window = UIWindow(windowScene: UIApplication.shared.connectedScenes.lazy.compactMap { $0 as? UIWindowScene }.first!)
		window.rootViewController = UIHostingController(
			rootView: NavigationStack { RoomView(context: context) }
				.environment(session).environment(session.client)
				.environment(CallManager(sessions: SessionManager()))
		)
		window.isHidden = false
		try await Task.sleep(for: .seconds(1))
		return try XCTUnwrap(views(PastingTextView.self, in: window).first)
	}

	func testDroppedFileIsAttached() async throws {
		let context = RoomContext(room: session.client.store.rooms[roomID]!, client: session.client)
		_ = try await showRoom(context)
		context.drop([provider([.utf8PlainText]), provider([.pdf], name: "document")], session: session)
		try await Task.sleep(for: .seconds(1))
		XCTAssertNil(context.droppedFile)
		XCTAssertEqual(context.attachment?.name, "document.pdf")
		context.attachment?.discard()
	}

	/// Needs `TEST_RUNNER_GOMUKS_SIMULATE_MAC`, as only images and videos can be pasted on other platforms.
	func testPastingFiles() async throws {
		try XCTSkipUnless(Platform.isMac)
		let context = RoomContext(room: session.client.store.rooms[roomID]!, client: session.client)
		let view = try await showRoom(context)
		let source = try Attachment.temporaryFile(named: "file.xyz")
		files.append(source.deletingLastPathComponent())
		try Data("original".utf8).write(to: source)

		view.actions?.paste(NSItemProvider(object: source.deletingLastPathComponent() as NSURL))
		try await Task.sleep(for: .seconds(1))
		XCTAssertNil(context.attachment)
		XCTAssertEqual(session.errorMessage, "Folders can't be attached.")

		view.actions?.paste(NSItemProvider(object: source as NSURL))
		try await Task.sleep(for: .seconds(1))
		let attachment = try XCTUnwrap(context.attachment)
		defer { attachment.discard() }
		XCTAssertEqual(attachment.name, "file.xyz")
		XCTAssertNotEqual(attachment.file, source)
		XCTAssertEqual(try String(contentsOf: XCTUnwrap(attachment.file), encoding: .utf8), "original")
	}

	private func dropInteraction(at view: UIView) throws -> UIDropInteraction {
		let parents = sequence(first: view, next: \.superview)
		return try XCTUnwrap(parents.lazy.flatMap(\.interactions).compactMap { $0 as? UIDropInteraction }.first)
	}

	func testDroppingOnRoom() async throws {
		let context = RoomContext(room: session.client.store.rooms[roomID]!, client: session.client)
		_ = try await showRoom(context)
		let view = try XCTUnwrap(window.hitTest(CGPoint(x: window.bounds.midX, y: window.bounds.midY), with: nil))
		let interaction = try dropInteraction(at: view)
		let delegate = try XCTUnwrap(interaction.delegate)

		let text = DropSession([provider([.utf8PlainText])], in: window)
		delegate.dropInteraction?(interaction, sessionDidEnter: text)
		XCTAssertNotEqual(delegate.dropInteraction?(interaction, sessionDidUpdate: text).operation, .copy)
		delegate.dropInteraction?(interaction, sessionDidExit: text)

		let file = DropSession([provider([.pdf], name: "document")], in: window)
		delegate.dropInteraction?(interaction, sessionDidEnter: file)
		XCTAssertEqual(delegate.dropInteraction?(interaction, sessionDidUpdate: file).operation, .copy)
		try await screenshot("drop-indicator")
		delegate.dropInteraction?(interaction, performDrop: file)
		try await Task.sleep(for: .seconds(1))
		XCTAssertEqual(context.attachment?.name, "document.pdf")
		context.attachment?.discard()
	}

	func testDroppingOnComposer() async throws {
		let context = RoomContext(room: session.client.store.rooms[roomID]!, client: session.client)
		let view = try await showRoom(context)
		let delegate = try XCTUnwrap(view.textDropDelegate)

		let text = DropRequest(DropSession([provider([.utf8PlainText])], in: window))
		XCTAssertTrue(delegate.textDroppableView?(view, proposalForDrop: text) === text.suggestedProposal)

		let file = DropRequest(DropSession([provider([.pdf], name: "document")], in: window))
		let proposal = try XCTUnwrap(delegate.textDroppableView?(view, proposalForDrop: file))
		XCTAssertEqual(proposal.operation, .copy)
		XCTAssertEqual(proposal.dropPerformer, .delegate)
		delegate.textDroppableView?(view, willPerformDrop: file)
		try await Task.sleep(for: .seconds(1))
		XCTAssertEqual(context.attachment?.name, "document.pdf")
		XCTAssertEqual(context.draft, "")
		context.attachment?.discard()
	}

	private func screenshot(_ name: String) async throws {
		try await Task.sleep(for: .seconds(1))
		let image = UIGraphicsImageRenderer(bounds: window.bounds).image { _ in
			window.drawHierarchy(in: window.bounds, afterScreenUpdates: true)
		}
		if let directory = ProcessInfo.processInfo.environment["GOMUKS_SCREENSHOT_DIR"] {
			try image.pngData()?.write(to: URL(filePath: directory).appending(path: "\(name).png"))
		}
	}

	func testReturnKey() async throws {
		let context = RoomContext(room: session.client.store.rooms[roomID]!, client: session.client)
		defer { context.draft = "" }
		let view = try await showRoom(context)
		func pressReturn() -> Bool {
			view.delegate!.textView!(view, shouldChangeTextInRanges: [], replacementText: "\n")
		}
		try await session.client.setPreference(.ctrlEnterSend, true, at: .device)
		try await Task.sleep(for: .seconds(0.5))
		context.draft = "Text"
		XCTAssertTrue(pressReturn())
		XCTAssertEqual(context.draft, "Text")

		try await session.client.setPreference(.ctrlEnterSend, false, at: .device)
		try await Task.sleep(for: .seconds(0.5))
		XCTAssertEqual(view.returnKeyType, .send)
		view.setMarkedText("か", selectedRange: NSRange(location: 1, length: 0))
		let composing = view.keyCommands?.filter { $0.input == "\r" && $0.modifierFlags == .shift }
		XCTAssertEqual(composing?.count, 0)
		view.unmarkText()
		context.draft = "Text"
		try await Task.sleep(for: .seconds(0.5))
		let newline = try XCTUnwrap(view.keyCommands?.last { $0.input == "\r" && $0.modifierFlags == .shift })
		view.perform(newline.action)
		XCTAssertEqual(context.draft, "Text\n")
		XCTAssertFalse(pressReturn())
		XCTAssertEqual(context.draft, "")
	}
}

private final class DropSession: NSObject, UIDropSession {
	let items: [UIDragItem]
	let localDragSession: (any UIDragSession)? = nil
	var progressIndicatorStyle = UIDropSessionProgressIndicatorStyle.none
	let allowsMoveOperation = false
	let isRestrictedToDraggingApplication = false
	let progress = Progress()
	private let window: UIWindow

	init(_ providers: [NSItemProvider], in window: UIWindow) {
		items = providers.map(UIDragItem.init)
		self.window = window
	}

	func location(in view: UIView) -> CGPoint {
		view.convert(CGPoint(x: window.bounds.midX, y: window.bounds.midY), from: nil)
	}

	func hasItemsConforming(toTypeIdentifiers identifiers: [String]) -> Bool {
		items.contains { item in identifiers.contains(where: item.itemProvider.hasItemConformingToTypeIdentifier) }
	}

	func canLoadObjects(ofClass type: any NSItemProviderReading.Type) -> Bool {
		items.contains { $0.itemProvider.canLoadObject(ofClass: type) }
	}

	func loadObjects(
		ofClass type: any NSItemProviderReading.Type, completion: @escaping ([any NSItemProviderReading]) -> Void
	) -> Progress {
		completion([])
		return progress
	}
}

private final class DropRequest: NSObject, UITextDropRequest {
	let dropPosition = UITextPosition()
	let suggestedProposal = UITextDropProposal(operation: .copy)
	let isSameView = false
	let dropSession: any UIDropSession

	init(_ session: any UIDropSession) {
		dropSession = session
	}
}
