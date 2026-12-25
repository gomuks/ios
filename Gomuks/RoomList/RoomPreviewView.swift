import GomuksKit
import SwiftUI

/// Shown for invites and links to rooms that the user hasn't joined.
struct RoomPreviewView: View {
	let roomIDOrAlias: String
	let via: [String]
	let invite: InvitedRoom?

	@Environment(Session.self) private var session
	@State private var summary: JSONValue?
	@State private var errorMessage: String?
	@State private var isLoading = true
	@State private var isWorking = false
	@State private var knockReason = ""

	private var client: Client { session.client }

	private var viaServers: [String] {
		if via.isEmpty, let inviter = invite?.invitedBy {
			return [MatrixID.serverName(inviter)]
		}
		return via
	}

	private var name: String {
		summary?["name"]?.nonEmptyString ?? summary?["canonical_alias"]?.nonEmptyString ?? invite?.name ?? roomIDOrAlias
	}

	private var showsAvatar: Bool { invite == nil || session.preferences.bool(.showInviteAvatars) }
	private var joinRule: String { summary?["join_rule"]?.nonEmptyString ?? invite?.joinRule ?? "invite" }
	private var canKnock: Bool { invite == nil && ["knock", "knock_restricted"].contains(joinRule) }

	private var requiresKnock: Bool {
		guard canKnock, joinRule == "knock_restricted" else {
			return canKnock
		}
		return !(summary?["allowed_room_ids"]?.stringArray ?? []).contains { session.store.room($0) != nil }
	}

	var body: some View {
		ScrollView {
			VStack(spacing: 16) {
				if let invite, let inviter = invite.invitedBy, invite.dmUserID == nil {
					HStack(spacing: 6) {
						AvatarView(
							id: inviter, name: invite.inviterProfile?.displayName,
							url: showsAvatar ? invite.inviterProfile?.avatarURL : nil, size: 24
						)
						Text("\(Text(MatrixID.displayName(inviter, invite.inviterProfile)).bold()) invited you to")
					}
				}
				AvatarButton(avatar: AvatarView(
					id: invite?.dmUserID ?? roomIDOrAlias, name: name,
					url: showsAvatar ? summary?["avatar_url"]?.nonEmptyString ?? invite?.avatar : nil, size: 112
				))
				Text(name).font(.title.bold()).multilineTextAlignment(.center)
				if let count = summary?["num_joined_members"]?.int, count > 0 {
					Label("^[\(count) member](inflect: true)", systemImage: "person.2").foregroundStyle(.secondary)
				} else if isLoading {
					ProgressView()
				}
				if let topic = summary?["topic"]?.nonEmptyString ?? invite?.topic {
					Text(topic).multilineTextAlignment(.center).foregroundStyle(.secondary)
				}
				if canKnock {
					TextField("Why do you want to join this room?", text: $knockReason)
						.textFieldStyle(.roundedBorder)
				}
				if let errorMessage {
					Label(errorMessage, systemImage: "exclamationmark.triangle").foregroundStyle(.red)
				}
				metadata
			}
			.padding()
			.frame(maxWidth: 500)
			.frame(maxWidth: .infinity)
		}
		.safeAreaInset(edge: .bottom) { buttons }
		.task { await loadSummary() }
	}

	private var buttons: some View {
		HStack(spacing: 12) {
			if let invite {
				Button(role: .destructive) {
					run {
						try await client.leaveRoom(invite.roomID)
						session.selectedRoomID = nil
					}
				} label: {
					Text("Reject").frame(maxWidth: .infinity)
				}
				.buttonStyle(.glass)
			}
			Button {
				run {
					if requiresKnock {
						try await client.knockRoom(roomIDOrAlias, via: viaServers, reason: knockReason)
						session.panel = nil
					} else {
						let roomID = try await client.joinRoom(roomIDOrAlias, via: viaServers, isInvite: invite != nil)
						session.openRoom(roomID)
					}
				}
			} label: {
				Text(requiresKnock ? "Ask to join" : invite == nil ? "Join room" : "Accept").frame(maxWidth: .infinity)
			}
			.buttonStyle(.glassProminent)
		}
		.controlSize(.extraLarge)
		.disabled(isWorking)
		.padding()
		.frame(maxWidth: 500)
	}

	private var metadata: some View {
		DisclosureGroup(invite == nil ? "Room details" : "Invite details") {
			Grid(alignment: .leadingFirstTextBaseline, horizontalSpacing: 12, verticalSpacing: 6) {
				detail("Room", roomIDOrAlias)
				detail("Invited by", invite?.invitedBy)
				detail("Alias", summary?["canonical_alias"]?.nonEmptyString ?? invite?.canonicalAlias)
				detail("Encryption", summary?["encryption"]?.nonEmptyString ?? invite?.encryption)
				detail("Join rule", joinRule)
				detail("Version", summary?["room_version"]?.nonEmptyString ?? invite?.roomVersion)
			}
			.font(.footnote)
			.textSelection(.enabled)
			.padding(.top, 8)
			.frame(maxWidth: .infinity, alignment: .leading)
		}
	}

	@ViewBuilder
	private func detail(_ title: String, _ value: String?) -> some View {
		if let value {
			GridRow {
				Text(title).foregroundStyle(.secondary)
				Text(value)
			}
		}
	}

	private func run(_ action: @escaping @MainActor () async throws -> Void) {
		isWorking = true
		errorMessage = nil
		Task {
			defer { isWorking = false }
			do {
				try await action()
			} catch {
				errorMessage = error.localizedDescription
			}
		}
	}

	private func loadSummary() async {
		defer { isLoading = false }
		do {
			summary = try await client.getRoomSummary(roomIDOrAlias, via: viaServers)
		} catch is CancellationError {
		} catch {
			if invite == nil {
				errorMessage = "Failed to load room info: \(error.localizedDescription)"
			}
		}
	}
}
