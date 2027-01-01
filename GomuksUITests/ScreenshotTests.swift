import XCTest

/// Walks through the main screens with a real backend and takes screenshots of them.
///
/// Requires `GOMUKS_SERVER`, `GOMUKS_USERNAME`, `GOMUKS_PASSWORD`, `GOMUKS_WRITE_ROOM` and `GOMUKS_ROOM_NAME`
/// in the environment, which can be set by adding the `TEST_RUNNER_` prefix when running `xcodebuild`.
/// Screenshots are saved in `GOMUKS_SCREENSHOT_DIR` if it's set, and as test attachments otherwise.
@MainActor
final class ScreenshotTests: XCTestCase {
	private let environment = ProcessInfo.processInfo.environment.filter { $0.key.hasPrefix("GOMUKS_") }
	private var app = XCUIApplication()

	override func setUp() async throws {
		try XCTSkipUnless(environment["GOMUKS_SERVER"] != nil, "No backend configured")
		continueAfterFailure = false
		app = XCUIApplication()
		app.launchEnvironment = environment
		app.launchArguments = environment["GOMUKS_LAUNCH_ARGUMENTS"]?.split(separator: " ").map(String.init) ?? []
		app.launch()
	}

	override func tearDown() async throws {
		if (testRun?.totalFailureCount ?? 0) > 0 {
			print(app.collectionViews["timeline"].debugDescription)
			screenshot("failure")
		}
	}

	private func screenshot(_ name: String) {
		let screenshot = app.screenshot()
		if let directory = environment["GOMUKS_SCREENSHOT_DIR"] {
			let url = URL(filePath: directory).appending(path: "\(name).png")
			XCTAssertNoThrow(try screenshot.pngRepresentation.write(to: url))
		} else {
			let attachment = XCTAttachment(screenshot: screenshot)
			attachment.name = name
			attachment.lifetime = .keepAlways
			add(attachment)
		}
	}

	private func openRoom() throws {
		let name = try XCTUnwrap(environment["GOMUKS_ROOM_NAME"])
		let row = app.staticTexts[name].firstMatch
		XCTAssertTrue(row.waitForExistence(timeout: 30))
		screenshot("room-list")
		row.tap()
		XCTAssertTrue(app.collectionViews["timeline"].otherElements["event"].firstMatch.waitForExistence(timeout: 30))
	}

	func testTimeline() throws {
		try openRoom()
		sleep(2)
		screenshot("timeline-1")
		for page in 2...5 {
			app.collectionViews["timeline"].swipeDown(velocity: .slow)
			sleep(1)
			screenshot("timeline-\(page)")
		}
	}

	func testSendingAndMenu() throws {
		try openRoom()
		let composer = app.textViews["composer"].exists ? app.textViews["composer"] : app.textFields["composer"]
		XCTAssertTrue(composer.waitForExistence(timeout: 10))
		composer.tap()
		let message = "UI test \(Int(Date.now.timeIntervalSince1970))"
		composer.typeText(message)
		screenshot("composer")
		app.buttons["send"].tap()
		let sent = app.collectionViews["timeline"].staticTexts[message].firstMatch
		XCTAssertTrue(sent.waitForExistence(timeout: 10))
		sleep(3)
		screenshot("sent")
		sent.press(forDuration: 1)
		XCTAssertTrue(app.buttons["Reply"].waitForExistence(timeout: 5))
		sleep(1)
		screenshot("menu")
		app.buttons["Reply"].tap()
		sleep(1)
		screenshot("reply")

		let timeline = app.collectionViews["timeline"]
		for _ in 0..<10 where sent.exists && sent.isHittable {
			timeline.swipeDown()
		}
		XCTAssertFalse(sent.exists && sent.isHittable)
		app.buttons.matching(NSPredicate(format: "label BEGINSWITH 'Replying to'")).firstMatch.tap()
		XCTAssertTrue(sent.waitForExistence(timeout: 10))
		XCTAssertTrue(sent.isHittable)
		screenshot("reply-jump")
	}

	/// Joins a video call, with a test pattern and tone instead of the camera and microphone.
	/// Set `GOMUKS_CALL_PARTICIPANTS` to wait for others.
	///
	/// Microphone access has to be granted with `xcrun simctl privacy booted grant microphone app.gomuks.ios`.
	func testCall() throws {
		if UIDevice.current.userInterfaceIdiom == .pad {
			XCUIDevice.shared.orientation = .landscapeLeft
		}
		app.launchEnvironment["GOMUKS_SIMULATE_MICROPHONE"] = "1"
		app.launch()
		try openRoom()
		sleep(1)
		screenshot("call-room")
		app.buttons["room-header"].tap()
		let call = app.buttons["Call"].firstMatch
		XCTAssertTrue(call.waitForExistence(timeout: 5))
		sleep(1)
		screenshot("call-room-info")
		call.tap()
		let confirm = app.alerts.buttons["Video Call"]
		XCTAssertTrue(confirm.waitForExistence(timeout: 5))
		sleep(1)
		screenshot("call-confirmation")
		confirm.tap()
		let waiting = app.staticTexts.matching(NSPredicate(format: "label CONTAINS 'Waiting…'")).firstMatch
		let tiles = app.descendants(matching: .any).matching(identifier: "call-tile")
		XCTAssertTrue(tiles.firstMatch.waitForExistence(timeout: 30))
		if let count = environment["GOMUKS_CALL_PARTICIPANTS"].flatMap(Int.init) {
			let predicate = NSPredicate { _, _ in tiles.count >= count }
			expectation(for: predicate, evaluatedWith: nil)
			waitForExpectations(timeout: 180)
		} else {
			XCTAssertTrue(waiting.waitForExistence(timeout: 30))
		}
		sleep(8)
		screenshot("call")
		app.buttons["Mute"].tap()
		XCTAssertTrue(app.buttons["Unmute"].waitForExistence(timeout: 5))
		app.buttons["Minimize call"].tap()
		XCTAssertTrue(app.buttons["call-bar"].waitForExistence(timeout: 5))
		sleep(2)
		screenshot("call-minimized")
		app.buttons["call-bar"].tap()
		XCTAssertTrue(app.buttons["Minimize call"].waitForExistence(timeout: 5))
		app.buttons["Unmute"].tap()
		sleep(UInt32(environment["GOMUKS_CALL_DURATION"] ?? "") ?? 2)
		screenshot("call-end")
		app.buttons["Leave call"].tap()
		XCTAssertTrue(app.buttons["Minimize call"].waitForNonExistence(timeout: 5))
		XCTAssertFalse(app.alerts.firstMatch.exists)
		sleep(3)
		screenshot("call-left")
	}

	/// Uses the interactions that are only enabled on Mac in the simulator. Has to be run on an iPad.
	///
	/// Keys are only received if the simulator was started with a hardware keyboard, which requires opening Device Hub
	/// right after booting it. `XCUIKeyboardKey.return`, `delete` and `escape` are ignored, but ⌘. is the same as escape.
	func testDesktopInteraction() throws {
		app.launchEnvironment["GOMUKS_SIMULATE_MAC"] = "1"
		app.launch()
		try openRoom()
		let composer = app.textViews["composer"]
		let timeline = app.collectionViews["timeline"]
		let prefix = "UI test \(Int(Date.now.timeIntervalSince1970))"

		XCTAssertTrue(composer.waitForExistence(timeout: 10))
		sleep(1)
		app.typeKey("a", modifierFlags: .command)
		app.typeKey("x", modifierFlags: .command)
		app.typeText("\(prefix) first")
		XCTAssertEqual(composer.value as? String, "\(prefix) first", "The composer should be focused automatically")
		app.typeKey("\n", modifierFlags: .shift)
		app.typeText("second")
		XCTAssertEqual(composer.value as? String, "\(prefix) first\nsecond")
		app.typeKey("\n", modifierFlags: [])
		let sent = timeline.staticTexts.matching(NSPredicate(format: "label CONTAINS %@", prefix)).firstMatch
		XCTAssertTrue(sent.waitForExistence(timeout: 10))
		XCTAssertEqual(composer.value as? String, "")
		sleep(3)

		app.typeText(":cat_fac")
		sleep(1)
		screenshot("desktop-suggestions")
		app.typeKey("\n", modifierFlags: [])
		let draft = try XCTUnwrap(composer.value as? String)
		XCTAssertFalse(draft.isEmpty || draft.contains(":cat_fac"))
		app.typeKey("a", modifierFlags: .command)
		app.typeKey("x", modifierFlags: .command)

		app.typeKey(.upArrow, modifierFlags: [])
		XCTAssertTrue(app.buttons["Save edit"].waitForExistence(timeout: 5))
		XCTAssertEqual(composer.value as? String, "\(prefix) first\nsecond")
		app.typeKey(".", modifierFlags: .command)
		XCTAssertTrue(app.buttons["Save edit"].waitForNonExistence(timeout: 5))

		sent.hover()
		let reply = app.buttons["Reply"]
		XCTAssertTrue(reply.waitForExistence(timeout: 5))
		sleep(1)
		screenshot("desktop-hover")
		reply.hover()
		sleep(1)
		XCTAssertTrue(reply.exists, "The buttons should stay visible when the pointer is on them")
		reply.click()
		let replying = app.buttons.matching(NSPredicate(format: "label BEGINSWITH 'Replying to'")).firstMatch
		XCTAssertTrue(replying.waitForExistence(timeout: 5))
		XCTAssertTrue(replying.label.contains(prefix), "Replied to the wrong message: \(replying.label)")
		app.typeKey(".", modifierFlags: .command)
		XCTAssertTrue(replying.waitForNonExistence(timeout: 5))

		sent.hover()
		app.buttons["More"].hover()
		app.buttons["More"].click()
		XCTAssertTrue(app.buttons["View Source"].waitForExistence(timeout: 5))
		sleep(1)
		screenshot("desktop-more")
		app.buttons["View Source"].firstMatch.tap()
		let closeButton = app.buttons["Close"].firstMatch
		XCTAssertTrue(closeButton.waitForExistence(timeout: 5))
		sleep(1)
		app.typeKey(".", modifierFlags: .command)
		XCTAssertTrue(closeButton.waitForNonExistence(timeout: 5))

		sent.rightClick()
		XCTAssertTrue(app.buttons["React"].waitForExistence(timeout: 5))
		sleep(1)
		screenshot("desktop-context-menu")
		app.buttons["React"].firstMatch.tap()
		XCTAssertTrue(closeButton.waitForExistence(timeout: 5))
		sleep(1)
		app.typeText("cat")
		sleep(1)
		screenshot("desktop-emoji-search")
		XCTAssertEqual(app.searchFields["Search emoji"].firstMatch.value as? String, "cat")
	}

