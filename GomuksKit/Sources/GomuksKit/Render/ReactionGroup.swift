import Foundation

/// Everyone who reacted to an event with the same key.
public struct ReactionGroup: Sendable, Identifiable, Equatable {
	public struct Sender: Sendable, Identifiable, Equatable {
		public let userID: String
		public let date: Date
		/// Bridged users can react multiple times with the same key.
		public internal(set) var eventIDs: [String]

		public var id: String { userID }
	}

	public let key: String
	public internal(set) var shortcode: String?
	public internal(set) var senders: [Sender] = []

	public var id: String { key }
	public var count: Int { senders.reduce(0) { $0 + $1.eventIDs.count } }

	/// Groups are in the same order as below messages. Senders stay in the order of the events.
	static func groups(of events: [Event]) -> [ReactionGroup] {
		var groups: [String: ReactionGroup] = [:]
		for event in events where event.redactedBy == nil && !event.isLocalEcho {
			guard let key = event.content["m.relates_to"]?["key"]?.nonEmptyString else {
				continue
			}
			var group = groups[key] ?? ReactionGroup(key: key)
			if group.shortcode == nil {
				group.shortcode = event.content["com.beeper.reaction.shortcode"]?.nonEmptyString?
					.replacing(":", with: "")
			}
			if let index = group.senders.firstIndex(where: { $0.userID == event.sender }) {
				group.senders[index].eventIDs.append(event.eventID)
			} else {
				group.senders.append(Sender(userID: event.sender, date: event.date, eventIDs: [event.eventID]))
			}
			groups[key] = group
		}
		return groups.values.sorted { ($1.count, $0.key) < ($0.count, $1.key) }
	}
}

extension [ReactionGroup] {
	public func removing(_ eventID: String) -> [ReactionGroup] {
		compactMap { group in
			var group = group
			group.senders = group.senders.compactMap { sender in
				var sender = sender
				sender.eventIDs.removeAll { $0 == eventID }
				return sender.eventIDs.isEmpty ? nil : sender
			}
			return group.senders.isEmpty ? nil : group
		}
	}
}
