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

@MainActor @Observable
public final class RoomStore: Identifiable {
	public nonisolated let roomID: String
	public private(set) var meta: RoomMeta
	/// Loaded timeline events from oldest to newest, followed by pending outgoing events.
	public private(set) var timeline: [Event] = []
	public private(set) var typing: [String] = []
	public internal(set) var hasMoreHistory = true
	public internal(set) var isPaginating = false
	public internal(set) var hasFullMemberList = false
	public private(set) var stateRevision = 0
	public private(set) var eventRevision = 0
	public private(set) var receiptRevision = 0
	public private(set) var accountData: [String: JSONValue] = [:]

	@ObservationIgnored private(set) var rows: [TimelineRow] = []
	@ObservationIgnored private var pendingEvents: [EventRowID] = []
	@ObservationIgnored private var state: [String: [String: EventRowID]] = [:]
	@ObservationIgnored private var eventsByRowID: [EventRowID: Event] = [:]
	@ObservationIgnored private var rowIDsByEventID: [String: EventRowID] = [:]
	@ObservationIgnored private var receiptsByEvent: [String: [Receipt]] = [:]
	@ObservationIgnored private var receiptsByUser: [String: Receipt] = [:]
	@ObservationIgnored private var memberCache: [RoomMember]?
	@ObservationIgnored private var nextRevision = 1
	@ObservationIgnored var isStateLoaded = false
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

	// MARK: Reading

	public func event(_ eventID: String) -> Event? {
		_ = eventRevision
		return rowIDsByEventID[eventID].flatMap { eventsByRowID[$0] }
	}

