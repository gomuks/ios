import GomuksKit
import SwiftUI

struct CreateRoomView: View {
	@Environment(Session.self) private var session
	@Environment(\.dismiss) private var dismiss
	@State private var draft = RoomDraft()
	@State private var isConfirmingDiscard = false
	@State private var isCreating = false
	@FocusState private var focusedInvite: UUID?

	private var hasChanges: Bool { draft != RoomDraft() }
	private var serverName: String { MatrixID.serverName(session.client.userID) }

	var body: some View {
		NavigationStack {
			form
				.disabled(isCreating)
				.navigationTitle(draft.kind == .space ? "Create space" : "Create room")
				.navigationBarTitleDisplayMode(.inline)
				.toolbar { toolbar }
		}
		.interactiveDismissDisabled(isCreating || hasChanges)
	}

	private var form: some View {
		Form {
			Section {
				Picker("Type", selection: $draft.kind) {
					ForEach(RoomDraft.Kind.allCases, id: \.self) { Text($0.title) }
				}
				.pickerStyle(.segmented)
				.labelsHidden()
			}
			.listRowBackground(Color.clear)
			.listRowInsets(EdgeInsets())
			Section {
				TextField("Name", text: $draft.name)
				TextField("Topic", text: $draft.topic, axis: .vertical)
					.lineLimit(1...10)
			}
			Section("Address") {
				HStack(spacing: 2) {
					Text("#").foregroundStyle(.secondary).accessibilityHidden(true)
					TextField("Optional", text: $draft.aliasLocalpart)
						.identifierInput()
						.accessibilityLabel("Address")
					Text(":\(serverName)").foregroundStyle(.secondary).lineLimit(1).truncationMode(.middle)
				}
			}
			Section {
				Picker("Access", selection: $draft.preset) {
					ForEach(RoomDraft.Preset.allCases, id: \.self) { Text($0.title) }
				}
				Toggle("Encrypted", isOn: $draft.isEncrypted)
			} footer: {
				Text(draft.preset.explanation)
			}
			inviteSection
			Section {
				NavigationLink("Advanced options") {
					AdvancedRoomOptions(draft: $draft, serverName: serverName)
				}
			}
		}
	}

	private var inviteSection: some View {
		Section("Invite") {
			ForEach($draft.invites) { $invite in
				HStack {
					TextField("@user:\(serverName)", text: $invite.userID)
						.identifierInput()
						.focused($focusedInvite, equals: invite.id)
						.accessibilityLabel("User ID")
					RemoveButton { draft.invites.removeAll { $0.id == invite.id } }
				}
			}
			Button("Add user", systemImage: "person.badge.plus") {
				let invite = RoomDraft.Invite()
				draft.invites.append(invite)
				focusedInvite = invite.id
			}
		}
	}

	@ToolbarContentBuilder
	private var toolbar: some ToolbarContent {
		ToolbarItem(placement: .cancellationAction) {
			Button(role: .cancel) {
				if hasChanges {
					isConfirmingDiscard = true
				} else {
					dismiss()
				}
			}
			.disabled(isCreating)
			.confirmationDialog("Discard room?", isPresented: $isConfirmingDiscard) {
				Button("Discard", role: .destructive) { dismiss() }
			}
		}
		ToolbarItem(placement: .confirmationAction) {
			if isCreating {
				ProgressView()
			} else {
				Button("Create", action: create)
			}
		}
	}

	private func create() {
		isCreating = true
		session.perform {
			defer { isCreating = false }
			let roomID = try await session.client.createRoom(draft)
			if draft.kind == .space {
				session.panel = nil
				session.filter = .space(roomID)
			} else {
				session.openRoom(roomID)
			}
		}
	}
}

private struct AdvancedRoomOptions: View {
	@Binding var draft: RoomDraft
	let serverName: String

	@Environment(Session.self) private var session
	@State private var calculatedRoomID: String?

