import SwiftUI
import XCTest

@testable import Gomuks
@testable import GomuksKit

@MainActor
final class ComposerPermissionTests: XCTestCase {
	private let storage = BackendStorage(.random())
	private let roomID = "!room:example.com"
	private var session: Session!
	private var window: UIWindow!

	private var room: RoomStore { session.client.store.rooms[roomID]! }

	override func setUp() async throws {
		session = Session(connection: RemoteConnection(credentials: Credentials(
			server: URL(string: "http://localhost:1")!, username: "", password: ""
		)), storage: storage)
		session.client.store.userID = "@me:example.com"
	}

	override func tearDown() async throws {
		window?.isHidden = true
		window = nil
		session = nil
		storage.delete(keepingDevicePreferences: false)
	}

	private func sync(_ powerLevels: JSONValue, tombstone: JSONValue = nil) {
		session.client.store.applySync(SyncComplete(["rooms": .object([roomID: [
			"meta": ["room_id": .string(roomID), "name": "Room", "sorting_timestamp": 1, "tombstone": tombstone],
			"events": [[
				"rowid": 1, "room_id": .string(roomID), "event_id": "$1", "sender": "@admin:example.com",
				"type": .string(EventType.powerLevels), "state_key": "", "content": powerLevels,
			]],
			"state": [EventType.powerLevels: ["": 1]],
		]])]))
	}

	private func show(_ context: RoomContext) {
		window = UIWindow(windowScene: UIApplication.shared.connectedScenes.lazy.compactMap { $0 as? UIWindowScene }.first!)
		window.rootViewController = UIHostingController(
			rootView: VStack {
				Spacer()
				ComposerView(context: context)
			}.environment(session).environment(session.client)
		)
		window.makeKeyAndVisible()
	}

	private func composers(in view: UIView) -> [PastingTextView] {
		(view as? PastingTextView).map { [$0] } ?? view.subviews.flatMap(composers)
	}

	private func screenshot(_ name: String) async throws {
		try await Task.sleep(for: .seconds(1))
		let image = UIGraphicsImageRenderer(bounds: window.bounds).image { _ in
			window.drawHierarchy(in: window.bounds, afterScreenUpdates: true)
		}
		if let directory = ProcessInfo.processInfo.environment["GOMUKS_SCREENSHOT_DIR"] {
			try image.pngData()?.write(to: URL(filePath: directory).appending(path: "\(name).png"))
		} else {
			let attachment = XCTAttachment(image: image)
			attachment.name = name
			attachment.lifetime = .keepAlways
			add(attachment)
		}
	}

	private func assertComposerCanBeShown(_ name: String) async throws {
		let context = session.context(for: room)
		session.selectedRoomID = roomID
		show(context)
		try await screenshot("composer-\(name)")
		XCTAssertTrue(composers(in: window).isEmpty)
		XCTAssertFalse(context.canAttach)

		window.overrideUserInterfaceStyle = .dark
		window.traitOverrides.preferredContentSizeCategory = .accessibilityLarge
		try await screenshot("composer-\(name)-large")

		context.ignoresPermissions = true
		context.wantsFocus = true
		try await screenshot("composer-\(name)-shown")
		XCTAssertEqual(composers(in: window).first?.isFirstResponder, true)
		XCTAssertTrue(context.canSendMessages)
		XCTAssertTrue(context.canAttach)

		session.selectedRoomID = nil
		XCTAssertFalse(context.ignoresPermissions)
	}

	func testMissingPermission() async throws {
		sync(["events_default": 50])
		try await assertComposerCanBeShown("read-only")
	}

	func testTombstone() async throws {
		sync([:], tombstone: ["body": "This room has been replaced", "replacement_room": "!new:example.com"])
		try await assertComposerCanBeShown("tombstoned")
	}
}
