import Foundation
import Network
import Observation
import OSLog

private let log = Logger(subsystem: "app.gomuks.ios", category: "client")

public enum ConnectionStatus: Sendable, Equatable {
	/// Not connected until `Client.start()` is called.
	case paused
	case connecting
	case connected
	case disconnected(error: String, nextAttempt: Date)
	/// Reconnecting won't help until the user changes something.
	case failed(error: String)
}

@MainActor @Observable
public final class Client {
	public private(set) var status = ConnectionStatus.paused
	public private(set) var state: ClientState?
	public private(set) var syncStatus: SyncStatus?
	/// True when the store is up to date with the backend.
	public private(set) var isInitialized = false
	public private(set) var cacheStatus = "Disabled"
	public let store: StateStore
	public let preferences: PreferenceStore
	public nonisolated let connection: any BackendConnection
	public nonisolated let storage: BackendStorage

	@ObservationIgnored public private(set) var imageAuthToken: String?
	@ObservationIgnored private var position = StreamPosition()
	@ObservationIgnored private var runTask: Task<Void, Never>?
	@ObservationIgnored private var maintenanceTask: Task<Void, Never>?
	@ObservationIgnored private var pathMonitor: NWPathMonitor?
	@ObservationIgnored private var lastActivity = Date.distantPast
	@ObservationIgnored private var lastAcknowledged: Int?
	@ObservationIgnored private var cache: StateCache?
	@ObservationIgnored private var cacheLoad: Task<Void, Never>?
	@ObservationIgnored private var arePacksOutdated = false
	@ObservationIgnored private var callPingTask: Task<Void, Never>?
	/// The call that this client is in. The backend leaves calls by itself if it doesn't receive pings often enough.
	@ObservationIgnored weak var activeCall: CallSession? {
		didSet { startCallPings() }
	}
	/// Called when the call in a room changes, including when others join it or stop inviting the user.
	@ObservationIgnored public var onCallChange: ((RoomStore) -> Void)?
	/// Whether the homeserver has the features that the backend needs for calls.
	public private(set) var supportsCalls = false
	@ObservationIgnored private var pendingStateRequests: [(roomID: String, type: String, stateKey: String)] = []

	public var userID: String { state?.userID ?? store.userID }

	public init(connection: BackendConnection, storage: BackendStorage) {
		self.connection = connection
		self.storage = storage
		preferences = PreferenceStore(defaults: storage.defaults)
		store = StateStore(preferences: preferences)
		store.publishInterval = .milliseconds(500)
	}

	// MARK: Lifecycle

	/// Starts or resumes the connection. Does nothing if already running.
	public func start() {
		guard runTask == nil else {
			return
		}
		status = .connecting
		// The client may be paused and started again before the cache has been loaded.
		let cacheLoad = cacheLoad ?? Task { await loadCache() }
		self.cacheLoad = cacheLoad
		runTask = Task { [weak self] in
			await cacheLoad.value
			await self?.connectLoop()
		}
		maintenanceTask = Task { [weak self] in
			while !Task.isCancelled {
				try? await Task.sleep(for: .seconds(60))
				guard !Task.isCancelled, let self else {
					return
				}
				await self.checkConnection()
				await self.flushCache()
				self.store.collectGarbage(notOpenedSince: .now.addingTimeInterval(-30 * 60))
			}
		}
		let monitor = NWPathMonitor()
		var previousInterface: NWInterface.InterfaceType?
		monitor.pathUpdateHandler = { [weak self] path in
			MainActor.assumeIsolated {
				let interface = path.availableInterfaces.first?.type
				defer { previousInterface = interface }
				if path.status == .satisfied, previousInterface != nil, interface != previousInterface {
					self?.reconnect()
				}
			}
		}
		monitor.start(queue: .main)
		pathMonitor = monitor
	}

	/// Closes the connection while keeping the state, so that it can be resumed with `start()`.
	public func pause() async {
		runTask?.cancel()
		runTask = nil
		status = .paused
		maintenanceTask?.cancel()
		maintenanceTask = nil
		pathMonitor?.cancel()
		pathMonitor = nil
		await flushCache()
	}

	public func reconnect() {
		guard runTask != nil else {
			return
		}
		runTask?.cancel()
		status = .connecting
		isInitialized = false
		runTask = Task { [weak self] in await self?.connectLoop() }
	}

	/// Clears everything stored on the device for this account.
	public func reset() async {
		await pause()
		await cacheLoad?.value
		store.clear()
		await takeCache().delete()
	}

	private func connectLoop() async {
		var failures = 0
		while !Task.isCancelled {
			status = .connecting
			isInitialized = false
			do {
				try await connection.authenticate()
				let stream = await connection.openEventStream(
					position: position, serverTimestamp: store.serverTimestamp
				)
				for try await message in stream {
					// Events that were already received must not be applied after the state has been cleared.
					try Task.checkCancellation()
					if status != .connected {
						status = .connected
					}
					failures = 0
					lastActivity = .now
					if message.requestID < 0 {
						position.lastReceivedEvent = message.requestID
					}
					if let event = message.event {
						handle(event)
					}
				}
				try Task.checkCancellation()
				throw URLError(.networkConnectionLost)
			} catch {
				guard !Task.isCancelled else {
					return
				}
				rooms(where: { !$0.typing.isEmpty }).forEach { $0.applyTyping([]) }
				if case BackendError.wrongCredentials = error {
					status = .failed(error: error.localizedDescription)
					return
				}
				failures += 1
				let backoff = min(pow(2, Double(failures - 4)), 10)
				log.error("Connection failed: \(error), reconnecting in \(backoff) seconds")
				status = .disconnected(error: error.localizedDescription, nextAttempt: .now.addingTimeInterval(backoff))
				try? await Task.sleep(for: .seconds(backoff))
			}
		}
	}

	private func rooms(where predicate: (RoomStore) -> Bool) -> [RoomStore] {
		store.rooms.values.filter(predicate)
	}

	private func checkConnection() async {
		guard status == .connected else {
			return
		}
		let isIdle = lastActivity.timeIntervalSinceNow < -60
		let current = position
		guard isIdle || (current.lastReceivedEvent != nil && current.lastReceivedEvent != lastAcknowledged) else {
			return
		}
		do {
			switch try await connection.ping(current) {
			case .ok: lastAcknowledged = current.lastReceivedEvent
			case .backendRestarted: reconnect()
			}
		} catch {
			log.error("Failed to ping backend: \(error)")
			if isIdle, status == .connected {
				reconnect()
			}
		}
	}