	public func event(rowID: EventRowID) -> Event? {
		_ = eventRevision
		return eventsByRowID[rowID]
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

	public func receipts(for eventIDs: [String]) -> [Receipt] {
		_ = receiptRevision
		return eventIDs.flatMap { receiptsByEvent[$0] ?? [] }
	}

	public var members: [RoomMember] {
		_ = stateRevision
		if let memberCache {
			return memberCache
		}
		let powerLevels = powerLevels
		let members = (state[EventType.member] ?? [:]).compactMap { userID, rowID -> RoomMember? in
			guard let event = eventsByRowID[rowID] else {
				return nil
			}
			let profile = MemberProfile(event.content)
			guard ["join", "invite", "knock"].contains(profile.membership) else {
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
		memberCache = members
		return members
	}

	public func members(matching query: String) -> [RoomMember] {
		let query = query.searchable
		return query.isEmpty ? members : members.filter { $0.searchString.contains(query) }
	}

	/// Servers that are likely to be able to help others join this room.
	public func viaServers(ownUserID: String) -> [String] {
		let ownServer = MatrixID.serverName(ownUserID)
		var counts: [String: Int] = [:]
		var powerServer: String?
		let usersDefault = powerLevels.usersDefault
		for member in members {
			let server = MatrixID.serverName(member.userID)
			guard server != ownServer else {
				continue
			}
			if powerServer == nil, member.powerLevel > usersDefault {
				powerServer = server
			}
			counts[server, default: 0] += 1
		}
		let biggest = counts.filter { $0.key != powerServer }.max { ($0.value, $1.key) < ($1.value, $0.key) }?.key
		return [ownServer] + [powerServer, biggest].compactMap(\.self)
	}

	// MARK: Applying changes

	func applySync(_ sync: SyncRoom) {
		if let newMeta = sync.meta, newMeta != meta {
			meta = newMeta
		}
		if !sync.accountData.isEmpty {
			accountData.merge(sync.accountData) { _, new in new }
		}
		for event in sync.events {
			apply(event)
		}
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
			rows = sync.timeline ?? []
			pendingEvents = []
		} else if let timeline = sync.timeline {
			rows.append(contentsOf: timeline)
		}
		if sync.reset || !sync.events.isEmpty || sync.timeline?.isEmpty == false {
			rebuildTimeline()
		}
		for (eventID, receipts) in sync.receipts {
			apply(receipts, eventID: eventID, override: false)
		}
	}

	func applyPagination(events: [Event], related: [Event], receipts: [String: [Receipt]], reset: Bool) {
		for event in related where eventsByRowID[event.rowID] == nil {
			apply(event)
		}
		let newRows = events.reversed().map { event in
			apply(event)
			return TimelineRow(timelineRowID: event.timelineRowID, eventRowID: event.rowID)
		}
		rows = reset ? newRows : newRows + rows
		rebuildTimeline()
		for (eventID, eventReceipts) in receipts {
			apply(eventReceipts, eventID: eventID, override: true)
		}
	}

	func apply(_ event: Event, pending: Bool = false, viewRedacted: Bool = false) {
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
			var target = self.event(targetID), target.lastEditRowID == event.rowID {
			target.applyEdit(event)
			save(target)
		}
		requestedEvents.remove(event.eventID)
		save(event)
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
		eventRevision += 1
	}

	func setViewingRedacted(_ eventID: String, _ viewing: Bool) {
		guard var event = event(eventID) else {
			return
		}
		event.isViewingRedacted = viewing
		save(event)
		rebuildTimeline()
	}

	func rebuildTimeline() {
		timeline = rows.compactMap { row in
			guard var event = eventsByRowID[row.eventRowID] else {
				return nil
			}
			event.timelineRowID = row.timelineRowID
			return event
		} + pendingEvents.compactMap { eventsByRowID[$0] }
	}

	private func stateChanged() {
		memberCache = nil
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
		var newState: [String: [String: EventRowID]] = [:]
		for event in events {
			guard let stateKey = event.stateKey else {
				continue
			}
			apply(event)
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
		for event in decrypted.events {
			apply(event)
		}
		rebuildTimeline()
		if let previewEventRowID = decrypted.previewEventRowID {
			meta.previewEventRowID = previewEventRowID
		}
		if let sortingTimestamp = decrypted.sortingTimestamp {
			meta.sortingTimestamp = sortingTimestamp
		}
	}

	func applyOutgoing(_ event: Event) {
		guard eventsByRowID[event.rowID] == nil else {
			return
		}
		pendingEvents.append(event.rowID)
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
		pendingEvents.removeAll { $0 == rowID }
		rebuildTimeline()
	}

	/// Marks the room as recently used, which keeps its history from being garbage collected.
	public func touch() {
		lastOpened = .now
	}

	func applyTyping(_ userIDs: [String]) {
		if typing != userIDs {
			typing = userIDs
		}
	}

	private func apply(_ receipts: [Receipt], eventID: String, override: Bool) {
		guard let event = event(eventID), event.timelineRowID != 0 else {
			return
		}
		let applied = receipts.compactMap { receipt -> Receipt? in
			var receipt = receipt
			receipt.timelineRowID = event.timelineRowID > Event.unsentTimelineRowIDBase ? 1 : event.timelineRowID
			if let existing = receiptsByUser[receipt.userID] {
				guard existing.timelineRowID < event.timelineRowID else {
					return nil
				}
				receiptsByEvent[existing.eventID]?.removeAll { $0.userID == receipt.userID }
			}
			receiptsByUser[receipt.userID] = receipt
			return receipt
		}.sorted { $0.timestamp < $1.timestamp }
		receiptsByEvent[eventID] = override ? applied : (receiptsByEvent[eventID] ?? []) + applied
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

	/// Drops everything except the data needed for the room list.
	func collectGarbage() {
		var keep: [EventRowID: Event] = [:]
		var newState: [String: [String: EventRowID]] = [:]
		func keepState(_ type: String, _ key: String) {
			if let rowID = state[type]?[key], let event = eventsByRowID[rowID] {
				keep[rowID] = event
				newState[type, default: [:]][key] = rowID
			}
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
		receiptsByEvent = [:]
		receiptsByUser = [:]
		requestedMembers = []
		requestedEvents = []
		isStateLoaded = false
		stateLoadTask = nil
		hasFullMemberList = false
		hasMoreHistory = true
		rebuildTimeline()
		stateChanged()
	}
}
