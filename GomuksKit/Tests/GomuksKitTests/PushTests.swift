import Foundation
import Testing
@testable import GomuksKit

struct PushTests {
	private static let key = Data(0..<32)
	/// Encrypted with Go in the same way as the backend does it.
	private static let encrypted = "YWJjZGVmZ2hpamtshBUTNnKOn8dj8yPvzS85Y7aH2JkewnoO1gAk0KrwcRcilyx7nRPXmw+vIpouQfhkBwVo6u52SuJ9DxwCeOzWNelXp553/W93LxEYnZ45Yg0iYvUneCWKnFUd1GL9wvBzGtQf556RFYXgZh+gtTzPe5Y1udFrVy5OgAVCi4wZm7A+USYXlLMU076eiqrLvZPfHesar1V7OoaNBv9SOKasj/yeEfLQUentrmj73SLecAipuNU6tKfGL4dYFWJBlM76alpk4Qth/MWX9fkcg5Q+cq1GAgQHorM4YW6thTuVIhMVZKPiU7MCPhwNgOuUBwAvj6UvXUv2BAj+cTgVh5/JIRLQbxBCrrMNS2GJ3jx3doBj4oIsMXgxYSFTxXWlbmP5lG0SYWzemNYCod0ibXvWn1KClAGbpYOYdFpZ0Ezg1eSyF6X5txeYO6h1cqOWsPAwnWHY91ta9ZVuzHSXoVGZkBodONnAE2PneadplxlfpdRN6wLsgUY1Er9he4goCL9zgSbJH1yXtOLrNmOsZM36XBGHWUtefOMw73WWiF0O2+xRAWQhdyVc7k2XsUVpSt7Co/9RM0+5RdZB73hx/79rNTcZN4GofPQafAIMljCW+bmFCQELxCr7KJPDotzuDpdFVYaQNewhGW3tedg9Ka3bEEifL6J2Lim7UI4bdhN/6CKvXJ+dKT7jERUQ2uo="

	@Test func decryptsPayload() throws {
		let payload = try PushPayload(userInfo: ["payload": Self.encrypted], key: Self.key)
		#expect(payload.imageAuthToken == "token")
		#expect(payload.unreadCount == 5)
		#expect(payload.dismissedRooms == ["!old:example.com", "!older:example.com"])
		let message = try #require(payload.message)
		#expect(message.text == "Hello")
		#expect(message.sender.name == "Alice")
		#expect(message.sender.avatar == ContentURI("mxc://example.com/abc"))
		#expect(message.isMention && message.hasSound && !message.isDM && !message.isReply)
		let notification = MessageNotification(message, backendID: BackendID(rawValue: "other"))
		#expect(MessageNotification(userInfo: notification.userInfo) == notification)
	}

	@Test func findsBackendOfPayload() throws {
		let otherKey = Data(repeating: 0, count: 32)
		let userInfo = ["payload": Self.encrypted]
		let (source, payload) = try PushPayload.decrypt(userInfo, keys: [("a", otherKey), ("b", Self.key)])
		#expect(source == "b")
		#expect(payload.unreadCount == 5)
		#expect(throws: (any Error).self) { try PushPayload.decrypt(userInfo, keys: [("a", otherKey)]) }
	}

	@Test func assignsOldNotificationsToOriginalBackend() throws {
		let notification = try #require(MessageNotification(userInfo: ["room_id": "!a", "event_id": "$a"]))
		#expect(notification.backendID == .original)
	}

	@Test func rejectsInvalidPayloads() {
		#expect(throws: (any Error).self) {
			try PushPayload(userInfo: ["payload": Self.encrypted], key: Data(repeating: 0, count: 32))
		}
		#expect(throws: (any Error).self) { try PushPayload(userInfo: ["payload": "AAAA"], key: Self.key) }
		#expect(throws: (any Error).self) { try PushPayload(userInfo: [:], key: Self.key) }
	}

	@Test func showsPerMessageProfile() throws {
		let message = try #require(PushPayload(["messages": [[
			"room_id": "!a", "event_id": "$b", "text": "", "sender": ["id": "@bot:example.com", "name": "Bot"],
			"per_message_profile": ["id": "alice", "name": "Alice"],
		]]]).message)
		#expect(message.sender.name == "Alice")
		#expect(message.text == "New message")
	}

	@Test func parsesCalls() throws {
		func message(_ call: JSONValue) throws -> PushPayload.Message {
			try #require(PushPayload(["messages": [[
				"room_id": "!a", "event_id": "$b", "text": "Started a call", "sender": ["id": "@a:example.com"],
				"sound": true, "call": call,
			]]]).message)
		}
		let invite = try message(["expires_at": 5000, "rings": true])
		#expect(invite.call?.expiresAt == Date(timeIntervalSince1970: 5))
		#expect(invite.call?.rings == true)
		#expect(invite.text == "Started a call" && invite.hasSound)
		let withdrawal = try message(["ended": true])
		#expect(withdrawal.text == "Ended the call" && !withdrawal.hasSound)
	}

	@Test func keepsMessagesNewerThanDismissal() throws {
		func notification(_ roomID: String, _ timestamp: Int) throws -> MessageNotification {
			try #require(MessageNotification(userInfo: ["room_id": roomID, "event_id": "$a", "timestamp": timestamp]))
		}
		let payload = PushPayload(["timestamp": 100, "dismiss": [["room_id": "!a"]]])
		#expect(payload.dismisses(try notification("!a", 100)))
		#expect(!payload.dismisses(try notification("!a", 101)))
		#expect(!payload.dismisses(try notification("!b", 50)))
		#expect(PushPayload(["dismiss": [["room_id": "!a"]]]).dismisses(try notification("!a", 101)))
	}

	@Test @MainActor func remembersAccountPreferences() throws {
		let suite = "push-tests-\(UUID())"
		let defaults = try #require(UserDefaults(suiteName: suite))
		defer { defaults.removePersistentDomain(forName: suite) }
		let first = PreferenceStore(defaults: defaults)
		first.setAccount(["send_read_receipts": false])
		first.setAccount(["send_read_receipts": true], roomID: "!a")
		let second = PreferenceStore(defaults: defaults)
		#expect(!second.bool(.sendReadReceipts, roomID: "!b"))
		#expect(second.bool(.sendReadReceipts, roomID: "!a"))
		second.clearAccount()
		#expect(PreferenceStore(defaults: defaults).bool(.sendReadReceipts, roomID: "!b"))
	}
}
