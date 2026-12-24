import Foundation

public struct LineSplitter {
	private var buffer = Data()

	public init() {}

	public mutating func append(_ data: Data) -> [Data] {
		var lines: [Data] = []
		var rest = data[...]
		while let newline = rest.firstIndex(of: 0x0a) {
			buffer.append(rest[..<newline])
			if !buffer.isEmpty {
				lines.append(buffer)
			}
			buffer = Data()
			rest = rest[(newline + 1)...]
		}
		buffer.append(rest)
		return lines
	}
}
