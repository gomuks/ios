import Foundation
import Observation

@MainActor @Observable
public final class StateStore {
	/// Commands handled by the backend.
	public internal(set) var commands: [BotCommand] = []
	public private(set) var roomList: [RoomListEntry] = []
	public private(set) var invites: [String: InvitedRoom] = [:]
	public private(set) var accountData: [String: JSONValue] = [:] {
		didSet { updateMutedRooms() }
	}
	public private(set) var topLevelSpaces: [String] = []
	public private(set) var spaceRevision = 0
	public private(set) var mutedRooms: Set<String> = []
	/// Bumped when rooms are added or removed.
	private var roomsRevision = 0
	private var unreadCounts: [RoomFilter: UnreadCounts] = [:]
	public let preferences: PreferenceStore

	/// Kept in the unread filter even after the room has been read.
	public var activeRoomID: String?

	@ObservationIgnored public private(set) var rooms: [String: RoomStore] = [:]
	@ObservationIgnored var userID = ""
	@ObservationIgnored private(set) var serverTimestamp: Int?
	@ObservationIgnored private var entries: [String: RoomListEntry] = [:]
	@ObservationIgnored private var spaces = SpaceGraph()

	/// How often the room list can be updated. Nil means that all changes are published immediately.
	@ObservationIgnored var publishInterval: Duration?
	@ObservationIgnored private var publishTask: Task<Void, Never>?
	@ObservationIgnored private var needsPublish = false

	/// Whether changes should be collected for writing to the on-disk cache.
	@ObservationIgnored var isCachingEnabled = false
	@ObservationIgnored private var cacheChanges: [StateCache.Key: StateCache.Change] = [:]

	init(preferences: PreferenceStore) {
		self.preferences = preferences
	}

	public func room(_ roomID: String) -> RoomStore? {
		_ = roomsRevision
		return rooms[roomID]
	}

	/// The loaded content of the event that the draft would replace.
	public func content(of draft: EventDraft, in destination: EventDraft.Destination) -> JSONValue? {
		switch destination {
		case .state(let room): room.stateEvent(draft.type, draft.stateKey)?.content
		case .accountData(let room?): (self.room(room.roomID) ?? room).accountData[draft.type]
		case .accountData(nil): accountData[draft.type]
		}
	}

	// MARK: Room list

	public func rooms(filter: RoomFilter, query: String = "") -> [RoomListEntry] {
		_ = spaceRevision
		let query = query.searchable
		let includes = spaces.predicate(for: filter)
		return roomList.filter { entry in
			(query.isEmpty || entry.searchName.contains(query))
				&& (includes(entry) || (filter == .unread && entry.roomID == activeRoomID))
		}
	}

	/// The filter to show instead of the selected one if it's hidden or nothing is selected.
	public func visibleFilter(for selected: RoomFilter?) -> RoomFilter {
		if let selected, !preferences.isHidden(selected) {
			return selected
		}
		return preferences.visibleFilters.first ?? topLevelSpaces.first.map(RoomFilter.space) ?? .all
	}

	/// Joined rooms and spaces with a matching name, alias or direct chat user. The earliest matches in the text and the
	/// most recently active rooms are first.
	public func roomsToMention(matching query: String) -> [RoomStore] {
		_ = roomsRevision
		let query = query.searchable
		guard !query.isEmpty else {
			return []
		}
		return rooms.values
			.compactMap { room -> (room: RoomStore, matchIndex: Int, timestamp: Int)? in
				let text = room.searchString
				guard let match = text.range(of: query, options: .literal), !room.meta.isTombstoned else {
					return nil
				}
				return (room, match.lowerBound.utf16Offset(in: text), room.meta.sortingTimestamp)
			}
			.sorted { ($0.matchIndex, $1.timestamp, $0.room.roomID) < ($1.matchIndex, $0.timestamp, $1.room.roomID) }
			.map(\.room)
	}

	public func unreadCounts(_ filter: RoomFilter) -> UnreadCounts {
		unreadCounts[filter] ?? UnreadCounts()
	}

	private func updateMutedRooms() {
		let rules = accountData["m.push_rules"]?["global"]?["room"]?.array ?? []
		let muted = Set(rules.compactMap { rule in
			rule["enabled"]?.bool == true && !(rule["actions"]?.stringArray.contains("notify") ?? false)
				? rule["rule_id"]?.string : nil
		})
		if muted != mutedRooms {
			mutedRooms = muted
		}
	}

