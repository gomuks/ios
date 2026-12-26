/// The message that a new message is a reply to.
public struct ReplyTarget: Sendable {
	public let event: Event
	/// Whether to leave out the mention of the sender.
	public var isSilent: Bool

	public init(_ event: Event, isSilent: Bool = false) {
		self.event = event
		self.isSilent = isSilent
	}

	/// Replies to thread messages from the main timeline are only fallbacks, so they never mention the sender.
	public func canMention(inThread threadRoot: String?) -> Bool {
		threadRoot != nil || event.threadRoot == nil
	}

	func mentionedUser(inThread threadRoot: String?) -> String? {
		!isSilent && canMention(inThread: threadRoot) ? event.sender : nil
	}
}