	private func handle(_ event: BackendEvent) {
		switch event {
		case .runID(let runID, let listenerID):
			if runID != position.runID {
				position.lastReceivedEvent = nil
			}
			position.runID = runID
			position.listenerID = listenerID
			activeCall?.streamReconnected()
		case .clientState(let newState):
			state = newState
			let changedUser = !store.userID.isEmpty && newState.userID != store.userID
			store.userID = newState.userID
			if changedUser {
				store.clear()
				position = .init()
				runTask?.cancel()
				runTask = Task { [weak self] in
					await self?.cache?.delete()
					await self?.connectLoop()
				}
			} else if !newState.userID.isEmpty {
				store.cacheChange(.userID, .set(.string(newState.userID)))
			}
		case .syncStatus(let newStatus):
			syncStatus = newStatus
		case .syncComplete(let sync):
			store.applySync(sync)
			for (roomID, room) in sync.rooms where room.rtc != nil {
				callChanged(in: roomID)
			}
			if let activeCall, sync.leftRooms.contains(activeCall.roomID) {
				activeCall.roomLeft()
			}
			if sync.isCatchup {
				// Catchups only contain the preview of each room, not other state that has changed.
				arePacksOutdated = true
			}
			if isInitialized, sync.accountData.keys.contains(where: { $0 == "im.ponies.emote_rooms" || $0 == "m.image_pack.rooms" }) {
				loadSubscribedPacks()
			}
		case .initComplete:
			store.publishRoomListNow()
			isInitialized = true
			// Left rooms aren't listed if the state was cleared when reconnecting.
			if let activeCall, store.rooms[activeCall.roomID] == nil {
				activeCall.roomLeft()
			}
			// Packs aren't cached, and their rooms may not have been synced yet when the subscriptions are received.
			loadSubscribedPacks()
			loadCommands()
			loadServerFeatures()
			Task { await flushCache() }
		case .eventsDecrypted(let decrypted):
			store.applyDecrypted(decrypted)
			if decrypted.rtc != nil {
				callChanged(in: decrypted.roomID)
			}
		case .sendComplete(let event):
			store.rooms[event.roomID]?.applySendComplete(event)
		case .typing(let roomID, let userIDs):
			store.rooms[roomID]?.applyTyping(userIDs)
		case .imageAuthToken(let token):
			imageAuthToken = token
		case .rtcKey(let key):
			activeCall?.receive(key)
		}
	}

	// MARK: Cache

	private func loadCache() async {
		guard preferences.bool(.lowBandwidth) else {
			return
		}
		let cache = StateCache(path: storage.stateCache)
		do {
			if let (userID, sync) = try await cache.load() {
				store.userID = userID
				store.applySync(sync)
				cacheStatus = "Loaded \(sync.rooms.count) rooms from cache"
			} else {
				cacheStatus = "No cached data found"
			}
			self.cache = cache
			store.isCachingEnabled = true
		} catch {
			log.error("Failed to load cache: \(error)")
			cacheStatus = "Failed: \(error.localizedDescription)"
			await cache.delete()
		}
	}

	/// Returns the cache for deleting it. Writing to it after that would create the file again.
	private func takeCache() -> StateCache {
		defer { cache = nil }
		return cache ?? StateCache(path: storage.stateCache)
	}

	private func flushCache() async {
		// Partial initial syncs must not be cached, as the next catchup would skip the missing rooms.
		guard let cache, isInitialized else {
			return
		}
		let changes = store.takeCacheChanges()
		guard !changes.isEmpty else {
			return
		}
		do {
			try await cache.write(changes)
		} catch {
			log.error("Failed to write cache: \(error)")
			store.restoreCacheChanges(changes)
		}
	}

	// MARK: Loading data

	/// Responses can have thousands of events, so they're parsed outside the main actor.
	@concurrent
	private nonisolated static func parseEvents(_ json: JSONValue?) async -> [Event] {
		json?.array?.compactMap(Event.init) ?? []
	}

	@discardableResult
	public func request(
		_ command: String, _ data: JSONValue = .object([:]), stream: StreamPosition? = nil
	) async throws -> JSONValue {
		#if DEBUG
		try DebugWriteGuard.check(command, data)
		#endif
		return try await connection.execute(command, data, stream: stream)
	}

	private func room(_ roomID: String) throws -> RoomStore {
		guard let room = store.rooms[roomID] else {
			throw BackendError.command("Room not found")
		}
		return room
	}

	/// Fetches a member event unless it's already loaded. Requests are batched automatically.
	public func requestMember(_ userID: String, in room: RoomStore) {
		guard room.stateEvent(EventType.member, userID) == nil, room.requestedMembers.insert(userID).inserted else {
			return
		}
		requestState([(room.roomID, EventType.member, userID)])
	}

	private func requestState(_ keys: [(roomID: String, type: String, stateKey: String)]) {
		let isScheduled = !pendingStateRequests.isEmpty
		pendingStateRequests.append(contentsOf: keys)
		guard !isScheduled, !pendingStateRequests.isEmpty else {
			return
		}
		Task {
			let requests = pendingStateRequests
			pendingStateRequests = []
			do {
				let response = try await request("get_specific_room_state", ["keys": .array(requests.map {
					["room_id": .string($0.roomID), "type": .string($0.type), "state_key": .string($0.stateKey)]
				})])
				for event in await Self.parseEvents(response) {
					store.applyState(event)
				}
			} catch {
				log.error("Failed to load state: \(error)")
				if requests.contains(where: { ImagePack.eventTypes.contains($0.type) }) {
					arePacksOutdated = true
				}
				for request in requests where request.type == EventType.member {
					store.rooms[request.roomID]?.requestedMembers.remove(request.stateKey)
				}
			}
		}
	}

	private func loadSubscribedPacks() {
		let reloadAll = arePacksOutdated
		arePacksOutdated = false
		requestState(store.subscribedPackKeys.flatMap { key in
			ImagePack.eventTypes.compactMap { type in
				guard let room = store.rooms[key.roomID], reloadAll || room.stateEvent(type, key.stateKey) == nil else {
					return nil
				}
				return (key.roomID, type, key.stateKey)
			}
		})
	}

	public func requestEvent(_ eventID: String, in room: RoomStore) {
		guard room.event(eventID) == nil, room.requestedEvents.insert(eventID).inserted else {
			return
		}
		Task {
			do {
				_ = try await fetchEvent(eventID, in: room)
			} catch {
				log.error("Failed to fetch event: \(error)")
			}
		}
	}