	func testMentionOptions() throws {
		try openRoom()
		let timeline = app.collectionViews["timeline"]
		let composer = app.textViews["composer"]
		let mentionRoom = app.switches["Mention @room"]
		composer.tap()
		let message = "UI test \(Int(Date.now.timeIntervalSince1970)) @room"
		composer.typeText(message)
		XCTAssertTrue(mentionRoom.waitForExistence(timeout: 5))
		XCTAssertEqual(mentionRoom.value as? String, "1")
		mentionRoom.switches.firstMatch.tap()
		XCTAssertEqual(mentionRoom.value as? String, "0")
		sleep(1)
		screenshot("mention-room-disabled")
		app.buttons["send"].tap()
		XCTAssertTrue(mentionRoom.waitForNonExistence(timeout: 5))
		let sent = timeline.staticTexts[message].firstMatch
		XCTAssertTrue(sent.waitForExistence(timeout: 10))
		sleep(3)
		sent.press(forDuration: 1)
		app.buttons["Edit"].tap()
		XCTAssertTrue(mentionRoom.waitForExistence(timeout: 5))
		XCTAssertEqual(mentionRoom.value as? String, "0")
		app.buttons["Cancel"].firstMatch.tap()

		sent.swipeLeft()
		let disable = app.buttons["Don't mention sender"]
		XCTAssertTrue(disable.waitForExistence(timeout: 5))
		sleep(1)
		screenshot("reply-mentioning")
		disable.tap()
		XCTAssertTrue(app.buttons["Mention sender"].waitForExistence(timeout: 5))
		screenshot("reply-silent")
		let reply = "Silent reply \(Int(Date.now.timeIntervalSince1970))"
		composer.typeText(reply)
		app.buttons["send"].tap()
		XCTAssertTrue(timeline.staticTexts[reply].firstMatch.waitForExistence(timeout: 10))
		sleep(3)
	}

	func testRoomMention() throws {
		try openRoom()
		let name = try XCTUnwrap(environment["GOMUKS_ROOM_NAME"])
		let composer = app.textViews["composer"]
		composer.tap()
		let prefix = "UI test \(Int(Date.now.timeIntervalSince1970))"
		composer.typeText("\(prefix) #\(name.filter { !$0.isWhitespace })")
		let suggestion = app.buttons[name].firstMatch
		XCTAssertTrue(suggestion.waitForExistence(timeout: 5))
		sleep(1)
		screenshot("room-suggestions")
		app.buttons.matching(identifier: name).allElementsBoundByIndex.last?.tap()
		let draft = try XCTUnwrap(composer.value as? String)
		XCTAssertTrue(draft.hasPrefix("\(prefix) ["))
		XCTAssertTrue(draft.contains("](https://matrix.to/#/"))
		app.buttons["send"].tap()
		let sent = app.collectionViews["timeline"].descendants(matching: .any)
			.matching(NSPredicate(format: "label CONTAINS %@", prefix)).firstMatch
		XCTAssertTrue(sent.waitForExistence(timeout: 10))
		sleep(3)
		screenshot("room-mention")
	}

	func testInteraction() throws {
		try openRoom()
		let timeline = app.collectionViews["timeline"]
		let spoiler = timeline.staticTexts.containing(NSPredicate(format: "label BEGINSWITH 'Some bold'")).firstMatch
		for _ in 0..<8 where !spoiler.isHittable {
			timeline.swipeDown(velocity: .slow)
		}
		sleep(1)
		screenshot("spoiler-hidden")
		spoiler.coordinate(withNormalizedOffset: CGVector(dx: 0.05, dy: 0.85)).tap()
		sleep(1)
		screenshot("spoiler-revealed")
		let image = timeline.buttons["img.png"].firstMatch
		for _ in 0..<8 where !image.isHittable {
			timeline.swipeUp(velocity: .slow)
		}
		image.tap()
		sleep(3)
		screenshot("image-inline")
		image.tap()
		let closeButton = app.buttons["Close"].firstMatch
		XCTAssertTrue(closeButton.waitForExistence(timeout: 5))
		sleep(3)
		screenshot("image-preview")
		app.images["img.png"].firstMatch.doubleTap()
		sleep(1)
		screenshot("image-zoomed")
		app.images["img.png"].firstMatch.doubleTap()
		sleep(1)
		app.swipeDown()
		XCTAssertTrue(closeButton.waitForNonExistence(timeout: 5))
	}

	func testMedia() throws {
		try openRoom()
		let timeline = app.collectionViews["timeline"]
		func scroll(to element: XCUIElement) {
			for _ in 0..<12 where !element.isHittable {
				timeline.swipeDown(velocity: .slow)
			}
			XCTAssertTrue(element.isHittable)
		}
		screenshot("latest")
		let play = timeline.buttons["Play"].firstMatch
		scroll(to: play)
		play.tap()
		sleep(2)
		screenshot("voice-playing")
		for name in ["giflike.mp4", "vid.webm", "vid.mp4"] {
			let video = timeline.buttons[name].firstMatch
			scroll(to: video)
			video.tap()
			sleep(2)
			video.tap()
			sleep(5)
			screenshot(name)
			if app.buttons["Close"].exists {
				app.buttons["Close"].firstMatch.tap()
				sleep(1)
			}
		}
	}

	func testNavigation() throws {
		XCTAssertTrue(app.staticTexts[environment["GOMUKS_ROOM_NAME"]!].firstMatch.waitForExistence(timeout: 30))
		app.navigationBars.buttons.firstMatch.tap()
		sleep(1)
		screenshot("spaces")
		app.buttons["settings"].firstMatch.tap()
		XCTAssertTrue(app.staticTexts["Device preferences"].waitForExistence(timeout: 5))
		sleep(1)
		screenshot("settings")
		app.staticTexts["Device preferences"].tap()
		sleep(1)
		screenshot("preferences")
	}

	/// Has to be run on an iPad with a hardware keyboard, like `testDesktopInteraction`.
	func testClosingRoom() throws {
		XCUIDevice.shared.orientation = .landscapeLeft
		defer { XCUIDevice.shared.orientation = .portrait }
		try openRoom()
		let closeButton = app.buttons["Close room"].firstMatch
		let placeholder = app.staticTexts["No room selected"]
		XCTAssertTrue(closeButton.waitForExistence(timeout: 5))
		sleep(1)
		screenshot("close-room")
		closeButton.tap()
		XCTAssertTrue(placeholder.waitForExistence(timeout: 5))
		XCTAssertFalse(closeButton.exists)
		sleep(1)
		screenshot("closed-room")

		try openRoom()
		let events = app.collectionViews["timeline"].otherElements.matching(identifier: "event")
		try XCTUnwrap(events.allElementsBoundByIndex.last { $0.isHittable }).press(forDuration: 1)
		XCTAssertTrue(app.buttons["Reply"].waitForExistence(timeout: 5))
		app.buttons["Reply"].firstMatch.tap()
		let replying = app.buttons.matching(NSPredicate(format: "label BEGINSWITH 'Replying to'")).firstMatch
		XCTAssertTrue(replying.waitForExistence(timeout: 5))
		sleep(1)
		app.typeKey(".", modifierFlags: .command)
		XCTAssertTrue(replying.waitForNonExistence(timeout: 5))
		XCTAssertTrue(closeButton.exists, "Cancelling a reply shouldn't close the room")

		app.buttons["room-header"].firstMatch.tap()
		let closeInfo = app.buttons["Close"].firstMatch
		XCTAssertTrue(closeInfo.waitForExistence(timeout: 5))
		sleep(1)
		screenshot("close-room-info")
		closeInfo.tap()
		XCTAssertTrue(closeInfo.waitForNonExistence(timeout: 5))
		XCTAssertTrue(closeButton.exists)
		app.typeKey(".", modifierFlags: .command)
		XCTAssertTrue(placeholder.waitForExistence(timeout: 5))

		try openRoom()
		XCUIDevice.shared.orientation = .portrait
		sleep(2)
		screenshot("close-room-portrait")
		closeButton.tap()
		sleep(1)
		screenshot("closed-room-portrait")
		let roomList = app.navigationBars["All Rooms"]
		XCTAssertTrue(roomList.isHittable)
		try openRoom()
		XCTAssertTrue(roomList.waitForNonExistence(timeout: 5), "The room list should be hidden again")
		sleep(1)
		screenshot("reopened-room-portrait")

		app.buttons["Show Sidebar"].firstMatch.tap()
		let hideButton = app.buttons["Hide room list"].firstMatch
		XCTAssertTrue(hideButton.waitForExistence(timeout: 5))
		sleep(1)
		screenshot("room-list-portrait")
		hideButton.tap()
		XCTAssertTrue(roomList.waitForNonExistence(timeout: 5))
		XCTAssertFalse(hideButton.exists)
		XCTAssertTrue(closeButton.exists)
		sleep(1)
		screenshot("hidden-room-list-portrait")
	}

