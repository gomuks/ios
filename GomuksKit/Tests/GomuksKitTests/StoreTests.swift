import Foundation
import Testing
@testable import GomuksKit

@MainActor
struct StoreTests {
	private let store: StateStore
	private let preferences: PreferenceStore
	private let defaults: UserDefaults

	init() throws {
		let suite = "test-\(UUID().uuidString)"
		defaults = try #require(UserDefaults(suiteName: suite))
		defaults.removePersistentDomain(forName: suite)
		preferences = PreferenceStore(defaults: defaults)
		store = StateStore(preferences: preferences)
		store.userID = "@me:example.com"
	}

	private func meta(_ id: String, name: String, timestamp: Int, _ extra: [String: JSONValue] = [:]) -> JSONValue {
		JSONValue.object([
			"room_id": .string(id), "name": .string(name), "sorting_timestamp": .int(Int64(timestamp)),
		]).merging(extra)
	}

	private func event(_ rowID: Int, _ text: String, room: String = "!a", _ extra: [String: JSONValue] = [:]) -> JSONValue {
		JSONValue.object([
			"rowid": .int(Int64(rowID)), "timeline_rowid": 0, "room_id": .string(room),
			"event_id": .string("$\(rowID)"), "sender": "@you:example.com", "type": "m.room.message",
			"timestamp": .int(Int64(rowID) * 1000), "content": ["msgtype": "m.text", "body": .string(text)],
		]).merging(extra)
	}

	private func sync(_ json: JSONValue) {
		store.applySync(SyncComplete(json))
	}

	@Test func sortsNewestFirst() {
		sync(["rooms": [
			"!a": ["meta": meta("!a", name: "A", timestamp: 1)], "!b": ["meta": meta("!b", name: "B", timestamp: 2)],
		]])
		#expect(store.roomList.map(\.roomID) == ["!b", "!a"])
		sync(["rooms": ["!a": ["meta": meta("!a", name: "A", timestamp: 3)]]])
		#expect(store.roomList.map(\.roomID) == ["!a", "!b"])
		sync(["left_rooms": ["!a"]])
		#expect(store.roomList.map(\.roomID) == ["!b"])
	}

	@Test func appliesTimelineAndEdits() throws {
		sync(["rooms": ["!a": [
			"meta": meta("!a", name: "A", timestamp: 1),
			"events": [event(1, "hello"), event(2, "world")],
			"timeline": [["timeline_rowid": 1, "event_rowid": 1], ["timeline_rowid": 2, "event_rowid": 2]],
		]]])
		let room = try #require(store.rooms["!a"])
		#expect(room.timeline.compactMap { $0.content["body"]?.string } == ["hello", "world"])

		sync(["rooms": ["!a": ["events": [
			event(3, "* edited", [
				"relates_to": "$1", "relation_type": "m.replace",
				"content": ["msgtype": "m.text", "body": "* edited", "m.new_content": ["msgtype": "m.text", "body": "edited"]],
			]),
			event(1, "hello", ["last_edit_rowid": 3]),
		]]]])
		#expect(room.timeline.compactMap { $0.content["body"]?.string } == ["edited", "world"])
	}

	@Test func keepsCommandOutputInPlace() throws {
		func outgoing(_ rowID: Int, _ text: String, sender: String) throws -> Event {
			try #require(Event(event(rowID, text, ["sender": .string(sender), "timeline_rowid": 0])))
		}
		sync(["rooms": ["!a": [
			"meta": meta("!a", name: "A", timestamp: 1), "events": [event(1, "first")],
			"timeline": [["timeline_rowid": 1, "event_rowid": 1]],
		]]])
		let room = try #require(store.rooms["!a"])
		func texts() -> [String] { room.timeline.compactMap { $0.content["body"]?.string } }

		room.applyOutgoing(try outgoing(2, "sending", sender: "@me:example.com"))
		room.applyOutgoing(try outgoing(-1, "output", sender: "@gomuks"))
		room.applyOutgoing(try outgoing(-2, "more output", sender: "@gomuks"))
		#expect(texts() == ["first", "sending", "output", "more output"])

		sync(["rooms": ["!a": [
			"events": [event(3, "other"), event(2, "sent"), event(4, "last")],
			"timeline": [
				["timeline_rowid": 2, "event_rowid": 3], ["timeline_rowid": 3, "event_rowid": 2],
				["timeline_rowid": 4, "event_rowid": 4],
			],
		]]])
		#expect(texts() == ["first", "other", "sent", "output", "more output", "last"])

		room.applyOutgoing(try outgoing(5, "failed", sender: "@me:example.com"))
		room.applyOutgoing(try outgoing(-3, "third output", sender: "@gomuks"))
		room.removeFailedEvent(5)
		#expect(texts() == ["first", "other", "sent", "output", "more output", "last", "third output"])
	}

