import Testing
@testable import GomuksKit

struct EventDraftTests {
	@Test func editingKeepsContent() throws {
		let content: JSONValue = [
			"url": "https://example.com/a", "null": nil, "number": 9_007_199_254_740_991, "float": 0.5, "bool": true,
			"nested": ["array": [1, "“quotes”", [:]]],
		]
		let draft = EventDraft(type: "com.example", stateKey: "key", editing: content)
		#expect(draft.content.contains("https://example.com/a"))
		#expect(try draft.parsedContent() == content)
		#expect(draft.isValid)
	}

	@Test func emptyContentIsEditable() throws {
		let draft = EventDraft(type: "com.example", editing: [:])
		#expect(draft.content == EventDraft.emptyJSON)
		#expect(try draft.parsedContent() == [:])
	}

	@Test(arguments: ["", "{", "[]", "null", "\"text\"", #"{"a": 1,, }"#, "{“a”: 1}"])
	func rejectsInvalidContent(_ text: String) {
		let draft = EventDraft(type: "com.example", content: text)
		#expect(!draft.isValid)
		#expect(throws: EventDraft.InvalidJSONError(field: "The content of com.example")) { try draft.parsedContent() }
	}

	@Test func requiresType() {
		#expect(!EventDraft().isValid)
		#expect(EventDraft(type: "com.example").isValid)
	}
}
