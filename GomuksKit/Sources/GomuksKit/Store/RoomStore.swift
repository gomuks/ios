import Foundation
import Observation

public struct RoomMember: Sendable, Identifiable, Hashable {
	public let userID: String
	public let profile: MemberProfile
	public let powerLevel: Int
	let searchString: String

	public var id: String { userID }
	public var displayName: String { MatrixID.displayName(userID, profile) }
}

extension [RoomMember] {
	public func matching(_ query: String) -> [RoomMember] {
		let query = query.searchable
		return query.isEmpty ? self : filter { $0.searchString.contains(query) }
	}
}

@MainActor @Observable
public final class RoomStore: Identifiable {
	public nonisolated let roomID: String
	public private(set) var meta: RoomMeta
	/// Loaded timeline events from oldest to newest, followed by pending outgoing events.
	public private(set) var timeline: [Event] = []
	/// Messages that the backend hasn't created an event for yet.
	public private(set) var placeholders: [Event] = []
	/// Shown instead of the live timeline after jumping to an old message.
	public var detached: DetachedTimeline?
	public private(set) var typing: [String] = []
	public internal(set) var hasMoreHistory = true
	public internal(set) var isPaginating = false
	public internal(set) var hasFullMemberList = false
	public private(set) var stateRevision = 0
	public private(set) var eventRevision = 0
	public private(set) var receiptRevision = 0
	public private(set) var accountData: [String: JSONValue] = [:]
	public private(set) var rtc: RoomRTC?
	/// Votes in polls that have been displayed, by the ID of the poll and the row ID of the vote.
	private var pollResponses: [String: [EventRowID: Event]] = [:]

	@ObservationIgnored private(set) var rows: [TimelineRow] = []
	@ObservationIgnored private var pendingEvents: [EventRowID] = []
	/// Output of commands, which only exists locally, and the events that it's displayed after.
	@ObservationIgnored private var commandOutputs: [(rowID: EventRowID, previous: EventRowID?)] = []
	/// The placeholders that events were originally displayed as.
	@ObservationIgnored private var placeholderIDs: [EventRowID: EventRowID] = [:]
	@ObservationIgnored private var nextPlaceholderID = Event.firstPlaceholderID
	@ObservationIgnored private var state: [String: [String: EventRowID]] = [:]
	@ObservationIgnored private var eventsByRowID: [EventRowID: Event] = [:]
	@ObservationIgnored private var rowIDsByEventID: [String: EventRowID] = [:]
	/// Positions of the events in the live timeline. Events in syncs don't contain their own position.
	@ObservationIgnored private var timelineRowIDs: [EventRowID: TimelineRowID] = [:]
	@ObservationIgnored private var receiptsByEvent: [String: [Receipt]] = [:]
	@ObservationIgnored private var receiptsByUser: [String: Receipt] = [:]
	@ObservationIgnored private var memberCache: [RoomMember]?
	@ObservationIgnored private var viaServerCache: [String]?
	@ObservationIgnored private(set) lazy var searchString = makeSearchString()
	@ObservationIgnored private var nextRevision = 1
	public internal(set) var isStateLoaded = false
	@ObservationIgnored var stateLoadTask: Task<Void, any Error>?
	@ObservationIgnored var requestedMembers: Set<String> = []
	@ObservationIgnored var requestedEvents: Set<String> = []
	@ObservationIgnored var lastOpened = Date.distantPast
	@ObservationIgnored var readUpToRow = -1
	@ObservationIgnored var isHiddenFromList = false

	public nonisolated var id: String { roomID }

	init(meta: RoomMeta) {
		roomID = meta.roomID
		self.meta = meta
	}

	private func makeSearchString() -> String {
		"\(meta.name ?? "")\(meta.canonicalAlias ?? "")\(meta.dmUserID ?? "")".searchable
	}

	// MARK: Reading

	public func event(_ eventID: String) -> Event? {
		_ = eventRevision
		return rowIDsByEventID[eventID].flatMap { eventsByRowID[$0] }
	}

