import Foundation
import SQLite3

struct CachedRoom: Sendable {
	let roomID: String
	let meta: JSONValue
	let events: JSONValue
	let state: JSONValue
}

struct CacheError: LocalizedError {
	let errorDescription: String?
}

/// On-disk cache of the room list used in low bandwidth mode.
///
/// Values are stored as JSON in a single key-value table, with the kind of data as a part of the key.
actor StateCache {
	enum Change: Sendable {
		case set(JSONValue)
		case delete
	}

	private static let schemaVersion = 1
	private var database: OpaquePointer?
	private let path: URL

	static let defaultPath = URL.applicationSupportDirectory.appending(path: "state-cache.db")

	init(path: URL = StateCache.defaultPath) {
		self.path = path
	}

	isolated deinit {
		sqlite3_close_v2(database)
	}

	private func open() throws -> OpaquePointer {
		if let database {
			return database
		}
		try FileManager.default.createDirectory(at: path.deletingLastPathComponent(), withIntermediateDirectories: true)
		var handle: OpaquePointer?
		let flags = SQLITE_OPEN_READWRITE | SQLITE_OPEN_CREATE | SQLITE_OPEN_FULLMUTEX
		guard sqlite3_open_v2(path.path(percentEncoded: false), &handle, flags, nil) == SQLITE_OK, let handle else {
			sqlite3_close_v2(handle)
			throw CacheError(errorDescription: "Failed to open cache database")
		}
		database = handle
		var backupExclusion = URLResourceValues()
		backupExclusion.isExcludedFromBackup = true
		var file = path
		try? file.setResourceValues(backupExclusion)
		try execute("PRAGMA journal_mode=WAL")
		if try query("PRAGMA user_version", { Int(sqlite3_column_int64($0, 0)) }).first != Self.schemaVersion {
			try execute("DROP TABLE IF EXISTS cache")
			try execute("""
				CREATE TABLE cache (
					kind  TEXT NOT NULL,
					key   TEXT NOT NULL,
					value BLOB NOT NULL,
					PRIMARY KEY (kind, key)
				) WITHOUT ROWID
				""")
			try execute("PRAGMA user_version=\(Self.schemaVersion)")
		}
		return handle
	}

	private func execute(_ sql: String) throws {
		guard sqlite3_exec(database, sql, nil, nil, nil) == SQLITE_OK else {
			throw CacheError(errorDescription: String(cString: sqlite3_errmsg(database)))
		}
	}

	private func query<T>(_ sql: String, _ read: (OpaquePointer) -> T) throws -> [T] {
		var statement: OpaquePointer?
		defer { sqlite3_finalize(statement) }
		guard sqlite3_prepare_v2(database, sql, -1, &statement, nil) == SQLITE_OK, let statement else {
			throw CacheError(errorDescription: String(cString: sqlite3_errmsg(database)))
		}
		var output: [T] = []
		while true {
			switch sqlite3_step(statement) {
			case SQLITE_ROW: output.append(read(statement))
			case SQLITE_DONE: return output
			default: throw CacheError(errorDescription: String(cString: sqlite3_errmsg(database)))
			}
		}
	}

	struct Key: Hashable, Sendable {
		enum Kind: String, Sendable {
			case meta, room, invite, space, accountData = "account_data", roomAccountData = "room_account_data"
		}

		let kind: Kind
		let key: String

		static let userID = Key(kind: .meta, key: "user_id")
		static let serverTimestamp = Key(kind: .meta, key: "server_timestamp")
		static let topLevelSpaces = Key(kind: .meta, key: "top_level_spaces")
	}

	func load() throws -> (userID: String, sync: SyncComplete)? {
		_ = try open()
		var values: [Key.Kind: [String: JSONValue]] = [:]
		let rows = try query("SELECT kind, key, value FROM cache") { statement in
			(
				String(cString: sqlite3_column_text(statement, 0)),
				String(cString: sqlite3_column_text(statement, 1)),
				Data(bytes: sqlite3_column_blob(statement, 2), count: Int(sqlite3_column_bytes(statement, 2)))
			)
		}
		for (kind, key, value) in rows {
			if let kind = Key.Kind(rawValue: kind) {
				values[kind, default: [:]][key] = try JSONValue(parsing: value)
			}
		}
		guard
			let userID = values[.meta]?["user_id"]?.nonEmptyString,
			let serverTimestamp = values[.meta]?["server_timestamp"]?.int,
			let rooms = values[.room], !rooms.isEmpty
		else {
			return nil
		}
		var sync = SyncComplete()
		sync.clearState = true
		sync.serverTimestamp = serverTimestamp
		sync.topLevelSpaces = values[.meta]?["top_level_spaces"]?.stringArray ?? []
		sync.rooms = rooms.mapValues(SyncRoom.init)
		sync.accountData = values[.accountData] ?? [:]
		sync.invitedRooms = (values[.invite] ?? [:]).map(\.value)
		sync.spaceEdges = (values[.space] ?? [:]).mapValues { $0.array?.compactMap(SpaceEdge.init) ?? [] }
		for (key, content) in values[.roomAccountData] ?? [:] {
			let parts = key.split(separator: " ", maxSplits: 1).map(String.init)
			if parts.count == 2 {
				sync.rooms[parts[0]]?.accountData[parts[1]] = content
			}
		}
		return (userID, sync)
	}

	func write(_ changes: [Key: Change]) throws {
		let database = try open()
		try execute("BEGIN IMMEDIATE")
		do {
			let transient = unsafeBitCast(-1, to: sqlite3_destructor_type.self)
			var upsert: OpaquePointer?
			var delete: OpaquePointer?
			defer {
				sqlite3_finalize(upsert)
				sqlite3_finalize(delete)
			}
			let upsertSQL = "INSERT OR REPLACE INTO cache (kind, key, value) VALUES (?, ?, ?)"
			guard sqlite3_prepare_v2(database, upsertSQL, -1, &upsert, nil) == SQLITE_OK,
				sqlite3_prepare_v2(database, "DELETE FROM cache WHERE kind=? AND key=?", -1, &delete, nil) == SQLITE_OK
			else {
				throw CacheError(errorDescription: String(cString: sqlite3_errmsg(database)))
			}
			for (key, change) in changes {
				let statement = if case .set = change { upsert } else { delete }
				sqlite3_reset(statement)
				sqlite3_bind_text(statement, 1, key.kind.rawValue, -1, transient)
				sqlite3_bind_text(statement, 2, key.key, -1, transient)
				if case .set(let value) = change {
					let data = value.serialized()
					_ = data.withUnsafeBytes {
						sqlite3_bind_blob64(statement, 3, $0.baseAddress, sqlite3_uint64($0.count), transient)
					}
				}
				guard sqlite3_step(statement) == SQLITE_DONE else {
					throw CacheError(errorDescription: String(cString: sqlite3_errmsg(database)))
				}
			}
			try execute("COMMIT")
		} catch {
			try? execute("ROLLBACK")
			throw error
		}
	}

	func delete() {
		sqlite3_close_v2(database)
		database = nil
		for suffix in ["", "-wal", "-shm"] {
			try? FileManager.default.removeItem(at: URL(filePath: path.path(percentEncoded: false) + suffix))
		}
	}
}