	public func childSpaces(of spaceID: String) -> [String] {
		_ = spaceRevision
		return (spaces.edges[spaceID] ?? []).map(\.childID).filter { spaces.edges[$0] != nil && rooms[$0] != nil }
	}

	private func isVisibleInRoomList(_ meta: RoomMeta) -> Bool {
		if let replacement = meta.replacementRoomID, rooms[replacement]?.meta.predecessorRoomID == meta.roomID {
			return false
		}
		return switch meta.type {
		case nil, "support.feline.policy.lists.msc.v1", "m.policy", "org.matrix.msc3417.call",
			"fi.mau.msc2545.image_pack": true
		default: false
		}
	}

	private func updateEntry(_ room: RoomStore) {
		let meta = room.meta
		room.isHiddenFromList = !isVisibleInRoomList(meta)
		guard !room.isHiddenFromList else {
			entries[room.roomID] = nil
			return
		}
		let preview = preferences.bool(.roomListPreview, roomID: room.roomID)
			? room.event(rowID: meta.previewEventRowID) : nil
		let senderName = preview.map { $0.sender == userID ? "You" : room.displayName($0.sender) }
		entries[room.roomID] = RoomListEntry(
			meta: meta, preview: preview, previewSenderName: senderName, tags: room.accountData[EventType.tag]?["tags"],
			muteLowPriority: preferences.bool(.muteLowPriority)
		)
	}

	private func publishRoomList() {
		guard let publishInterval else {
			publishRoomListNow()
			return
		}
		needsPublish = true
		guard publishTask == nil else {
			return
		}
		publishTask = Task { [weak self] in
			while let self, !Task.isCancelled, needsPublish {
				needsPublish = false
				let (entries, spaces, order, previous) = (entries, spaces, roomListOrder, roomList)
				let snapshot = await Task.detached(priority: .userInitiated) {
					RoomListSnapshot(entries: entries, spaces: spaces, order: order, previous: previous)
				}.value
				guard !Task.isCancelled else {
					return
				}
				apply(snapshot)
				try? await Task.sleep(for: publishInterval)
			}
			if !Task.isCancelled {
				self?.publishTask = nil
			}
		}
	}

	func publishRoomListNow() {
		publishTask?.cancel()
		publishTask = nil
		needsPublish = false
		apply(RoomListSnapshot(entries: entries, spaces: spaces, order: roomListOrder, previous: roomList))
	}

	private var roomListOrder: RoomListOrder {
		RoomListOrder(
			alphabetical: preferences.bool(.alphabeticalOrder), pinFavorites: preferences.bool(.pinFavorites),
			pinLowPriority: preferences.bool(.pinLowPriority)
		)
	}

	private func apply(_ snapshot: RoomListSnapshot) {
		if snapshot.isChanged {
			roomList = snapshot.rooms
		}
		if snapshot.unreadCounts != unreadCounts {
			unreadCounts = snapshot.unreadCounts
		}
	}

	func rebuildRoomList() {
		rooms.values.forEach(updateEntry)
		publishRoomList()
	}

	func refreshEntry(_ room: RoomStore) {
		updateEntry(room)
		publishRoomList()
	}

	// MARK: Applying changes