	/// Has to be run on an iPad.
	func testCollapsedSpaceList() throws {
		XCUIDevice.shared.orientation = .landscapeLeft
		defer { XCUIDevice.shared.orientation = .portrait }
		try openRoom()
		let expand = app.buttons["Expand sidebar"]
		if expand.exists {
			expand.tap()
		}
		let title = app.staticTexts["Direct Chats"]
		XCTAssertTrue(title.waitForExistence(timeout: 5))
		sleep(1)
		screenshot("spaces-expanded")
		app.buttons["Collapse sidebar"].tap()
		XCTAssertTrue(expand.waitForExistence(timeout: 5))
		sleep(1)
		screenshot("spaces-collapsed")
		let row = app.buttons["Direct Chats"].firstMatch
		XCTAssertLessThan(row.frame.width, 64)
		row.tap()
		XCTAssertTrue(app.navigationBars["Direct Chats"].waitForExistence(timeout: 5))
		app.buttons["settings"].firstMatch.tap()
		XCTAssertTrue(app.staticTexts["Device preferences"].waitForExistence(timeout: 5))
		sleep(1)
		screenshot("spaces-collapsed-settings")
		app.buttons["Close"].firstMatch.tap()
		XCUIDevice.shared.orientation = .portrait
		sleep(2)
		screenshot("spaces-portrait")
		XCUIDevice.shared.orientation = .landscapeLeft
		XCTAssertTrue(expand.waitForExistence(timeout: 5))
		expand.tap()
		XCTAssertTrue(title.waitForExistence(timeout: 5))
	}

	func testReactionsAndThread() throws {
		try openRoom()
		let timeline = app.collectionViews["timeline"]
		let root = timeline.staticTexts["This is a message that gets a reply, a thread and reactions"].firstMatch
		for _ in 0..<8 where !root.isHittable {
			timeline.swipeDown(velocity: .slow)
		}
		screenshot("reactions")
		root.press(forDuration: 1)
		app.buttons["Open Thread"].tap()
		XCTAssertTrue(app.staticTexts["Thread message 2"].waitForExistence(timeout: 10))
		sleep(1)
		screenshot("thread")
		app.buttons["Close"].firstMatch.tap()
		sleep(1)
		root.press(forDuration: 1)
		app.buttons["More reactions"].tap()
		sleep(1)
		screenshot("emoji-picker")
		app.buttons["Close"].firstMatch.tap()
		sleep(1)
		let sent = timeline.staticTexts["This is the reply"].firstMatch
		sent.swipeLeft()
		sleep(1)
		screenshot("swipe-reply")
	}

	private func confirmUpload() {
		let upload = app.buttons["Upload"].firstMatch
		XCTAssertTrue(upload.waitForExistence(timeout: 20))
		// Taps are ignored while the sheet is still appearing.
		sleep(1)
		upload.tap()
		XCTAssertTrue(upload.waitForNonExistence(timeout: 5))
	}

	func testUploadOptions() throws {
		try openRoom()
		let timeline = app.collectionViews["timeline"]
		app.buttons["Attach"].firstMatch.tap()
		app.buttons["Photo or Video"].firstMatch.tap()
		let photo = app.images.matching(NSPredicate(format: "label BEGINSWITH 'Photo,'")).firstMatch
		XCTAssertTrue(photo.waitForExistence(timeout: 20))
		photo.tap()
		let name = app.textFields["File name"]
		XCTAssertTrue(name.waitForExistence(timeout: 20))
		sleep(2)
		screenshot("upload-options")
		let filename = "upload-\(Int(Date.now.timeIntervalSince1970)).webp"
		app.switches["Mark as spoiler"].switches.firstMatch.tap()
		app.swipeUp()
		app.buttons.matching(NSPredicate(format: "label BEGINSWITH 'Format'")).firstMatch.tap()
		app.buttons["WebP"].tap()
		app.sliders["Resize"].adjust(toNormalizedSliderPosition: 0.25)
		app.sliders["Quality"].adjust(toNormalizedSliderPosition: 1)
		sleep(1)
		screenshot("upload-options-conversion")
		app.swipeDown()
		name.coordinate(withNormalizedOffset: CGVector(dx: 0.99, dy: 0.7)).tap()
		name.typeText(String(repeating: XCUIKeyboardKey.delete.rawValue, count: 40) + filename)
		screenshot("upload-options-name")
		confirmUpload()
		XCTAssertTrue(app.staticTexts["Ready to send"].waitForExistence(timeout: 60))
		XCTAssertTrue(app.buttons["Don't mark as spoiler"].exists)
		screenshot("upload-options-ready")
		app.buttons["send"].tap()
		let sent = timeline.buttons[filename].firstMatch
		XCTAssertTrue(sent.waitForExistence(timeout: 10))
		sleep(4)
		XCTAssertEqual(sent.value as? String, "Hidden spoiler")
		screenshot("upload-spoiler-sent")

		sent.press(forDuration: 1)
		app.buttons["Edit"].tap()
		XCTAssertTrue(app.buttons["Don't mark as spoiler"].waitForExistence(timeout: 5))
		app.typeText("Caption")
		app.buttons["send"].tap()
		sleep(4)
		XCTAssertEqual(sent.value as? String, "Hidden spoiler")
		screenshot("upload-spoiler-edited")
		sent.press(forDuration: 1)
		app.buttons["Edit"].tap()
		app.buttons["Don't mark as spoiler"].tap()
		app.buttons["send"].tap()
		sleep(4)
		XCTAssertNotEqual(sent.value as? String, "Hidden spoiler")
		screenshot("upload-spoiler-removed")
	}

	func testAttachments() throws {
		try openRoom()
		app.buttons["Attach"].firstMatch.tap()
		app.buttons["Photo or Video"].firstMatch.tap()
		let photo = app.images.matching(NSPredicate(format: "label BEGINSWITH 'Photo,'")).firstMatch
		XCTAssertTrue(photo.waitForExistence(timeout: 20))
		screenshot("photo-picker")
		photo.tap()
		confirmUpload()
		let ready = app.staticTexts["Ready to send"]
		XCTAssertTrue(ready.waitForExistence(timeout: 60))
		screenshot("photo-attached")
		app.buttons["send"].tap()
		XCTAssertTrue(ready.waitForNonExistence(timeout: 10))

		app.buttons["Attach"].firstMatch.tap()
		app.buttons["Voice Message"].firstMatch.tap()
		let allow = XCUIApplication(bundleIdentifier: "com.apple.springboard").buttons["Allow"]
		if allow.waitForExistence(timeout: 5) {
			allow.tap()
		}
		sleep(4)
		screenshot("recording")
		try XCTSkipIf(app.alerts.firstMatch.exists, "Recording isn't possible without a microphone")
		app.buttons["Finish recording"].firstMatch.tap()
		XCTAssertTrue(ready.waitForExistence(timeout: 60))
		screenshot("voice-attached")
		app.buttons["send"].tap()
		sleep(6)
		screenshot("attachments-sent")
	}

	func testEditingAttachments() throws {
		try openRoom()
		let timeline = app.collectionViews["timeline"]
		let composer = app.descendants(matching: .any)["composer"].firstMatch
		let text = "Edit test \(Int(Date.now.timeIntervalSince1970))"
		composer.tap()
		composer.typeText(text)
		app.buttons["send"].tap()
		let sent = timeline.staticTexts[text].firstMatch
		XCTAssertTrue(sent.waitForExistence(timeout: 10))
		sleep(3)

		func edit() {
			sent.press(forDuration: 1)
			XCTAssertTrue(app.buttons["Edit"].waitForExistence(timeout: 5))
			app.buttons["Edit"].tap()
			XCTAssertTrue(app.staticTexts["Editing message"].waitForExistence(timeout: 5))
		}

		edit()
		app.buttons["Attach"].firstMatch.tap()
		XCTAssertTrue(app.buttons["Photo or Video"].waitForExistence(timeout: 5))
		XCTAssertFalse(app.buttons["Sticker"].exists)
		app.buttons["Photo or Video"].firstMatch.tap()
		let photo = app.images.matching(NSPredicate(format: "label BEGINSWITH 'Photo,'")).firstMatch
		XCTAssertTrue(photo.waitForExistence(timeout: 20))
		photo.tap()
		confirmUpload()
		XCTAssertTrue(app.staticTexts["Ready to send"].waitForExistence(timeout: 60))
		screenshot("edit-attachment-added")
		app.buttons["send"].tap()
		sleep(4)
		screenshot("edit-attachment-added-sent")

		edit()
		XCTAssertTrue(app.staticTexts["Attached"].waitForExistence(timeout: 5))
		sleep(2)
		screenshot("edit-attachment-existing")
		app.buttons["Remove attachment"].tap()
		XCTAssertTrue(app.staticTexts["Attached"].waitForNonExistence(timeout: 5))
		app.buttons["send"].tap()
		sleep(4)
		XCTAssertTrue(sent.exists)
		screenshot("edit-attachment-removed")
	}

