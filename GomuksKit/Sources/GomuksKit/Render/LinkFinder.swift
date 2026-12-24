import Foundation

/// Finds links that can be previewed in message drafts, using the same rules as gomuks web.
public enum LinkFinder {
	public static func previewableURLs(in text: String) -> [String] {
		var seen: Set<String> = []
		return text.matches(of: /(?i)\bhttps?:\/\/[^\s\/_*]+(?:\/\S*)?\b/.wordBoundaryKind(.simple))
			.map { String($0.output) }
			.filter { !$0.hasPrefix("https://matrix.to") && seen.insert($0).inserted }
	}

	public static func matchedURL(of preview: JSONValue) -> String? {
		(preview["matrix:matched_url"] ?? preview["matched_url"])?.string
	}
}