	public func event(rowID: EventRowID) -> Event? {
		_ = eventRevision
		return eventsByRowID[rowID]
	}

	/// The events that should currently be shown in the main view of the room.
	public var visibleTimeline: [Event] {
		detached?.rowIDs.compactMap(event(rowID:)) ?? timeline
	}

	public func stateEvent(_ type: String, _ key: String = "") -> Event? {
		_ = stateRevision
		return state[type]?[key].flatMap { eventsByRowID[$0] }
	}

	public func stateKeys(_ type: String) -> [String] {
		_ = stateRevision
		return state[type].map { Array($0.keys) } ?? []
	}

	public func allState() -> [String: [String: Event]] {
		_ = stateRevision
		return state.mapValues { $0.compactMapValues { eventsByRowID[$0] } }
	}

	/// The profile of a member as it should be displayed, or nil if it hasn't been loaded.
	public func member(_ userID: String) -> MemberProfile? {
		guard let event = stateEvent(EventType.member, userID) else {
			return nil
		}
		let profile = MemberProfile(event.content)
		if event.redactedBy != nil {
			return MemberProfile(membership: profile.membership)
		} else if profile.membership == "leave", profile.displayName == nil, profile.avatarURL == nil,
			let previous = event.previousContent {
			return MemberProfile(previous)
		}
		return profile
	}

	public func displayName(_ userID: String) -> String {
		MatrixID.displayName(userID, member(userID))
	}

	public var powerLevels: PowerLevels {
		PowerLevels(content: stateEvent(EventType.powerLevels)?.content, createEvent: stateEvent(EventType.create))
	}

	public var pinnedEvents: [String] {
		stateEvent(EventType.pinnedEvents)?.content["pinned"]?.stringArray ?? []
	}

	/// Returns nil if the responses haven't been loaded.
	public func pollResponses(_ pollID: String) -> [Event]? {
		pollResponses[pollID].map { Array($0.values) }
	}

	/// Commands of bots in the room.
	public var botCommands: [BotCommand] {
		let type = "org.matrix.msc4391.command_description"
		return stateKeys(type).sorted().compactMap { key in
			guard let event = stateEvent(type, key), event.redactedBy == nil,
				!hasFullMemberList || member(event.sender)?.membership == "join"
			else {
				return nil
			}
			return BotCommand(event.content, source: event.sender)
		}
	}

	public func receipts(for eventIDs: [String]) -> [Receipt] {
		_ = receiptRevision
		return eventIDs.flatMap { receiptsByEvent[$0] ?? [] }
	}

	/// Joined, invited and knocking members sorted by power level and name.
	public func members() async -> [RoomMember] {
		if let memberCache {
			return memberCache
		}
		let revision = stateRevision
		let events = (state[EventType.member] ?? [:]).values.compactMap { eventsByRowID[$0] }
		let members = await Self.sortedMembers(events, powerLevels)
		if revision == stateRevision {
			memberCache = members
		}
		return members
	}

	@concurrent
	private nonisolated static func sortedMembers(_ events: [Event], _ powerLevels: PowerLevels) async -> [RoomMember] {
		events.compactMap { event -> RoomMember? in
			let profile = MemberProfile(event.content)
			guard let userID = event.stateKey, ["join", "invite", "knock"].contains(profile.membership) else {
				return nil
			}
			return RoomMember(
				userID: userID, profile: profile, powerLevel: powerLevels.level(of: userID),
				searchString: "\(profile.displayName ?? "")\(userID.dropFirst())".searchable
			)
		}.sorted { left, right in
			let leftKnocked = left.profile.membership == "knock", rightKnocked = right.profile.membership == "knock"
			if leftKnocked != rightKnocked {
				return rightKnocked
			} else if left.powerLevel != right.powerLevel {
				return left.powerLevel > right.powerLevel
			}
			return switch left.displayName.localizedStandardCompare(right.displayName) {
			case .orderedAscending: true
			case .orderedDescending: false
			case .orderedSame: left.userID < right.userID
			}
		}
	}

