import GomuksKit
import SwiftUI

struct RoomStateView: View {
	let room: RoomStore
	@Environment(Session.self) private var session

	var body: some View {
		let state = room.allState()
		List(state.keys.sorted(), id: \.self) { type in
			let keys = (state[type] ?? [:]).keys.sorted()
			if keys.count == 1 {
				NavigationLink(value: panel(type, keys[0])) { row(type, keys[0]) }
			} else {
				DisclosureGroup {
					ForEach(keys, id: \.self) { key in
						NavigationLink(value: panel(type, key)) { Text(key.isEmpty ? "(empty)" : key) }
					}
				} label: {
					Text(type).badge(keys.count)
				}
			}
		}
		.font(.footnote.monospaced())
		.navigationTitle("Room state")
		.toolbar { NewEventButton(destination: .state(room)) }
		.task { try? await session.client.loadRoomState(room) }
	}

	private func panel(_ type: String, _ key: String) -> Panel {
		.stateEvent(roomID: room.roomID, type: type, stateKey: key)
	}

	private func row(_ type: String, _ key: String) -> some View {
		VStack(alignment: .leading) {
			Text(type)
			if !key.isEmpty {
				Text(key).foregroundStyle(.secondary)
			}
		}
	}
}

struct StateEventView: View {
	let room: RoomStore
	let type: String
	let stateKey: String

	var body: some View {
		let event = room.stateEvent(type, stateKey)
		EditableJSONView(
			value: event?.raw, content: event?.content, type: type, stateKey: stateKey, destination: .state(room)
		)
		.navigationSubtitle(stateKey)
	}
}

struct AccountDataView: View {
	/// Global account data is shown if the room is nil.
	let room: RoomStore?
	@Environment(Session.self) private var session

	var body: some View {
		let types = (room?.accountData ?? session.store.accountData).keys.sorted()
		List(types, id: \.self) { type in
			NavigationLink(type, value: Panel.accountDataContent(roomID: room?.roomID, type: type))
		}
		.font(.footnote.monospaced())
		.overlay {
			if types.isEmpty {
				ContentUnavailableView("No account data", systemImage: "tray")
			}
		}
		.navigationTitle(room == nil ? "Account data" : "Room account data")
		.toolbar { NewEventButton(destination: .accountData(room)) }
	}
}

struct AccountDataContentView: View {
	let room: RoomStore?
	let type: String
	@Environment(Session.self) private var session

	var body: some View {
		let content = (room?.accountData ?? session.store.accountData)[type]
		EditableJSONView(value: content, content: content, type: type, destination: .accountData(room))
	}
}

private struct EditableJSONView: View {
	let value: JSONValue?
	let content: JSONValue?
	let type: String
	var stateKey = ""
	let destination: EventEditor.Destination
	@State private var isEditing = false

	var body: some View {
		Group {
			if let value {
				JSONText(value: value)
			} else {
				ContentUnavailableView("Event not found", systemImage: "questionmark.bubble")
			}
		}
		.navigationTitle(type)
		.toolbar {
			ToolbarItem(placement: .topBarLeading) {
				Button("Edit", systemImage: "pencil") { isEditing = true }.disabled(content == nil)
			}
		}
		.sheet(isPresented: $isEditing) {
			EventEditor(
				destination: destination, isNew: false,
				draft: EventDraft(type: type, stateKey: stateKey, editing: content ?? [:])
			)
		}
	}
}

private struct NewEventButton: ToolbarContent {
	let destination: EventEditor.Destination
	@State private var isCreating = false

	var body: some ToolbarContent {
		ToolbarItem(placement: .topBarLeading) {
			Button("New event", systemImage: "plus") { isCreating = true }
				.sheet(isPresented: $isCreating) {
					EventEditor(destination: destination, isNew: true, draft: EventDraft())
				}
		}
	}
}

private struct EventEditor: View {
	enum Destination {
		case state(RoomStore)
		/// Global account data if the room is nil.
		case accountData(RoomStore?)
	}

	let destination: Destination
	let isNew: Bool

	@Environment(Session.self) private var session
	@Environment(\.dismiss) private var dismiss
	@State private var original: EventDraft
	@State private var draft: EventDraft
	@State private var isSaving = false
	@State private var errorMessage: String?

	private var hasChanges: Bool { draft != original }

	private var isState: Bool {
		if case .state = destination { true } else { false }
	}

	private var replacesExisting: Bool {
		guard isNew else {
			return false
		}
		return switch destination {
		case .state(let room): room.stateEvent(draft.type, draft.stateKey) != nil
		case .accountData(let room): (room?.accountData ?? session.store.accountData)[draft.type] != nil
		}
	}

	private var title: String {
		switch destination {
		case .state: isNew ? "New state event" : "Edit state event"
		case .accountData: isNew ? "New account data" : "Edit account data"
		}
	}

	init(destination: Destination, isNew: Bool, draft: EventDraft) {
		self.destination = destination
		self.isNew = isNew
		_original = State(initialValue: draft)
		_draft = State(initialValue: draft)
	}

	var body: some View {
		NavigationStack {
			form
				.disabled(isSaving)
				.navigationTitle(title)
				.navigationBarTitleDisplayMode(.inline)
				.toolbar { toolbar }
		}
		.interactiveDismissDisabled(isSaving || hasChanges)
		.errorAlert($errorMessage)
	}

	private var form: some View {
		Form {
			Section {
				if isNew {
					TextField("Event type", text: $draft.type).identifierInput()
					if isState {
						TextField("State key", text: $draft.stateKey).identifierInput()
					}
				} else {
					identifier("Event type", draft.type)
					if !draft.stateKey.isEmpty {
						identifier("State key", draft.stateKey)
					}
				}
			} footer: {
				if replacesExisting {
					Text("This already exists. Saving will replace its current content.")
				}
			}
			Section {
				JSONEditor(label: "Event content", text: $draft.content)
			} header: {
				Text("Content")
			} footer: {
				InvalidJSONLabel(text: draft.content)
			}
		}
	}

	private func identifier(_ title: String, _ value: String) -> some View {
		LabeledContent(title) {
			Text(value).font(.footnote.monospaced()).textSelection(.enabled)
		}
	}

	@ToolbarContentBuilder
	private var toolbar: some ToolbarContent {
		ToolbarItem(placement: .cancellationAction) {
			DiscardButton(title: "Discard changes", hasChanges: hasChanges).disabled(isSaving)
		}
		ToolbarItem(placement: .confirmationAction) {
			if isSaving {
				ProgressView()
			} else {
				Button(role: .confirm, action: save).disabled(!hasChanges || !draft.isValid)
			}
		}
	}

	private func save() {
		isSaving = true
		Task {
			defer { isSaving = false }
			do {
				let content = try draft.parsedContent()
				switch destination {
				case .state(let room):
					try await session.client.setState(draft.type, stateKey: draft.stateKey, content, in: room)
				case .accountData(let room):
					try await session.client.setAccountData(draft.type, content, roomID: room?.roomID)
				}
				dismiss()
			} catch {
				errorMessage = error.localizedDescription
			}
		}
	}
}