	func applySync(_ sync: SyncComplete) {
		let previousRoomCount = rooms.count
		defer {
			if rooms.count != previousRoomCount || !sync.leftRooms.isEmpty || sync.clearState {
				roomsRevision += 1
			}
		}
		if sync.clearState, !rooms.isEmpty {
			clear()
		} else if sync.isCatchup {
			rooms.values.forEach { $0.collectGarbage() }
		}
		for data in sync.invitedRooms {
			guard let invite = InvitedRoom(data, ownUserID: userID) else {
				continue
			}
			invites[invite.roomID] = invite
			entries[invite.roomID] = RoomListEntry(invite: invite)
			cache(.invite, invite.roomID, .set(data))
		}

		// Global preferences affect how rooms are listed, so they have to be applied first.
		if !sync.accountData.isEmpty {
			accountData.merge(sync.accountData) { _, new in new }
		}
		for (type, content) in sync.accountData {
			cache(.accountData, type, .set(content))
			if type == EventType.preferences {
				preferences.setAccount(content)
			}
		}

		var changed: [RoomStore] = []
		for (roomID, data) in sync.rooms {
			if let room = applySync(data, roomID: roomID) {
				changed.append(room)
			}
		}
		let leftPredecessors = sync.leftRooms.compactMap { rooms[$0]?.meta.predecessorRoomID }
		for roomID in sync.leftRooms {
			rooms[roomID]?.accountData.keys.forEach { cache(.roomAccountData, "\(roomID) \($0)", .delete) }
			rooms[roomID] = nil
			invites[roomID] = nil
			entries[roomID] = nil
			cache(.room, roomID, .delete)
			cache(.invite, roomID, .delete)
		}
		if !sync.spaceEdges.isEmpty || sync.topLevelSpaces != nil {
			spaces.update(edges: sync.spaceEdges, topLevel: sync.topLevelSpaces)
			topLevelSpaces = spaces.topLevel
			spaceRevision += 1
			for (spaceID, edges) in sync.spaceEdges {
				cache(.space, spaceID, .set(.array(edges.map(\.json))))
			}
			if let topLevelSpaces = sync.topLevelSpaces {
				cacheChange(.topLevelSpaces, .set(.array(topLevelSpaces.map(JSONValue.string))))
			}
		}

		if sync.accountData[EventType.preferences] != nil {
			rebuildRoomList()
		} else {
			for room in changed {
				updateEntry(room)
				// Hide the old room after joining the replacement of a tombstoned room.
				if let predecessor = room.meta.predecessorRoomID.flatMap({ rooms[$0] }) {
					updateEntry(predecessor)
				}
			}
			leftPredecessors.compactMap { rooms[$0] }.forEach(updateEntry)
			publishRoomList()
		}
		if let serverTimestamp = sync.serverTimestamp {
			self.serverTimestamp = serverTimestamp
			cacheChange(.serverTimestamp, .set(.int(Int64(serverTimestamp))))
		}
	}

	private func applySync(_ data: SyncRoom, roomID: String) -> RoomStore? {
		let room: RoomStore
		if let existing = rooms[roomID] {
			room = existing
		} else if let meta = data.meta {
			room = RoomStore(meta: meta)
			rooms[roomID] = room
			preferences.loadRoom(roomID)
			if invites.removeValue(forKey: roomID) != nil {
				cache(.invite, roomID, .delete)
			}
		} else {
			return nil
		}
		if let content = data.accountData[EventType.preferences] {
			preferences.setAccount(content, roomID: roomID)
		}
		room.applySync(data)
		if isCachingEnabled {
			cacheChanges[.init(kind: .room, key: roomID)] = .set(Self.cacheValue(room.cacheSnapshot()))
			for (type, content) in data.accountData {
				cache(.roomAccountData, "\(roomID) \(type)", .set(content))
			}
		}
		return room
	}

	func applyState(_ event: Event) {
		guard let room = rooms[event.roomID] else {
			return
		}
		room.applyState(event)
		if event.type == EventType.member, event.stateKey == room.event(rowID: room.meta.previewEventRowID)?.sender {
			refreshEntry(room)
			if isCachingEnabled {
				cache(.room, room.roomID, .set(Self.cacheValue(room.cacheSnapshot())))
			}
		}
	}

	func applyDecrypted(_ decrypted: DecryptedEvents) {
		guard let room = rooms[decrypted.roomID] else {
			return
		}
		room.applyDecrypted(decrypted)
		if decrypted.previewEventRowID != nil || decrypted.sortingTimestamp != nil {
			refreshEntry(room)
			if isCachingEnabled {
				cache(.room, room.roomID, .set(Self.cacheValue(room.cacheSnapshot())))
			}
		}
	}

	func setAccountDataLocally(_ type: String, _ content: JSONValue) {
		accountData[type] = content
	}

	/// Drops message history from rooms that haven't been opened in a while.
	func collectGarbage(notOpenedSince cutoff: Date) {
		for room in rooms.values where room.roomID != activeRoomID && room.lastOpened < cutoff {
			room.collectGarbage()
		}
	}

	func clear() {
		if isCachingEnabled {
			for (roomID, room) in rooms {
				cache(.room, roomID, .delete)
				room.accountData.keys.forEach { cache(.roomAccountData, "\(roomID) \($0)", .delete) }
			}
			invites.keys.forEach { cache(.invite, $0, .delete) }
			spaces.edges.keys.forEach { cache(.space, $0, .delete) }
			accountData.keys.forEach { cache(.accountData, $0, .delete) }
		}
		publishTask?.cancel()
		publishTask = nil
		needsPublish = false
		rooms = [:]
		roomsRevision += 1
		unreadCounts = [:]
		invites = [:]
		entries = [:]
		roomList = []
		accountData = [:]
		topLevelSpaces = []
		spaces = SpaceGraph()
		spaceRevision += 1
		serverTimestamp = nil
		preferences.clearAccount()
	}

