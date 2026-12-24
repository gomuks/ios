import Foundation
import Testing
@testable import GomuksKit

struct NetworkTests {
	private static let compressed = Data(base64Encoded: """
		KLUv/QRYLQQAQgQOFYBrOnag9cdCMIObgcM2KT3aEY1KB6eh1LZt25IkSZL//6MLYhCCVJ62OnbAJUxhTh3CjLWW45onIHCj0h6LWG5hF1nuwha53MIustyFLXK5hV1kuQtb5OUOXJjBFylgOYIWNuAiAl8ugIUB9CJ/XG4ZxCADBXggAwp4QHZAESt6DOFuw0s=
		""")!

	@Test func decompressesByteByByte() throws {
		let decompressor = ZstdDecompressor()
		var splitter = LineSplitter()
		var lines: [Data] = []
		for byte in Self.compressed {
			lines += splitter.append(try decompressor.decompress(Data([byte])))
		}
		#expect(lines.count == 40)
		#expect(try JSONValue(parsing: try #require(lines.last))["n"]?.int == 40)
	}

	@Test func rejectsCorruptData() {
		#expect(throws: ZstdError.self) {
			try ZstdDecompressor().decompress(Data("definitely not zstd".utf8))
		}
	}

	@Test(arguments: [
		("example.com", "https://example.com"),
		("https://example.com/", "https://example.com"),
		("localhost:29325", "https://localhost:29325"),
		("http://192.168.1.2:29325", "http://192.168.1.2:29325"),
	])
	func parsesServerAddresses(input: String, expected: String) throws {
		let url = try #require(Credentials.parseServer(input))
		#expect(url.absoluteString.trimmingCharacters(in: ["/"]) == expected)
	}
}
