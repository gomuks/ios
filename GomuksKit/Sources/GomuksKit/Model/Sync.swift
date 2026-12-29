import Foundation

public struct SyncRoom: Sendable {
	public var meta: RoomMeta?
	public var timeline: [TimelineRow]?
	public var events: [Event] = []
	public var state: [String: [String: EventRowID]] = [:]
	public var reset = false
	public var accountData: [String: JSONValue] = [:]
	public var receipts: [String: [Receipt]] = [:]
	/// The call in the room, if it has changed.
	public var rtc: RoomRTC?

	init(_ json: JSONValue) {
		meta = json["meta"].flatMap(RoomMeta.init)
		timeline = json["timeline"]?.array?.compactMap(TimelineRow.init)
		events = json["events"]?.array?.compactMap(Event.init) ?? []
		state = json["state"]?.object?.compactMapValues { $0.object?.compactMapValues(\.int) } ?? [:]
		reset = json["reset"]?.bool ?? false
		accountData = json["account_data"]?.object?.compactMapValues { $0["content"] } ?? [:]
		receipts = Receipt.parseMap(json["receipts"])
		rtc = json["rtc"].flatMap { $0.object == nil ? nil : RoomRTC($0) }
	}

	init(meta: RoomMeta, events: [Event], state: [String: [String: EventRowID]], accountData: [String: JSONValue]) {
		self.meta = meta
		self.events = events
		self.state = state
		self.accountData = accountData
	}
}

public struct SyncComplete: Sendable {
	public var rooms: [String: SyncRoom] = [:]
	public var invitedRooms: [JSONValue] = []
	public var leftRooms: [String] = []
	public var accountData: [String: JSONValue] = [:]
	public var spaceEdges: [String: [SpaceEdge]] = [:]
	public var topLevelSpaces: [String]?
	public var clearState = false
	public var isCatchup = false
	public var serverTimestamp: Int?

	init() {}

	init(_ json: JSONValue) {
		rooms = json["rooms"]?.object?.mapValues(SyncRoom.init) ?? [:]
		invitedRooms = json["invited_rooms"]?.array ?? []
		leftRooms = json["left_rooms"]?.stringArray ?? []
		accountData = json["account_data"]?.object?.compactMapValues { $0["content"] } ?? [:]
		spaceEdges = json["space_edges"]?.object?.mapValues { $0.array?.compactMap(SpaceEdge.init) ?? [] } ?? [:]
		topLevelSpaces = json["top_level_spaces"]?.stringArray
		clearState = json["clear_state"]?.bool ?? false
		isCatchup = json["catchup"]?.bool ?? false
		serverTimestamp = json["server_timestamp"]?.int.flatMap { $0 == 0 ? nil : $0 }
	}
}

public struct ClientState: Sendable, Hashable {
	public let isInitialized: Bool
	public let isLoggedIn: Bool
	public let isVerified: Bool
	public let userID: String
	public let deviceID: String
	public let homeserverURL: String
	public let displayName: String?
	public let avatarURL: String?

	init(_ json: JSONValue) {
		isInitialized = json["is_initialized"]?.bool ?? false
		isLoggedIn = json["is_logged_in"]?.bool ?? false
		isVerified = json["is_verified"]?.bool ?? false
		userID = json["user_id"]?.string ?? ""
		deviceID = json["device_id"]?.string ?? ""
		homeserverURL = json["homeserver_url"]?.string ?? ""
		displayName = json["displayname"]?.nonEmptyString
		avatarURL = json["avatar_url"]?.nonEmptyString
	}
}

public struct SyncStatus: Sendable, Hashable {
	public let type: String
	public let error: String?

	init(_ json: JSONValue) {
		type = json["type"]?.string ?? "waiting"
		error = json["error"]?.nonEmptyString
	}

	public var isFailing: Bool { type == "erroring" || type == "permanently-failed" }
}

public struct DecryptedEvents: Sendable {
	public let roomID: String
	public let previewEventRowID: EventRowID?
	public let sortingTimestamp: Int?
	public let events: [Event]
	public let rtc: RoomRTC?

	init(_ json: JSONValue) {
		roomID = json["room_id"]?.string ?? ""
		previewEventRowID = json["preview_event_rowid"]?.int.flatMap { $0 == 0 ? nil : $0 }
		sortingTimestamp = json["sorting_timestamp"]?.int.flatMap { $0 <= 0 ? nil : $0 }
		events = json["events"]?.array?.compactMap(Event.init) ?? []
		rtc = json["rtc"].flatMap { $0.object == nil ? nil : RoomRTC($0) }
	}
}

public enum BackendEvent: Sendable {
	case runID(runID: String, listenerID: Int)
	case clientState(ClientState)
	case syncStatus(SyncStatus)
	case syncComplete(SyncComplete)
	case initComplete
	case eventsDecrypted(DecryptedEvents)
	case sendComplete(Event)
	case typing(roomID: String, userIDs: [String])
	case imageAuthToken(String)
	case rtcKey(RTCKey)

	init?(command: String, data: JSONValue) {
		switch command {
		case "run_id":
			self = .runID(runID: data["run_id"]?.string ?? "", listenerID: data["listener_id"]?.int ?? 0)
		case "client_state":
			self = .clientState(ClientState(data))
		case "sync_status":
			self = .syncStatus(SyncStatus(data))
		case "sync_complete":
			self = .syncComplete(SyncComplete(data))
		case "init_complete":
			self = .initComplete
		case "events_decrypted":
			self = .eventsDecrypted(DecryptedEvents(data))
		case "send_complete":
			guard let event = data["event"].flatMap(Event.init) else {
				return nil
			}
			self = .sendComplete(event)
		case "typing":
			self = .typing(roomID: data["room_id"]?.string ?? "", userIDs: data["user_ids"]?.stringArray ?? [])
		case "rtc_key":
			guard let key = RTCKey(data) else {
				return nil
			}
			self = .rtcKey(key)
		case "image_auth_token":
			self = .imageAuthToken(data.string ?? "")
		default:
			return nil
		}
	}
}