	/// Servers that are likely to be able to help others join this room.
	public func viaServers(ownUserID: String) -> [String] {
		_ = stateRevision
		if let viaServerCache {
			return viaServerCache
		}
		let ownServer = MatrixID.serverName(ownUserID)
		var counts: [String: Int] = [:]
		var mostPowerful: (level: Int, userID: String)?
		let powerLevels = powerLevels
		for (userID, rowID) in state[EventType.member] ?? [:] {
			let server = MatrixID.serverName(userID)
			guard server != ownServer, eventsByRowID[rowID]?.content["membership"]?.string == "join" else {
				continue
			}
			let level = powerLevels.level(of: userID)
			if level > powerLevels.usersDefault, mostPowerful.map({ ($0.level, userID) < (level, $0.userID) }) ?? true {
				mostPowerful = (level, userID)
			}
			counts[server, default: 0] += 1
		}
		let powerServer = mostPowerful.map { MatrixID.serverName($0.userID) }
		let biggest = counts.filter { $0.key != powerServer }.max { ($0.value, $1.key) < ($1.value, $0.key) }?.key
		let servers = [ownServer] + [powerServer, biggest].compactMap(\.self)
		viaServerCache = servers
		return servers
	}

	// MARK: Applying changes

	func applySync(_ sync: SyncRoom) {
		if let newMeta = sync.meta, newMeta != meta {
			meta = newMeta
			searchString = makeSearchString()
		}
		if !sync.accountData.isEmpty {
			accountData.merge(sync.accountData) { _, new in new }
		}
		if let newRTC = sync.rtc, newRTC != rtc {
			rtc = newRTC
		}
		store(sync.events)
		if !sync.state.isEmpty {
			for (type, changes) in sync.state {
				state[type, default: [:]].merge(changes) { _, new in new }
				if type == EventType.member {
					requestedMembers.subtract(changes.keys)
				}
			}
			stateChanged()
		}
		if sync.reset {
			pollResponses = [:]
			rows = []
			rows = unknownRows(sync.timeline ?? [])
			pendingEvents = []
			commandOutputs = []
			clearReceipts()
		} else if let timeline = sync.timeline {
			rows += unknownRows(timeline)
		}
		if sync.reset || !sync.events.isEmpty || sync.timeline?.isEmpty == false {
			rebuildTimeline()
		}
		apply(sync.receipts)
	}

	func applyPagination(events: [Event], related: [Event], receipts: [String: [Receipt]]) {
		store(related.filter { eventsByRowID[$0.rowID] == nil } + events)
		rows = unknownRows(events.reversed().map {
			TimelineRow(timelineRowID: $0.timelineRowID, eventRowID: $0.rowID)
		}) + rows
		rebuildTimeline()
		apply(receipts)
	}

	/// History can be loaded before receiving the syncs that contain the same events, as they're sent separately.
	private func unknownRows(_ new: [TimelineRow]) -> [TimelineRow] {
		var known = Set(rows.map(\.eventRowID))
		return new.filter { known.insert($0.eventRowID).inserted }
	}

	/// Replaces the given old rows with new history. Rows that were synced while loading the history are kept.
	func resetTimeline(
		replacing oldRows: [TimelineRow], events: [Event], related: [Event], receipts: [String: [Receipt]]
	) {
		let replaced = Set(oldRows.map(\.eventRowID) + events.map(\.rowID))
		rows.removeAll { replaced.contains($0.eventRowID) }
		let newEventIDs = Set(rows.compactMap { eventsByRowID[$0.eventRowID]?.eventID })
		let newReceipts = receiptsByEvent.filter { newEventIDs.contains($0.key) }
		clearReceipts()
		applyPagination(events: events, related: related, receipts: receipts)
		apply(newReceipts)
	}

	func apply(_ event: Event, pending: Bool = false, viewRedacted: Bool = false) {
		store(event, pending: pending, viewRedacted: viewRedacted)
		eventRevision += 1
	}

