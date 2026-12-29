import GomuksKit
import SwiftUI

/// Adds the current and incoming calls on top of the app.
struct CallInterface: ViewModifier {
	@Environment(CallManager.self) private var calls

	func body(content: Content) -> some View {
		ZStack {
			VStack(spacing: 0) {
				if let active = calls.active, !calls.isExpanded {
					CallBar(call: active.call)
						.modifier(CallEnvironment(session: active.session, roomID: active.call.roomID))
						.transition(.move(edge: .top).combined(with: .opacity))
				}
				content
			}
			.accessibilityHidden(isCovered)
			if let active = calls.active, isCovered {
				CallView(call: active.call)
					.modifier(CallEnvironment(session: active.session, roomID: active.call.roomID))
					.transition(.move(edge: .bottom))
					.zIndex(1)
			}
		}
		.animation(.spring(duration: 0.35, bounce: 0), value: calls.isExpanded)
		.animation(.spring(duration: 0.35, bounce: 0), value: calls.active?.call.id)
		.modifier(IncomingCallBanner())
		.onChange(of: isCovered) { _, isCovered in
			if isCovered {
				UIApplication.shared.sendAction(#selector(UIResponder.resignFirstResponder), to: nil, from: nil, for: nil)
			}
		}
		.alert(
			"Call ended", isPresented: Binding { calls.message != nil } set: { if !$0 { calls.message = nil } }
		) {
		} message: {
			Text(calls.message ?? "")
		}
	}

	private var isCovered: Bool { calls.active != nil && calls.isExpanded }
}

/// Calls can belong to another backend than the one that's being displayed.
private struct CallEnvironment: ViewModifier {
	let session: Session
	let roomID: String

	func body(content: Content) -> some View {
		content
			.modifier(Themed(roomID: roomID))
			.environment(session)
			.environment(session.client)
	}
}

/// A minimized call.
private struct CallBar: View {
	let call: CallSession
	@Environment(CallManager.self) private var calls
	@Environment(\.theme) private var theme

	var body: some View {
		HStack(spacing: 4) {
			Button {
				calls.isExpanded = true
			} label: {
				HStack {
					Image(systemName: "phone.fill").accessibilityHidden(true)
					Text(call.room.meta.displayName).fontWeight(.semibold)
					CallStatus(call: call)
					Spacer(minLength: 0)
				}
				.lineLimit(1)
				.frame(minHeight: 44)
				.contentShape(.rect)
			}
			.accessibilityHint("Returns to the call")
			.accessibilityIdentifier("call-bar")
			Group {
				MicrophoneButton(call: call)
				Button("Leave call", systemImage: "phone.down.fill", action: calls.hangUp)
			}
			.labelStyle(.iconOnly)
			.frame(width: 44, height: 44)
			.contentShape(.rect)
		}
		.buttonStyle(.plain)
		.font(.subheadline)
		.dynamicTypeSize(...DynamicTypeSize.accessibility2)
		.foregroundStyle(theme.onAccent)
		.padding(.leading, 16)
		.padding(.trailing, 8)
		.background {
			theme.accent.ignoresSafeArea(edges: [.top, .horizontal])
			PictureInPictureSource(controller: calls.pictureInPicture)
		}
	}
}

/// Incoming calls on devices where the system doesn't show them.
struct IncomingCallBanner: ViewModifier {
	@Environment(CallManager.self) private var calls
	@Environment(SessionManager.self) private var sessions

	func body(content: Content) -> some View {
		content
			.overlay(alignment: .top) {
				if !calls.usesSystemInterface, let incoming = calls.incoming.first,
					let session = sessions.sessions[incoming.room.backendID] {
					banner(incoming, room: session.store.room(incoming.room.roomID))
						.modifier(CallEnvironment(session: session, roomID: incoming.room.roomID))
						.id(incoming.id)
						.transition(.move(edge: .top).combined(with: .opacity))
				}
			}
			.animation(.spring(duration: 0.35, bounce: 0), value: calls.incoming)
	}

	private func banner(_ incoming: CallManager.IncomingCall, room: RoomStore?) -> some View {
		HStack(spacing: 12) {
			AvatarView(
				id: room?.meta.dmUserID ?? incoming.room.roomID, name: incoming.callerName, url: room?.meta.avatar, size: 44
			)
			VStack(alignment: .leading) {
				Text(incoming.callerName).font(.headline)
				Text("Incoming call").font(.subheadline).foregroundStyle(.secondary)
			}
			.lineLimit(1)
			.frame(maxWidth: .infinity, alignment: .leading)
			.accessibilityElement(children: .combine)
			Button("Decline", systemImage: "phone.down.fill") { calls.decline(incoming.id) }
				.buttonStyle(CallButtonStyle(color: .red, size: 44))
			Button("Answer with video", systemImage: "video.fill") { calls.answer(incoming.id, hasVideo: true) }
				.buttonStyle(CallButtonStyle(color: .green, size: 44))
			Button("Answer", systemImage: "phone.fill") { calls.answer(incoming.id) }
				.buttonStyle(CallButtonStyle(color: .green, size: 44))
		}
		.dynamicTypeSize(...DynamicTypeSize.accessibility1)
		.padding(12)
		.background(.regularMaterial, in: .rect(cornerRadius: 28))
		.shadow(color: .black.opacity(0.2), radius: 16)
		.frame(maxWidth: 440)
		.padding(8)
	}
}
