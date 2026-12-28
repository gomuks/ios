import SwiftUI
import XCTest

@testable import Gomuks
@testable import GomuksKit

/// Lays out all types of messages in the bubble layout.
///
/// Screenshots are saved in `GOMUKS_SCREENSHOT_DIR` if it's set, and as test attachments otherwise.
@MainActor
final class MessageBubbleTests: XCTestCase {
	private static let ownUserID = "@me:example.com", otherUserID = "@alice:example.com"

	private let roomID = "!\(UUID().uuidString):example.com"
	private let storage = BackendStorage(.random())
	private var session: Session!
	private var window: UIWindow!
	private var events: [JSONValue] = []

	private var room: RoomStore { session.client.store.rooms[roomID]! }

	override func setUp() async throws {
		session = Session(connection: RemoteConnection(credentials: Credentials(
			server: URL(string: "http://localhost:1")!, username: "", password: ""
		)), storage: storage)
		session.client.store.userID = Self.ownUserID
		sync([:])
	}

	override func tearDown() async throws {
		window?.isHidden = true
		window = nil
		session = nil
		storage.delete(keepingDevicePreferences: false)
	}

	private func sync(_ data: [String: JSONValue]) {
		let meta: JSONValue = ["room_id": .string(roomID), "name": "Room", "sorting_timestamp": 1]
		session.client.store.applySync(SyncComplete(["rooms": .object([roomID: .object(data.merging(["meta": meta]) { $1 })])]))
	}

	private func add(
		_ content: JSONValue, from sender: String = otherUserID, type: String = EventType.message,
		_ extra: [String: JSONValue] = [:]
	) {
		let id = Int64(events.count + 1)
		events.append(JSONValue.object([
			"rowid": .int(id), "timeline_rowid": 0, "room_id": .string(roomID), "event_id": .string("$\(id)"),
			"sender": .string(sender), "type": .string(type), "timestamp": .int(1_700_000_000_000 + id * 1000),
			"content": content,
		]).merging(extra))
	}

	private func addText(_ text: String, from sender: String = otherUserID, _ extra: [String: JSONValue] = [:]) {
		add(["msgtype": "m.text", "body": .string(text)], from: sender, extra)
	}

	private func addHTML(_ html: String, from sender: String) {
		addText("", from: sender, ["local_content": ["sanitized_html": .string(html)]])
	}

	private func syncEvents(receipts: JSONValue = [:]) {
		sync([
			"events": .array(events), "receipts": receipts,
			"timeline": .array(events.map { ["timeline_rowid": $0["rowid"]!, "event_rowid": $0["rowid"]!] }),
		])
	}

	private func show(_ context: RoomContext, width: Double = 402, height: Double, style: UIUserInterfaceStyle = .light) {
		show(
			Timeline(context: context)
				.background { TimelineBackground() }
				.modifier(Themed(roomID: roomID, isTimeline: true)),
			width: width, height: height, style: style
		)
	}