	private func fetchEvent(_ eventID: String, in room: RoomStore, unredact: Bool = false) async throws -> Event? {
		let response = try await request("get_event", [
			"room_id": .string(room.roomID), "event_id": .string(eventID), "unredact": .bool(unredact),
		])
		guard let event = Event(response) else {
			throw BackendError.invalidResponse
		}
		if let editRowID = event.lastEditRowID, room.event(rowID: editRowID) == nil,
			let edit = Event(try await request("get_event_by_rowid", ["event_rowid": .int(Int64(editRowID))])) {
			room.apply(edit)
		}
		room.apply(event, viewRedacted: unredact)
		return event
	}

	public func setViewingRedacted(_ event: Event, in room: RoomStore, _ viewing: Bool) async throws {
		if viewing, event.content.isEmptyObject {
			_ = try await fetchEvent(event.eventID, in: room, unredact: true)
			room.rebuildTimeline()
		} else {
			room.setViewingRedacted(event.eventID, viewing)
		}
	}

	public func loadRoomState(_ room: RoomStore) async throws {
		guard !room.isStateLoaded else {
			return
		}
		if let task = room.stateLoadTask {
			return try await task.value
		}
		let task = Task { try await fetchRoomState(room, includeMembers: false) }
		room.stateLoadTask = task
		defer { room.stateLoadTask = nil }
		try await task.value
	}

	public func loadMembers(_ room: RoomStore) async throws {
		if !room.hasFullMemberList {
			try await fetchRoomState(room, includeMembers: true)
		}
	}

	/// Makes the backend fetch the entire state from the homeserver again.
	public func resyncRoomState(_ room: RoomStore) async throws {
		try await fetchRoomState(room, includeMembers: true, refetch: true)
	}

	private func fetchRoomState(_ room: RoomStore, includeMembers: Bool, refetch: Bool = false) async throws {
		let response = try await request("get_room_state", [
			"room_id": .string(room.roomID),
			"include_members": .bool(includeMembers),
			"fetch_members": .bool(includeMembers && !room.meta.hasMemberList),
			"refetch": .bool(refetch),
		])
		room.applyFullState(await Self.parseEvents(response), includesMembers: includeMembers)
		if includeMembers {
			store.refreshEntry(room)
		}
	}

	public func loadMoreHistory(_ room: RoomStore) async throws {
		guard !room.isPaginating, room.hasMoreHistory else {
			return
		}
		room.isPaginating = true
		defer { room.isPaginating = false }
		// The timeline can be reset while loading, in which case the loaded page doesn't connect to it anymore.
		while try await !loadOlderPage(room) {}
	}

	/// Returns false if the timeline was reset.
	private func loadOlderPage(_ room: RoomStore) async throws -> Bool {
		let oldest = room.rows.first?.timelineRowID
		var wasReset: Bool { room.rows.first?.timelineRowID != oldest }
		do {
			let (events, related, receipts, hasMore) = try await paginate(
				room, before: oldest ?? 0, limit: room.rows.count < 100 ? 50 : 100
			)
			guard !wasReset else {
				return false
			}
			room.hasMoreHistory = hasMore
			room.applyPagination(events: events, related: related, receipts: receipts)
			return true
		} catch {
			// The backend cancels pagination when it resets the timeline, but the error can arrive before the new timeline.
			for _ in 0..<20 where !wasReset {
				try await Task.sleep(for: .milliseconds(100))
			}
			guard wasReset else {
				throw error
			}
			return false
		}
	}

	/// Makes the backend forget the timeline of the room and load it from the homeserver again.
	public func resetTimeline(_ room: RoomStore) async throws {
		guard !room.isPaginating else {
			throw BackendError.command("Messages are already being loaded")
		}
		room.isPaginating = true
		defer { room.isPaginating = false }
		let oldRows = room.rows
		let (events, related, receipts, hasMore) = try await paginate(room, before: 0, limit: 50, reset: true)
		room.hasMoreHistory = hasMore
		room.resetTimeline(replacing: oldRows, events: events, related: related, receipts: receipts)
	}

	private func paginate(
		_ room: RoomStore, before rowID: TimelineRowID, limit: Int, reset: Bool = false
	) async throws -> (events: [Event], related: [Event], receipts: [String: [Receipt]], hasMore: Bool) {
		let response = try await request("paginate", [
			"room_id": .string(room.roomID), "max_timeline_id": .int(Int64(rowID)), "limit": .int(Int64(limit)),
			"reset": .bool(reset),
		])
		return (
			await Self.parseEvents(response["events"]), await Self.parseEvents(response["related_events"]),
			Receipt.parseMap(response["receipts"]), response["has_more"]?.bool ?? false
		)
	}

	/// Loads the messages around an event. Returns nil if the event is in the live timeline.
	public func loadContext(of eventID: String, in room: RoomStore) async throws -> DetachedTimeline? {
		try await loadHistory(room, maxPages: 1) { !room.timeline.isEmpty }
		guard !room.timeline.contains(where: { $0.eventID == eventID }) else {
			return nil
		}
		let response = try await request("get_event_context", [
			"room_id": .string(room.roomID), "event_id": .string(eventID), "limit": 50,
		])
		guard let target = response["event"].flatMap(Event.init) else {
			throw BackendError.invalidResponse
		}
		let before = await Self.parseEvents(response["before"])
		let after = await Self.parseEvents(response["after"])
		let events = before.reversed() + [target] + after
		room.applyDetached(events: events, related: await Self.parseEvents(response["related_events"]))
		return DetachedTimeline(
			rowIDs: events.map(\.rowID), olderToken: response["start"]?.nonEmptyString,
			newerToken: response["end"]?.nonEmptyString
		)
	}

	public func loadOlder(_ detached: DetachedTimeline, in room: RoomStore) async throws {
		guard let token = detached.olderToken, !detached.isLoadingOlder else {
			return
		}
		detached.isLoadingOlder = true
		defer { detached.isLoadingOlder = false }
		let page = try await loadDetachedPage(room, since: token, direction: "b")
		detached.prepend(page.rowIDs.reversed())
		detached.olderToken = page.rowIDs.isEmpty ? nil : page.nextBatch
	}

	/// Loads newer messages, or switches back to the live timeline if there aren't any.
	public func loadNewer(_ detached: DetachedTimeline, in room: RoomStore) async throws {
		guard !detached.isLoadingNewer else {
			return
		}
		detached.isLoadingNewer = true
		defer { detached.isLoadingNewer = false }
		if let token = detached.newerToken {
			let page = try await loadDetachedPage(room, since: token, direction: "f")
			detached.append(page.rowIDs)
			detached.newerToken = page.rowIDs.isEmpty ? nil : page.nextBatch
		}
		guard detached.newerToken == nil else {
			return
		}
		// The messages on the screen have to exist in the live timeline for the scroll position to be kept.
		let oldestVisible = detached.rowIDs.suffix(40).first
		try await loadHistory(room, maxPages: 3) { room.rows.contains { $0.eventRowID == oldestVisible } }
		if room.detached === detached {
			room.detached = nil
		}
	}

