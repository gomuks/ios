import Foundation

public struct Poll: Sendable, Hashable {
	public struct Answer: Sendable, Hashable, Identifiable {
		public let id: String
		public let text: String
	}

	public static let responseType = "org.matrix.msc3381.poll.response"
	public static let endType = "org.matrix.msc3381.poll.end"
	private static let startType = EventType.pollStart

	public let question: String
	public let answers: [Answer]
	public let maxSelections: Int
	/// Whether the results should be hidden until the poll is closed.
	public let isUndisclosed: Bool

	public init(_ content: JSONValue) {
		let start = content[Self.startType] ?? content["m.poll"]
		question = Self.text(start?["question"]) ?? "No question provided"
		answers = (start?["answers"]?.array ?? []).compactMap { answer in
			answer["id"]?.nonEmptyString.map { Answer(id: $0, text: Self.text(answer) ?? "") }
		}
		let max = start?["max_selections"]?.int ?? 0
		maxSelections = max > 0 && max <= answers.count ? max : answers.count
		isUndisclosed = start?["kind"]?.string?.hasSuffix("undisclosed") ?? false
	}

	private static func text(_ content: JSONValue?) -> String? {
		(content?["org.matrix.msc1767.text"] ?? content?["body"])?.nonEmptyString
			?? content?["m.text"]?.array?.first?["body"]?.nonEmptyString
			?? content?["org.matrix.msc1767.message"]?.array?.first?["body"]?.nonEmptyString
	}

	/// Returns the new vote after the user selects or deselects an answer.
	public func toggling(_ answerID: String, in vote: [String]) -> [String] {
		vote.contains(answerID) ? vote.filter { $0 != answerID } : Array((vote + [answerID]).suffix(maxSelections))
	}
}

public struct PollResults: Sendable, Hashable {
	/// The answers selected by each user.
	public let votes: [String: [String]]
	public let isClosed: Bool

	/// - Parameter responses: Events that refer to the poll.
	public init(_ poll: Poll, startedBy sender: String, responses: [Event], powerLevels: PowerLevels) {
		let responses = responses.filter { $0.redactedBy == nil && $0.realSendError == nil }
			.sorted { $0.timestamp < $1.timestamp }
		let end = responses.first {
			$0.type == Poll.endType && Self.canClose($0.sender, startedBy: sender, powerLevels: powerLevels)
		}
		isClosed = end != nil
		let answerIDs = Set(poll.answers.map(\.id))
		var votes: [String: [String]] = [:]
		for response in responses where response.type == Poll.responseType {
			guard end.map({ response.timestamp <= $0.timestamp }) ?? true else {
				continue
			}
			let selected = response.content[Poll.responseType]?["answers"]?.stringArray ?? []
			var unique: [String] = []
			for answer in selected.prefix(poll.maxSelections) where answerIDs.contains(answer) && !unique.contains(answer) {
				unique.append(answer)
			}
			votes[response.sender] = unique
		}
		self.votes = votes
	}

	public static func canClose(_ userID: String, startedBy sender: String, powerLevels: PowerLevels) -> Bool {
		userID == sender || powerLevels.level(of: userID) >= powerLevels.level(for: .redact)
	}

	public func voters(for answerID: String) -> [String] {
		votes.filter { $0.value.contains(answerID) }.keys.sorted()
	}

	public var totalVotes: Int { votes.values.reduce(0) { $0 + $1.count } }
}