	func testTextSelection() throws {
		try openRoom()
		let composer = app.descendants(matching: .any)["composer"].firstMatch
		let title = "Selection test \(Int(Date.now.timeIntervalSince1970))"
		composer.tap()
		composer.typeText("""
			\(title)

			Some **bold**, *italic* and `code` with a [link](https://example.com) and a ||secret|| word

			* first item that is long enough to be wrapped to more than one line on a phone
			* second item

			> quoted text

			```
			let code = 1
			let more = 2
			```
			""")
		app.buttons["send"].tap()
		let sent = app.collectionViews["timeline"].staticTexts[title].firstMatch
		XCTAssertTrue(sent.waitForExistence(timeout: 10))
		sleep(3)
		sent.press(forDuration: 1)
		XCTAssertTrue(app.buttons["Select Text"].waitForExistence(timeout: 5))
		app.buttons["Select Text"].tap()
		let text = app.textViews["selectable-text"]
		XCTAssertTrue(text.waitForExistence(timeout: 5))
		sleep(1)
		screenshot("text-selection")
		XCTAssertFalse((text.value as? String ?? "").contains("secret"))
		text.links["Hidden spoiler"].firstMatch.tap()
		let isRevealed = expectation(for: NSPredicate(format: "value CONTAINS 'secret'"), evaluatedWith: text)
		wait(for: [isRevealed], timeout: 5)

		text.coordinate(withNormalizedOffset: .zero).withOffset(CGVector(dx: 40, dy: 24)).doubleTap()
		XCTAssertTrue(app.menuItems["Copy"].firstMatch.waitForExistence(timeout: 5))
		sleep(1)
		screenshot("text-selection-word")
	}

	func testRawCommands() throws {
		try openRoom()
		let timeline = app.collectionViews["timeline"]
		let composer = app.descendants(matching: .any)["composer"].firstMatch
		let text = "Raw test \(Int(Date.now.timeIntervalSince1970))"
		let messages = timeline.staticTexts.matching(identifier: text)
		composer.tap()
		composer.typeText(text)
		app.buttons["send"].tap()
		XCTAssertTrue(messages.firstMatch.waitForExistence(timeout: 10))
		sleep(3)

		for (index, title) in ["/raw Command", "/raw Command with Profile"].enumerated() {
			messages.firstMatch.press(forDuration: 1)
			XCTAssertTrue(app.buttons["View Source"].waitForExistence(timeout: 5))
			app.buttons["View Source"].tap()
			XCTAssertTrue(app.textViews["source-text"].waitForExistence(timeout: 5))
			app.navigationBars["Event source"].buttons["Copy"].tap()
			XCTAssertTrue(app.buttons[title].waitForExistence(timeout: 5))
			sleep(1)
			screenshot("raw-menu-\(index)")
			app.buttons[title].tap()
			XCTAssertTrue(app.textViews["source-text"].waitForNonExistence(timeout: 5))

			composer.tap()
			let paste = app.descendants(matching: .any).matching(NSPredicate(format: "label == 'Paste'")).firstMatch
			if !paste.waitForExistence(timeout: 2) {
				composer.press(forDuration: 1)
			}
			XCTAssertTrue(paste.waitForExistence(timeout: 5))
			paste.tap()
			sleep(1)
			let draft = try XCTUnwrap(composer.value as? String)
			XCTAssertTrue(draft.hasPrefix("/raw m.room.message {\n"), draft)
			XCTAssertEqual(draft.contains("com.beeper.per_message_profile"), index == 1)
			screenshot("raw-pasted-\(index)")
			app.buttons["send"].tap()
			let isSent = expectation(for: NSPredicate(format: "count == \(index + 2)"), evaluatedWith: messages)
			wait(for: [isSent], timeout: 15)
			sleep(3)
			screenshot("raw-sent-\(index)")
		}
	}

	func testEditHistory() throws {
		try openRoom()
		let timeline = app.collectionViews["timeline"]
		let composer = app.descendants(matching: .any)["composer"].firstMatch
		let title = "History test \(Int(Date.now.timeIntervalSince1970))"
		composer.tap()
		composer.typeText("\(title)\n\nThis mesage has some *formatted* text in it\n\n* first item\n* second item")
		app.buttons["send"].tap()
		let sent = timeline.staticTexts[title].firstMatch
		XCTAssertTrue(sent.waitForExistence(timeout: 10))
		sleep(3)

		func delete(_ count: Int) -> String {
			String(repeating: XCUIKeyboardKey.delete.rawValue, count: count)
		}
		for change in [delete(4) + "entry\n* third", delete(8) + "\n\n```\nlet code = 1\n```"] {
			sent.press(forDuration: 1)
			XCTAssertTrue(app.buttons["Edit"].waitForExistence(timeout: 5))
			app.buttons["Edit"].tap()
			XCTAssertTrue(app.staticTexts["Editing message"].waitForExistence(timeout: 5))
			composer.typeText(change)
			app.buttons["send"].tap()
			sleep(3)
		}

		let editedAt = timeline.buttons.matching(NSPredicate(format: "label BEGINSWITH 'edited at'"))
		editedAt.allElementsBoundByIndex.max { $0.frame.maxY < $1.frame.maxY }?.tap()
		XCTAssertTrue(app.navigationBars["Edit history"].waitForExistence(timeout: 5))
		let revisions = app.staticTexts.matching(identifier: title)
		XCTAssertTrue(revisions.element(boundBy: 2).waitForExistence(timeout: 10))
		sleep(1)
		screenshot("edit-history")
		app.navigationBars["Edit history"].descendants(matching: .any)["Show changes"].firstMatch.tap()
		sleep(1)
		screenshot("edit-history-without-changes")
	}

	func testSendAnimation() throws {
		try openRoom()
		let timeline = app.collectionViews["timeline"]
		let composer = app.descendants(matching: .any)["composer"].firstMatch
		composer.tap()
		sleep(1)
		let id = Int(Date.now.timeIntervalSince1970)

		func send(_ text: String) {
			composer.typeText(text)
			sleep(1)
			app.buttons["send"].tap()
			sleep(3)
		}

		send("Short \(id)")
		send("First line \(id)\nSecond line that is long enough to be wrapped to more than one line\nThird line\nFourth *line*")
		let message = timeline.staticTexts["Short \(id)"].firstMatch
		message.swipeLeft()
		sleep(1)
		send("Reply \(id)")
		app.buttons["Attach"].firstMatch.tap()
		app.buttons["Photo or Video"].firstMatch.tap()
		let photo = app.images.matching(NSPredicate(format: "label BEGINSWITH 'Photo,'")).firstMatch
		XCTAssertTrue(photo.waitForExistence(timeout: 20))
		photo.tap()
		confirmUpload()
		XCTAssertTrue(app.staticTexts["Ready to send"].waitForExistence(timeout: 60))
		composer.tap()
		send("Caption \(id)")
		screenshot("send-animation")

		timeline.staticTexts["Reply \(id)"].firstMatch.press(forDuration: 1)
		app.buttons["Open Thread"].tap()
		let threadComposer = app.textViews.matching(identifier: "composer").allElementsBoundByIndex.last { $0.isHittable }
		let field = try XCTUnwrap(threadComposer)
		field.tap()
		sleep(1)
		field.typeText("Thread \(id)\nSecond line")
		app.buttons.matching(identifier: "send").allElementsBoundByIndex.last { $0.isHittable }?.tap()
		sleep(3)
		screenshot("send-animation-thread")
	}

	func testURLPreview() throws {
		try openRoom()
		let composer = app.descendants(matching: .any)["composer"].firstMatch
		composer.tap()
		composer.typeText("https://github.com/gomuks/gomuks ")
		let suggestion = app.buttons["Preview https://github.com/gomuks/gomuks"].firstMatch
		XCTAssertTrue(suggestion.waitForExistence(timeout: 5))
		suggestion.tap()
		XCTAssertTrue(suggestion.waitForNonExistence(timeout: 30))
		sleep(2)
		screenshot("preview-draft")
		openPreviewImage(in: app)
		app.buttons["send"].tap()
		sleep(4)
		screenshot("preview-sent")
		let timeline = app.collectionViews["timeline"]
		let hiddenImage = timeline.buttons["Show image"].firstMatch
		if hiddenImage.exists {
			hiddenImage.tap()
		}
		openPreviewImage(in: timeline)
		screenshot("preview-closed")
	}

	private func openPreviewImage(in container: XCUIElement) {
		let image = container.buttons["View preview image"].firstMatch
		XCTAssertTrue(image.waitForExistence(timeout: 5))
		image.tap()
		let close = app.buttons["Close"].firstMatch
		XCTAssertTrue(close.waitForExistence(timeout: 5))
		sleep(2)
		screenshot("preview-image")
		close.tap()
		XCTAssertTrue(close.waitForNonExistence(timeout: 5))
	}