	private func loadDetachedPage(
		_ room: RoomStore, since: String, direction: String
	) async throws -> (rowIDs: [EventRowID], nextBatch: String?) {
		let response = try await request("paginate_manual", [
			"room_id": .string(room.roomID), "since": .string(since), "direction": .string(direction), "limit": 50,
		])
		let events = await Self.parseEvents(response["events"])
		room.applyDetached(events: events, related: await Self.parseEvents(response["related_events"]))
		return (events.map(\.rowID), response["next_batch"]?.nonEmptyString)
	}

	private func loadHistory(_ room: RoomStore, maxPages: Int, until isDone: () -> Bool) async throws {
		var pages = 0
		while !isDone(), room.hasMoreHistory, pages < maxPages {
			if room.isPaginating {
				try await Task.sleep(for: .milliseconds(100))
			} else {
				pages += 1
				try await loadMoreHistory(room)
			}
		}
	}

	/// Loads messages that caused a notification from newest to oldest.
	public func loadNotifications(
		_ type: UnreadType, in room: RoomStore?, before timestamp: Int? = nil
	) async throws -> (events: [Event], nextTimestamp: Int?) {
		let limit = 50
		var params: [String: JSONValue] = [
			"max_timestamp": .int(Int64(timestamp ?? Int(Date.now.timeIntervalSince1970 * 1000))),
			"type": .int(Int64(type.rawValue)), "limit": .int(Int64(limit)),
		]
		params["room_id"] = (room?.roomID).map(JSONValue.string)
		let response = try await request("get_mentions", .object(params))
		let events = await Self.parseEvents(response["events"])
		for event in await Self.parseEvents(response["related_events"]) + events {
			store.rooms[event.roomID]?.applyIfMissing(event)
			store.rooms[event.roomID]?.touch()
		}
		return (
			events.filter { store.rooms[$0.roomID] != nil },
			events.count < limit ? nil : events.last.map { $0.timestamp - 1 }
		)
	}

	/// Loads the messages in a thread from oldest to newest.
	public func loadThread(_ rootID: String, in room: RoomStore, since: String = "") async throws -> (
		events: [String], nextBatch: String?
	) {
		let response = try await request("paginate_manual", [
			"room_id": .string(room.roomID), "since": .string(since), "direction": "b", "limit": 50,
			"thread_root": .string(rootID),
		])
		let events = await Self.parseEvents(response["events"])
		for event in await Self.parseEvents(response["related_events"]) + events {
			room.applyIfMissing(event)
		}
		return (events.reversed().map(\.eventID), response["next_batch"]?.nonEmptyString)
	}

	public func searchMessages(
		_ term: String, in room: RoomStore, isLocal: Bool, isSortedByTime: Bool, nextBatch: String? = nil
	) async throws -> (events: [String], nextBatch: String?) {
		var params: [String: JSONValue] = [
			"search_term": .string(term), "limit": 50, "room_ids": [.string(room.roomID)],
			"sort_by_time": .bool(isSortedByTime),
		]
		params["next_batch"] = nextBatch.map(JSONValue.string)
		let response = try await request(isLocal ? "search_local" : "search_server", .object(params))
		let events = await Self.parseEvents(response["events"])
		for event in await Self.parseEvents(response["related_events"]) + events {
			room.applyIfMissing(event)
		}
		return (events.map(\.eventID), response["next_batch"]?.nonEmptyString)
	}

	public func getEditHistory(_ event: Event, in room: RoomStore) async throws -> [EventRevision] {
		let edits = try await relatedEvents(to: event, in: room, relation: "m.replace")
		return await EventRevision.history(of: event, edits: edits)
	}

	public func getReactions(to event: Event, in room: RoomStore) async throws -> [ReactionGroup] {
		ReactionGroup.groups(of: try await relatedEvents(to: event, in: room, relation: "m.annotation"))
	}

	public func relatedEvents(to event: Event, in room: RoomStore, relation: String) async throws -> [Event] {
		let response = try await request("get_related_events", [
			"room_id": .string(room.roomID), "event_id": .string(event.eventID), "relation_type": .string(relation),
		])
		return await Self.parseEvents(response).sorted { $0.timestamp < $1.timestamp }
	}

	private func loadCommands() {
		Task {
			do {
				let definitions = try await request("get_command_definitions").array ?? []
				store.commands = definitions.compactMap { BotCommand($0, source: BotCommand.gomuksSource) }
			} catch {
				log.error("Failed to load command definitions: \(error)")
			}
		}
	}

	private func loadServerFeatures() {
		Task {
			do {
				supportsCalls = ServerVersions(try await request("get_versions")).supportsCalls
			} catch {
				log.error("Failed to load server versions: \(error)")
			}
		}
	}

	// MARK: Sending

	public func sendMessage(
		_ text: String, in room: RoomStore, baseContent: JSONValue? = nil, replyTo: ReplyTarget? = nil,
		editing: Event? = nil, threadRoot: String? = nil, lastThreadEvent: String? = nil, urlPreviews: [JSONValue] = [],
		extra: [String: JSONValue] = [:], mentioning: String? = nil, mentionsRoom: Bool = true,
		placeholder: Event? = nil
	) async throws {
		defer {
			if let placeholder {
				room.removePlaceholder(placeholder.rowID)
			}
		}
		let relation: [String: JSONValue]
		if let editing {
			relation = ["rel_type": "m.replace", "event_id": .string(editing.eventID)]
		} else {
			relation = Self.relation(replyTo: replyTo, threadRoot: threadRoot, lastThreadEvent: lastThreadEvent)
		}
		let mentionedUser = mentioning ?? (editing == nil ? replyTo?.mentionedUser(inThread: threadRoot) : nil)
		var params: [String: JSONValue] = [
			"room_id": .string(room.roomID),
			"text": .string(text),
			"mentions": [
				"user_ids": .array(mentionedUser.map { [.string($0)] } ?? []),
				"room": .bool(mentionsRoom && text.contains("@room")),
			],
		]
		if !relation.isEmpty {
			params["relates_to"] = .object(relation)
		}
		params["base_content"] = baseContent
		if !urlPreviews.isEmpty {
			params["url_previews"] = .array(urlPreviews)
		}
		var extra = extra
		// The backend drops fields it doesn't know from the base content.
		for key in SpoilerKey.all {
			extra[key] = extra[key] ?? baseContent?[key]
		}
		if !preferences.bool(.hideFingerprint, roomID: room.roomID) {
			extra["app.gomuks"] = "ios"
		}
		if !extra.isEmpty {
			params["extra"] = .object(extra)
		}
		let response = try await request("send_message", .object(params))
		if let event = Event(response) {
			room.applyOutgoing(event, replacing: placeholder?.rowID)
		}
	}