	private func show(_ view: some View, width: Double = 402, height: Double, style: UIUserInterfaceStyle = .light) {
		window?.isHidden = true
		window = UIWindow(windowScene: UIApplication.shared.connectedScenes.lazy.compactMap { $0 as? UIWindowScene }.first!)
		window.frame = CGRect(x: 0, y: 0, width: width, height: height)
		window.overrideUserInterfaceStyle = style
		window.rootViewController = UIHostingController(rootView: view.environment(session))
		window.isHidden = false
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

	private func screenshots(_ name: String, height: Double) async throws {
		syncEvents()
		try await session.client.setPreference(.messageBubbles, true, at: .device)
		let context = RoomContext(room: room, client: session.client)
		show(context, height: height)
		try await screenshot("bubbles-\(name)")
		show(context, height: height, style: .dark)
		try await screenshot("bubbles-\(name)-dark")
		show(context, width: 1000, height: height)
		try await screenshot("bubbles-\(name)-wide")
		show(context, width: 375, height: height * 1.3)
		window.traitOverrides.preferredContentSizeCategory = .accessibilityLarge
		try await screenshot("bubbles-\(name)-large")
	}

	func testCustomEmojis() async throws {
		let image = UIGraphicsImageRenderer(size: CGSize(width: 64, height: 64)).image { context in
			UIColor.systemTeal.setFill()
			context.cgContext.fillEllipse(in: CGRect(x: 0, y: 0, width: 64, height: 64))
		}
		let file = FileManager.default.temporaryDirectory.appending(path: UUID().uuidString)
		try XCTUnwrap(image.pngData()).write(to: file)
		defer { try? FileManager.default.removeItem(at: file) }
		let uri = try XCTUnwrap(ContentURI("mxc://example.com/emoji"))
		try await session.media.cache(file, as: ImageRequest(uri: uri, maxPixelSize: 256))
		let emoji = #"<img alt="" src="mxc://example.com/emoji" class="hicli-inline-img hicli-custom-emoji">"#
		for sender in [Self.otherUserID, Self.ownUserID] {
			addHTML("A few \(emoji)\(emoji) in text", from: sender)
			addHTML("Many:<br>" + String(repeating: emoji, count: 120) + "<br>and text after them", from: sender)
		}
		try await screenshots("emojis", height: 900)
	}

	func testText() async throws {
		let long = "A longer message that has to be wrapped to multiple lines, as it doesn't fit on a single one."
		for sender in [Self.otherUserID, Self.ownUserID] {
			addText("Short", from: sender)
			addText(long, from: sender, ["reactions": ["👍": 2, "🎉": 1], "own_reactions": ["👍": ["$x"]]])
			add(["msgtype": "m.emote", "body": "waves"], from: sender)
			add(["msgtype": "m.emote", "body": .string(long)], from: sender)
			add(["msgtype": "m.emote", "body": "🐈"], from: sender, ["local_content": ["big_emoji": true]])
			add(["msgtype": "m.notice", "body": "A notice"], from: sender)
			add([
				"msgtype": "m.text", "body": "A reply", "m.relates_to": ["m.in_reply_to": ["event_id": "$2"]],
			], from: sender)
			addText("🐈", from: sender, ["local_content": ["big_emoji": true]])
			addHTML("""
				Some <b>bold</b> text, <a href="https://example.com">a link</a>, <code>code</code> and \
				<span class="hicli-spoiler">a spoiler</span>\
				<blockquote>Quote</blockquote><ul><li>One</li><li>Two</li></ul>\
				<pre><code>let code = "block"</code></pre><details><summary>Details</summary>Hidden</details>
				""", from: sender)
			addText("Mention", from: sender, ["unread_type": 7])
			addText("Soft failed", from: sender, ["unsigned": ["io.element.synapse.soft_failed": true]])
		}
		addText("Sending", from: Self.ownUserID, ["event_id": "~1", "transaction_id": "a", "send_error": "not sent"])
		addText("Sent", from: Self.ownUserID, ["transaction_id": "b"])
		addText(long, from: Self.ownUserID, ["transaction_id": "c", "send_error": "M_FORBIDDEN: not allowed to send"])
		try await screenshots("text", height: 2500)
	}

	func testTables() async throws {
		for sender in [Self.otherUserID, Self.ownUserID] {
			addHTML("""
				<blockquote><table><thead><tr><th></th><th>1 Message</th></tr></thead><tbody>\
				<tr><td>:book:</td><td>This PR is still a Draft: Some checks will be skipped.</td></tr>\
				<tr><td>Short</td><td>One line</td></tr>\
				<tr><td>A long cell in the first column that also has to be wrapped</td>\
				<td>Even longer text that needs at least three lines when it\u{2019}s wrapped to the maximum width of a cell</td></tr>\
				</tbody></table>Text after the table</blockquote>
				""", from: sender)
		}
		try await screenshots("tables", height: 700)
	}

	func testOtherReceivedTypes() async throws {
		try await showOtherTypes("received", from: Self.otherUserID)
	}

	func testOtherOwnTypes() async throws {
		try await showOtherTypes("own", from: Self.ownUserID)
	}

	private func showOtherTypes(_ name: String, from sender: String) async throws {
		let media: JSONValue = ["w": 800, "h": 600, "size": 123456, "duration": 12000]
		add(["msgtype": "m.image", "body": "a.png", "url": "mxc://example.com/a", "info": media], from: sender)
		add([
			"msgtype": "m.image", "body": "Caption", "filename": "a.png", "url": "mxc://example.com/a", "info": media,
		], from: sender)
		add([
			"body": "cat", "url": "mxc://example.com/a", "info": ["w": 100, "h": 100],
		], from: sender, type: EventType.sticker)
		add(["msgtype": "m.file", "body": "document.pdf", "url": "mxc://example.com/a", "info": media], from: sender)
		add([
			"msgtype": "m.audio", "body": "voice.ogg", "url": "mxc://example.com/a", "info": media,
			"org.matrix.msc3245.voice": [:], "org.matrix.msc1767.audio": ["waveform": [100, 900, 400, 700, 200]],
		], from: sender)
		add(["msgtype": "m.gallery", "body": "", "items": [
			["msgtype": "m.image", "body": "a.png", "url": "mxc://example.com/a", "info": media],
			["msgtype": "m.image", "body": "b.png", "url": "mxc://example.com/a", "info": media],
		]], from: sender)
		add(["msgtype": "m.location", "body": "Somewhere", "geo_uri": "geo:60.17,24.94"], from: sender)
		add([
			"org.matrix.msc3381.poll.start": [
				"question": ["body": "Which one?"], "max_selections": 1,
				"answers": [["id": "a", "org.matrix.msc1767.text": "First"], ["id": "b", "org.matrix.msc1767.text": "Second"]],
			],
		], from: sender, type: EventType.pollStart)
		add([
			"msgtype": "m.text", "body": "Buttons", "com.beeper.msc4604.buttons": [
				["id": "a", "label": "Yes", "style": "primary", "action": ["type": "copy", "text": "a"]],
				["id": "b", "label": "No", "action": ["type": "copy", "text": "b"]],
			],
			"m.url_previews": [["og:url": "https://example.com", "og:title": "Preview", "og:description": "Text"]],
		], from: sender)
		addText("Deleted", from: sender, ["redacted_by": "$99"])
		add([:], from: sender, type: EventType.encrypted)
		add(["msgtype": "com.example", "body": "Unknown"], from: sender)
		add(["name": "Room"], type: EventType.roomName, ["state_key": ""])
		try await screenshots(name, height: 1600)
	}

	func testReceipts() async throws {
		addText("Message with receipts", from: Self.ownUserID)
		addText("A longer message that fills the available width, but has space for one receipt.", from: Self.ownUserID)
		addText("A longer message that fills the available width, but has too many receipts.", from: Self.ownUserID)
		addText("Received message")
		func receipts(_ count: Int) -> JSONValue {
			.array((0..<count).map { ["user_id": .string("@user\(count)-\($0):example.com"), "timestamp": 1] })
		}
		syncEvents(receipts: ["$1": receipts(3), "$2": receipts(1), "$3": receipts(7), "$4": receipts(2)])
		try await session.client.setPreference(.messageBubbles, true, at: .device)
		show(RoomContext(room: room, client: session.client), height: 500)
		try await screenshot("bubbles-receipts")
	}

	func testChangingLayout() async throws {
		addText("Received")
		syncEvents()
		_ = try XCTUnwrap(room.addPlaceholder(["msgtype": "m.text", "body": "Own"], sender: Self.ownUserID))
		show(RoomContext(room: room, client: session.client), height: 800)
		func textFrame() async throws -> CGRect {
			try await Task.sleep(for: .seconds(1))
			let anchor = try XCTUnwrap(FlightAnchor.views(in: window)[.text])
			return anchor.convert(anchor.bounds, to: nil)
		}
		let flat = try await textFrame()
		XCTAssertLessThan(flat.maxX, window.bounds.midX)

		try await session.client.setPreference(.messageBubbles, true, at: .roomDevice, roomID: roomID)
		let bubble = try await textFrame()
		XCTAssertEqual(bubble.maxX, window.bounds.maxX - 24, accuracy: 1)
		XCTAssertEqual(bubble.width, flat.width, accuracy: 1)

		try await session.client.setPreference(.messageBubbles, nil, at: .roomDevice, roomID: roomID)
		let restored = try await textFrame()
		XCTAssertEqual(restored, flat)
	}

	func testTheme() async throws {
		let html = "Some text with <a href=\"https://example.com\">a link</a>"
		for sender in [Self.otherUserID, Self.ownUserID] {
			addHTML(html, from: sender)
			addText("Reactions", from: sender, ["reactions": ["👍": 2, "🎉": 1], "own_reactions": ["👍": ["$x"]]])
			add([
				"msgtype": "m.audio", "body": "voice.ogg", "url": "mxc://example.com/a", "info": ["duration": 12000],
				"org.matrix.msc3245.voice": [:],
			], from: sender)
			add(["msgtype": "m.text", "body": "Buttons", "com.beeper.msc4604.buttons": [
				["id": "a", "label": "Yes", "style": "primary", "action": ["type": "copy", "text": "a"]],
			]], from: sender)
		}
		let accent = try XCTUnwrap(ThemePreset.accents.first { $0.name == "Yellow" })
		let background = try XCTUnwrap(ThemePreset.backgrounds.first { $0.name == "Cool" })
		try await session.client.setPreference(.themeAccent, ["light": "#ff0000", "dark": "#ff0000"], at: .device)
		try await session.client.setPreference(.themeAccent, accent.colors.json, at: .roomDevice, roomID: roomID)
		try await session.client.setPreference(.themeBackground, background.colors.json, at: .roomDevice, roomID: roomID)
		try await screenshots("theme", height: 900)
	}

	func testThemeEditor() async throws {
		let blue = try XCTUnwrap(ThemePreset.accents.first { $0.name == "Blue" })
		try await session.client.setPreference(.messageBubbles, true, at: .device)
		try await session.client.setPreference(.themeAccent, blue.colors.json, at: .device)
		for preference in [Preference.themeAccent, .themeBackground] {
			for style in [UIUserInterfaceStyle.light, .dark] {
				show(NavigationStack {
					ThemeColorEditor(preference: preference, level: .device, roomID: nil)
				}, height: 1000, style: style)
				try await screenshot("editor-\(preference.rawValue)-\(style == .dark ? "dark" : "light")")
			}
		}
		try await session.client.setPreference(.themeAccent, ["light": "#ffff00", "dark": "#000040"], at: .device)
		show(NavigationStack {
			ThemeColorEditor(preference: .themeAccent, level: .device, roomID: nil)
		}, width: 375, height: 1500)
		window.traitOverrides.preferredContentSizeCategory = .accessibilityLarge
		try await screenshot("editor-large")
	}

	private struct Timeline: View {
		let context: RoomContext
		@Environment(Session.self) private var session

		var body: some View {
			TimelineView(
				items: TimelineBuilder(room: context.room, preferences: session.preferences)
					.build(context.room.timeline + context.room.placeholders),
				context: context, insets: EdgeInsets(), isLoading: false,
				usesBubbles: session.preferences.bool(.messageBubbles, roomID: context.room.roomID), onReachStart: {}
			)
		}
	}
}
