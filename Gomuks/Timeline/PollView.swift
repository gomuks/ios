import GomuksKit
import SwiftUI

struct PollView: View {
	let event: Event
	let room: RoomStore

	@Environment(Session.self) private var session
	@State private var error: String?
	@State private var pendingAnswer: String?
	@State private var isConfirmingClose = false
	@State private var isClosing = false

	private var client: Client { session.client }

	var body: some View {
		let poll = Poll(event.content)
		let powerLevels = room.powerLevels
		let results = room.pollResponses(event.eventID).map {
			PollResults(poll, startedBy: event.sender, responses: $0, powerLevels: powerLevels)
		}
		let isOpen = results?.isClosed == false
		let hasPermission = powerLevels.level(of: client.userID) >= powerLevels.level(forEvent: Poll.responseType)
		VStack(alignment: .leading, spacing: 10) {
			Label(poll.question, systemImage: "chart.bar.xaxis").font(.headline)
			ForEach(poll.answers) { answer in
				Button { vote(answer.id, poll, results) } label: {
					AnswerRow(
						answer: answer, isSelected: results?.votes[client.userID]?.contains(answer.id) ?? false,
						isLoading: pendingAnswer == answer.id, allowsMultiple: poll.maxSelections > 1,
						voteCount: poll.isUndisclosed && isOpen ? nil : results?.voters(for: answer.id).count,
						totalVotes: results?.totalVotes ?? 0
					)
				}
				.buttonStyle(.plain)
				.disabled(!isOpen || !hasPermission || pendingAnswer != nil)
			}
			HStack {
				Text(status(poll, results, hasPermission: hasPermission))
				Spacer()
				if error != nil {
					Button("Retry") { Task { await load() } }.expandedButton(margin: 10).foregroundStyle(.tint)
				} else if isOpen, !event.isLocalEcho,
					PollResults.canClose(client.userID, startedBy: event.sender, powerLevels: powerLevels) {
					Button("Close poll") { isConfirmingClose = true }
						.expandedButton(margin: 10)
						.foregroundStyle(.tint)
						.disabled(isClosing)
				}
			}
			.font(.caption)
			.foregroundStyle(.secondary)
		}
		.frame(maxWidth: 396)
		.modifier(MessageCard(
			fill: AnyShapeStyle(.fill.quaternary), insets: EdgeInsets(top: 12, leading: 12, bottom: 12, trailing: 12),
			cornerRadius: 12
		))
		.task(id: results == nil) {
			if results == nil, !event.isLocalEcho {
				await load()
			}
		}
		.confirmationDialog("Close this poll?", isPresented: $isConfirmingClose, titleVisibility: .visible) {
			Button("Close poll", role: .destructive, action: close)
		} message: {
			Text("Nobody can vote after the poll is closed.")
		}
	}

	private func status(_ poll: Poll, _ results: PollResults?, hasPermission: Bool) -> String {
		if let error {
			return error
		}
		guard let results else {
			return "Loading votes…"
		}
		let voters = results.votes.values.filter { !$0.isEmpty }.count
		let count = "\(voters) \(voters == 1 ? "voter" : "voters")"
		if results.isClosed {
			return "Poll closed, \(count)"
		} else if !hasPermission {
			return "\(count), you don't have permission to vote"
		}
		return poll.maxSelections > 1 ? "\(count), choose up to \(poll.maxSelections)" : count
	}

	private func load() async {
		error = nil
		do {
			try await client.loadPollResponses(event, in: room)
		} catch is CancellationError {
		} catch {
			self.error = error.localizedDescription
		}
	}

	private func vote(_ answerID: String, _ poll: Poll, _ results: PollResults?) {
		let vote = poll.toggling(answerID, in: results?.votes[client.userID] ?? [])
		pendingAnswer = answerID
		session.perform {
			defer { pendingAnswer = nil }
			try await client.vote(vote, in: event, room: room)
		}
	}

	private func close() {
		isClosing = true
		session.perform {
			defer { isClosing = false }
			try await client.closePoll(event, in: room)
		}
	}
}

private struct AnswerRow: View {
	let answer: Poll.Answer
	let isSelected: Bool
	let isLoading: Bool
	let allowsMultiple: Bool
	/// Nil if the results aren't available.
	let voteCount: Int?
	let totalVotes: Int

	private var icon: String {
		switch (allowsMultiple, isSelected) {
		case (true, true): "checkmark.square.fill"
		case (true, false): "square"
		case (false, true): "checkmark.circle.fill"
		case (false, false): "circle"
		}
	}

	var body: some View {
		HStack(alignment: .firstTextBaseline, spacing: 8) {
			Image(systemName: icon)
				.foregroundStyle(isSelected ? AnyShapeStyle(.tint) : AnyShapeStyle(.secondary))
				.opacity(isLoading ? 0 : 1)
				.overlay {
					if isLoading {
						ProgressView().controlSize(.small)
					}
				}
			VStack(alignment: .leading, spacing: 5) {
				HStack(alignment: .firstTextBaseline) {
					Text(answer.text).frame(maxWidth: .infinity, alignment: .leading)
					Text(voteCount.map(String.init) ?? "").monospacedDigit().foregroundStyle(.secondary)
				}
				ProgressView(value: Double(voteCount ?? 0), total: Double(max(totalVotes, 1)))
			}
		}
		.contentShape(.rect)
		.accessibilityElement()
		.accessibilityLabel(answer.text)
		.accessibilityValue(voteCount.map { "\($0) \($0 == 1 ? "vote" : "votes")" } ?? "")
		.accessibilityAddTraits(isSelected ? .isSelected : [])
	}
}
