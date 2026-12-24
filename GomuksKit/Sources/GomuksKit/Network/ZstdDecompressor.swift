import CZstd
import Foundation

public struct ZstdError: LocalizedError {
	public let errorDescription: String?
}

/// Streaming zstd decoder. URLSession doesn't support zstd natively, so responses are decoded by hand.
public final class ZstdDecompressor {
	private let stream: OpaquePointer
	private var output = [UInt8](repeating: 0, count: ZSTD_DStreamOutSize())

	public init() {
		stream = ZSTD_createDStream()
	}

	deinit {
		ZSTD_freeDStream(stream)
	}

	public func decompress(_ data: Data) throws -> Data {
		var result = Data()
		try data.withUnsafeBytes { source in
			var input = ZSTD_inBuffer(src: source.baseAddress, size: source.count, pos: 0)
			var outputWasFull = false
			while input.pos < input.size || outputWasFull {
				try output.withUnsafeMutableBytes { destination in
					var out = ZSTD_outBuffer(dst: destination.baseAddress, size: destination.count, pos: 0)
					let status = ZSTD_decompressStream(stream, &out, &input)
					if ZSTD_isError(status) != 0 {
						throw ZstdError(
							errorDescription: "Failed to decompress response: \(String(cString: ZSTD_getErrorName(status)))"
						)
					}
					result.append(contentsOf: destination[..<out.pos])
					outputWasFull = out.pos == out.size
				}
			}
		}
		return result
	}
}
