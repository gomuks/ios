import Foundation

@MainActor
public struct RedactionReason {
	public let text: String
	/// Anyone can redact their own messages, so reasons from users who aren't moderators may be spam
	/// and must be hidden by default.
	public let isTrusted: Bool

	public init?(_ redaction: Event, in room: RoomStore) {
		guard redaction.redactedBy == nil, let reason = redaction.content["reason"]?.string else {
			return nil
		}
		let singleLine = reason.split(whereSeparator: \.isWhitespace).joined(separator: " ")
		guard !singleLine.isEmpty else {
			return nil
		}
		// A single character can contain any number of combining marks, so characters can't be used for the limit.
		let scalars = singleLine.unicodeScalars
		text = scalars.count > 120 ? String(scalars.prefix(100)) + "[…]" : singleLine
		let powerLevels = room.powerLevels
		isTrusted = powerLevels.level(of: redaction.sender) > powerLevels.level(for: .redact)
	}
}