	func testMediaLinks() throws {
		let links = environment["GOMUKS_MEDIA_LINKS"]?.split(separator: " ").map(String.init) ?? []
		try XCTSkipIf(links.isEmpty, "No media links configured")
		try openRoom()
		let composer = app.descendants(matching: .any)["composer"].firstMatch
		for (index, link) in links.enumerated() {
			composer.tap()
			composer.typeText(link)
			app.buttons["send"].tap()
			sleep(4)
			let sent = app.collectionViews["timeline"].staticTexts[link].firstMatch
			XCTAssertTrue(sent.waitForExistence(timeout: 10))
			// The link wraps to multiple lines, so there may not be any text in the middle.
			sent.coordinate(withNormalizedOffset: CGVector(dx: 0.2, dy: 0.1)).tap()
			let close = app.buttons["Close"].firstMatch
			XCTAssertTrue(close.waitForExistence(timeout: 10))
			sleep(4)
			screenshot("media-link-\(index)")
			let download = app.buttons["Download"].firstMatch
			if download.exists {
				download.tap()
				sleep(4)
				screenshot("media-link-\(index)-download")
				app.buttons["Close"].firstMatch.tap()
				sleep(1)
			}
			if close.exists {
				close.tap()
			}
			XCTAssertTrue(close.waitForNonExistence(timeout: 5))
		}
	}

	func testReactionBar() throws {
		try openRoom()
		sleep(2)
		let timeline = app.collectionViews["timeline"]
		for (name, y) in [("bottom", 0.84), ("middle", 0.5), ("top", 0.17)] {
			timeline.coordinate(withNormalizedOffset: CGVector(dx: 0.5, dy: y)).press(forDuration: 1)
			let more = app.buttons["More reactions"]
			XCTAssertTrue(more.waitForExistence(timeout: 5))
			sleep(1)
			screenshot("reaction-bar-\(name)")
			XCTAssertTrue(more.isHittable)
			for action in ["Reply", "Open Thread"] {
				XCTAssertFalse(app.buttons[action].firstMatch.frame.intersects(more.frame))
			}
			if name == "top" {
				more.tap()
				XCTAssertTrue(app.navigationBars["Emoji"].waitForExistence(timeout: 5))
			} else {
				app.coordinate(withNormalizedOffset: CGVector(dx: 0.95, dy: 0.92)).tap()
			}
			XCTAssertTrue(more.waitForNonExistence(timeout: 5))
			sleep(1)
		}
		app.buttons["Close"].firstMatch.tap()
		sleep(1)

		let message = timeline.coordinate(withNormalizedOffset: CGVector(dx: 0.5, dy: 0.5))
		message.press(forDuration: 1)
		let more = app.buttons["More reactions"]
		XCTAssertTrue(more.waitForExistence(timeout: 5))
		sleep(1)
		let frame = more.frame
		app.coordinate(withNormalizedOffset: CGVector(dx: 0.95, dy: 0.92)).tap()
		XCTAssertTrue(more.waitForNonExistence(timeout: 5))
		sleep(1)
		let target = app.coordinate(withNormalizedOffset: .zero).withOffset(CGVector(dx: frame.midX, dy: frame.midY))
		message.press(forDuration: 1.5, thenDragTo: target, withVelocity: .slow, thenHoldForDuration: 0.5)
		XCTAssertTrue(app.navigationBars["Emoji"].waitForExistence(timeout: 5))
	}

	func testReactingFromBar() throws {
		try openRoom()
		let timeline = app.collectionViews["timeline"]
		let composer = app.textViews["composer"].exists ? app.textViews["composer"] : app.textFields["composer"]
		composer.tap()
		let id = "UI test \(Int(Date.now.timeIntervalSince1970))"
		composer.typeText(id + String(repeating: " long message", count: 150))
		app.buttons["send"].tap()
		let sent = timeline.staticTexts.matching(NSPredicate(format: "label BEGINSWITH %@", id)).firstMatch
		XCTAssertTrue(sent.waitForExistence(timeout: 10))
		sleep(4)
		let message = timeline.coordinate(withNormalizedOffset: CGVector(dx: 0.5, dy: 0.4))
		message.press(forDuration: 1)
		let heart = app.buttons["❤️"].firstMatch
		XCTAssertTrue(heart.waitForExistence(timeout: 5))
		sleep(1)
		screenshot("reaction-bar-long")
		heart.tap()
		let reaction = timeline.buttons.matching(NSPredicate(format: "label CONTAINS '❤️'")).firstMatch
		XCTAssertTrue(reaction.waitForExistence(timeout: 15))
		sleep(2)
		screenshot("reaction-bar-reacted")
		timeline.coordinate(withNormalizedOffset: CGVector(dx: 0.5, dy: 0.18)).press(forDuration: 1)
		XCTAssertTrue(heart.waitForExistence(timeout: 5))
		sleep(1)
		XCTAssertTrue(heart.isSelected)
		screenshot("reaction-bar-selected")
		heart.tap()
		XCTAssertTrue(reaction.waitForNonExistence(timeout: 15))
		timeline.coordinate(withNormalizedOffset: CGVector(dx: 0.5, dy: 0.18)).press(forDuration: 1)
		app.buttons["Open Thread"].tap()
		XCTAssertTrue(app.navigationBars["Thread"].waitForExistence(timeout: 10))
		sleep(2)
		app.coordinate(withNormalizedOffset: CGVector(dx: 0.5, dy: 0.4)).press(forDuration: 1)
		XCTAssertTrue(heart.waitForExistence(timeout: 5))
		sleep(1)
		screenshot("reaction-bar-thread")
	}

	func testSendingReaction() throws {
		try openRoom()
		let timeline = app.collectionViews["timeline"]
		let message = timeline.staticTexts["This is the reply"].firstMatch
		for _ in 0..<8 where !message.isHittable {
			timeline.swipeDown(velocity: .slow)
		}
		message.press(forDuration: 1)
		app.buttons["❤️"].firstMatch.tap()
		let reaction = timeline.buttons.matching(NSPredicate(format: "label CONTAINS '❤️'")).firstMatch
		XCTAssertTrue(reaction.waitForExistence(timeout: 15))
		sleep(3)
		screenshot("reaction-sent")
		reaction.tap()
		XCTAssertTrue(reaction.waitForNonExistence(timeout: 15))
	}

	func testReactionDetails() throws {
		try openRoom()
		let timeline = app.collectionViews["timeline"]
		let composer = app.descendants(matching: .any)["composer"].firstMatch
		let text = "Reaction test \(Int(Date.now.timeIntervalSince1970))"
		composer.tap()
		composer.typeText(text)
		app.buttons["send"].tap()
		let sent = timeline.staticTexts[text].firstMatch
		XCTAssertTrue(sent.waitForExistence(timeout: 10))
		sleep(3)
		for emoji in ["❤️", "👍️"] {
			sent.press(forDuration: 1)
			app.buttons[emoji].firstMatch.tap()
			sleep(3)
		}

		sent.press(forDuration: 1)
		let view = app.buttons["View Reactions"]
		XCTAssertTrue(view.waitForExistence(timeout: 5))
		sleep(1)
		screenshot("reaction-details-menu")
		view.tap()
		XCTAssertTrue(app.navigationBars["Reactions"].waitForExistence(timeout: 5))
		let list = app.collectionViews["reactions"]
		let heart = list.staticTexts.matching(NSPredicate(format: "label CONTAINS '❤️'")).firstMatch
		XCTAssertTrue(heart.waitForExistence(timeout: 10))
		sleep(2)
		screenshot("reaction-details")

		try XCTUnwrap(list.cells.allElementsBoundByIndex.first { $0.frame.minY >= heart.frame.maxY }).swipeLeft()
		app.buttons["Remove"].firstMatch.tap()
		XCTAssertTrue(heart.waitForNonExistence(timeout: 10))
		sleep(1)
		screenshot("reaction-details-removed")
	}

	func testLogoutAndLogin() throws {
		XCTAssertTrue(app.buttons["settings"].firstMatch.waitForExistence(timeout: 30))
		app.buttons["settings"].firstMatch.tap()
		let logOut = app.buttons["Log out of gomuks backend"].firstMatch
		for _ in 0..<4 where !logOut.isHittable {
			app.swipeUp()
		}
		logOut.tap()
		sleep(1)
		screenshot("logout")
		app.buttons["Log out of backend"].firstMatch.tap()
		let password = app.secureTextFields.firstMatch
		XCTAssertTrue(password.waitForExistence(timeout: 10))
		screenshot("login")
		for (index, key) in ["GOMUKS_SERVER", "GOMUKS_USERNAME"].enumerated() {
			let field = app.textFields.element(boundBy: index)
			field.tap()
			field.typeText(try XCTUnwrap(environment[key]))
		}
		password.tap()
		password.typeText(try XCTUnwrap(environment["GOMUKS_PASSWORD"]) + "\n")
		let room = app.staticTexts[try XCTUnwrap(environment["GOMUKS_ROOM_NAME"])].firstMatch
		XCTAssertTrue(room.waitForExistence(timeout: 30))
	}

	/// The settings button is in the sidebar on iPad, which is hidden by default.
	private func findSettings() -> XCUIElement {
		let settings = app.buttons["settings"].firstMatch
		if !settings.waitForExistence(timeout: 2) {
			app.navigationBars.buttons.firstMatch.tap()
			XCTAssertTrue(settings.waitForExistence(timeout: 5))
		}
		return settings
	}