	@Test func showsBubblesOnlyWhenEnabled() throws {
		#expect(!preferences.bool(.messageBubbles, roomID: "!a"))
		store.applySync(SyncComplete(["account_data": [
			"fi.mau.gomuks.preferences": ["content": ["message_bubbles": true]],
		]]))
		#expect(preferences.bool(.messageBubbles, roomID: "!a"))
	}

	@Test func leavesOutBubbles() throws {
		sync(["rooms": ["!a": ["meta": meta("!a", name: "A", timestamp: 1)]]])
		let room = try #require(store.rooms["!a"])
		let builder = TimelineBuilder(room: room, preferences: preferences)
		func hasBubble(_ content: JSONValue, _ extra: [String: JSONValue] = [:]) throws -> Bool {
			let event = try #require(Event(event(1, "", extra.merging(["content": content]) { $1 })))
			return builder.buildStandalone(event).hasBubble
		}
		let text: JSONValue = ["msgtype": "m.text", "body": "🐈"]
		let sticker: JSONValue = ["body": "cat", "url": "mxc://example.com/a"]
		#expect(try hasBubble(text))
		#expect(try !hasBubble(text, ["local_content": ["big_emoji": true]]))
		#expect(try !hasBubble(sticker, ["type": "m.sticker"]))
		#expect(try hasBubble(sticker, ["type": "m.sticker", "redacted_by": "$2"]))
		#expect(try hasBubble(["msgtype": "m.file", "body": "a.txt"]))
		#expect(try !hasBubble(["msgtype": "m.image", "body": "a.png"]))
		#expect(try hasBubble(["msgtype": "m.image", "body": "caption", "filename": "a.png"]))
		#expect(try !hasBubble(["name": "A"], ["type": "m.room.name", "state_key": ""]))
	}

