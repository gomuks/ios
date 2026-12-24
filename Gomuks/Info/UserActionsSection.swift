import GomuksKit
import SwiftUI

struct UserActionsSection: View {
	let userID: String
	let room: RoomStore?

	@Environment(Session.self) private var session
	@State private var pendingAction: Client.MembershipAction?
	@State private var isCreatingDM = false
	@State private var isConfirmingRedaction = false
	@State private var isEditingPowerLevel = false
	@State private var remainingRedactions = 0
	@State private var reason = ""
	@State private var powerLevel = ""

	private var client: Client { session.client }
	private var isSelf: Bool { userID == client.userID }

	var body: some View {
		Section("Actions") {
			if !isSelf, room?.meta.dmUserID != userID {
				dmButton
			}
			if let room {
				moderation(room)
			}
			if !isSelf {
				let isIgnored = client.isIgnored(userID)
				Button(
					isIgnored ? "Unignore" : "Ignore", systemImage: isIgnored ? "eye" : "eye.slash",
					role: isIgnored ? nil : .destructive
				) {
					session.perform { try await client.setIgnored(userID, !isIgnored) }
				}
			}
		}
		.alert(
			pendingAction.map { "\($0.rawValue.capitalized) user" } ?? "",
			isPresented: Binding { pendingAction != nil } set: { if !$0 { pendingAction = nil } },
			presenting: pendingAction
		) { action in
			TextField("Reason (optional)", text: $reason)
			Button(action.rawValue.capitalized, role: action == .invite || action == .unban ? nil : .destructive) {
				perform(action, redactEvents: false)
			}
			if action == .ban {
				Button("Ban and remove messages", role: .destructive) { perform(action, redactEvents: true) }
			}
			Button("Cancel", role: .cancel) { reason = "" }
		} message: { action in
			Text("Are you sure you want to \(action.rawValue) \(userID)?")
		}
	}

	@ViewBuilder
	private func moderation(_ room: RoomStore) -> some View {
		let powerLevels = room.powerLevels
		let membership = room.stateEvent(EventType.member, userID)?.content["membership"]?.string ?? "leave"
		let level = powerLevels.level(of: userID)
		let ownLevel = powerLevels.level(of: client.userID)

		powerLevelRow(room, powerLevels, level: level, ownLevel: ownLevel)
		if membership == "leave" || membership == "knock", powerLevels.can(client.userID, .invite) {
			Button(membership == "knock" ? "Accept join request" : "Invite", systemImage: "person.badge.plus") {
				pendingAction = .invite
			}
		}
		if ["knock", "invite", "join"].contains(membership), powerLevels.can(client.userID, .kick, target: userID) {
			Button(
				membership == "join" ? "Kick" : membership == "invite" ? "Revoke invitation" : "Reject join request",
				systemImage: "person.badge.minus", role: .destructive
			) {
				pendingAction = .kick
			}
		}
		if powerLevels.can(client.userID, .ban, target: userID) {
			Button(
				membership == "ban" ? "Unban" : "Ban", systemImage: "nosign", role: membership == "ban" ? nil : .destructive
			) {
				pendingAction = membership == "ban" ? .unban : .ban
			}
		}
		if ownLevel >= powerLevels.level(forEvent: EventType.redaction),
			isSelf || powerLevels.can(client.userID, .redact) {
			redactButton(room)
		}
	}

	@ViewBuilder
	private func powerLevelRow(_ room: RoomStore, _ powerLevels: PowerLevels, level: Int, ownLevel: Int) -> some View {
		let isCreator = powerLevels.isCreator(userID)
		let canEdit = !isCreator && ownLevel >= powerLevels.level(forEvent: EventType.powerLevels, state: true)
			&& (ownLevel > level || !powerLevels.hasExplicitLevel(userID) || isSelf)
		Button {
			powerLevel = String(level)
			isEditingPowerLevel = true
		} label: {
			LabeledContent {
				Text(isCreator ? "Creator" : level.formatted())
			} label: {
				Label("Power level", systemImage: "shield")
			}
		}
		.foregroundStyle(.primary)
		.disabled(!canEdit)
		.alert("Power level", isPresented: $isEditingPowerLevel) {
			TextField("Power level", text: $powerLevel).keyboardType(.numbersAndPunctuation)
			Button("Save") {
				guard let newLevel = Int(powerLevel) else {
					return
				}
				session.perform { try await client.setPowerLevel(userID, min(newLevel, ownLevel), in: room) }
			}
			Button("Cancel", role: .cancel) {}
		} message: {
			Text("The highest level you can set is \(ownLevel == .max ? "unlimited" : ownLevel.formatted()).")
		}
	}

	private func redactButton(_ room: RoomStore) -> some View {
		let events = room.timeline.filter {
			$0.sender == userID && $0.redactedBy == nil && $0.stateKey == nil && !$0.isLocalEcho
		}
		return Button(
			remainingRedactions > 0 ? "Removing, \(remainingRedactions) left" : "Remove recent messages",
			systemImage: "trash", role: .destructive
		) {
			isConfirmingRedaction = true
		}
		.disabled(events.isEmpty || remainingRedactions > 0)
		.alert("Remove \(events.count) messages?", isPresented: $isConfirmingRedaction) {
			TextField("Reason (optional)", text: $reason)
			Button("Remove", role: .destructive) { redact(events, in: room) }
			Button("Cancel", role: .cancel) { reason = "" }
		} message: {
			Text("Only messages that have been loaded in the timeline are removed.")
		}
	}

	private func perform(_ action: Client.MembershipAction, redactEvents: Bool) {
		let reason = reason
		self.reason = ""
		guard let room else {
			return
		}
		session.perform {
			try await client.setMembership(userID, action, in: room, reason: reason, redactEvents: redactEvents)
		}
	}

	private func redact(_ events: [Event], in room: RoomStore) {
		let reason = reason
		self.reason = ""
		remainingRedactions = events.count
		session.perform {
			defer { remainingRedactions = 0 }
			for event in events {
				try await client.redact(event.eventID, in: room, reason: reason)
				remainingRedactions -= 1
			}
		}
	}

	@ViewBuilder
	private var dmButton: some View {
		if let existingRoomID = client.existingDM(with: userID) {
			Button("Go to DM", systemImage: "bubble.left") { session.openRoom(existingRoomID) }
		} else {
			Button(isCreatingDM ? "Creating DM…" : "Create DM", systemImage: "plus.bubble") {
				isCreatingDM = true
				session.perform {
					defer { isCreatingDM = false }
					session.openRoom(try await client.createDM(with: userID))
				}
			}
			.disabled(isCreatingDM)
		}
	}
}