	/// Needs another backend in `GOMUKS_SECOND_SERVER`, `GOMUKS_SECOND_USERNAME` and `GOMUKS_SECOND_PASSWORD`.
	func testMultipleBackends() throws {
		let server = environment["GOMUKS_SECOND_SERVER"]
		try XCTSkipUnless(server != nil, "No second backend configured")
		let room = app.staticTexts[try XCTUnwrap(environment["GOMUKS_ROOM_NAME"])].firstMatch
		XCTAssertTrue(room.waitForExistence(timeout: 30))
		findSettings().tap()
		app.buttons["Add backend"].firstMatch.tap()
		let password = app.secureTextFields.firstMatch
		XCTAssertTrue(password.waitForExistence(timeout: 5))
		for (index, text) in [server, environment["GOMUKS_SECOND_USERNAME"]].enumerated() {
			let field = app.textFields.element(boundBy: index)
			field.tap()
			field.typeText(try XCTUnwrap(text))
		}
		password.tap()
		password.typeText(try XCTUnwrap(environment["GOMUKS_SECOND_PASSWORD"]))
		app.switches["Stay connected"].switches.firstMatch.tap()
		screenshot("add-backend")
		app.buttons["Log in"].firstMatch.tap()
		XCTAssertTrue(password.waitForNonExistence(timeout: 30))
		XCTAssertTrue(app.cells.firstMatch.waitForExistence(timeout: 30))
		XCTAssertFalse(room.exists)
		for source in [app, XCUIApplication(bundleIdentifier: "com.apple.springboard")] {
			let dismissPasswordPrompt = source.buttons["Not Now"].firstMatch
			if dismissPasswordPrompt.waitForExistence(timeout: 3) {
				dismissPasswordPrompt.tap()
				break
			}
		}
		sleep(2)
		screenshot("second-backend")

		findSettings().tap()
		let details = app.buttons.matching(NSPredicate(format: "label BEGINSWITH 'Settings for'"))
		XCTAssertTrue(details.element(boundBy: 1).waitForExistence(timeout: 5))
		XCTAssertEqual(details.count, 2)
		sleep(1)
		screenshot("backend-list")
		details.element(boundBy: 1).tap()
		let isEager = app.switches["Stay connected"]
		XCTAssertTrue(isEager.waitForExistence(timeout: 5))
		XCTAssertEqual(isEager.value as? String, "0")
		sleep(1)
		screenshot("backend-settings")
		app.navigationBars.buttons.firstMatch.tap()
		app.buttons["Close"].firstMatch.tap()
		sleep(1)

		findSettings().press(forDuration: 1)
		sleep(1)
		screenshot("backend-menu")
		app.buttons.matching(NSPredicate(format: "label CONTAINS '@' AND label CONTAINS ':'")).firstMatch.tap()
		XCTAssertTrue(room.waitForExistence(timeout: 10))
		sleep(2)
		screenshot("first-backend")

		findSettings().tap()
		details.element(boundBy: 1).tap()
		app.buttons["Log out of gomuks backend"].firstMatch.tap()
		app.buttons["Log out of backend"].firstMatch.tap()
		XCTAssertTrue(details.element(boundBy: 1).waitForNonExistence(timeout: 10))
		XCTAssertTrue(details.firstMatch.exists)
		screenshot("removed-backend")
	}

	func testHiddenPseudoSpaces() {
		if UIDevice.current.userInterfaceIdiom == .pad {
			XCUIDevice.shared.orientation = .landscapeLeft
		}
		defer { XCUIDevice.shared.orientation = .portrait }
		XCTAssertTrue(app.navigationBars["All Rooms"].waitForExistence(timeout: 30))
		findSettings().tap()
		app.staticTexts["Device preferences"].tap()
		let menu = app.buttons["hidden_pseudo_spaces"].firstMatch
		let reset = app.buttons["Use inherited value"].firstMatch
		scroll(to: menu)
		menu.tap()
		XCTAssertTrue(app.buttons["All Rooms"].firstMatch.waitForExistence(timeout: 5))
		sleep(1)
		screenshot("pseudo-spaces-menu")
		app.buttons["All Rooms"].firstMatch.tap()
		sleep(1)
		menu.tap()
		app.buttons["Other Rooms"].firstMatch.tap()
		sleep(1)
		screenshot("pseudo-spaces-preference")
		app.navigationBars["Device preferences"].buttons.firstMatch.tap()
		app.buttons["Close"].firstMatch.tap()
		XCTAssertTrue(app.navigationBars["Unread"].waitForExistence(timeout: 5))
		sleep(1)
		screenshot("pseudo-spaces-room-list")
		if !app.staticTexts["Direct Chats"].exists {
			app.navigationBars.buttons.firstMatch.tap()
		}
		XCTAssertTrue(app.staticTexts["Direct Chats"].waitForExistence(timeout: 5))
		XCTAssertFalse(app.staticTexts["All Rooms"].exists)
		XCTAssertFalse(app.staticTexts["Other Rooms"].exists)
		sleep(1)
		screenshot("pseudo-spaces-hidden")
		app.staticTexts["Unread"].firstMatch.tap()
		XCTAssertTrue(app.navigationBars["Unread"].waitForExistence(timeout: 5))

		findSettings().tap()
		app.staticTexts["Device preferences"].tap()
		scroll(to: menu)
		reset.tap()
		XCTAssertTrue(reset.waitForNonExistence(timeout: 5))
	}

	private func setMessageBubbles(_ isEnabled: Bool) {
		findSettings().tap()
		app.staticTexts["Device preferences"].tap()
		let toggle = app.switches.matching(NSPredicate(format: "label BEGINSWITH 'Message bubbles'")).firstMatch
		scroll(to: toggle)
		if (toggle.value as? String == "1") != isEnabled {
			toggle.switches.firstMatch.tap()
		}
		XCTAssertEqual(toggle.value as? String, isEnabled ? "1" : "0")
		screenshot("bubbles-\(isEnabled ? "enabled" : "disabled")")
		app.terminate()
		app.launch()
	}

	func testMessageBubbles() throws {
		let room = app.staticTexts[try XCTUnwrap(environment["GOMUKS_ROOM_NAME"])].firstMatch
		XCTAssertTrue(room.waitForExistence(timeout: 30))
		setMessageBubbles(true)
		try openRoom()
		let timeline = app.collectionViews["timeline"]
		let composer = app.textViews["composer"]
		let message = "Bubble \(Int(Date.now.timeIntervalSince1970))"
		composer.tap()
		composer.typeText(message)
		app.buttons["send"].tap()
		let sent = timeline.staticTexts[message].firstMatch
		XCTAssertTrue(sent.waitForExistence(timeout: 10))
		sleep(3)
		XCTAssertGreaterThan(sent.frame.minX, timeline.frame.midX)
		screenshot("bubbles-sent")
		sent.press(forDuration: 1)
		XCTAssertTrue(app.buttons["More reactions"].waitForExistence(timeout: 5))
		sleep(1)
		screenshot("bubbles-menu")
		app.buttons["Reply"].tap()
		composer.typeText("Reply to \(message)")
		app.buttons["send"].tap()
		XCTAssertTrue(timeline.staticTexts["Reply to \(message)"].firstMatch.waitForExistence(timeout: 10))
		sleep(3)
		sent.swipeLeft()
		XCTAssertTrue(app.buttons.matching(NSPredicate(format: "label BEGINSWITH 'Replying to'")).firstMatch
			.waitForExistence(timeout: 5))
		screenshot("bubbles-swipe-reply")

		app.terminate()
		app.launch()
		XCTAssertTrue(room.waitForExistence(timeout: 30))
		setMessageBubbles(false)
		try openRoom()
		XCTAssertTrue(sent.waitForExistence(timeout: 10))
		XCTAssertLessThan(sent.frame.minX, timeline.frame.midX)
		screenshot("bubbles-restored")
	}

	func testTheme() throws {
		if UIDevice.current.userInterfaceIdiom == .pad {
			XCUIDevice.shared.orientation = .landscapeLeft
		}
		defer { XCUIDevice.shared.orientation = .portrait }
		let room = app.staticTexts[try XCTUnwrap(environment["GOMUKS_ROOM_NAME"])].firstMatch
		try openRoom()
		setTheme(accent: "Purple", background: "Warm")
		screenshot("theme-info")
		app.buttons["Close"].firstMatch.tap()
		sleep(2)
		screenshot("theme-room")
		app.textViews["composer"].tap()
		app.textViews["composer"].typeText("Draft")
		sleep(1)
		screenshot("theme-composer")
		app.textViews["composer"].typeText(String(repeating: XCUIKeyboardKey.delete.rawValue, count: 5))
		app.collectionViews["timeline"].otherElements["event"].firstMatch.press(forDuration: 1)
		XCTAssertTrue(app.buttons["More reactions"].waitForExistence(timeout: 5))
		sleep(1)
		screenshot("theme-menu")

		app.terminate()
		app.launch()
		XCTAssertTrue(room.waitForExistence(timeout: 30))
		sleep(2)
		screenshot("theme-room-list")
		try openRoom()
		sleep(2)
		screenshot("theme-restored")
		setTheme(accent: nil, background: nil)
	}