	/// Saves an event without notifying observers, which is slow to do separately for thousands of events.
	private func store(_ event: Event, pending: Bool = false, viewRedacted: Bool = false) {
		var event = event
		event.isPending = pending
		event.isViewingRedacted = viewRedacted
		if pending {
			event.timelineRowID = Event.unsentTimelineRowIDBase + event.timestamp
		} else {
			pendingEvents.removeAll { $0 == event.rowID }
		}
		if let editRowID = event.lastEditRowID {
			if let edit = eventsByRowID[editRowID] {
				event.applyEdit(edit)
			}
		} else if event.relationType == "m.replace", let targetID = event.relatesTo,
			var target = rowIDsByEventID[targetID].flatMap({ eventsByRowID[$0] }), target.lastEditRowID == event.rowID {
			target.applyEdit(event)
			save(target)
		}
		requestedEvents.remove(event.eventID)
		if event.relationType == "m.reference", let pollID = event.relatesTo, pollResponses[pollID] != nil {
			pollResponses[pollID]?[event.rowID] = event
		}
		save(event)
	}

	func setPollResponses(_ events: [Event], for pollID: String) {
		pollResponses[pollID] = Dictionary(events.map { ($0.rowID, $0) }) { _, last in last }
	}

	private func store(_ events: [Event]) {
		guard !events.isEmpty else {
			return
		}
		for event in events {
			store(event)
		}
		eventRevision += 1
	}

	/// Saves events that may not be connected to the live timeline.
	func applyDetached(events: [Event], related: [Event]) {
		let live = Set(rows.map(\.eventRowID))
		store(related.filter { eventsByRowID[$0.rowID] == nil } + events.compactMap { event in
			guard !live.contains(event.rowID) else {
				return nil
			}
			var event = event
			event.timelineRowID = eventsByRowID[event.rowID]?.timelineRowID ?? event.timelineRowID
			return event
		})
	}

	func applyIfMissing(_ event: Event) {
		if eventsByRowID[event.rowID] == nil {
			apply(event)
		}
	}

	private func save(_ event: Event) {
		var event = event
		event.revision = nextRevision
		nextRevision += 1
		// Pending events change their event ID after the homeserver has accepted them.
		if let old = eventsByRowID[event.rowID], old.eventID != event.eventID {
			rowIDsByEventID[old.eventID] = nil
		}
		eventsByRowID[event.rowID] = event
		rowIDsByEventID[event.eventID] = event.rowID
	}

	func setViewingRedacted(_ eventID: String, _ viewing: Bool) {
		guard var event = event(eventID) else {
			return
		}
		event.isViewingRedacted = viewing
		save(event)
		eventRevision += 1
		rebuildTimeline()
	}

	func rebuildTimeline() {
		var events = rows.compactMap { row -> Event? in
			guard var event = eventsByRowID[row.eventRowID] else {
				return nil
			}
			event.timelineRowID = row.timelineRowID
			return event
		} + pendingEvents.compactMap { eventsByRowID[$0] }
		timelineRowIDs = Dictionary(events.map { ($0.rowID, $0.timelineRowID) }) { _, last in last }
		for (rowID, previous) in commandOutputs {
			guard let output = eventsByRowID[rowID] else {
				continue
			}
			if let previous {
				if let index = events.lastIndex(where: { $0.rowID == previous }) {
					events.insert(output, at: index + 1)
				}
			} else {
				events.insert(output, at: 0)
			}
		}
		timeline = events
	}

	private func stateChanged() {
		memberCache = nil
		viaServerCache = nil
		stateRevision += 1
	}

	func applyState(_ event: Event) {
		guard let stateKey = event.stateKey else {
			return
		}
		apply(event)
		state[event.type, default: [:]][stateKey] = event.rowID
		if event.type == EventType.member {
			requestedMembers.remove(stateKey)
		}
		stateChanged()
	}

