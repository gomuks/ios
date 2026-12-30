import GomuksKit
import SwiftUI

struct RoomStateView: View {
	let room: RoomStore
	@Environment(Session.self) private var session
	@State private var isLoadingState = false
	@State private var isResettingTimeline = false

	var body: some View {
		let state = room.allState()
		List {
			Section {
				actionButton(
					loadTitle, systemImage: "arrow.trianglehead.2.clockwise", isRunning: $isLoadingState, action: loadState
				)
				actionButton(
					"Reset timeline", systemImage: "clock.arrow.trianglehead.counterclockwise.rotate.90",
					isRunning: $isResettingTimeline
				) {
					try await session.client.resetTimeline(room)
				}
				.disabled(room.isPaginating)
			}
			Section {
				ForEach(state.keys.sorted(), id: \.self) { type in
					typeRow(type, keys: (state[type] ?? [:]).keys.sorted())
				}
			}
			.font(.footnote.monospaced())
		}
		.navigationTitle("Room state")
		.toolbar { NewEventButton(destination: .state(room)) }
		.task { session.perform { try await session.client.loadRoomState(room) } }
	}

	private var loadTitle: String {
		if !room.isStateLoaded {
			"Load room state and members"
		} else if !room.hasFullMemberList {
			"Load room members"
		} else {
			"Resync full room state"
		}
	}

	private func loadState() async throws {
		if room.isStateLoaded, room.hasFullMemberList {
			try await session.client.resyncRoomState(room)
		} else {
			try await session.client.loadMembers(room)
		}
	}

	private func actionButton(
		_ title: String, systemImage: String, isRunning: Binding<Bool>, action: @escaping @MainActor () async throws -> Void
	) -> some View {
		Button {
			isRunning.wrappedValue = true
			session.perform {
				defer { isRunning.wrappedValue = false }
				try await action()
			}
		} label: {
			HStack {
				Label(title, systemImage: systemImage)
				if isRunning.wrappedValue {
					Spacer()
					ProgressView()
				}
			}
		}
		.disabled(isRunning.wrappedValue)
	}

	@ViewBuilder
	private func typeRow(_ type: String, keys: [String]) -> some View {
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
	let destination: EventDraft.Destination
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
				destination: destination, original: content,
				draft: EventDraft(type: type, stateKey: stateKey, editing: content ?? [:])
			)
		}
	}
}

private struct NewEventButton: ToolbarContent {
	let destination: EventDraft.Destination
	@State private var isCreating = false

	var body: some ToolbarContent {
		ToolbarItem(placement: .topBarLeading) {
			Button("New event", systemImage: "plus") { isCreating = true }
				.sheet(isPresented: $isCreating) {
					EventEditor(destination: destination, original: nil, draft: EventDraft())
				}
		}
	}
}

private struct EventEditor: View {
	let destination: EventDraft.Destination

	@Environment(Session.self) private var session
	@Environment(\.dismiss) private var dismiss
	/// The content when the editor was opened, or nil for new events.
	@State private var original: JSONValue?
	@State private var initialDraft: EventDraft
	@State private var draft: EventDraft
	@State private var isSaving = false
	@State private var errorMessage: String?
	@State private var conflict: EventDraft.ConflictError?

	private var hasChanges: Bool { draft != initialDraft }
	private var isNew: Bool { original == nil }

	private var isState: Bool {
		if case .state = destination { true } else { false }
	}

	private var replacesExisting: Bool {
		isNew && session.store.content(of: draft, in: destination) != nil
	}

	private var title: String {
		switch destination {
		case .state: isNew ? "New state event" : "Edit state event"
		case .accountData: isNew ? "New account data" : "Edit account data"
		}
	}

	init(destination: EventDraft.Destination, original: JSONValue?, draft: EventDraft) {
		self.destination = destination
		_original = State(initialValue: original)
		_initialDraft = State(initialValue: draft)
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
		.alert(
			isNew ? "Replace existing content?" : "Replace newer changes?",
			isPresented: Binding { conflict != nil } set: { if !$0 { conflict = nil } },
			presenting: conflict
		) { conflict in
			Button("Replace", role: .destructive) { save(replacing: conflict.current) }
			Button("Keep editing", role: .cancel) {}
		} message: { _ in
			Text(isNew
				? "This already exists. Saving will replace its current content."
				: "This was changed somewhere else while you were editing it. Saving will overwrite those changes.")
		}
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
				Button(role: .confirm) { save(replacing: original) }.disabled(!hasChanges || !draft.isValid)
			}
		}
	}

	private func save(replacing expected: JSONValue?) {
		isSaving = true
		Task {
			defer { isSaving = false }
			do {
				try await session.client.save(draft, to: destination, replacing: expected)
				dismiss()
			} catch let error as EventDraft.ConflictError {
				conflict = error
			} catch {
				errorMessage = error.localizedDescription
			}
		}
	}
}