	// MARK: Caching

	private static func cacheValue(_ room: CachedRoom) -> JSONValue {
		["meta": room.meta, "events": room.events, "state": room.state]
	}

	private func cache(_ kind: StateCache.Key.Kind, _ key: String, _ change: StateCache.Change) {
		cacheChange(.init(kind: kind, key: key), change)
	}

	func cacheChange(_ key: StateCache.Key, _ change: StateCache.Change) {
		if isCachingEnabled {
			cacheChanges[key] = change
		}
	}

	func takeCacheChanges() -> [StateCache.Key: StateCache.Change] {
		defer { cacheChanges = [:] }
		return cacheChanges
	}

	func restoreCacheChanges(_ changes: [StateCache.Key: StateCache.Change]) {
		cacheChanges.merge(changes) { newer, _ in newer }
	}

	// MARK: Custom emoji

	/// Emoji packs that the user has enabled globally, in the user's preferred order.
	var subscribedPackKeys: [(roomID: String, stateKey: String)] {
		let content = accountData["m.image_pack.rooms"] ?? accountData["im.ponies.emote_rooms"]
		return (content?["rooms"]?.object ?? [:])
			.flatMap { roomID, packs in
				(packs.object ?? [:]).map { (roomID, $0.key, $0.value["fi.mau.msc4377.order"]?.double ?? 0) }
			}
			.sorted { ($0.2, $0.0, $0.1) < ($1.2, $1.0, $1.1) }
			.map { ($0.0, $0.1) }
	}

	public func imagePacks(in room: RoomStore) -> [ImagePack] {
		var packs = accountData["im.ponies.user_emotes"].flatMap {
			ImagePack($0, id: "user", fallbackName: "Personal emoji")
		}.map { [$0] } ?? []
		var seen: Set<String> = []
		func add(_ room: RoomStore, _ stateKey: String) {
			let id = "\(room.roomID) \(stateKey)"
			guard !seen.contains(id) else {
				return
			}
			let event = ImagePack.eventTypes.lazy.compactMap { room.stateEvent($0, stateKey) }.first
			let fallbackName = stateKey.isEmpty ? room.meta.displayName : "\(room.meta.displayName) - \(stateKey)"
			if let event, event.redactedBy == nil,
				let pack = ImagePack(event.content, id: id, fallbackName: fallbackName) {
				seen.insert(id)
				packs.append(pack)
			}
		}
		for (roomID, stateKey) in subscribedPackKeys {
			if let room = rooms[roomID] {
				add(room, stateKey)
			}
		}
		if preferences.bool(.showRoomEmojiPacks, roomID: room.roomID) {
			for type in ImagePack.eventTypes {
				room.stateKeys(type).sorted().forEach { add(room, $0) }
			}
		}
		return packs
	}

	/// The most used reactions, filled up with common ones. Custom emoji are only included if they're in an available pack.
	public func quickReactions(in room: RoomStore, count: Int) -> [Emoji] {
		let custom = Dictionary(
			imagePacks(in: room).flatMap(\.emojis).map { ($0.url, Emoji($0)) }, uniquingKeysWith: { first, _ in first }
		)
		let frequent = frequentEmoji
		let fallbacks = ["👍️", "❤️", "😂", "🎉", "😮", "😢"].filter { !frequent.contains($0) }
		let available = (frequent + fallbacks).lazy.compactMap { key in
			key.hasPrefix("mxc://") ? custom[key] : Emoji(freeform: key)
		}
		return Array(available.prefix(count))
	}

	/// Reactions and emojis the user has sent, with the most used ones first.
	public var frequentEmoji: [String] {
		(accountData["io.element.recent_emoji"]?["recent_emoji"]?.array ?? [])
			.compactMap { item -> (String, Int)? in
				guard let pair = item.array, pair.count == 2, let emoji = pair[0].string, let count = pair[1].int else {
					return nil
				}
				return (emoji, count)
			}
			.enumerated()
			.sorted { ($0.element.1, $1.offset) > ($1.element.1, $0.offset) }
			.map(\.element.0)
	}
}
