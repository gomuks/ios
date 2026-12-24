import GomuksKit
import Observation
import SwiftUI

/// UI state of an open room or thread, kept while switching between rooms.
@MainActor @Observable
final class RoomContext {
	struct ReasonPrompt: Identifiable {
		enum Action {
			case redact, report
		}

		let action: Action
		let event: Event
		var id: EventRowID { event.rowID }
	}

	let room: RoomStore
	let client: Client
	let threadRoot: String?

	var draft: String {
		didSet { saveDraft() }
	}
	var replyTo: Event?
	private(set) var editing: Event?
	var attachment: Attachment?
	let previews = PreviewDrafts()
	var reactionTarget: Event?
	var reasonPrompt: ReasonPrompt?
	var wantsFocus = false
	/// The thread event that new messages should have as their fallback reply target.
	@ObservationIgnored var lastThreadEvent: String?

	var isAtBottom = true
	private(set) var highlightedEvent: String?
	/// Incremented to make the timeline scroll to the highlighted event, or the bottom if there isn't one.
	private(set) var scrollRequest = 0

	@ObservationIgnored private var draftBeforeEditing = ""
	@ObservationIgnored private var highlightTask: Task<Void, Never>?

	private static let draftPrefix = "draft-"
	private var draftKey: String { "\(Self.draftPrefix)\(room.roomID)\(threadRoot ?? "")" }

	init(room: RoomStore, client: Client, threadRoot: String? = nil) {
		self.room = room
		self.client = client
		self.threadRoot = threadRoot
		draft = UserDefaults.standard.string(forKey: "\(Self.draftPrefix)\(room.roomID)\(threadRoot ?? "")") ?? ""
	}

	private func saveDraft() {
		guard editing == nil else {
			return
		}
		if draft.isEmpty {
			UserDefaults.standard.removeObject(forKey: draftKey)
		} else {
			UserDefaults.standard.set(draft, forKey: draftKey)
		}
	}

	static func deleteDrafts() {
		for key in UserDefaults.standard.dictionaryRepresentation().keys where key.hasPrefix(draftPrefix) {
			UserDefaults.standard.removeObject(forKey: key)
		}
	}

	// MARK: Composer

	func reply(to event: Event) {
		guard editing == nil else {
			return
		}
		replyTo = event
		wantsFocus = true
	}

	func startEditing(_ event: Event) {
		if editing == nil {
			draftBeforeEditing = draft
		}
		editing = event
		replyTo = nil
		draft = event.localContent?.editSource ?? event.content["body"]?.string ?? ""
		previews.reset(to: event.urlPreviews)
		wantsFocus = true
	}

	func cancelEditing() {
		previews.reset()
		draft = draftBeforeEditing
		editing = nil
		saveDraft()
	}

	/// Puts a message that failed to send back into the composer.
	func undoSend(_ event: Event) {
		client.discardFailed(event, in: room)
		draft = event.localContent?.editSource ?? event.content["body"]?.string ?? ""
		replyTo = event.isFallbackReply ? nil : event.replyTo.flatMap(room.event)
		wantsFocus = true
	}

	// MARK: Scrolling

	func scrollToBottom() {
		highlightedEvent = nil
		scrollRequest += 1
	}

	/// Scrolls to an event, loading older messages if it isn't in the timeline yet.
	func jump(to eventID: String) async throws {
		var attempts = 0
		while !room.timeline.contains(where: { $0.eventID == eventID }) {
			guard room.hasMoreHistory, attempts < 20 else {
				throw EventNotFoundError()
			}
			attempts += 1
			if room.isPaginating {
				try await Task.sleep(for: .milliseconds(100))
			} else {
				try await client.loadMoreHistory(room)
			}
		}
		highlightedEvent = eventID
		scrollRequest += 1
		highlightTask?.cancel()
		highlightTask = Task {
			try? await Task.sleep(for: .seconds(3))
			if !Task.isCancelled {
				withAnimation { highlightedEvent = nil }
			}
		}
	}
}

struct EventNotFoundError: LocalizedError {
	let errorDescription: String? = "That message is too far back to jump to."
}