	func applyFullState(_ events: [Event], includesMembers: Bool) {
		store(events.filter { $0.stateKey != nil })
		var newState: [String: [String: EventRowID]] = [:]
		for event in events {
			guard let stateKey = event.stateKey else {
				continue
			}
			newState[event.type, default: [:]][stateKey] = event.rowID
		}
		if includesMembers {
			hasFullMemberList = true
			meta.hasMemberList = true
		} else {
			newState[EventType.member] = state[EventType.member]
		}
		state = newState
		isStateLoaded = true
		stateChanged()
	}

	func applyDecrypted(_ decrypted: DecryptedEvents) {
		if let newRTC = decrypted.rtc {
			rtc = newRTC
		}
		store(decrypted.events)
		rebuildTimeline()
		if let previewEventRowID = decrypted.previewEventRowID {
			meta.previewEventRowID = previewEventRowID
		}
		if let sortingTimestamp = decrypted.sortingTimestamp {
			meta.sortingTimestamp = sortingTimestamp
		}
	}

	func addPlaceholder(_ content: JSONValue, sender: String) -> Event? {
		let rowID = nextPlaceholderID
		nextPlaceholderID += 1
		let isSticker = content["msgtype"] == "m.sticker"
		let body = content["body"]?.string ?? ""
		guard var event = Event([
			"rowid": .int(Int64(rowID)), "event_id": .string("~placeholder\(rowID)"), "room_id": .string(roomID),
			"transaction_id": .string("placeholder\(rowID)"), "sender": .string(sender),
			"type": .string(isSticker ? EventType.sticker : EventType.message), "content": content,
			"timestamp": .int(Int64(Date.now.timeIntervalSince1970 * 1000)),
			"local_content": ["was_plaintext": true, "big_emoji": .bool(body.utf8.count < 100 && body.isOnlyEmoji)],
		]) else {
			return nil
		}
		event.isPending = true
		placeholders.append(event)
		return event
	}

	func removePlaceholder(_ rowID: EventRowID) {
		if placeholders.contains(where: { $0.rowID == rowID }) {
			placeholders.removeAll { $0.rowID == rowID }
		}
	}

	/// An identifier that stays the same when a placeholder is replaced with the real event.
	func displayID(_ event: Event) -> EventRowID {
		placeholderIDs[event.rowID] ?? event.rowID
	}

	func applyOutgoing(_ event: Event, replacing placeholder: EventRowID? = nil) {
		guard eventsByRowID[event.rowID] == nil else {
			return
		}
		if let placeholder {
			placeholderIDs[event.rowID] = placeholder
			removePlaceholder(placeholder)
		}
		if event.sender == BotCommand.gomuksSource {
			commandOutputs.append((event.rowID, timeline.last?.rowID))
		} else {
			pendingEvents.append(event.rowID)
		}
		apply(event, pending: true)
		rebuildTimeline()
	}

	func applySendComplete(_ event: Event) {
		if let existing = eventsByRowID[event.rowID], !existing.isPending {
			return
		}
		apply(event, pending: true)
		rebuildTimeline()
	}

	func removeFailedEvent(_ rowID: EventRowID) {
		if let index = timeline.firstIndex(where: { $0.rowID == rowID }) {
			let previous = index > 0 ? timeline[index - 1].rowID : nil
			for output in commandOutputs.indices where commandOutputs[output].previous == rowID {
				commandOutputs[output].previous = previous
			}
		}
		pendingEvents.removeAll { $0 == rowID }
		rebuildTimeline()
	}

	/// Marks the room as recently used, which keeps its history from being garbage collected.
	public func touch() {
		lastOpened = .now
	}

	public func typingDescription(excluding ownUserID: String) -> String? {
		let others = typing.filter { $0 != ownUserID }
		return switch others.count {
		case 0: nil
		case 1...2: "\(humanJoin(others.map(displayName))) \(others.count == 1 ? "is" : "are") typing"
		default: "\(others.count) people are typing"
		}
	}

	func applyTyping(_ userIDs: [String]) {
		if typing != userIDs {
			typing = userIDs
		}
	}

