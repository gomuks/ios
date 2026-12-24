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
		sleep(8)
		screenshot("image-preview")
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
		XCTAssertTrue(app.buttons["settings"].firstMatch.waitForExistence(timeout: 30))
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

	func testInfo() throws {
		try openRoom()
		app.buttons["room-header"].firstMatch.tap()
		XCTAssertTrue(app.staticTexts["Room info"].waitForExistence(timeout: 10))
		sleep(1)
		screenshot("room-info")
		app.buttons.containing(NSPredicate(format: "label BEGINSWITH 'Members'")).firstMatch.tap()
		sleep(2)
		screenshot("members")
		app.collectionViews.cells.firstMatch.tap()
		sleep(3)
		screenshot("user")
		app.swipeUp()
		sleep(1)
		screenshot("user-2")
	}
}
