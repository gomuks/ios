import GomuksKit
import SwiftUI

struct MemberListView: View {
	let room: RoomStore
	@Environment(Session.self) private var session
	@State private var query = ""
	@State private var isLoading = true
	@State private var allMembers: [RoomMember] = []

	var body: some View {
		let members = allMembers.matching(query)
		let defaultPowerLevel = room.powerLevels.usersDefault
		List(members) { member in
			NavigationLink(value: Panel.user(member.userID, roomID: room.roomID)) {
				HStack(spacing: 12) {
					AvatarView(userID: member.userID, profile: member.profile)
					VStack(alignment: .leading) {
						Text(member.displayName).lineLimit(1)
						Text(member.userID).font(.caption).foregroundStyle(.secondary).lineLimit(1)
					}
					Spacer()
					status(member, defaultPowerLevel)
				}
			}
		}
		.listStyle(.plain)
		.overlay {
			if members.isEmpty, !query.isEmpty {
				ContentUnavailableView.search(text: query)
			}
		}
		.navigationTitle("Members")
		.navigationSubtitle(isLoading ? Text("Loading…") : Text("^[\(allMembers.count) member](inflect: true)"))
		.searchable(text: $query, placement: .navigationBarDrawer(displayMode: .always), prompt: "Search members")
		.autocorrectionDisabled()
		.textInputAutocapitalization(.never)
		.task(id: room.stateRevision) { allMembers = await room.members() }
		.task {
			defer { isLoading = false }
			do {
				try await session.client.loadRoomState(room)
				try await session.client.loadMembers(room)
			} catch {
				session.errorMessage = error.localizedDescription
			}
		}
	}

	@ViewBuilder
	private func status(_ member: RoomMember, _ defaultPowerLevel: Int) -> some View {
		Group {
			if member.profile.membership == "invite" {
				Text("Invited")
			} else if member.profile.membership == "knock" {
				Text("Wants to join")
			} else if member.powerLevel == .max {
				Text("Creator")
			} else if member.powerLevel != defaultPowerLevel {
				Text(member.powerLevel, format: .number)
			}
		}
		.font(.caption)
		.foregroundStyle(.secondary)
	}
}
