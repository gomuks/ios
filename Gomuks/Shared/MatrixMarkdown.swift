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

	static func mention(_ userID: String, name: String) -> String {
		let encoded = userID.addingPercentEncoding(withAllowedCharacters: .alphanumerics) ?? userID
		return "[\(escape(name))](https://matrix.to/#/\(encoded)) "
	}

	static func customEmoji(_ shortcode: String, url: String) -> String {
		"![:\(escape(shortcode)):](\(url) \"Emoji: :\(escape(shortcode)):\")"
	}
}
