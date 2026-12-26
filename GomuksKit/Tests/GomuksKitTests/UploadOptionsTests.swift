import CoreGraphics
import Testing
@testable import GomuksKit

struct UploadOptionsTests {
	@Test func uploadsPortableFilesAsIs() {
		let options = UploadOptions(filename: "a.png", mimeType: "image/png")
		#expect(options.query == ["encrypt": "false", "filename": "a.png"])
		#expect(!options.changesAppearance)
	}

	@Test func convertsNonPortableImages() {
		var options = UploadOptions(filename: "IMG.1.HEIC", mimeType: "image/heic")
		#expect(options.query == [
			"encrypt": "false", "filename": "IMG.1.jpg", "encode_to": "image/jpeg", "quality": "80",
		])
		#expect(!options.changesAppearance)
		options.encoding = nil
		#expect(options.query == ["encrypt": "false", "filename": "IMG.1.HEIC"])
	}

	@Test func convertsVoiceMessages() {
		let options = UploadOptions(filename: "voice.m4a", mimeType: "audio/mp4", isVoice: true)
		#expect(options.query == [
			"encrypt": "false", "filename": "voice.ogg", "encode_to": "audio/ogg; codecs=opus", "voice_message": "true",
		])
	}

	@Test func keepsCustomExtension() {
		var options = UploadOptions(filename: "a.png", mimeType: "image/png")
		options.filename = "hello.world"
		options.encoding = .webp
		#expect(options.filename == "hello.world")
	}

	@Test func resizingChoosesFormat() {
		var image = UploadOptions(filename: "a.png", mimeType: "image/png")
		image.resizePercent = 50
		#expect(image.encoding == .png)
		#expect(image.query == [
			"encrypt": "false", "filename": "a.png", "encode_to": "image/png", "resize_percent": "50",
		])
		image.encoding = nil
		#expect(image.resizePercent == 100)

		var video = UploadOptions(filename: "a.mov", mimeType: "video/quicktime")
		#expect(!video.canResize)
		video.dimensions = CGSize(width: 1920, height: 1080)
		#expect(video.canResize)
		video.resizePercent = 33
		#expect(video.encoding == .mp4)
		#expect(video.filename == "a.mp4")
		#expect(video.query["resize_width"] == "632")
		#expect(video.query["resize_height"] == "356")
	}

	@Test func neverResizesToNothing() {
		var options = UploadOptions(filename: "a.png", mimeType: "image/png")
		options.dimensions = CGSize(width: 1000, height: 10)
		options.resizePercent = 1
		#expect(options.resizedDimensions == CGSize(width: 10, height: 1))
	}

	@Test func otherFilesCannotBeConverted() {
		#expect(UploadOptions(filename: "a.pdf", mimeType: "application/pdf").availableEncodings.isEmpty)
		#expect(UploadOptions(filename: "a.svg", mimeType: "image/svg+xml").availableEncodings.isEmpty)
	}

	@Test func togglesSpoiler() {
		let content: JSONValue = ["msgtype": "m.image", "body": "a.png"]
		let spoiler = content.settingSpoiler(true)
		#expect(MediaContent(spoiler)?.isSpoiler == true)
		#expect(spoiler.settingSpoiler(false) == content)
		#expect(content.settingSpoiler(false) == content)

		let withReason = spoiler.setting("page.codeberg.everypizza.msc4193.spoiler.reason", "hi")
		#expect(withReason.settingSpoiler(true) == withReason)
		#expect(withReason.settingSpoiler(false) == content)
	}
}