	private static func relation(
		replyTo: ReplyTarget?, threadRoot: String?, lastThreadEvent: String?
	) -> [String: JSONValue] {
		var relation: [String: JSONValue] = [:]
		if let threadRoot {
			relation = [
				"rel_type": "m.thread", "event_id": .string(threadRoot), "is_falling_back": true,
				"m.in_reply_to": ["event_id": .string(lastThreadEvent ?? threadRoot)],
			]
		}
		if let replyTo {
			relation["m.in_reply_to"] = ["event_id": .string(replyTo.event.eventID)]
			if threadRoot != nil {
				relation["is_falling_back"] = false
			} else if let root = replyTo.event.threadRoot {
				relation["rel_type"] = "m.thread"
				relation["event_id"] = .string(root)
				relation["is_falling_back"] = true
			}
		}
		return relation
	}

	/// Shows a message in the timeline until `sendMessage` replaces it with the event created by the backend.
	///
	/// Returns nil if the backend would handle the text as a command.
	public func addPlaceholder(
		_ text: String, in room: RoomStore, baseContent: JSONValue? = nil, replyTo: ReplyTarget? = nil,
		threadRoot: String? = nil, lastThreadEvent: String? = nil
	) -> Event? {
		guard !text.hasPrefix("/") else {
			return nil
		}
		let text = text.trimmingCharacters(in: .whitespacesAndNewlines)
		var content = baseContent ?? ["msgtype": "m.text"]
		if !text.isEmpty {
			content = content.setting("body", .string(text))
		}
		let relation = Self.relation(replyTo: replyTo, threadRoot: threadRoot, lastThreadEvent: lastThreadEvent)
		if !relation.isEmpty {
			content = content.setting("m.relates_to", .object(relation))
		}
		return room.addPlaceholder(content, sender: userID)
	}

	/// Sends a message to a room that doesn't have to be loaded. Used outside of the normal app interface.
	public func sendMessage(_ text: String, baseContent: JSONValue? = nil, toRoom roomID: String) async throws {
		var params: [String: JSONValue] = ["room_id": .string(roomID), "text": .string(text)]
		params["base_content"] = baseContent
		try await request("send_message", .object(params))
	}

	public func sendCommand(
		_ invocation: CommandInvocation, in room: RoomStore, attachment: JSONValue? = nil, replyTo: ReplyTarget? = nil,
		threadRoot: String? = nil, lastThreadEvent: String? = nil
	) async throws {
		let command = invocation.command
		guard command.isInternal || !preferences.bool(.hideFingerprint, roomID: room.roomID) else {
			throw BackendError.command("Bot commands are disabled when the hide fingerprint option is enabled")
		}
		let content = (attachment ?? ["msgtype": "m.text"]).merging([
			"body": .string(invocation.text),
			"org.matrix.msc4391.command": [
				"command": .string(command.name), "arguments": .object(invocation.arguments),
			],
		])
		try await sendMessage(
			"", in: room, baseContent: content, replyTo: replyTo, threadRoot: threadRoot, lastThreadEvent: lastThreadEvent,
			mentioning: command.source
		)
	}

	public func sendLocation(
		_ location: GeoLocation, description: String, in room: RoomStore, replyTo: ReplyTarget? = nil, editing: Event? = nil,
		threadRoot: String? = nil, lastThreadEvent: String? = nil
	) async throws {
		let uri = JSONValue.string(location.uri)
		try await sendMessage(
			"", in: room,
			baseContent: [
				"msgtype": "m.location", "body": .string(description.isEmpty ? "Location" : description), "geo_uri": uri,
			],
			replyTo: replyTo, editing: editing, threadRoot: threadRoot, lastThreadEvent: lastThreadEvent,
			extra: [
				"org.matrix.msc3488.asset": ["type": "m.pin"],
				"org.matrix.msc3488.location": ["uri": uri, "description": .string(description)],
			]
		)
	}

	// MARK: Polls

	public func loadPollResponses(_ poll: Event, in room: RoomStore) async throws {
		room.setPollResponses(try await relatedEvents(to: poll, in: room, relation: "m.reference"), for: poll.eventID)
	}

	public func vote(_ answers: [String], in poll: Event, room: RoomStore) async throws {
		try await sendEvent(Poll.responseType, [
			"m.relates_to": ["rel_type": "m.reference", "event_id": .string(poll.eventID)],
			Poll.responseType: ["answers": .array(answers.map(JSONValue.string))],
		], in: room)
	}

	public func closePoll(_ poll: Event, in room: RoomStore) async throws {
		try await sendEvent(Poll.endType, [
			"m.relates_to": ["rel_type": "m.reference", "event_id": .string(poll.eventID)],
			Poll.endType: .object([:]),
			"org.matrix.msc1767.text": "Poll closed",
		], in: room)
	}

	public func sendEvent(_ type: String, _ content: JSONValue, in room: RoomStore) async throws {
		let response = try await request("send_event", [
			"room_id": .string(room.roomID), "type": .string(type), "content": content,
			"disable_encryption": false, "synchronous": false,
		])
		if let event = Event(response) {
			room.applyOutgoing(event)
		}
	}

	/// Sends a reaction, or removes it if the user has already reacted with the same key.
	public func toggleReaction(_ key: String, shortcode: String? = nil, to event: Event, in room: RoomStore) async throws {
		let latest = room.event(event.eventID) ?? event
		if let existing = latest.ownReactions[key]?.first {
			return try await redact(existing, in: room, reason: "")
		}
		var content: JSONValue = ["m.relates_to": [
			"rel_type": "m.annotation", "event_id": .string(event.eventID), "key": .string(key),
		]]
		if key.hasPrefix("mxc://"), let shortcode {
			content = content.setting("com.beeper.reaction.shortcode", .string(":\(shortcode):"))
		}
		try await sendEvent(EventType.reaction, content, in: room)
		try? await countEmojiUse(key)
	}

	private func countEmojiUse(_ emoji: String) async throws {
		let type = "io.element.recent_emoji"
		var recent = store.accountData[type]?["recent_emoji"]?.array ?? []
		var count: Int64 = 1
		if let index = recent.firstIndex(where: { $0.array?.first?.string == emoji }) {
			count += Int64(recent.remove(at: index).array?.last?.int ?? 0)
		}
		recent.insert([.string(emoji), .int(count)], at: 0)
		let content = (store.accountData[type] ?? .object([:])).setting("recent_emoji", .array(Array(recent.prefix(100))))
		store.setAccountDataLocally(type, content)
		try await setAccountData(type, content)
	}

