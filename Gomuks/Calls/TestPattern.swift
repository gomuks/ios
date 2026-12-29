#if DEBUG && targetEnvironment(simulator)
import LiveKit
import UIKit

/// Used in place of the camera, which simulators don't have.
@MainActor
final class TestPattern {
	private let capturer: BufferCapturer?
	private var task: Task<Void, Never>?

	init(_ track: LocalVideoTrack) {
		capturer = track.capturer as? BufferCapturer
		task = Task { [weak self] in
			var frame = 0
			while !Task.isCancelled {
				self?.send(frame)
				frame += 1
				try? await Task.sleep(for: .milliseconds(100))
			}
		}
	}

	func stop() {
		task?.cancel()
	}

	private func send(_ frame: Int) {
		var buffer: CVPixelBuffer?
		let size = CGSize(width: 480, height: 640)
		CVPixelBufferCreate(nil, 480, 640, kCVPixelFormatType_32BGRA, [
			kCVPixelBufferIOSurfacePropertiesKey: [:] as CFDictionary,
		] as CFDictionary, &buffer)
		guard let buffer else {
			return
		}
		CVPixelBufferLockBaseAddress(buffer, [])
		if let context = CGContext(
			data: CVPixelBufferGetBaseAddress(buffer), width: 480, height: 640, bitsPerComponent: 8,
			bytesPerRow: CVPixelBufferGetBytesPerRow(buffer), space: CGColorSpaceCreateDeviceRGB(),
			bitmapInfo: CGImageAlphaInfo.premultipliedFirst.rawValue | CGBitmapInfo.byteOrder32Little.rawValue
		) {
			context.setFillColor(UIColor(hue: Double(frame % 100) / 100, saturation: 0.6, brightness: 0.7, alpha: 1).cgColor)
			context.fill(CGRect(origin: .zero, size: size))
			context.setFillColor(UIColor.white.cgColor)
			context.fillEllipse(in: CGRect(x: Double(frame * 8 % 380), y: 270, width: 100, height: 100))
		}
		CVPixelBufferUnlockBaseAddress(buffer, [])
		capturer?.capture(buffer)
	}
}
#endif
