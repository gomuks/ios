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

	struct CommandForm: Identifiable {
		let id = UUID()
		let invocation: CommandInvocation
	}

	struct ButtonPress: Identifiable {
		let id = UUID()
		let button: MessageButton
		let command: BotCommand
		let event: Event
	}

	let room: RoomStore
	let client: Client
	let threadRoot: String?

	var draft: String {
		didSet {
			saveDraft()
			if draft.isEmpty {
				mentionsRoom = true
			}
		}
	}
	/// Whether `@room` in the draft notifies everyone. Reset when the draft is cleared.
	var mentionsRoom = true
	var replyTo: ReplyTarget?
	private(set) var editing: Event?
	/// Stickers have their own event type, which can't be changed by editing.
	var isEditingSticker: Bool { editing?.type == EventType.sticker }
	var attachment: Attachment?
	/// A temporary copy of a file that was dropped on the room and hasn't been attached yet.
	var droppedFile: URL?
	let previews = PreviewDrafts()
	var reactionTarget: Event?
	/// The message whose text is being selected.
	var selectionTarget: Event?
	var reasonPrompt: ReasonPrompt?
	var commandForm: CommandForm?
	var buttonPress: ButtonPress?
	/// Text from a button that's copied after confirming.
	var textToCopy: String?
	var wantsFocus = false
	/// Whether the composer was enabled manually in a room that is tombstoned or doesn't allow sending messages.
	var ignoresPermissions = false
	/// Fills in the first suggestion for the draft, or nil if there aren't any.
	@ObservationIgnored var acceptSuggestion: (() -> Void)?
	/// The thread event that new messages should have as their fallback reply target.
	@ObservationIgnored var lastThreadEvent: String?
	@ObservationIgnored var threadEvents: Set<String> = []
	/// The messages that are currently in the timeline of the room or thread, starting from the oldest.
	@ObservationIgnored var displayedItems: () -> [TimelineItem] = { [] }
	@ObservationIgnored let composerAnchors = ComposerAnchors()
	/// The message that's about to move from the composer to the timeline.
	@ObservationIgnored var flight: MessageFlight?

	private var expandedDetails: [EventRowID: Set<Int>] = [:]
	/// The message whose top should stay in place the next time its height changes.
	@ObservationIgnored var resizingItem: EventRowID?

	/// How many consecutive hidden events can be loaded before older messages have to be requested manually.
	static let hiddenEventLimit = 1000
	/// The oldest loaded event when older messages were last requested manually. Only hidden events before it are counted.
	var continuedFrom: EventRowID?

	var isAtBottom = true
	private(set) var isJumping = false
	private(set) var highlightedEvent: String?
	/// Incremented to make the timeline scroll to the highlighted event, or the bottom if there isn't one.
	private(set) var scrollRequest = 0

	@ObservationIgnored private var draftBeforeEditing = ""
	@ObservationIgnored private var mentionsRoomBeforeEditing = true
	@ObservationIgnored private var attachmentBeforeEditing: Attachment?
	@ObservationIgnored private var jumpID = 0
	@ObservationIgnored private var highlightTask: Task<Void, Never>?

	private static let draftPrefix = "draft-"
	private let defaults: UserDefaults
	private var draftKey: String { "\(Self.draftPrefix)\(room.roomID)\(threadRoot ?? "")" }

	init(room: RoomStore, client: Client, threadRoot: String? = nil) {
		self.room = room
		self.client = client
		self.threadRoot = threadRoot
		defaults = client.storage.defaults
		draft = defaults.string(forKey: "\(Self.draftPrefix)\(room.roomID)\(threadRoot ?? "")") ?? ""
	}

	private func saveDraft() {
		guard editing == nil else {
			return
		}
		if draft.isEmpty {
			defaults.removeObject(forKey: draftKey)
		} else {
			defaults.set(draft, forKey: draftKey)
		}
	}

	static func deleteDrafts(from defaults: UserDefaults) {
		for key in defaults.dictionaryRepresentation().keys where key.hasPrefix(draftPrefix) {
			defaults.removeObject(forKey: key)
		}
	}

	// MARK: Commands

	var commands: [BotCommand] {
		client.store.commands.filter { !Session.unsupportedCommands.contains($0.name) } + BotCommand.prefixes + room.botCommands
	}

	/// The command in the current draft, if there is one.
	var command: CommandInvocation? {
		guard draft.hasPrefix("/"), !draft.hasPrefix("//") else {
			return nil
		}
		return CommandInvocation(parsing: draft.trimmingCharacters(in: .whitespacesAndNewlines), commands: commands)
	}

	// MARK: Composer

	var canMentionRoom: Bool {
		draft.contains("@room") && (editing != nil || command == nil)
	}

	var canSendMessages: Bool {
		ignoresPermissions || room.powerLevels.canSendMessages(client.userID, isEncrypted: room.meta.isEncrypted)
	}

	var canAttach: Bool {
		canSendMessages && (ignoresPermissions || !room.meta.isTombstoned) && !isEditingSticker
	}

	func canEdit(_ event: Event) -> Bool {
		event.sender == client.userID && event.redactedBy == nil && !event.isPending && !event.isLocalEcho
			&& (event.type == EventType.message || event.type == EventType.sticker) && event.relationType != "m.replace"
			&& (event.realSendError == nil || event.transactionID == nil) && canSendMessages
	}

	func editLastMessage() {
		if let item = displayedItems().last(where: { canEdit($0.event) }) {
			startEditing(item.event)
		}
	}

	func reply(to event: Event) {
		guard editing == nil else {
			return
		}
		withAnimation(.keyboard) { replyTo = ReplyTarget(event) }
		wantsFocus = true
	}

	func startEditing(_ event: Event) {
		if editing == nil {
			draftBeforeEditing = draft
			mentionsRoomBeforeEditing = mentionsRoom
			attachmentBeforeEditing = attachment
		} else {
			attachment?.discard()
		}
		withAnimation(.keyboard) {
			editing = event
			replyTo = nil
			attachment = event.editableMedia.map(Attachment.init(content:))
			draft = event.editableText
			mentionsRoom = !event.omitsRoomMention
			previews.reset(to: event.urlPreviews)
		}
		wantsFocus = true
	}

	/// Goes back to the message that was being written before editing.
	func stopEditing() {
		previews.reset()
		attachment?.discard()
		attachment = attachmentBeforeEditing
		attachmentBeforeEditing = nil
		draft = draftBeforeEditing
		mentionsRoom = mentionsRoomBeforeEditing
		editing = nil
		saveDraft()
	}

	/// Puts a message that failed to send back into the composer.
	func undoSend(_ event: Event) {
		client.discardFailed(event, in: room)
		withAnimation(.keyboard) {
			draft = event.localContent?.editSource ?? event.content["body"]?.string ?? ""
			mentionsRoom = !event.omitsRoomMention
			replyTo = event.isFallbackReply ? nil : event.replyTo.flatMap(room.event).map {
				// The backend never includes the user's own ID in mentions.
				ReplyTarget($0, isSilent: $0.sender != client.userID && event.omitsMention(of: $0.sender))
			}
		}
		wantsFocus = true
	}

	// MARK: Details

	/// Rows are recreated when they're scrolled out of view, so they can't store which details blocks are expanded.
	func expandedDetails(in item: EventRowID) -> Binding<Set<Int>> {
		Binding {
			self.expandedDetails[item] ?? []
		} set: { indexes in
			self.resizingItem = item
			self.expandedDetails[item] = indexes
		}
	}

	// MARK: Scrolling

	/// Whether the newest messages are on the screen.
	var isShowingNewest: Bool {
		isAtBottom && (threadRoot != nil || room.detached == nil)
	}

	func scrollToBottom() {
		jumpID += 1
		isJumping = false
		if threadRoot == nil {
			room.detached = nil
		}
		highlightedEvent = nil
		scrollRequest += 1
	}

	/// Scrolls to an event in the room, switching to a detached timeline if it isn't in the current one.
	func jump(to eventID: String) async throws {
		jumpID += 1
		let id = jumpID
		if !room.visibleTimeline.contains(where: { $0.eventID == eventID }) {
			isJumping = true
			defer {
				if id == jumpID {
					isJumping = false
				}
			}
			let detached = try await client.loadContext(of: eventID, in: room)
			guard id == jumpID else {
				return
			}
			room.detached = detached
		}
		highlight(eventID)
	}

	/// Scrolls to an event that's already loaded.
	func highlight(_ eventID: String) {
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
