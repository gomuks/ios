/// The media keys received during a call, so that they can be installed in connections that are opened later.
struct CallKeys {
	/// The latest key of each identity and index, oldest first.
	private(set) var all: [RTCKey] = []

	mutating func add(_ key: RTCKey) {
		all.removeAll { $0.identity == key.identity && $0.index == key.index }
		all.append(key)
	}

	func currentIndex(of identity: String) -> Int? {
		all.last { $0.identity == identity && $0.use }?.index
	}
}