	public func redact(_ eventID: String, in room: RoomStore, reason: String) async throws {
		try await request("redact_event", [
			"room_id": .string(room.roomID), "event_id": .string(eventID), "reason": .string(reason),
		])
	}

	public func report(_ event: Event, in room: RoomStore, reason: String) async throws {
		try await request("report_event", [
			"room_id": .string(room.roomID), "event_id": .string(event.eventID), "reason": .string(reason),
		])
	}

	public func resend(_ event: Event, in room: RoomStore) async throws {
		guard let transactionID = event.transactionID else {
			return
		}
		let response = try await request("resend_event", ["transaction_id": .string(transactionID)])
		if let event = Event(response) {
			room.apply(event, pending: true)
			room.rebuildTimeline()
		}
	}

	public func discardFailed(_ event: Event, in room: RoomStore) {
		room.removeFailedEvent(event.rowID)
	}

	public func requestSession(for event: Event, in room: RoomStore) async throws {
		try await request("rerequest_session", [
			"room_id": .string(room.roomID), "session_id": event.content["session_id"] ?? "",
			"sender": .string(event.sender),
		])
	}

	public func setTyping(_ isTyping: Bool, in room: RoomStore) async throws {
		guard preferences.bool(.sendTypingNotifications, roomID: room.roomID) else {
			return
		}
		try await request("set_typing", ["room_id": .string(room.roomID), "timeout": isTyping ? 10_000 : 0])
	}

	/// Sends a read receipt for the newest event if it hasn't been read yet.
	public func markRead(_ room: RoomStore, force: Bool = false) async throws {
		let newest = room.timeline.last { !$0.isPending } ?? room.event(rowID: room.meta.previewEventRowID)
		guard let newest, !newest.isLocalEcho else {
			return
		}
		guard force || room.meta.markedUnread
			|| (room.readUpToRow < newest.timelineRowID && newest.sender != userID) else {
			return
		}
		room.readUpToRow = newest.timelineRowID
		room.setMarkedUnread(false)
		let isPublic = preferences.bool(.sendReadReceipts, roomID: room.roomID)
		do {
			try await request("mark_read", [
				"room_id": .string(room.roomID), "event_id": .string(newest.eventID),
				"receipt_type": isPublic ? "m.read" : "m.read.private",
			])
		} catch {
			room.readUpToRow = -1
			throw error
		}
	}

	// MARK: Push notifications

	private static let pushGateway = "push.gomuks.app"

	/// Registers this device for push notifications. Must be repeated before the registration expires after 30 days.
	///
	/// The VoIP token is used for calls that should ring.
	public func registerPush(
		_ identity: PushIdentity, token: Data, voipToken: Data?, appID: String, isSandbox: Bool
	) async throws {
		func hex(_ token: Data) -> JSONValue {
			.string(token.map { String(format: "%02x", $0) }.joined())
		}
		let data: JSONValue = [
			"token": hex(token), "gateway": .string(Self.pushGateway), "app_id": .string(appID),
			"sandbox": .bool(isSandbox),
		]
		try await request("register_push", [
			"device_id": .string(identity.deviceID.uuidString),
			"type": "apns",
			"data": data.setting("voip_token", voipToken.map(hex)),
			"encryption": ["key": .string(identity.key.base64EncodedString())],
			"expiration": .int(Int64(Date.now.addingTimeInterval(30 * 24 * 60 * 60).timeIntervalSince1970)),
		])
	}

	public func unregisterPush(_ identity: PushIdentity) async throws {
		try await request("register_push", [
			"device_id": .string(identity.deviceID.uuidString),
			"type": "apns",
			"data": .object([:]),
			"encryption": .object([:]),
			"expiration": .int(Int64(Date.now.timeIntervalSince1970)),
		])
	}

	// Notification actions can be used without opening the app, so these must work before anything has been synced.

	public func reply(to notification: MessageNotification, text: String) async throws {
		try await sendMessage(text, toRoom: notification.roomID)
	}

	public func markRead(_ notification: MessageNotification) async throws {
		preferences.loadRoom(notification.roomID)
		let isPublic = preferences.bool(.sendReadReceipts, roomID: notification.roomID)
		try await request("mark_read", [
			"room_id": .string(notification.roomID), "event_id": .string(notification.eventID),
			"receipt_type": isPublic ? "m.read" : "m.read.private",
		])
	}

	// MARK: Rooms

	public func setAccountData(_ type: String, _ content: JSONValue, roomID: String? = nil) async throws {
		var params: [String: JSONValue] = ["type": .string(type), "content": content]
		params["room_id"] = roomID.map(JSONValue.string)
		try await request("set_account_data", .object(params))
	}

	public func markUnread(_ room: RoomStore) async throws {
		try await setAccountData("m.marked_unread", ["unread": true], roomID: room.roomID)
	}

	public func setTag(_ tag: String, _ isTagged: Bool, on room: RoomStore) async throws {
		let tags = (room.accountData[EventType.tag]?["tags"] ?? .object([:])).setting(tag, isTagged ? .object([:]) : nil)
		try await setAccountData(EventType.tag, ["tags": tags], roomID: room.roomID)
	}

	public func isMuted(_ roomID: String) -> Bool {
		store.mutedRooms.contains(roomID)
	}

	public func setMuted(_ roomID: String, _ muted: Bool) async throws {
		try await request("mute_room", ["room_id": .string(roomID), "muted": .bool(muted)])
	}

	public func joinRoom(_ roomIDOrAlias: String, via: [String] = [], isInvite: Bool = false) async throws -> String {
		let response = try await request("join_room", [
			"room_id_or_alias": .string(roomIDOrAlias), "via": .array(via.map(JSONValue.string)),
			"from_invite": .bool(isInvite),
		])
		return response["room_id"]?.string ?? roomIDOrAlias
	}

	public func knockRoom(_ roomIDOrAlias: String, via: [String], reason: String) async throws {
		try await request("knock_room", [
			"room_id_or_alias": .string(roomIDOrAlias), "via": .array(via.map(JSONValue.string)), "reason": .string(reason),
		])
	}

	public func leaveRoom(_ roomID: String) async throws {
		try await request("leave_room", ["room_id": .string(roomID)])
	}

	public func resolveAlias(_ alias: String) async throws -> (roomID: String, servers: [String]) {
		let response = try await request("resolve_alias", ["alias": .string(alias)])
		guard let roomID = response["room_id"]?.string else {
			throw BackendError.invalidResponse
		}
		return (roomID, response["servers"]?.stringArray ?? [])
	}