	@Test func replacesPlaceholderWithoutChangingIdentity() throws {
		sync(["rooms": ["!a": ["meta": meta("!a", name: "A", timestamp: 1)]]])
		let room = try #require(store.rooms["!a"])
		let builder = TimelineBuilder(room: room, preferences: PreferenceStore())
		func items() -> [TimelineItem] { builder.build(room.timeline + room.placeholders) }

		let placeholder = try #require(room.addPlaceholder(["msgtype": "m.text", "body": "*hi*"], sender: "@me:example.com"))
		#expect(placeholder.isPlaceholder && placeholder.isLocalEcho)
		let before = items()
		#expect(before.map(\.id) == [placeholder.rowID])

		room.applyOutgoing(try #require(Event(event(2, "hi"))), replacing: placeholder.rowID)
		let after = items()
		#expect(after.map(\.id) == [placeholder.rowID])
		#expect(after.map(\.event.rowID) == [2])
		#expect(!after[0].isDisplayedLike(before[0]))

		let failed = try #require(room.addPlaceholder(["msgtype": "m.text", "body": "failed"], sender: "@me:example.com"))
		#expect(items().count == 2)
		room.removePlaceholder(failed.rowID)
		#expect(items().count == 1)
	}

	@Test func keepsDetachedTimelineSeparate() throws {
		sync(["rooms": ["!a": [
			"meta": meta("!a", name: "A", timestamp: 1), "events": [event(10, "live")],
			"timeline": [["timeline_rowid": 10, "event_rowid": 10]],
		]]])
		let room = try #require(store.rooms["!a"])
		let old = try (1...3).map { try #require(Event(event($0, "old \($0)"))) }
		func texts() -> [String] { room.visibleTimeline.compactMap { $0.content["body"]?.string } }

		room.applyDetached(events: old, related: [])
		let detached = DetachedTimeline(rowIDs: [2], olderToken: "a", newerToken: "b")
		detached.append([2, 3, 3])
		detached.prepend([1, 2])
		room.detached = detached
		#expect(texts() == ["old 1", "old 2", "old 3"])
		sync(["rooms": ["!a": [
			"events": [event(11, "new")], "timeline": [["timeline_rowid": 11, "event_rowid": 11]],
		]]])
		#expect(texts() == ["old 1", "old 2", "old 3"])

		room.collectGarbage()
		#expect(texts() == ["old 1", "old 2", "old 3"])
		room.detached = nil
		#expect(texts() == [])
	}

	@Test func removesBlankLinesFromPreviews() throws {
		let event = try #require(Event(event(1, "x", ["local_content": ["preview_text": "one\n\n \r\ntwo\nthree\n"]])))
		#expect(event.localContent?.previewText == "one\ntwo\nthree")
	}

	@Test func movesReceiptsForward() throws {
		sync(["rooms": ["!a": [
			"meta": meta("!a", name: "A", timestamp: 1),
			"events": [event(1, "a"), event(2, "b")],
			"timeline": [["timeline_rowid": 1, "event_rowid": 1], ["timeline_rowid": 2, "event_rowid": 2]],
			"receipts": ["$1": [["user_id": "@you:example.com", "event_id": "$1", "timestamp": 1]]],
		]]])
		let room = try #require(store.rooms["!a"])
		#expect(room.receipts(for: ["$1"]).count == 1)
		sync(["rooms": ["!a": ["receipts": ["$2": [["user_id": "@you:example.com", "event_id": "$2", "timestamp": 2]]]]]])
		#expect(room.receipts(for: ["$1"]).isEmpty)
		#expect(room.receipts(for: ["$2"]).map(\.userID) == ["@you:example.com"])
	}

	private func receipts(_ eventIDs: String...) -> JSONValue {
		.object(Dictionary(uniqueKeysWithValues: eventIDs.map {
			($0, [["user_id": "@you:example.com", "event_id": .string($0), "timestamp": 1]])
		}))
	}

	private func timeline(_ rows: [Int: Int]) -> JSONValue {
		.array(rows.sorted { $0.key < $1.key }.map {
			["timeline_rowid": .int(Int64($0.key)), "event_rowid": .int(Int64($0.value))]
		})
	}

	@Test func keepsNewestReceipt() throws {
		sync(["rooms": ["!a": [
			"meta": meta("!a", name: "A", timestamp: 1), "events": [event(1, "a"), event(2, "b"), event(3, "c")],
			"timeline": timeline([1: 1, 2: 2, 3: 3]), "receipts": receipts("$1", "$3", "$2"),
		]]])
		let room = try #require(store.rooms["!a"])
		#expect(room.receipts(for: ["$1", "$2", "$3"]).map(\.eventID) == ["$3"])
		// Existing events are sent again when they change.
		sync(["rooms": ["!a": ["events": [event(3, "edited")], "receipts": receipts("$2", "$3")]]])
		#expect(room.receipts(for: ["$1", "$2", "$3"]).map(\.eventID) == ["$3"])
		sync(["rooms": ["!a": [
			"events": [event(4, "d")], "timeline": timeline([4: 4]), "receipts": receipts("$4"),
		]]])
		#expect(room.receipts(for: ["$1", "$2", "$3", "$4"]).map(\.eventID) == ["$4"])
	}

	@Test func loadsReceiptsAgainAfterTimelineReset() throws {
		sync(["rooms": ["!a": [
			"meta": meta("!a", name: "A", timestamp: 1), "events": [event(1, "a")],
			"timeline": timeline([1: 1]), "receipts": receipts("$1"),
		]]])
		let room = try #require(store.rooms["!a"])
		sync(["rooms": ["!a": [
			"reset": true, "events": [event(5, "b", ["sender": "@other:example.com"])], "timeline": timeline([2: 5]),
		]]])
		#expect(room.receipts(for: ["$1", "$5"]).isEmpty)
		let old = try #require(Event(event(1, "a", ["timeline_rowid": -2])))
		room.applyPagination(events: [old], related: [], receipts: Receipt.parseMap(receipts("$1")))
		#expect(room.receipts(for: ["$1", "$5"]).map(\.eventID) == ["$1"])
	}

	@Test func keepsEventsSyncedDuringTimelineReset() throws {
		sync(["rooms": ["!a": [
			"meta": meta("!a", name: "A", timestamp: 1), "events": [event(1, "a"), event(2, "b")],
			"timeline": timeline([1: 1, 2: 2]), "receipts": receipts("$2"),
		]]])
		let room = try #require(store.rooms["!a"])
		let oldRows = room.rows
		sync(["rooms": ["!a": [
			"events": [event(3, "c"), event(4, "d")], "timeline": timeline([3: 3, 4: 4]), "receipts": receipts("$4"),
		]]])
		let loaded = try [(3, -2), (2, -3)].map { rowID, position in
			try #require(Event(event(rowID, "new", ["timeline_rowid": .int(position)])))
		}
		room.resetTimeline(
			replacing: oldRows, events: loaded, related: [], receipts: Receipt.parseMap(receipts("$2"))
		)
		#expect(room.timeline.map(\.rowID) == [2, 3, 4])
		#expect(room.timeline.map(\.timelineRowID) == [-3, -2, 4])
		#expect(room.receipts(for: ["$2", "$3", "$4"]).map(\.eventID) == ["$4"])
	}

	@Test func movesReceiptsPastUnsentEvents() throws {
		sync(["rooms": ["!a": ["meta": meta("!a", name: "A", timestamp: 1)]]])
		let room = try #require(store.rooms["!a"])
		room.applyOutgoing(try #require(Event(event(1, "a"))))
		sync(["rooms": ["!a": ["receipts": receipts("$1")]]])
		#expect(room.receipts(for: ["$1"]).count == 1)
		sync(["rooms": ["!a": [
			"events": [event(2, "b")], "timeline": timeline([1: 2]), "receipts": receipts("$2"),
		]]])
		#expect(room.receipts(for: ["$1", "$2"]).map(\.eventID) == ["$2"])
	}

	@Test func filtersBySpaceRecursively() {
		sync([
			"rooms": [
				"!a": ["meta": meta("!a", name: "A", timestamp: 1, ["unread_messages": 3])],
				"!b": ["meta": meta("!b", name: "B", timestamp: 2)],
				"!s1": ["meta": meta("!s1", name: "S1", timestamp: 0, ["creation_content": ["type": "m.space"]])],
				"!s2": ["meta": meta("!s2", name: "S2", timestamp: 0, ["creation_content": ["type": "m.space"]])],
			],
			"space_edges": [
				"!s1": [["child_id": "!s2"]],
				"!s2": [["child_id": "!a"], ["child_id": "!s1"]],
			],
			"top_level_spaces": ["!s1"],
		])
		#expect(store.roomList.map(\.roomID) == ["!b", "!a"])
		#expect(store.rooms(filter: .space("!s1")).map(\.roomID) == ["!a"])
		#expect(store.rooms(filter: .orphans).map(\.roomID) == ["!b"])
		#expect(store.unreadCounts(.space("!s1")).messages == 3)
		#expect(store.rooms(filter: .all, query: "b").map(\.roomID) == ["!b"])
	}

	@Test func countsUnreadsPerFilter() {
		sync([
			"rooms": [
				"!a": ["meta": meta("!a", name: "A", timestamp: 1, ["unread_messages": 2])],
				"!b": ["meta": meta("!b", name: "B", timestamp: 2, ["unread_messages": 3, "dm_user_id": "@you:example.com"])],
			],
			"space_edges": ["!parent": [["child_id": "!child"]], "!child": [["child_id": "!a"]]],
			"top_level_spaces": ["!parent"],
		])
		#expect(store.unreadCounts(.all).messages == 5)
		#expect(store.unreadCounts(.directChats).messages == 3)
		#expect(store.unreadCounts(.space("!parent")).messages == 2)
		#expect(store.unreadCounts(.orphans) == UnreadCounts())
	}

	@Test func publishesRoomListInBatches() async throws {
		store.publishInterval = .milliseconds(50)
		for index in 0..<10 {
			sync(["rooms": [.init("!\(index)"): ["meta": meta("!\(index)", name: "Room", timestamp: index)]]])
		}
		#expect(store.roomList.isEmpty)
		store.publishRoomListNow()
		#expect(store.roomList.count == 10)
		sync(["left_rooms": ["!0"]])
		try await Task.sleep(for: .milliseconds(300))
		#expect(store.roomList.count == 9)
	}

	@Test func tracksMutedRooms() {
		sync(["account_data": ["m.push_rules": ["content": ["global": ["room": [
			["rule_id": "!muted", "enabled": true, "actions": []],
			["rule_id": "!loud", "enabled": true, "actions": ["notify"]],
			["rule_id": "!disabled", "enabled": false, "actions": []],
		]]]]]])
		#expect(store.mutedRooms == ["!muted"])
	}

	@Test func sortsMembersAndPicksViaServers() async throws {
		sync(["rooms": ["!a": ["meta": meta("!a", name: "A", timestamp: 1)]]])
		let room = try #require(store.rooms["!a"])
		func state(_ rowID: Int, _ type: String, _ key: String, _ content: JSONValue) throws -> Event {
			try #require(Event(event(rowID, "", ["type": .string(type), "state_key": .string(key), "content": content])))
		}
		func member(_ rowID: Int, _ userID: String, _ name: String, _ membership: String = "join") throws -> Event {
			try state(rowID, EventType.member, userID, ["membership": .string(membership), "displayname": .string(name)])
		}
		room.applyFullState([
			try state(1, EventType.powerLevels, "", ["users": ["@admin:small.com": 100]]),
			try member(2, "@b:big.com", "Bob"), try member(3, "@a:big.com", "Alice"),
			try member(4, "@admin:small.com", "Zed"), try member(5, "@gone:left.com", "Gone", "leave"),
			try member(6, "@me:example.com", "Me"),
		], includesMembers: true)
		let members = await room.members()
		#expect(members.map(\.displayName) == ["Zed", "Alice", "Bob", "Me"])
		#expect(members.matching("ali").map(\.userID) == ["@a:big.com"])
		#expect(room.viaServers(ownUserID: "@me:example.com") == ["example.com", "small.com", "big.com"])
	}

	@Test func usesPreviousNameOfLeftButNotBannedUsers() throws {
		sync(["rooms": ["!a": ["meta": meta("!a", name: "A", timestamp: 1)]]])
		let room = try #require(store.rooms["!a"])
		func member(_ rowID: Int, _ membership: String) throws -> Event {
			let event = try #require(Event(event(rowID, "", [
				"type": .string(EventType.member), "state_key": "@you:example.com", "sender": "@mod:example.com",
				"content": ["membership": .string(membership)],
				"unsigned": ["prev_content": ["membership": "join", "displayname": "Spam", "avatar_url": "mxc://a/b"]],
			])))
			room.applyFullState([event], includesMembers: true)
			return event
		}
		let left = try member(1, "leave")
		#expect(room.displayName("@you:example.com") == "Spam")
		#expect(StateDescription(left, in: room)?.text == "mod kicked Spam")
		let banned = try member(2, "ban")
		#expect(room.member("@you:example.com") == MemberProfile(membership: "ban"))
		#expect(StateDescription(banned, in: room)?.text == "mod banned you")
	}

	@Test func onlyTrustsRedactionReasonsFromModerators() throws {
		sync(["rooms": ["!a": ["meta": meta("!a", name: "A", timestamp: 1)]]])
		let room = try #require(store.rooms["!a"])
		func reason(_ text: String, from sender: String, _ extra: [String: JSONValue] = [:]) throws -> RedactionReason? {
			RedactionReason(try #require(Event(event(2, "", [
				"type": .string(EventType.redaction), "sender": .string(sender), "content": ["reason": .string(text)],
			].merging(extra) { $1 }))), in: room)
		}
		#expect(try reason("spam", from: "@admin:example.com")?.isTrusted == false)
		room.applyFullState([try #require(Event(event(1, "", [
			"type": .string(EventType.powerLevels), "state_key": "",
			"content": ["users": ["@admin:example.com": 100, "@mod:example.com": 50]],
		])))], includesMembers: false)
		#expect(try reason("spam", from: "@admin:example.com")?.isTrusted == true)
		#expect(try reason("spam", from: "@mod:example.com")?.isTrusted == true)
		#expect(try reason("spam", from: "@you:example.com")?.isTrusted == false)
		#expect(try reason("spam", from: "@you:example.com", ["redacted_by": "$3"]) == nil)
		#expect(try reason(" \n ", from: "@you:example.com") == nil)
		#expect(try reason("a\n\n\nb", from: "@you:example.com")?.text == "a b")
		let long = String(repeating: "a", count: 120)
		#expect(try reason(long, from: "@you:example.com")?.text == long)
		#expect(try reason(long + "a", from: "@you:example.com")?.text == long.prefix(100) + "[…]")
		let combining = "a" + String(repeating: "\u{301}", count: 500)
		#expect(try reason(combining, from: "@you:example.com")?.text.unicodeScalars.count == 103)
	}

	@Test func findsChangedRoomDetails() throws {
		sync(["rooms": ["!a": ["meta": meta("!a", name: "Generated", timestamp: 1)]]])
		let room = try #require(store.rooms["!a"])
		func apply(_ state: [(String, JSONValue)]) throws {
			room.applyFullState(try state.enumerated().map { index, state in
				try #require(Event(event(index + 1, "", [
					"type": .string(state.0), "state_key": "", "content": state.1,
				])))
			}, includesMembers: false)
		}
		try apply([(EventType.create, ["room_version": "6"])])
		#expect(room.supportedJoinRules == ["public", "invite"])
		let allow: JSONValue = [["type": "m.room_membership", "room_id": "!space"]]
		try apply([
			(EventType.create, ["room_version": "9"]), (EventType.roomTopic, ["topic": "Old"]),
			(EventType.joinRules, ["join_rule": "restricted", "allow": allow]),
			(EventType.powerLevels, ["users": ["@me:example.com": 50], "events": ["m.room.avatar": 100]]),
		])
		#expect(room.supportedJoinRules == ["public", "restricted", "knock", "invite"])
		#expect(room.canSendState(EventType.roomName, as: store.userID))
		#expect(!room.canSendState(EventType.roomAvatar, as: store.userID))

		let original = RoomDetails(room)
		#expect(original.name.isEmpty)
		#expect(original.changes(from: original, in: room).isEmpty)
		var details = original
		details.topic = " New\n"
		details.joinRule = "knock"
		details.setAvatar(uploaded: ["msgtype": "m.image", "url": "mxc://a/b", "info": ["w": 1]])
		var changes = details.changes(from: original, in: room)
		#expect(changes.map(\.type) == [EventType.roomTopic, EventType.roomAvatar, EventType.joinRules])
		#expect(changes.map(\.content) == [
			["topic": "New"], ["url": "mxc://a/b", "info": ["w": 1]], ["join_rule": "knock", "allow": allow],
		])
		let withAvatar = details
		details.removeAvatar()
		changes = details.changes(from: withAvatar, in: room)
		#expect(changes.map(\.content) == [[:]])
	}

	@Test func describesTypingUsers() throws {
		sync(["rooms": ["!a": ["meta": meta("!a", name: "A", timestamp: 1)]]])
		let room = try #require(store.rooms["!a"])
		func description(_ userIDs: String...) -> String? {
			room.applyTyping(userIDs.map { "@\($0):example.com" })
			return room.typingDescription(excluding: store.userID)
		}
		#expect(description() == nil)
		#expect(description("me") == nil)
		#expect(description("me", "alice") == "alice is typing")
		#expect(description("alice", "bob") == "alice and bob are typing")
		#expect(description("alice", "bob", "carol") == "3 people are typing")
	}

	@Test func updatesPreviewSenderWhenMemberIsLoaded() throws {
		sync(["rooms": ["!a": [
			"meta": meta("!a", name: "A", timestamp: 1, ["preview_event_rowid": 1]), "events": [event(1, "Hi")],
		]]])
		#expect(store.roomList.first?.previewSenderName == "you")
		store.applyState(try #require(Event(event(2, "", [
			"type": "m.room.member", "state_key": "@you:example.com", "content": ["displayname": "Yolanda"],
		]))))
		#expect(store.roomList.first?.previewSenderName == "Yolanda")
	}

	@Test func findsRoomsToMention() {
		sync(["rooms": [
			"!old": ["meta": meta("!old", name: "Cats", timestamp: 9, ["tombstone": [:]])],
			"!a": ["meta": meta("!a", name: "Cats", timestamp: 1)],
			"!b": ["meta": meta("!b", name: "Cät pictures", timestamp: 2)],
			"!c": ["meta": meta("!c", name: "All cats", timestamp: 3)],
			"!space": ["meta": meta("!space", name: "Pets", timestamp: 0, [
				"canonical_alias": "#cats:example.com", "creation_content": ["type": "m.space"],
			])],
			"!dm": ["meta": meta("!dm", name: "Alice", timestamp: 4, ["dm_user_id": "@cathy:example.com"])],
		]])
		func matches(_ query: String) -> [String] {
			store.roomsToMention(matching: query).map(\.roomID)
		}
		#expect(matches("cat") == ["!b", "!a", "!c", "!space", "!dm"])
		#expect(matches("cats:example") == ["!space"])
		#expect(matches("#").isEmpty)
		sync(["rooms": ["!a": ["meta": meta("!a", name: "Dogs", timestamp: 1)]]])
		#expect(matches("dogs") == ["!a"])
	}

	@Test func hidesReplacedRoomsOnlyWithValidPredecessor() {
		sync(["rooms": ["!old": ["meta": meta("!old", name: "Old", timestamp: 1, ["tombstone": ["replacement_room": "!new"]])]]])
		#expect(store.roomList.map(\.roomID) == ["!old"])
		sync(["rooms": ["!new": ["meta": meta("!new", name: "New", timestamp: 2, [
			"creation_content": ["predecessor": ["room_id": "!old"]],
		])]]])
		#expect(store.roomList.map(\.roomID) == ["!new"])
		sync(["left_rooms": ["!new"]])
		#expect(store.roomList.map(\.roomID) == ["!old"])
	}

	@Test func includesAvailableCustomEmojiInQuickReactions() throws {
		sync(["rooms": ["!a": ["meta": meta("!a", name: "A", timestamp: 1)]]])
		store.setAccountDataLocally("im.ponies.user_emotes", [
			"images": ["cat": ["url": "mxc://example.com/cat"]],
		])
		store.setAccountDataLocally("io.element.recent_emoji", [
			"recent_emoji": [["🎉", 2], ["mxc://example.com/missing", 9], ["mxc://example.com/cat", 5]],
		])
		let reactions = store.quickReactions(in: try #require(store.room("!a")), count: 4)
		#expect(reactions.map(\.key) == ["mxc://example.com/cat", "🎉", "👍️", "❤️"])
		#expect(reactions.first?.name == "cat")
	}

	@Test func resolvesPreferenceLevels() {
		#expect(preferences.bool(.sendReadReceipts, roomID: "!a"))
		preferences.setAccount(["send_read_receipts": false])
		#expect(!preferences.bool(.sendReadReceipts, roomID: "!a"))
		preferences.setLocal(.sendReadReceipts, true, roomID: nil)
		#expect(preferences.bool(.sendReadReceipts, roomID: "!a"))
		preferences.setAccount(["send_read_receipts": false], roomID: "!a")
		#expect(!preferences.bool(.sendReadReceipts, roomID: "!a"))
		preferences.setLocal(.sendReadReceipts, true, roomID: "!a")
		#expect(preferences.bool(.sendReadReceipts, roomID: "!a"))

		let reloaded = PreferenceStore(defaults: defaults)
		reloaded.loadRoom("!a")
		#expect(reloaded.value(.sendReadReceipts, at: .roomDevice, roomID: "!a")?.bool == true)
	}

	@Test func inheritsPreferencesFromLowerLevelsOnly() {
		preferences.setLocal(.hiddenPseudoSpaces, ["home"], roomID: nil)
		#expect(preferences.inherited(.hiddenPseudoSpaces, at: .account) == [])
		preferences.setAccount(["hidden_pseudo_spaces": ["unreads"]])
		#expect(preferences.inherited(.hiddenPseudoSpaces, at: .device) == ["unreads"])
		#expect(preferences.resolved(.hiddenPseudoSpaces) == ["home"])
	}

	@Test func hidesPseudoSpaces() {
		#expect(preferences.visibleFilters == RoomFilter.general)
		#expect(store.visibleFilter(for: nil) == .all)
		preferences.setAccount(["hidden_pseudo_spaces": ["home", "space_orphans", "unknown"]])
		#expect(preferences.visibleFilters == [.unread, .directChats])
		#expect(store.visibleFilter(for: .all) == .unread)
		#expect(store.visibleFilter(for: .directChats) == .directChats)
		#expect(store.visibleFilter(for: .space("!s")) == .space("!s"))

		preferences.setLocal(.hiddenPseudoSpaces, [], roomID: nil)
		#expect(preferences.visibleFilters == RoomFilter.general)

		preferences.setLocal(.hiddenPseudoSpaces, ["home", "direct_chats", "unreads", "space_orphans"], roomID: nil)
		#expect(preferences.visibleFilters.isEmpty)
		#expect(store.visibleFilter(for: .all) == .all)
		sync(["top_level_spaces": ["!s"]])
		#expect(store.visibleFilter(for: .all) == .space("!s"))

		preferences.setLocal(.hiddenPseudoSpaces, "home", roomID: nil)
		#expect(preferences.visibleFilters == [.unread, .directChats])
	}

	@Test func sendsWithEnterByDefaultOnMac() {
		#expect(Preference.ctrlEnterSend.defaultValue(onMac: true) == false)
		#expect(Preference.ctrlEnterSend.defaultValue(onMac: false) == true)
		#expect(Preference.uploadDialog.defaultValue(onMac: true) == Preference.uploadDialog.defaultValue(onMac: false))
		for value in [true, false] {
			preferences.setAccount(["ctrl_enter_send": .bool(value)])
			#expect(preferences.bool(.ctrlEnterSend, roomID: "!a") == value)
			preferences.setLocal(.ctrlEnterSend, .bool(!value), roomID: nil)
			#expect(preferences.bool(.ctrlEnterSend, roomID: "!a") == !value)
			preferences.setLocal(.ctrlEnterSend, nil, roomID: nil)
		}
	}

	@Test func restoresRoomListFromCache() async throws {
		let url = URL.temporaryDirectory.appending(path: "\(UUID().uuidString).db")
		let cache = StateCache(path: url)
		_ = try await cache.load()
		store.isCachingEnabled = true
		store.cacheChange(.userID, .set("@me:example.com"))
		sync([
			"rooms": ["!a": [
				"meta": meta("!a", name: "A", timestamp: 5, ["preview_event_rowid": 1]), "events": [event(1, "hello", ["local_content": ["preview_text": "hello"]])],
				"timeline": [["timeline_rowid": 1, "event_rowid": 1]],
				"account_data": ["m.tag": ["content": ["tags": ["m.favourite": ["order": 0.5]]]]],
			]],
			"server_timestamp": 1234,
		])
		try await cache.write(store.takeCacheChanges())

		let (userID, restored) = try #require(await StateCache(path: url).load())
		let second = StateStore(preferences: PreferenceStore(defaults: defaults))
		second.userID = userID
		second.applySync(restored)
		#expect(userID == "@me:example.com")
		#expect(second.serverTimestamp == 1234)
		#expect(second.roomList == store.roomList)
		#expect(second.roomList.first?.previewText == "hello")
		#expect(second.roomList.first?.favoriteOrder == 0.5)
		await cache.delete()
		#expect(!FileManager.default.fileExists(atPath: url.path))
	}

	@Test func clearsCachedRoomsWithState() throws {
		store.isCachingEnabled = true
		sync(["rooms": ["!a": ["meta": meta("!a", name: "A", timestamp: 5)]]])
		_ = store.takeCacheChanges()
		sync(["clear_state": true, "rooms": ["!b": ["meta": meta("!b", name: "B", timestamp: 5)]]])
		let changes = store.takeCacheChanges()
		guard case .delete? = changes[.init(kind: .room, key: "!a")], case .set? = changes[.init(kind: .room, key: "!b")]
		else {
			Issue.record("Unexpected changes: \(changes.keys)")
			return
		}
	}

	/// Replays a real sync response given in the environment, to catch crashes with real data.
	@Test(.enabled(if: ProcessInfo.processInfo.environment["GOMUKS_SYNC_LOG"] != nil))
	func replaysRecordedSync() throws {
		let path = try #require(ProcessInfo.processInfo.environment["GOMUKS_SYNC_LOG"])
		for line in try Data(contentsOf: URL(filePath: path)).split(separator: UInt8(ascii: "\n")) {
			let message = try JSONValue(parsing: line)
			if message["command"]?.string == "sync_complete", let data = message["data"] {
				store.applySync(SyncComplete(data))
			}
		}
		#expect(store.roomList.count > 0)
		#expect(store.rooms.count >= store.roomList.count)
	}

	@Test func groupsMessagesAndMovesHiddenReceipts() throws {
		sync(["rooms": ["!a": [
			"meta": meta("!a", name: "A", timestamp: 1),
			"events": [
				event(1, "a"), event(2, "b"),
				event(3, "", ["type": "m.reaction", "content": [:]]),
				event(4, "c", ["sender": "@other:example.com"]),
			],
			"timeline": .array((1...4).map { ["timeline_rowid": .int($0), "event_rowid": .int($0)] }),
		]]])
		preferences.setLocal(.showHiddenEvents, false, roomID: nil)
		let room = try #require(store.rooms["!a"])
		let items = TimelineBuilder(room: room, preferences: preferences).build(room.timeline)
		#expect(items.map(\.event.rowID) == [1, 2, 4])
		#expect(items.map(\.showsSender) == [true, false, true])
		#expect(items.map(\.startsNewDay) == [true, false, false])
		#expect(items[1].receiptEventIDs == ["$2", "$3"])
	}

	@Test func alwaysHidesHiddenEventsFromGitHubBot() throws {
		sync(["rooms": ["!a": [
			"meta": meta("!a", name: "A", timestamp: 1),
			"events": [
				event(1, "a", ["sender": "@github:maunium.net"]),
				event(2, "", ["type": "m.reaction", "content": [:], "sender": "@github:maunium.net"]),
				event(3, "", ["type": "m.reaction", "content": [:]]),
			],
			"timeline": .array((1...3).map { ["timeline_rowid": .int($0), "event_rowid": .int($0)] }),
		]]])
		preferences.setLocal(.showHiddenEvents, true, roomID: nil)
		let room = try #require(store.rooms["!a"])
		let items = TimelineBuilder(room: room, preferences: preferences).build(room.timeline)
		#expect(items.map(\.event.rowID) == [1, 3])
	}
}