	/// Changes the theme of the open room on this device, or removes it if the names are nil.
	private func setTheme(accent: String?, background: String?) {
		app.buttons["room-header"].tap()
		let preferences = app.buttons["On this device"]
		XCTAssertTrue(app.navigationBars["Room info"].waitForExistence(timeout: 10))
		scroll(to: preferences)
		preferences.tap()
		for (name, preset) in [("ios_theme_accent", accent), ("ios_theme_background", background)] {
			let row = app.buttons[name]
			scroll(to: row)
			row.tap()
			let button = app.buttons[preset ?? "Use inherited value"]
			XCTAssertTrue(app.staticTexts["Presets"].waitForExistence(timeout: 5))
			scroll(to: button)
			button.tap()
			sleep(1)
			screenshot("theme-\(name)")
			app.navigationBars.buttons.element(boundBy: 0).tap()
			sleep(1)
		}
		app.navigationBars["Device preferences"].buttons.element(boundBy: 0).tap()
		sleep(1)
	}

	func testSearch() throws {
		try openRoom()
		app.buttons["room-header"].firstMatch.tap()
		app.staticTexts["Search messages"].firstMatch.tap()
		let field = app.searchFields["Search messages"].firstMatch
		XCTAssertTrue(field.waitForExistence(timeout: 5))
		field.tap()
		field.typeText("reply")
		let result = app.staticTexts["This is the reply"].firstMatch
		XCTAssertTrue(result.waitForExistence(timeout: 10))
		screenshot("search")
		result.press(forDuration: 1)
		app.buttons["Go to Message"].firstMatch.tap()
		sleep(1)
		screenshot("search-jump")
	}

	func testLowBandwidthMode() throws {
		XCTAssertTrue(app.buttons["settings"].firstMatch.waitForExistence(timeout: 30))
		sleep(8)
		app.terminate()
		app.launch()
		app.buttons["settings"].firstMatch.tap()
		let status = app.staticTexts.matching(NSPredicate(format: "label CONTAINS 'from cache'")).firstMatch
		for _ in 0..<4 where !status.exists {
			app.swipeUp()
		}
		screenshot("low-bandwidth-cache")
		XCTAssertTrue(status.exists)
	}

	private func viewAvatar(screenshotName: String) {
		app.buttons["View avatar"].firstMatch.tap()
		let avatar = app.images["avatar"].firstMatch
		XCTAssertTrue(avatar.waitForExistence(timeout: 10))
		sleep(1)
		screenshot(screenshotName)
		app.swipeUp()
		XCTAssertTrue(avatar.waitForNonExistence(timeout: 5))
	}

	func testRoomEditing() throws {
		try openRoom()
		app.buttons["room-header"].firstMatch.tap()
		XCTAssertTrue(app.buttons["Edit"].waitForExistence(timeout: 10))
		sleep(1)
		screenshot("room-info-editable")
		app.buttons["Edit"].tap()
		let topic = app.textViews["Topic"].exists ? app.textViews["Topic"] : app.textFields["Topic"]
		XCTAssertTrue(topic.waitForExistence(timeout: 5))
		screenshot("room-editor")
		let originalTopic = topic.value as? String ?? ""
		func save(topic newTopic: String) {
			topic.coordinate(withNormalizedOffset: CGVector(dx: 0.95, dy: 0.95)).tap()
			let current = topic.value as? String ?? ""
			topic.typeText(String(repeating: XCUIKeyboardKey.delete.rawValue, count: current.count) + newTopic)
			screenshot("room-editor-changed")
			app.navigationBars["Edit room"].buttons.element(boundBy: 1).tap()
			XCTAssertTrue(app.navigationBars["Edit room"].waitForNonExistence(timeout: 20))
		}
		let newTopic = "UI test \(Int(Date.now.timeIntervalSince1970))"
		save(topic: newTopic)
		XCTAssertTrue(app.staticTexts[newTopic].waitForExistence(timeout: 20))
		screenshot("room-info-changed")
		app.buttons["Edit"].tap()
		XCTAssertTrue(topic.waitForExistence(timeout: 5))
		save(topic: originalTopic == "No topic" ? "" : originalTopic)

		app.buttons["Edit"].tap()
		XCTAssertTrue(app.buttons["Edit avatar"].waitForExistence(timeout: 5))
		sleep(1)
		app.buttons["Edit avatar"].tap()
		XCTAssertTrue(app.buttons["Choose photo"].waitForExistence(timeout: 5))
		screenshot("room-editor-avatar-menu")
		app.buttons["Choose photo"].tap()
		let photo = app.images.matching(NSPredicate(format: "label BEGINSWITH 'Photo,'")).firstMatch
		XCTAssertTrue(photo.waitForExistence(timeout: 20))
		photo.tap()
		let saveButton = app.navigationBars["Edit room"].buttons.element(boundBy: 1)
		let isUploaded = expectation(for: NSPredicate(format: "isEnabled == true"), evaluatedWith: saveButton)
		wait(for: [isUploaded], timeout: 60)
		screenshot("room-editor-avatar")
		app.navigationBars["Edit room"].buttons.element(boundBy: 0).tap()
		sleep(1)
		screenshot("room-editor-discard")
		app.buttons["Discard changes"].firstMatch.tap()
		XCTAssertTrue(app.navigationBars["Edit room"].waitForNonExistence(timeout: 5))
	}

	/// The room isn't actually created, as `GOMUKS_WRITE_ROOM` blocks it.
	func testRoomCreation() throws {
		try XCTSkipUnless(environment["GOMUKS_WRITE_ROOM"] != nil, "Creating rooms isn't blocked")
		XCTAssertTrue(app.buttons["Create room"].waitForExistence(timeout: 30))
		sleep(2)
		screenshot("create-room-button")
		app.buttons["Create room"].tap()
		XCTAssertTrue(app.textFields["Name"].waitForExistence(timeout: 5))
		sleep(1)
		screenshot("create-room")
		app.buttons["Space"].tap()
		XCTAssertTrue(app.navigationBars["Create space"].waitForExistence(timeout: 5))
		app.buttons["Direct chat"].tap()
		app.textFields["User ID"].tap()
		app.textFields["User ID"].typeText("@user:example.com")
		screenshot("create-room-direct")
		app.swipeUp()
		app.buttons["Advanced options"].tap()
		let timestamp = app.textFields["Creation timestamp"]
		XCTAssertTrue(timestamp.waitForExistence(timeout: 5))
		sleep(1)
		screenshot("create-room-advanced")
		timestamp.tap()
		timestamp.typeText("1234567890123")
		XCTAssertTrue(app.staticTexts.matching(NSPredicate(format: "label CONTAINS '!'")).firstMatch
			.waitForExistence(timeout: 10))
		app.collectionViews.element(boundBy: app.collectionViews.count - 1).swipeUp()
		sleep(1)
		let creationContent = app.textFields["Creation content"]
		creationContent.tap()
		creationContent.typeText("\"")
		XCTAssertTrue(app.staticTexts["Not a valid JSON object"].waitForExistence(timeout: 5))
		screenshot("create-room-invalid")
		creationContent.typeText(XCUIKeyboardKey.delete.rawValue)
		app.swipeUp()
		app.buttons["Add initial state event"].tap()
		sleep(1)
		screenshot("create-room-state")
		app.navigationBars["Advanced options"].buttons.firstMatch.tap()
		app.buttons["Create"].tap()
		XCTAssertTrue(app.alerts["Something went wrong"].waitForExistence(timeout: 10))
		screenshot("create-room-error")
		app.alerts.buttons.firstMatch.tap()
		app.navigationBars["Create room"].buttons.firstMatch.tap()
		XCTAssertTrue(app.buttons["Discard room"].waitForExistence(timeout: 5))
		app.buttons["Discard room"].tap()
		XCTAssertTrue(app.navigationBars["Create room"].waitForNonExistence(timeout: 5))
	}

	func testRoomDataExplorers() throws {
		try openRoom()
		app.buttons["room-header"].firstMatch.tap()
		let type = "fi.mau.gomuks.ui_test"
		openExplorer("Room state")
		screenshot("room-state")
		createEvent(in: "New state event", type: type, stateKey: "meow")
		editEvent(in: "Edit state event", type: type, screenshotName: "state-event")
		app.navigationBars[type].buttons["BackButton"].tap()
		app.navigationBars["Room state"].buttons["BackButton"].tap()

		openExplorer("Room account data")
		createEvent(in: "New account data", type: type)
		screenshot("room-account-data")
		editEvent(in: "Edit account data", type: type, screenshotName: "room-account-data")
	}

	func testResyncingRoom() throws {
		try openRoom()
		app.buttons["room-header"].firstMatch.tap()
		openExplorer("Room state")
		let resync = app.buttons["Resync full room state"]
		if !resync.exists {
			app.buttons["Load room members"].tap()
			XCTAssertTrue(resync.waitForExistence(timeout: 30))
		}
		screenshot("room-state-actions")
		for button in [resync, app.buttons["Reset timeline"]] {
			button.tap()
			wait(for: [expectation(for: NSPredicate(format: "isEnabled == true"), evaluatedWith: button)], timeout: 60)
			XCTAssertFalse(app.alerts.firstMatch.exists)
		}
		app.navigationBars["Room state"].buttons.element(boundBy: app.navigationBars["Room state"].buttons.count - 1).tap()
		XCTAssertTrue(app.collectionViews["timeline"].otherElements["event"].firstMatch.waitForExistence(timeout: 10))
		sleep(2)
		screenshot("timeline-after-reset")
	}

