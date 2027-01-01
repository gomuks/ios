import SwiftUI
import XCTest

@testable import Gomuks
@testable import GomuksKit

@MainActor
final class TimelineJumpTests: XCTestCase {
	private static let size = CGSize(width: 402, height: 874)

	private let roomID = "!\(UUID().uuidString):example.com"
	private let storage = BackendStorage(.random())
	private var session: Session!
	private var window: UIWindow!
	private var context: RoomContext!
	private var timeline: UICollectionView!

	private var room: RoomStore { session.client.store.rooms[roomID]! }

	override func setUp() async throws {
		session = Session(connection: RemoteConnection(credentials: Credentials(
			server: URL(string: "http://localhost:1")!, username: "", password: ""
		)), storage: storage)
		session.client.store.userID = "@me:example.com"
		let events = (101...300).map(event)
		session.client.store.applySync(SyncComplete(["rooms": .object([roomID: [
			"meta": ["room_id": .string(roomID), "name": "Room", "sorting_timestamp": 1],
			"events": .array(events),
			"timeline": .array(events.map { ["timeline_rowid": $0["rowid"]!, "event_rowid": $0["rowid"]!] }),
		]])]))
		context = RoomContext(room: room, client: session.client)
		window = UIWindow(windowScene: UIApplication.shared.connectedScenes.lazy.compactMap { $0 as? UIWindowScene }.first!)
		window.frame = CGRect(origin: .zero, size: Self.size)
		window.rootViewController = UIHostingController(rootView: Timeline(context: context).environment(session))
		window.isHidden = false
		try await Task.sleep(for: .seconds(1))
		timeline = try XCTUnwrap(find(in: window))
	}

	override func tearDown() async throws {
		window?.isHidden = true
		window = nil
		session = nil
		storage.delete(keepingDevicePreferences: false)
	}

	private func event(_ id: Int) -> JSONValue {
		let lines = (0...(id * 7 % 5)).map { "Message \(id), line \($0)" }.joined(separator: "\n")
		return [
			"rowid": .int(Int64(id)), "timeline_rowid": 0, "room_id": .string(roomID), "event_id": .string("$\(id)"),
			"sender": .string("@user\(id % 3):example.com"), "type": "m.room.message",
			"timestamp": .int(1_700_000_000_000 + Int64(id) * 1000),
			"content": ["msgtype": "m.text", "body": .string(lines)],
		]
	}

	private func find(in view: UIView) -> UICollectionView? {
		view as? UICollectionView ?? view.subviews.lazy.compactMap(find).first
	}

	/// The vertical offset that the timeline is moving from, or nil if it isn't being animated.
	private func startOffset() async throws -> Double? {
		try await Task.sleep(for: .seconds(0.1))
		return (timeline.layer.animation(forKey: "jump") as? CABasicAnimation)?.fromValue as? Double
	}

	private func assertCentered(_ id: Int, file: StaticString = #filePath, line: UInt = #line) throws {
		let ids = room.visibleTimeline.reversed().map(\.rowID)
		let item = try XCTUnwrap(ids.firstIndex(of: EventRowID(id))) + (room.detached == nil ? 0 : 1)
		let frame = try XCTUnwrap(timeline.cellForItem(at: IndexPath(item: item, section: 0)), file: file, line: line).frame
		let visible = timeline.bounds.inset(by: timeline.contentInset)
		XCTAssertEqual(frame.midY, visible.midY, accuracy: 2, file: file, line: line)
	}

	private func record(_ name: String) async throws {
		guard let directory = ProcessInfo.processInfo.environment["GOMUKS_SCREENSHOT_DIR"] else {
			return
		}
		for frame in 0..<8 {
			let image = UIGraphicsImageRenderer(bounds: window.bounds).image { _ in
				window.drawHierarchy(in: window.bounds, afterScreenUpdates: false)
			}
			try image.pngData()?.write(to: URL(filePath: directory).appending(path: "jump-\(name)-\(frame).png"))
			try await Task.sleep(for: .milliseconds(30))
		}
	}

	func testLoadedMessages() async throws {
		try await context.jump(to: "$150")
		let up = try await startOffset()
		XCTAssertEqual(up, -Self.size.height)
		try await record("up")
		try await Task.sleep(for: .seconds(1))
		try assertCentered(150)
		XCTAssertEqual(timeline.superview?.subviews.count, 1)

		let offset = timeline.contentOffset.y
		try await context.jump(to: "$151")
		let visible = try await startOffset()
		XCTAssertNil(visible)
		XCTAssertEqual(timeline.contentOffset.y, offset)

		context.scrollToBottom()
		let down = try await startOffset()
		XCTAssertEqual(down, Self.size.height)
		try await record("down")
		XCTAssertEqual(timeline.contentOffset.y, -timeline.contentInset.top)
	}

	func testNearbyMessage() async throws {
		let oldest = try XCTUnwrap(timeline.indexPathsForVisibleItems.map(\.item).max())
		let cell = try XCTUnwrap(timeline.cellForItem(at: IndexPath(item: oldest, section: 0)))
		let oldY = cell.frame.minY - timeline.contentOffset.y
		try await context.jump(to: "$\(300 - oldest)")
		let start = try await startOffset()
		let newY = cell.frame.minY - timeline.contentOffset.y
		XCTAssertEqual(try XCTUnwrap(start), newY - oldY, accuracy: 2)
		XCTAssertLessThan(newY, oldY)
		try await record("nearby")
		try assertCentered(300 - oldest)
	}

	func testDetachedTimeline() async throws {
		room.applyDetached(events: (1...60).compactMap { Event(event($0)) }, related: [])
		room.detached = DetachedTimeline(rowIDs: (1...60).map { EventRowID($0) }, olderToken: nil, newerToken: "a")
		context.highlight("$30")
		let up = try await startOffset()
		XCTAssertEqual(up, -Self.size.height)
		try await record("detached")
		try await Task.sleep(for: .seconds(1))
		try assertCentered(30)

		context.scrollToBottom()
		let down = try await startOffset()
		XCTAssertEqual(down, Self.size.height)
		try await record("live")
		XCTAssertEqual(timeline.contentOffset.y, -timeline.contentInset.top)
	}

	private struct Timeline: View {
		let context: RoomContext
		@Environment(Session.self) private var session

		var body: some View {
			TimelineView(
				items: TimelineBuilder(room: context.room, preferences: session.preferences)
					.build(context.room.visibleTimeline),
				context: context, insets: EdgeInsets(top: 60, leading: 0, bottom: 80, trailing: 0), isLoading: false,
				isLive: context.room.detached == nil, onReachStart: {}
			)
			.ignoresSafeArea()
			.modifier(Themed(roomID: context.room.roomID, isTimeline: true))
		}
	}
}