	private func apply(_ receipts: [String: [Receipt]]) {
		guard !receipts.isEmpty else {
			return
		}
		for (eventID, eventReceipts) in receipts {
			guard let position = timelineRowID(of: eventID) else {
				continue
			}
			for receipt in eventReceipts.sorted(by: { $0.timestamp < $1.timestamp }) {
				if let existing = receiptsByUser[receipt.userID] {
					guard existing.eventID != eventID, isBefore(existing, position) else {
						continue
					}
					receiptsByEvent[existing.eventID]?.removeAll { $0.userID == receipt.userID }
				}
				receiptsByUser[receipt.userID] = receipt
				receiptsByEvent[eventID, default: []].append(receipt)
			}
		}
		receiptRevision += 1
	}

	private func timelineRowID(of eventID: String) -> TimelineRowID? {
		rowIDsByEventID[eventID].flatMap { timelineRowIDs[$0] }
	}

	private func isBefore(_ receipt: Receipt, _ position: TimelineRowID) -> Bool {
		guard let current = timelineRowID(of: receipt.eventID) else {
			return true
		}
		// The real position of unsent events isn't known yet, so receipts must be able to move past them.
		return current > Event.unsentTimelineRowIDBase || current < position
	}

	/// Must be called when the timeline is reset, as older events get lower positions than before when they're loaded again.
	/// Pagination returns the receipts for them.
	private func clearReceipts() {
		receiptsByEvent = [:]
		receiptsByUser = [:]
		receiptRevision += 1
	}

	func setMarkedUnread(_ markedUnread: Bool) {
		meta.markedUnread = markedUnread
	}

	// MARK: Caching

	/// The minimal data needed to show the room in the room list, similar to what the backend sends on initial sync.
	func cacheSnapshot() -> CachedRoom {
		var events: [JSONValue] = []
		var state: JSONValue = .object([:])
		if let preview = eventsByRowID[meta.previewEventRowID] {
			events.append(preview.raw)
			if let member = stateEvent(EventType.member, preview.sender) {
				events.append(member.raw)
				state = [EventType.member: [preview.sender: .int(Int64(member.rowID))]]
			}
			if let edit = preview.lastEditRowID.flatMap({ eventsByRowID[$0] }) {
				events.append(edit.raw)
			}
		}
		return CachedRoom(roomID: roomID, meta: meta.updatedJSON, events: .array(events), state: state)
	}

	/// Drops everything except the data needed for the room list and the detached timeline.
	func collectGarbage() {
		var keep: [EventRowID: Event] = [:]
		var newState: [String: [String: EventRowID]] = [:]
		func keepState(_ type: String, _ key: String) {
			if let rowID = state[type]?[key], let event = eventsByRowID[rowID] {
				keep[rowID] = event
				newState[type, default: [:]][key] = rowID
			}
		}
		for rowID in detached?.rowIDs ?? [] {
			keep[rowID] = eventsByRowID[rowID]
		}
		if let preview = eventsByRowID[meta.previewEventRowID] {
			keep[preview.rowID] = preview
			if let editRowID = preview.lastEditRowID {
				keep[editRowID] = eventsByRowID[editRowID]
			}
			keepState(EventType.member, preview.sender)
		}
		for type in ImagePack.eventTypes {
			for key in state[type]?.keys.map(\.self) ?? [] {
				keepState(type, key)
			}
		}
		state = newState
		eventsByRowID = keep
		rowIDsByEventID = Dictionary(keep.values.map { ($0.eventID, $0.rowID) }) { _, last in last }
		rows = []
		pendingEvents = []
		commandOutputs = []
		clearReceipts()
		requestedMembers = []
		requestedEvents = []
		pollResponses = [:]
		isStateLoaded = false
		stateLoadTask = nil
		hasFullMemberList = false
		hasMoreHistory = true
		rebuildTimeline()
		stateChanged()
	}
}

extension String {
	fileprivate var isOnlyEmoji: Bool {
		!isEmpty && allSatisfy { character in
			character.unicodeScalars.first?.properties.isEmojiPresentation == true
				|| character.unicodeScalars.contains("\u{fe0f}")
		}
	}
}