	public func getRoomSummary(_ roomIDOrAlias: String, via: [String]) async throws -> JSONValue {
		try await request("get_room_summary", [
			"room_id_or_alias": .string(roomIDOrAlias), "via": .array(via.map(JSONValue.string)),
		])
	}

	public func setState(_ type: String, stateKey: String = "", _ content: JSONValue, in room: RoomStore) async throws {
		try await request("set_state", [
			"room_id": .string(room.roomID), "type": .string(type), "state_key": .string(stateKey), "content": content,
		])
	}

	/// Sends a draft if the current content is still what it's supposed to replace, which is nil for new events.
	///
	/// Matrix doesn't have conditional writes, so changes that reach the backend after the check are still overwritten.
	public func save(
		_ draft: EventDraft, to destination: EventDraft.Destination, replacing expected: JSONValue?
	) async throws {
		let content = try draft.parsedContent()
		let current: JSONValue?
		switch destination {
		case .state(let room):
			current = try await fetchStateEvent(draft.type, draft.stateKey, in: room)?.content
		case .accountData:
			// There's no command for fetching account data, but all changes to it are synced.
			guard status == .connected, isInitialized else {
				throw BackendError.command("Can't check for newer changes without being connected. Try again later.")
			}
			current = store.content(of: draft, in: destination)
		}
		guard current == expected else {
			throw EventDraft.ConflictError(current: current)
		}
		switch destination {
		case .state(let room):
			try await setState(draft.type, stateKey: draft.stateKey, content, in: room)
		case .accountData(let room):
			try await setAccountData(draft.type, content, roomID: room?.roomID)
		}
	}

	/// Gets the current state event from the backend, as the store may be outdated or not have members.
	func fetchStateEvent(_ type: String, _ stateKey: String, in room: RoomStore) async throws -> Event? {
		let known = room.stateEvent(type, stateKey)
		let response = try await request("get_specific_room_state", ["keys": [
			["room_id": .string(room.roomID), "type": .string(type), "state_key": .string(stateKey)],
		]])
		guard let events = response.array else {
			throw BackendError.invalidResponse
		}
		if let json = events.first {
			guard let event = Event(json) else {
				throw BackendError.invalidResponse
			}
			let isUnchanged = event.rowID == known?.rowID && event.content == known?.content
			// A newer event may have been synced while waiting for the response.
			if !isUnchanged, room.stateEvent(type, stateKey)?.rowID == known?.rowID {
				store.applyState(event)
			}
		} else if type == EventType.member, !room.meta.hasMemberList {
			// The backend may not know about the member either before it has fetched the full list.
			try await loadMembers(room)
		}
		return room.stateEvent(type, stateKey)
	}

	public func setPinned(_ eventID: String, _ pinned: Bool, in room: RoomStore) async throws {
		var events = room.pinnedEvents
		guard events.contains(eventID) != pinned else {
			return
		}
		if pinned {
			events.append(eventID)
		} else {
			events.removeAll { $0 == eventID }
		}
		try await setState(EventType.pinnedEvents, ["pinned": .array(events.map(JSONValue.string))], in: room)
	}

	public func setPreference(
		_ preference: Preference, _ value: JSONValue?, at level: PreferenceLevel, roomID: String? = nil
	) async throws {
		if level.isLocal {
			preferences.setLocal(preference, value, roomID: roomID)
			store.rebuildRoomList()
			if preference == .lowBandwidth, !preferences.bool(.lowBandwidth) {
				await deleteCache()
			}
			return
		}
		let updated = preferences.content(at: level, roomID: roomID).setting(preference.rawValue, value)
		try await setAccountData(EventType.preferences, updated, roomID: level.isRoom ? roomID : nil)
	}

	/// Forgets the on-disk room list cache. It's recreated on the next launch unless low bandwidth mode is disabled.
	public func deleteCache() async {
		store.isCachingEnabled = false
		await takeCache().delete()
		cacheStatus = "Deleted"
	}

	// MARK: Users

	public func getProfile(_ userID: String) async throws -> UserProfile {
		UserProfile(try await request("get_profile", ["user_id": .string(userID)]))
	}

	public func setProfileField(_ field: String, _ value: JSONValue?) async throws {
		var params: [String: JSONValue] = ["field": .string(field)]
		params["value"] = value
		try await request("set_profile_field", .object(params))
	}

	public func getEncryptionInfo(_ userID: String) async throws -> EncryptionInfo {
		EncryptionInfo(try await request("get_profile_encryption_info", ["user_id": .string(userID)]))
	}

	public func trackDevices(_ userID: String) async throws -> EncryptionInfo {
		EncryptionInfo(try await request("track_user_devices", ["user_id": .string(userID)]))
	}

	public func trustMasterKey(_ userID: String, _ masterKey: String) async throws -> EncryptionInfo {
		EncryptionInfo(try await request("reset_master_key_tofu", [
			"user_id": .string(userID), "master_key": .string(masterKey),
		]))
	}

	/// Returns shared rooms that are visible in the room list and the number of rooms that aren't.
	public func getMutualRooms(_ userID: String) async throws -> (rooms: [RoomStore], otherCount: Int) {
		let response = try await request("get_mutual_rooms", ["user_id": .string(userID)])
		let joined = response["joined"]?.stringArray ?? []
		let visible = joined.compactMap { store.rooms[$0] }.filter { !$0.isHiddenFromList }
		return (visible, max(0, (response["count"]?.int ?? 0) - joined.count))
	}

	public enum MembershipAction: String, Sendable {
		case invite, kick, ban, unban
	}

	public func setMembership(
		_ userID: String, _ action: MembershipAction, in room: RoomStore, reason: String, redactEvents: Bool = false
	) async throws {
		try await request("set_membership", [
			"room_id": .string(room.roomID), "user_id": .string(userID), "action": .string(action.rawValue),
			"reason": .string(reason), "msc4293_redact_events": .bool(redactEvents),
		])
	}

	public func setPowerLevel(_ userID: String, _ level: Int, in room: RoomStore) async throws {
		try await setState(
			EventType.powerLevels, room.powerLevels.settingLevel(of: userID, to: level), in: room
		)
	}

	public func isIgnored(_ userID: String) -> Bool {
		store.accountData["m.ignored_user_list"]?["ignored_users"]?[userID] != nil
	}

	public func setIgnored(_ userID: String, _ ignored: Bool) async throws {
		let type = "m.ignored_user_list"
		let content = store.accountData[type] ?? .object([:])
		let users = (content["ignored_users"] ?? .object([:])).setting(userID, ignored ? .object([:]) : nil)
		try await setAccountData(type, content.setting("ignored_users", users))
	}