	var body: some View {
		Form {
			Section {
				Toggle("Direct chat", isOn: $draft.isDirect)
				field("Room version", prompt: "Server default", text: $draft.roomVersion)
			}
			Section {
				if draft.hasDerivedRoomID {
					field("Creation timestamp", prompt: "Current time", text: $draft.createTimestamp)
						.keyboardType(.numberPad)
					if !draft.createTimestamp.isEmpty {
						LabeledContent("Room ID") {
							Text(calculatedRoomID ?? "Unknown").font(.caption.monospaced()).textSelection(.enabled)
						}
					}
				} else {
					field("Room ID", prompt: "!meow:\(serverName)", text: $draft.customRoomID)
				}
			} footer: {
				Text(draft.hasDerivedRoomID
					? "In milliseconds. Only works if the server supports custom timestamps."
					: "Only works if the server supports custom room IDs.")
			}
			jsonSection("Power level override", text: $draft.powerLevelOverride)
			jsonSection("Creation content", text: $draft.creationContent)
			ForEach($draft.initialState) { $event in
				Section {
					HStack {
						TextField("Event type", text: $event.type).identifierInput()
						RemoveButton { draft.initialState.removeAll { $0.id == event.id } }
					}
					TextField("State key", text: $event.stateKey).identifierInput()
					JSONEditor(label: "Event content", text: $event.content)
				} header: {
					Text("Initial state")
				} footer: {
					InvalidJSONLabel(text: event.content)
				}
			}
			Section {
				Button("Add initial state event", systemImage: "plus") {
					draft.initialState.append(RoomDraft.StateEvent())
				}
			}
		}
		.navigationTitle("Advanced options")
		.navigationBarTitleDisplayMode(.inline)
		.task(id: [draft.roomVersion, draft.createTimestamp, draft.creationContent]) {
			do {
				try await Task.sleep(for: .milliseconds(calculatedRoomID == nil ? 0 : 500))
				let roomID = try await session.client.calculateRoomID(draft)
				try Task.checkCancellation()
				calculatedRoomID = roomID
			} catch is CancellationError {
			} catch {
				calculatedRoomID = nil
			}
		}
	}

	private func field(_ title: String, prompt: String, text: Binding<String>) -> some View {
		LabeledContent(title) {
			TextField(prompt, text: text)
				.identifierInput()
				.multilineTextAlignment(.trailing)
		}
	}

	private func jsonSection(_ title: String, text: Binding<String>) -> some View {
		Section {
			JSONEditor(label: title, text: text)
		} header: {
			Text(title)
		} footer: {
			InvalidJSONLabel(text: text.wrappedValue)
		}
	}
}

private struct InvalidJSONLabel: View {
	let text: String

	var body: some View {
		if !RoomDraft.isValidJSON(text) {
			Text("Not a valid JSON object").foregroundStyle(.red)
		}
	}
}

private struct RemoveButton: View {
	let action: () -> Void

	var body: some View {
		Button("Remove", systemImage: "minus.circle.fill", role: .destructive, action: action)
			.labelStyle(.iconOnly)
			.buttonStyle(.borderless)
			.foregroundStyle(.red)
	}
}

extension View {
	fileprivate func identifierInput() -> some View {
		textInputAutocapitalization(.never).autocorrectionDisabled()
	}
}

extension RoomDraft.Kind {
	fileprivate var title: String {
		switch self {
		case .room: "Room"
		case .directChat: "Direct chat"
		case .space: "Space"
		}
	}
}

extension RoomDraft.Preset {
	fileprivate var title: String {
		switch self {
		case .publicChat: "Public"
		case .privateChat: "Private"
		case .trustedPrivateChat: "Trusted private"
		}
	}

	fileprivate var explanation: String {
		switch self {
		case .publicChat: "Anyone can join."
		case .privateChat: "Only invited users can join."
		case .trustedPrivateChat: "Only invited users can join, and they get the same permissions as you."
		}
	}
}
