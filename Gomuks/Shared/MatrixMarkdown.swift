import Foundation

enum MatrixMarkdown {
	private static let specialCharacters = Set("\\`*_[]<>#|~")

	static func escape(_ text: String) -> String {
		text.reduce(into: "") { output, character in
			if specialCharacters.contains(character) {
				output.append("\\")
			}
			output.append(character == "\n" ? " " : character)
		}
	}

	/// A link to a user, room ID or room alias.
	static func mention(_ identifier: String, name: String, via: [String] = []) -> String {
		let query = via.isEmpty ? "" : "?" + via.map { "via=\(encode($0))" }.joined(separator: "&")
		return "[\(escape(name))](https://matrix.to/#/\(encode(identifier))\(query)) "
	}

	private static func encode(_ text: String) -> String {
		text.addingPercentEncoding(withAllowedCharacters: .alphanumerics) ?? text
	}

	static func customEmoji(_ shortcode: String, url: String) -> String {
		"![:\(escape(shortcode)):](\(url) \"Emoji: :\(escape(shortcode)):\")"
	}
}
