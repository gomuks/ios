import CoreVideo
import Foundation
import LiveKit
import os

/// Replaces outgoing media with silence and black frames until it's known to be encrypted.
///
/// LiveKit starts sending a track before attaching the encryption to it, so the first frames would be sent unencrypted.
/// The replacements still have to be sent, as the encryption only reports that it's working after encrypting something.
final class EncryptionGate: NSObject, Sendable {
	private struct State {
		var openSources: Set<Track.Source> = []
		nonisolated(unsafe) var blackFrame: CVPixelBuffer?
	}

	private let state = OSAllocatedUnfairLock(initialState: State())

	func open(_ source: Track.Source) {
		state.withLock { _ = $0.openSources.insert(source) }
	}

	func close(_ source: Track.Source) {
		state.withLock { _ = $0.openSources.remove(source) }
	}

	func closeAll() {
		state.withLock { $0.openSources = [] }
	}

	func isOpen(_ source: Track.Source) -> Bool {
		state.withLock { $0.openSources.contains(source) }
	}

	fileprivate func blackFrame(width: Int, height: Int) -> CVPixelBuffer? {
		state.withLockUnchecked { state in
			if let frame = state.blackFrame, CVPixelBufferGetWidth(frame) == width, CVPixelBufferGetHeight(frame) == height {
				return frame
			}
			state.blackFrame = Self.makeBlackFrame(width: width, height: height)
			return state.blackFrame
		}
	}

	private static func makeBlackFrame(width: Int, height: Int) -> CVPixelBuffer? {
		var buffer: CVPixelBuffer?
		let attributes = [kCVPixelBufferIOSurfacePropertiesKey: [:] as CFDictionary] as CFDictionary
		CVPixelBufferCreate(
			nil, width, height, kCVPixelFormatType_420YpCbCr8BiPlanarFullRange, attributes, &buffer
		)
		guard let buffer else {
			return nil
		}
		CVPixelBufferLockBaseAddress(buffer, [])
		defer { CVPixelBufferUnlockBaseAddress(buffer, []) }
		for (plane, value) in [Int32(0), 128].enumerated() {
			if let address = CVPixelBufferGetBaseAddressOfPlane(buffer, plane) {
				let size = CVPixelBufferGetBytesPerRowOfPlane(buffer, plane) * CVPixelBufferGetHeightOfPlane(buffer, plane)
				memset(address, value, size)
			}
		}
		return buffer
	}
}

extension EncryptionGate: AudioCustomProcessingDelegate {
	func audioProcessingInitialize(sampleRate sampleRateHz: Int, channels: Int) {}

	func audioProcessingProcess(audioBuffer: LKAudioBuffer) {
		guard !isOpen(.microphone) else {
			return
		}
		for channel in 0..<audioBuffer.channels {
			audioBuffer.rawBuffer(forChannel: channel).update(repeating: 0, count: audioBuffer.frames)
		}
	}

	func audioProcessingRelease() {}
}

/// The gate for one video track.
final class VideoEncryptionGate: NSObject, VideoProcessor {
	private let gate: EncryptionGate
	private let source: Track.Source

	init(_ gate: EncryptionGate, source: Track.Source) {
		self.gate = gate
		self.source = source
	}

	func process(frame: VideoFrame) -> VideoFrame? {
		guard !gate.isOpen(source) else {
			return frame
		}
		return gate.blackFrame(width: Int(frame.dimensions.width), height: Int(frame.dimensions.height)).map {
			VideoFrame(
				dimensions: frame.dimensions, rotation: frame.rotation, timeStampNs: frame.timeStampNs,
				buffer: CVPixelVideoBuffer(pixelBuffer: $0)
			)
		}
	}
}
