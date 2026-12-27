import Foundation

public enum MatrixID {
	public static func localpart(_ userID: String) -> String {
		let withoutSigil = userID.dropFirst()
		return String(withoutSigil.prefix { $0 != ":" })
	}

	public static func serverName(_ userID: String) -> String {
		guard let colon = userID.firstIndex(of: ":") else {
			return userID
		}
		return String(userID[userID.index(after: colon)...])
	}

	public static func displayName(_ userID: String, _ profile: MemberProfile?) -> String {
		if let name = profile?.displayName {
			return name
		}
		let localpart = localpart(userID)
		return localpart.isEmpty ? userID : localpart
	}

	public static func colorIndex(_ userID: String) -> Int {
		userID.utf16.reduce(0) { $0 + Int($1) } % 10
	}

	/// The character shown in placeholder avatars: the first alphanumeric one near the start of the name.
	public static func fallbackCharacter(name: String?, id: String) -> String {
		for candidate in [name ?? "", String(id.dropFirst())] {
			let start = candidate.prefix(4)
			if let character = start.first(where: { $0.isLetter || $0.isNumber }) ?? start.first {
				return character.uppercased()
			}
		}
		return ""
	}
}

public struct ContentURI: Hashable, Sendable {
	public let server: String
	public let mediaID: String

	public init?(_ uri: String?) {
		// Messages can have over a thousand images, which would take too long to parse with a regex.
		let prefix = "mxc://"
		guard let uri, uri.hasPrefix(prefix) else {
			return nil
		}
		let parts = uri.dropFirst(prefix.count).split(separator: "/", omittingEmptySubsequences: false)
		guard parts.count == 2,
			Self.isValid(parts[0], punctuation: ".:-"), Self.isValid(parts[1], punctuation: "_-") else {
			return nil
		}
		server = String(parts[0])
		mediaID = String(parts[1])
	}

	private static func isValid(_ part: Substring, punctuation: StaticString) -> Bool {
		!part.isEmpty && part.utf8.allSatisfy { byte in
			switch byte {
			case UInt8(ascii: "a")...UInt8(ascii: "z"), UInt8(ascii: "A")...UInt8(ascii: "Z"),
				UInt8(ascii: "0")...UInt8(ascii: "9"): true
			default: punctuation.withUTF8Buffer { $0.contains(byte) }
			}
		}
	}

	/// Parses the backend-relative media paths used in sanitized HTML.
	public init?(mediaPath: String) {
		if mediaPath.hasPrefix("mxc://") {
			self.init(mediaPath)
			return
		}
		guard let match = mediaPath.firstMatch(of: /_gomuks\/media\/([^\/?]+)\/([^\/?]+)/) else {
			return nil
		}
		self.init("mxc://\(match.1)/\(match.2)")
	}

	public var string: String { "mxc://\(server)/\(mediaID)" }
}

public struct MatrixURI: Hashable, Sendable {
	/// A user ID, room ID or room alias, including the sigil.
	public let identifier: String
	public let eventID: String?
	public let via: [String]

	public init?(_ url: URL) {
		if url.scheme == "matrix" {
			self.init(matrixScheme: url)
		} else if url.scheme == "https" && url.host() == "matrix.to" {
			self.init(matrixTo: url)
		} else {
			return nil
		}
	}

	private init?(matrixScheme url: URL) {
		let withoutScheme = url.absoluteString.dropFirst("matrix:".count)
		let pathAndQuery = withoutScheme.split(separator: "?", maxSplits: 1)
		guard let path = pathAndQuery.first else {
			return nil
		}
		let parts = path.split(separator: "/").map { $0.removingPercentEncoding ?? String($0) }
		guard parts.count >= 2 else {
			return nil
		}
		switch parts[0] {
		case "u": identifier = "@" + parts[1]
		case "r": identifier = "#" + parts[1]
		case "roomid": identifier = "!" + parts[1]
		default: return nil
		}
		eventID = parts.count >= 4 && parts[2] == "e" ? "$" + parts[3] : nil
		via = Self.parseVia(pathAndQuery.count > 1 ? String(pathAndQuery[1]) : nil)
	}

	private init?(matrixTo url: URL) {
		guard let fragment = url.absoluteString.split(separator: "#", maxSplits: 1).last else {
			return nil
		}
		let pathAndQuery = fragment.split(separator: "?", maxSplits: 1)
		let parts = (pathAndQuery.first ?? "").split(separator: "/").map { $0.removingPercentEncoding ?? String($0) }
		guard let first = parts.first, let sigil = first.first, "@#!".contains(sigil) else {
			return nil
		}
		identifier = first
		eventID = parts.count > 1 && parts[1].hasPrefix("$") ? parts[1] : nil
		via = Self.parseVia(pathAndQuery.count > 1 ? String(pathAndQuery[1]) : nil)
	}

	private static func parseVia(_ query: String?) -> [String] {
		var components = URLComponents()
		components.percentEncodedQuery = query
		return components.queryItems?.filter { $0.name == "via" }.compactMap(\.value) ?? []
	}

	/// A shareable matrix.to link.
	public static func matrixTo(_ identifier: String, eventID: String? = nil, via: [String] = []) -> URL? {
		var allowed = CharacterSet.alphanumerics
		allowed.insert(charactersIn: "-_.~:@!$")
		var link = "https://matrix.to/#/"
		link += identifier.addingPercentEncoding(withAllowedCharacters: allowed) ?? identifier
		if let eventID {
			link += "/" + (eventID.addingPercentEncoding(withAllowedCharacters: allowed) ?? eventID)
		}
		if !via.isEmpty {
			link += "?" + via.map { "via=\($0)" }.joined(separator: "&")
		}
		return URL(string: link)
	}
}

extension String {
	public var searchable: String {
		let folded = decomposedStringWithCompatibilityMapping
			.folding(options: [.caseInsensitive, .diacriticInsensitive], locale: nil)
		return String(String.UnicodeScalarView(folded.unicodeScalars.filter(CharacterSet.searchable.contains)))
	}
}

extension CharacterSet {
	fileprivate static let searchable: CharacterSet = {
		var hidden = CharacterSet.whitespacesAndNewlines.union(.controlCharacters)
		hidden.insert(charactersIn: "\\'!\"#$%&()*+,-./:;<=>?@[]^_`{|}~")
		hidden.insert(charactersIn: "\u{2000}"..."\u{206f}")
		hidden.insert(charactersIn: "\u{2e00}"..."\u{2e7f}")
		hidden.insert(charactersIn: "\u{0300}"..."\u{036f}")
		hidden.insert("\u{2800}")
		return hidden.inverted
	}()
}

public func humanJoin(_ items: [String], conjunction: String = " and ") -> String {
	guard items.count > 1, let last = items.last else {
		return items.first ?? ""
	}
	return items.dropLast().joined(separator: ", ") + conjunction + last
}