	/// The ID of the most recently active direct chat with the user.
	public func existingDM(with userID: String) -> String? {
		store.roomList.filter { $0.dmUserID == userID && !$0.isInvite }
			.max { $0.sortingTimestamp < $1.sortingTimestamp }?.roomID
	}

	/// Creates a new direct chat, which is encrypted if the other user has any devices that support it.
	public func createDM(with userID: String) async throws -> String {
		var initialState: JSONValue = .array([])
		if let info = try? await trackDevices(userID), !info.devices.isEmpty {
			initialState = [["type": "m.room.encryption", "content": ["algorithm": "m.megolm.v1.aes-sha2"]]]
		}
		return try await createRoom([
			"is_direct": true, "preset": "trusted_private_chat", "invite": [.string(userID)],
			"initial_state": initialState,
		])
	}

	public func createRoom(_ draft: RoomDraft) async throws -> String {
		try await createRoom(draft.request(derivedRoomID: calculateRoomID(draft)))
	}

	/// Returns nil if the room ID can't be known before creating the room.
	public func calculateRoomID(_ draft: RoomDraft) async throws -> String? {
		guard let parameters = try draft.roomIDCalculation() else {
			return nil
		}
		return try await request("calculate_room_id", parameters).string
	}

	private func createRoom(_ parameters: JSONValue) async throws -> String {
		let response = try await request("create_room", parameters)
		guard let roomID = response["room_id"]?.string else {
			throw BackendError.invalidResponse
		}
		// The room only becomes usable after it has been received through sync.
		for _ in 0..<50 where store.rooms[roomID] == nil {
			try await Task.sleep(for: .milliseconds(200))
		}
		return roomID
	}

	// MARK: Calls

	private func callChanged(in roomID: String) {
		guard let room = store.rooms[roomID] else {
			return
		}
		if let activeCall, activeCall.roomID == roomID {
			activeCall.update(room.rtc)
		}
		onCallChange?(room)
	}

	private func startCallPings() {
		callPingTask?.cancel()
		guard activeCall != nil else {
			return
		}
		callPingTask = Task { [weak self] in
			var failures = 0
			while !Task.isCancelled {
				try? await Task.sleep(for: .seconds(10))
				guard !Task.isCancelled, let self, activeCall != nil else {
					return
				}
				guard status == .connected else {
					continue
				}
				let current = position
				do {
					let result = try await connection.ping(current)
					failures = 0
					if result == .backendRestarted, position.listenerID == current.listenerID {
						reconnect()
					}
				} catch {
					failures += 1
					log.error("Failed to ping backend during call: \(error)")
					if failures >= 2, position.listenerID == current.listenerID {
						failures = 0
						reconnect()
					}
				}
			}
		}
	}

	/// The position of the current event stream, which must be open for joining calls.
	private func openStream() async throws -> StreamPosition {
		for _ in 0..<200 {
			switch status {
			case .connected where position.listenerID != nil: return position
			case .failed(let error): throw BackendError.command(error)
			default: try await Task.sleep(for: .milliseconds(100))
			}
		}
		throw URLError(.timedOut)
	}

	func joinCall(in roomID: String, video: Bool) async throws -> RTCJoinResponse {
		let response = try await request(
			"rtc_join", ["room_id": .string(roomID), "video": .bool(video)], stream: try await openStream()
		)
		guard let joined = RTCJoinResponse(response) else {
			throw BackendError.invalidResponse
		}
		return joined
	}

	/// Moves the call to the current event stream and returns the latest keys of all members.
	func resumeCall(_ memberID: String) async throws -> [RTCKey] {
		let response = try await request(
			"rtc_resume", ["member_id": .string(memberID)], stream: try await openStream()
		)
		return response["keys"]?.array?.compactMap(RTCKey.init) ?? []
	}

	func leaveCall(_ memberID: String) async throws {
		try await request("rtc_leave", ["member_id": .string(memberID)])
	}

	func setCallVideo(_ memberID: String, _ video: Bool) async throws {
		try await request("rtc_set_video", ["member_id": .string(memberID), "video": .bool(video)])
	}

	func subscribeToCall(in roomID: String, transport: RTCTransport) async throws -> String {
		let response = try await request("rtc_subscribe", ["room_id": .string(roomID), "transport": transport.json])
		guard let token = response["jwt"]?.nonEmptyString else {
			throw BackendError.invalidResponse
		}
		return token
	}

	/// Works before anything has been synced, as calls can be declined without opening the app.
	public func declineCall(in roomID: String, invite eventID: String) async throws {
		try await request("rtc_decline", ["room_id": .string(roomID), "event_id": .string(eventID)])
	}

	/// Whether the user can join the call in a room, or start one if there isn't one.
	public func canCall(in room: RoomStore) -> Bool {
		guard supportsCalls, !room.meta.isTombstoned else {
			return false
		}
		return room.rtc?.isSlotOpen == true
			|| room.powerLevels.level(of: userID) >= room.powerLevels.level(forEvent: EventType.callSlot, state: true)
	}

	// MARK: Media

	public func playableMediaURL(_ uri: ContentURI, isEncrypted: Bool) -> URL {
		connection.playableURL(uri, isEncrypted: isEncrypted, authToken: imageAuthToken)
	}

	public func getURLPreview(_ url: String, encrypt: Bool) async throws -> JSONValue {
		try await connection.urlPreview(url, encrypt: encrypt)
	}
}

#if DEBUG
/// Prevents accidental changes when testing against a real account.
///
/// If the `GOMUKS_WRITE_ROOM` environment variable is set, all commands that change something
/// are blocked unless they target that room.
enum DebugWriteGuard {
	private static let allowedRoom = ProcessInfo.processInfo.environment["GOMUKS_WRITE_ROOM"]
	private static let readOnlyCommands: Set<String> = [
		"paginate", "paginate_manual", "resolve_alias", "track_user_devices", "search_local", "search_server",
		"calculate_room_id",
		// These only affect a call that was joined using rtc_join, which has a room ID.
		"rtc_leave", "rtc_resume", "rtc_set_video",
	]

	static func check(_ command: String, _ data: JSONValue) throws {
		let isReadOnly = (command.hasPrefix("get_") || readOnlyCommands.contains(command)) && data["reset"] != true
		guard let allowedRoom, !isReadOnly else {
			return
		}
		guard data["room_id"]?.string == allowedRoom else {
			throw BackendError.command("\(command) was blocked by GOMUKS_WRITE_ROOM")
		}
	}
}
#endif
