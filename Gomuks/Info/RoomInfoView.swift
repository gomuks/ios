import GomuksKit
import SwiftUI

struct RoomInfoView: View {
	let room: RoomStore
	@Environment(Session.self) private var session
	@State private var isConfirmingLeave = false
	@State private var isEditing = false
	@State private var isConfirmingCall = false

	private var client: Client { session.client }

	private var canEdit: Bool {
		room.isStateLoaded && RoomDetails.eventTypes.contains { room.canSendState($0, as: client.userID) }
	}

	var body: some View {
		let meta = room.meta
		List {
			Section {
				VStack(spacing: 8) {
					AvatarButton(avatar: AvatarView(room: meta, size: 96))
					Text(meta.displayName).font(.title2.bold()).multilineTextAlignment(.center)
					if let alias = meta.canonicalAlias {
						Text(alias).font(.subheadline).foregroundStyle(.secondary).textSelection(.enabled)
					}
				}
				.frame(maxWidth: .infinity)
			}
			.listRowBackground(Color.clear)
			if let topic = room.stateEvent(EventType.roomTopic), let text = topic.content["topic"]?.nonEmptyString {
				Section("Topic") {
					RichTextView(text: RichText(topic.localContent, fallback: text), roomID: room.roomID)
				}
			} else if let topic = meta.topic {
				Section("Topic") { Text(topic) }
			}
			Section {
				NavigationLink(value: Panel.members(room.roomID)) {
					Label("Members", systemImage: "person.2").badge(meta.joinedMemberCount ?? 0)
				}
				NavigationLink(value: Panel.pinnedMessages(room.roomID)) {
					Label("Pinned messages", systemImage: "pin").badge(room.pinnedEvents.count)
				}
				NavigationLink(value: Panel.search(room.roomID)) {
					Label("Search messages", systemImage: "magnifyingglass")
				}
				NavigationLink(value: Panel.notifications(room.roomID)) {
					Label("Mentions", systemImage: "at")
				}
				if let userID = meta.dmUserID {
					NavigationLink(value: Panel.user(userID, roomID: room.roomID)) {
						Label("View user", systemImage: "person.crop.circle")
					}
				}
				if client.canCall(in: room) {
					CallButton(room: room, isConfirming: $isConfirmingCall)
				}
			}
			Section {
				Toggle(isOn: Binding { client.isMuted(room.roomID) } set: { muted in
					session.perform { try await client.setMuted(room.roomID, muted) }
				}) {
					Label("Mute", systemImage: "bell.slash")
				}
				tagToggle("Favorite", icon: "star", tag: "m.favourite")
				tagToggle("Low priority", icon: "arrow.down.to.line", tag: "m.lowpriority")
			}
			Section("Preferences") {
				NavigationLink("On all devices") { PreferenceList(level: .roomAccount, room: room) }
				NavigationLink("On this device") { PreferenceList(level: .roomDevice, room: room) }
			}
			Section("Details") {
				LabeledContent("Encryption", value: meta.isEncrypted ? "Enabled" : "Not enabled")
				if room.isStateLoaded {
					let details = RoomDetails(room)
					LabeledContent("Who can join", value: RoomEditor.joinRuleName(details.joinRule))
					LabeledContent("Who can read history", value: RoomEditor.historyVisibilityName(details.historyVisibility))
				}
				if let version = room.stateEvent(EventType.create)?.content["room_version"]?.nonEmptyString {
					LabeledContent("Room version", value: version)
				}
				LabeledContent("Room ID") {
					Text(room.roomID).font(.caption.monospaced()).textSelection(.enabled)
				}
				NavigationLink("Room state", value: Panel.roomState(room.roomID))
				NavigationLink("Room account data", value: Panel.accountData(roomID: room.roomID))
				if let predecessor = meta.predecessorRoomID {
					Button("Open previous room") {
						let via = room.stateEvent(EventType.create).map { [MatrixID.serverName($0.sender)] } ?? []
						session.open(predecessor, via: via, from: room.roomID)
					}
				}
			}
			Section {
				if let link = MatrixURI.matrixTo(
					meta.canonicalAlias ?? room.roomID,
					via: meta.canonicalAlias == nil ? room.viaServers(ownUserID: client.userID) : []
				) {
					ShareLink("Share room", item: link)
				}
				Button("Leave room", systemImage: "rectangle.portrait.and.arrow.right", role: .destructive) {
					isConfirmingLeave = true
				}
				.confirmationDialog("Leave \(meta.displayName)?", isPresented: $isConfirmingLeave, titleVisibility: .visible) {
					Button("Leave", role: .destructive) {
						session.perform {
							try await client.leaveRoom(room.roomID)
							session.selectedRoomID = nil
							session.panel = nil
						}
					}
				}
			}
		}
		.navigationTitle(meta.type == "m.space" ? "Space info" : "Room info")
		.toolbar {
			if canEdit {
				ToolbarItem(placement: .topBarLeading) {
					Button("Edit") { isEditing = true }
				}
			}
		}
		.modifier(CallConfirmation(room: room, isPresented: $isConfirmingCall))
		.sheet(isPresented: $isEditing) { RoomEditor(room: room) }
		.task { try? await client.loadRoomState(room) }
	}

	private func tagToggle(_ title: String, icon: String, tag: String) -> some View {
		Toggle(isOn: Binding { room.accountData[EventType.tag]?["tags"]?[tag] != nil } set: { isTagged in
			session.perform { try await client.setTag(tag, isTagged, on: room) }
		}) {
			Label(title, systemImage: icon)
		}
	}
}
