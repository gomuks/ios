import Foundation
import Observation

@MainActor @Observable
public final class StateStore {
	public private(set) var roomList: [RoomListEntry] = []
	public private(set) var invites: [String: InvitedRoom] = [:]
	public private(set) var accountData: [String: JSONValue] = [:]
	public private(set) var topLevelSpaces: [String] = []
	public private(set) var spaceRevision = 0
	public let preferences: PreferenceStore

	/// Kept in the unread filter even after the room has been read.
	public var activeRoomID: String?

	@ObservationIgnored public private(set) var rooms: [String: RoomStore] = [:]
	@ObservationIgnored var userID = ""
	@ObservationIgnored private(set) var serverTimestamp: Int?
	@ObservationIgnored private var entries: [String: RoomListEntry] = [:]
	@ObservationIgnored private var spaces = SpaceGraph()

	/// Whether changes should be collected for writing to the on-disk cache.
	@ObservationIgnored var isCachingEnabled = false
	@ObservationIgnored private var cacheChanges: [StateCache.Key: StateCache.Change] = [:]

	init(preferences: PreferenceStore) {
		self.preferences = preferences
	}

	public func room(_ roomID: String) -> RoomStore? {
		// Room list changes are the only way for rooms to appear or disappear.
		_ = roomList
		return rooms[roomID]
	}

	// MARK: Room list

	public func rooms(filter: RoomFilter, query: String = "") -> [RoomListEntry] {
		let query = query.searchable
		return roomList.filter { entry in
			(query.isEmpty || entry.searchName.contains(query)) && includes(entry, in: filter)
		}
	}

	private func includes(_ entry: RoomListEntry, in filter: RoomFilter) -> Bool {
		_ = spaceRevision
		return switch filter {
		case .all: true
		case .unread: entry.hasUnreads || entry.roomID == activeRoomID
		case .directChats: entry.dmUserID != nil
		case .orphans: entry.dmUserID == nil && !spaces.isInAnySpace(entry.roomID)
		case .space(let id): spaces.rooms(in: id).contains(entry.roomID)
		}
	}

	public func unreadCounts(_ filter: RoomFilter) -> UnreadCounts {
		roomList.reduce(into: UnreadCounts()) { counts, entry in
			if entry.hasUnreads, includes(entry, in: filter) {
				counts.add(entry)
			}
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
		let alphabetical = preferences.bool(.alphabeticalOrder)
		let pinFavorites = preferences.bool(.pinFavorites)
		let pinLowPriority = preferences.bool(.pinLowPriority)
		let sorted = entries.values.sorted { left, right in
			if pinLowPriority, left.isLowPriority != right.isLowPriority {
				return right.isLowPriority
			}
			if pinFavorites, left.favoriteOrder != right.favoriteOrder {
				return (left.favoriteOrder ?? .infinity) < (right.favoriteOrder ?? .infinity)
			}
			if alphabetical {
				let order = left.name.localizedStandardCompare(right.name)
				return order == .orderedSame ? left.roomID < right.roomID : order == .orderedAscending
			}
			return (left.sortingTimestamp, left.roomID) > (right.sortingTimestamp, right.roomID)
		}
		if sorted != roomList {
			roomList = sorted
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
		for (type, content) in sync.accountData {
			accountData[type] = content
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
		rooms = [:]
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
