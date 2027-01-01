import GomuksKit
import SwiftUI

/// Opens the current call, or asks for confirmation using `CallConfirmation` if the user isn't in the call of the room.
struct CallButton: View {
	let room: RoomStore
	@Binding var isConfirming: Bool
	@Environment(Session.self) private var session
	@Environment(CallManager.self) private var calls

	var body: some View {
		if calls.isActive(in: room.roomID, of: session) {
			Button("Return to call", systemImage: "phone.fill") {
				session.panel = nil
				calls.isExpanded = true
			}
		} else {
			Button("Call", systemImage: "phone") { isConfirming = true }
		}
	}
}

struct CallConfirmation: ViewModifier {
	let room: RoomStore
	@Binding var isPresented: Bool
	@Environment(Session.self) private var session
	@Environment(CallManager.self) private var calls

	private var title: String {
		let name = room.meta.displayName
		if room.rtc?.members.isEmpty == false {
			return "Join the call in \(name)?"
		}
		return room.meta.dmUserID == nil ? "Start a call in \(name)?" : "Call \(name)?"
	}

	func body(content: Content) -> some View {
		content.alert(title, isPresented: $isPresented) {
			Button("Voice Call") { start(hasVideo: false) }
			Button("Video Call") { start(hasVideo: true) }
			Button("Cancel", role: .cancel) {}
		}
	}

	private func start(hasVideo: Bool) {
		session.panel = nil
		calls.start(in: room, of: session, hasVideo: hasVideo)
	}
}

/// Shows that there's a call in the room that the user hasn't joined on this device.
struct OngoingCallBanner: View {
	let room: RoomStore
	@Environment(Session.self) private var session
	@Environment(CallManager.self) private var calls

	private var userIDs: [String] {
		var seen: Set<String> = []
		return (room.rtc?.members ?? []).map(\.userID).filter { seen.insert($0).inserted }
	}

	private var names: String {
		userIDs.map { $0 == session.client.userID ? "You (on another device)" : room.displayName($0) }
			.formatted(.list(type: .and))
	}

	var body: some View {
		if !userIDs.isEmpty, !calls.isActive(in: room.roomID, of: session) {
			HStack(spacing: 12) {
				HStack(spacing: -10) {
					ForEach(userIDs.prefix(3), id: \.self) { userID in
						AvatarView(userID: userID, profile: room.member(userID), size: 32)
					}
				}
				VStack(alignment: .leading) {
					Text("Ongoing call").font(.subheadline.weight(.semibold))
					Text(names).font(.caption).foregroundStyle(.secondary)
				}
				.lineLimit(1)
				.frame(maxWidth: .infinity, alignment: .leading)
				.accessibilityElement(children: .combine)
				if session.client.canCall(in: room) {
					Button("Join") { calls.start(in: room, of: session, hasVideo: false) }
						.buttonStyle(.glassProminent)
						.accessibilityIdentifier("join-call")
				}
			}
			.dynamicTypeSize(...DynamicTypeSize.accessibility2)
			.padding(.leading, 12)
			.padding(.trailing, 8)
			.padding(.vertical, 8)
			.glassEffect(.regular, in: .rect(cornerRadius: 26))
			.padding(.horizontal, 12)
			.padding(.vertical, 6)
			.task(id: userIDs) { userIDs.forEach { session.client.requestMember($0, in: room) } }
			.transition(.move(edge: .top).combined(with: .opacity))
		}
	}
}