	/// Nothing is actually saved, as `GOMUKS_WRITE_ROOM` blocks it.
	func testAccountDataExplorer() throws {
		try XCTSkipUnless(environment["GOMUKS_WRITE_ROOM"] != nil, "Changing account data isn't blocked")
		XCTAssertTrue(app.buttons["Create room"].waitForExistence(timeout: 30))
		sleep(3)
		if !app.buttons["Settings"].exists {
			app.navigationBars.buttons.firstMatch.tap()
			XCTAssertTrue(app.buttons["Settings"].waitForExistence(timeout: 5))
		}
		app.buttons["Settings"].tap()
		openExplorer("Account data")
		screenshot("account-data")
		scroll(to: app.buttons["m.push_rules"])
		app.buttons["m.push_rules"].tap()
		XCTAssertTrue(app.buttons["Edit"].waitForExistence(timeout: 5))
		app.buttons["Edit"].tap()
		XCTAssertTrue(app.navigationBars["Edit account data"].waitForExistence(timeout: 10))
		sleep(1)
		screenshot("account-data-editor")
		app.navigationBars["Edit account data"].buttons.element(boundBy: 0).tap()
		app.navigationBars["m.push_rules"].buttons["BackButton"].tap()

		app.buttons["New event"].tap()
		app.textFields["Event type"].tap()
		app.textFields["Event type"].typeText("m.push_rules")
		XCTAssertTrue(app.staticTexts["This already exists. Saving will replace its current content."]
			.waitForExistence(timeout: 5))
		app.textFields["Event type"].typeText("_test")
		app.navigationBars["New account data"].buttons.element(boundBy: 1).tap()
		XCTAssertTrue(app.alerts["Something went wrong"].waitForExistence(timeout: 10))
		screenshot("account-data-error")
		app.alerts.buttons.firstMatch.tap()
		app.navigationBars["New account data"].buttons.element(boundBy: 0).tap()
		app.buttons["Discard changes"].firstMatch.tap()
		XCTAssertTrue(app.navigationBars["New account data"].waitForNonExistence(timeout: 5))
	}

	private func scroll(to element: XCUIElement) {
		for _ in 0..<8 where !(element.exists && element.isHittable) {
			app.swipeUp()
		}
	}

	private func openExplorer(_ name: String) {
		scroll(to: app.buttons[name])
		app.buttons[name].tap()
		XCTAssertTrue(app.navigationBars[name].waitForExistence(timeout: 10))
		sleep(2)
	}

	private func createEvent(in title: String, type: String, stateKey: String? = nil) {
		app.buttons["New event"].tap()
		app.textFields["Event type"].tap()
		app.textFields["Event type"].typeText(type)
		if let stateKey {
			app.textFields["State key"].tap()
			app.textFields["State key"].typeText(stateKey)
		}
		app.navigationBars[title].buttons.element(boundBy: 1).tap()
		let replaceAlert = app.alerts["Replace existing content?"]
		if replaceAlert.waitForExistence(timeout: 5) {
			screenshot("event-exists")
			replaceAlert.buttons["Replace"].tap()
		}
		XCTAssertTrue(app.navigationBars[title].waitForNonExistence(timeout: 20))
		// The new content has to be synced before editing it.
		sleep(3)
	}

	/// Runs a command as if it was sent by another client.
	private func execute(_ command: String, _ data: [String: Any]) async throws {
		let server = try XCTUnwrap(environment["GOMUKS_SERVER"].flatMap(URL.init))
		func post(_ url: URL, _ body: Data?, _ headers: [String: String]) async throws -> Data {
			var request = URLRequest(url: url)
			request.httpMethod = "POST"
			request.httpBody = body
			headers.forEach { request.setValue($1, forHTTPHeaderField: $0) }
			let (data, response) = try await URLSession.shared.data(for: request)
			XCTAssertTrue([200, 201].contains((response as? HTTPURLResponse)?.statusCode))
			return data
		}
		let username = environment["GOMUKS_USERNAME"] ?? "", password = environment["GOMUKS_PASSWORD"] ?? ""
		let basicAuth = Data("\(username):\(password)".utf8).base64EncodedString()
		let login = try await post(
			server.appending(path: "_gomuks/auth").appending(queryItems: [
				.init(name: "output", value: "json"), .init(name: "no_prompt", value: "true"),
			]),
			nil, ["Authorization": "Basic \(basicAuth)"]
		)
		let token = try XCTUnwrap((JSONSerialization.jsonObject(with: login) as? [String: Any])?["token"] as? String)
		_ = try await post(
			server.appending(path: "_gomuks/exec/\(command)"), JSONSerialization.data(withJSONObject: data),
			["Cookie": "gomuks_auth=\(token)", "Content-Type": "application/json"]
		)
	}

	private func replaceContent(_ newContent: String) {
		let content = app.textViews["Event content"].exists
			? app.textViews["Event content"] : app.textFields["Event content"]
		XCTAssertTrue(content.waitForExistence(timeout: 5))
		let length = (content.value as? String ?? "").count
		content.coordinate(withNormalizedOffset: CGVector(dx: 0.95, dy: 0.95)).tap()
		content.typeText(String(repeating: XCUIKeyboardKey.delete.rawValue, count: length) + newContent)
	}

	func testEditConflicts() async throws {
		let room = try XCTUnwrap(environment["GOMUKS_WRITE_ROOM"])
		let type = "fi.mau.gomuks.ui_test"
		try openRoom()
		app.buttons["room-header"].firstMatch.tap()
		for (explorer, command, title) in [
			("Room state", "set_state", "Edit state event"),
			("Room account data", "set_account_data", "Edit account data"),
		] {
			var event: [String: Any] = ["room_id": room, "type": type, "content": ["test": "before"]]
			if command == "set_state" {
				event["state_key"] = "meow"
			}
			try await execute(command, event)
			openExplorer(explorer)
			let row = app.buttons.matching(NSPredicate(format: "label BEGINSWITH %@", type)).firstMatch
			scroll(to: row)
			row.tap()
			XCTAssertTrue(app.staticTexts.matching(NSPredicate(format: "label CONTAINS 'before'")).firstMatch
				.waitForExistence(timeout: 10))
			app.buttons["Edit"].tap()
			replaceContent("{\"test\": \"mine\"}")

			event["content"] = ["test": "theirs"]
			try await execute(command, event)
			sleep(3)
			app.navigationBars[title].buttons.element(boundBy: 1).tap()
			let alert = app.alerts["Replace newer changes?"]
			XCTAssertTrue(alert.waitForExistence(timeout: 10))
			screenshot("\(command)-conflict")
			alert.buttons["Keep editing"].tap()
			XCTAssertTrue(app.staticTexts.matching(NSPredicate(format: "label CONTAINS 'theirs'")).firstMatch.exists)
			app.navigationBars[title].buttons.element(boundBy: 1).tap()
			alert.buttons["Replace"].tap()
			XCTAssertTrue(app.navigationBars[title].waitForNonExistence(timeout: 20))
			XCTAssertTrue(app.staticTexts.matching(NSPredicate(format: "label CONTAINS 'mine'")).firstMatch
				.waitForExistence(timeout: 20))
			app.navigationBars[type].buttons["BackButton"].tap()
			app.navigationBars[explorer].buttons["BackButton"].tap()
		}
	}

	private func editEvent(in title: String, type: String, screenshotName: String) {
		let row = app.buttons.matching(NSPredicate(format: "label BEGINSWITH %@", type)).firstMatch
		_ = row.waitForExistence(timeout: 5)
		scroll(to: row)
		row.tap()
		XCTAssertTrue(app.buttons["Edit"].waitForExistence(timeout: 5))
		app.buttons["Edit"].tap()
		let content = app.textViews["Event content"].exists
			? app.textViews["Event content"] : app.textFields["Event content"]
		let value = "\(Int(Date.now.timeIntervalSince1970))"
		replaceContent("{\"test\": \"\(value)\"")
		let save = app.navigationBars[title].buttons.element(boundBy: 1)
		XCTAssertFalse(save.isEnabled)
		screenshot("\(screenshotName)-invalid")
		content.typeText("}")
		XCTAssertTrue(save.isEnabled)
		save.tap()
		XCTAssertTrue(app.navigationBars[title].waitForNonExistence(timeout: 20))
		XCTAssertTrue(app.staticTexts.matching(NSPredicate(format: "label CONTAINS %@", value)).firstMatch
			.waitForExistence(timeout: 20))
		screenshot("\(screenshotName)-saved")
	}

	func testInfo() throws {
		try openRoom()
		app.buttons["room-header"].firstMatch.tap()
		XCTAssertTrue(app.staticTexts["Room info"].waitForExistence(timeout: 10))
		sleep(1)
		screenshot("room-info")
		if app.buttons["View avatar"].exists {
			viewAvatar(screenshotName: "room-avatar")
		}
		app.buttons.containing(NSPredicate(format: "label BEGINSWITH 'Members'")).firstMatch.tap()
		sleep(2)
		screenshot("members")
		app.collectionViews.cells.firstMatch.tap()
		sleep(3)
		screenshot("user")
		viewAvatar(screenshotName: "avatar")
		app.swipeUp()
		sleep(1)
		screenshot("user-2")
	}
}
