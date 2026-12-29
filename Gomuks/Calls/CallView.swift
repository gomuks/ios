import AVKit
import GomuksKit
import SwiftUI

/// The call that the user is in, covering the entire window.
struct CallView: View {
	@Bindable var call: CallSession
	@Environment(CallManager.self) private var calls

	private var sharedScreens: [CallParticipant] { call.others.filter { $0.media.screen != nil } }

	var body: some View {
		VStack(spacing: 12) {
			header
			media
				.frame(maxWidth: .infinity, maxHeight: .infinity)
				.background { PictureInPictureSource(controller: calls.pictureInPicture) }
			CallControls(call: call)
		}
		.padding(.horizontal, 12)
		.padding(.bottom, 12)
		.background { Color(.systemBackground).ignoresSafeArea() }
		.accessibilityAddTraits(.isModal)
		.alert(
			"Something went wrong",
			isPresented: Binding { call.mediaError != nil } set: { if !$0 { call.mediaError = nil } }
		) {
		} message: {
			Text(call.mediaError ?? "")
		}
		.task(id: call.participants.map(\.userID)) {
			call.participants.forEach { call.client.requestMember($0.userID, in: call.room) }
		}
	}

	private var header: some View {
		HStack {
			Button("Minimize call", systemImage: "chevron.down") { calls.isExpanded = false }
				.buttonStyle(CallButtonStyle(size: 44))
				.keyboardShortcut(.cancelAction)
			VStack {
				Text(call.room.meta.displayName)
					.font(.headline)
				CallStatus(call: call)
					.font(.subheadline)
					.foregroundStyle(.secondary)
			}
			.lineLimit(1)
			.dynamicTypeSize(...DynamicTypeSize.accessibility2)
			.frame(maxWidth: .infinity)
			.accessibilityElement(children: .combine)
			Button("Switch camera", systemImage: "arrow.triangle.2.circlepath.camera") { calls.switchCamera() }
				.buttonStyle(CallButtonStyle(size: 44))
				.opacity(canSwitchCamera ? 1 : 0)
				.disabled(!canSwitchCamera)
				.accessibilityHidden(!canSwitchCamera)
		}
		.padding(.top, 4)
	}

	private var canSwitchCamera: Bool { call.localMedia.camera && !Platform.isMac }

	@ViewBuilder
	private var media: some View {
		if !sharedScreens.isEmpty {
			VStack(spacing: 8) {
				ForEach(sharedScreens) { CallTile(participant: $0, room: call.room, content: .screen) }
				ScrollView(.horizontal) {
					HStack(spacing: 8) {
						ForEach(call.participants) {
							CallTile(participant: $0, room: call.room).frame(width: 120)
						}
					}
				}
				.scrollIndicators(.hidden)
				.frame(height: 120)
			}
		} else if call.others.count > 1 {
			CallGrid(participants: call.participants, room: call.room)
		} else {
			Group {
				if let other = call.others.first {
					CallTile(participant: other, room: call.room, showsName: !call.isDirect || other.media.isMuted)
				} else {
					waiting
				}
			}
			.frame(maxWidth: .infinity, maxHeight: .infinity)
			.overlay(alignment: .bottomTrailing) {
				if let local = call.participants.first(where: \.isLocal), local.media.camera != nil {
					CallTile(participant: local, room: call.room, showsName: false)
						.frame(width: 110, height: 150)
						.padding(12)
						.shadow(radius: 8)
				}
			}
		}
	}

	private var waiting: some View {
		AvatarView(
			id: call.room.meta.dmUserID ?? call.roomID, name: call.room.meta.displayName, url: call.room.meta.avatar,
			size: 128
		)
	}
}

struct CallStatus: View {
	let call: CallSession

	var body: some View {
		switch call.state {
		case .joining, .connecting: Text("Connecting…")
		case .reconnecting: Text("Reconnecting…")
		case .ended: Text("Call ended")
		case .connected:
			if let startedAt = call.startedAt, !call.others.isEmpty {
				Text(startedAt, style: .timer).monospacedDigit()
			} else {
				Text(call.isDirect ? "Calling…" : "Waiting…")
			}
		}
	}
}

private struct CallControls: View {
	let call: CallSession
	@Environment(CallManager.self) private var calls

	var body: some View {
		HStack(spacing: 14) {
			MicrophoneButton(call: call)
				.buttonStyle(CallButtonStyle(isOn: call.localMedia.microphone))
			Button(
				call.localMedia.camera ? "Turn camera off" : "Turn camera on",
				systemImage: call.localMedia.camera ? "video.fill" : "video.slash.fill", action: calls.toggleCamera
			)
			.buttonStyle(CallButtonStyle(isOn: call.localMedia.camera))
			audioOutput
			Button(
				call.localMedia.screen ? "Stop sharing screen" : "Share screen",
				systemImage: "rectangle.on.rectangle"
			) {
				call.setScreenShare(!call.localMedia.screen)
			}
			.buttonStyle(CallButtonStyle(isOn: call.localMedia.screen))
			Button("Leave call", systemImage: "phone.down.fill", action: calls.hangUp)
				.buttonStyle(CallButtonStyle(color: .red))
		}
	}

	@ViewBuilder
	private var audioOutput: some View {
		if calls.audio.hasExternalDevices, !Platform.isMac {
			AudioRoutePicker()
				.frame(width: 56, height: 56)
				.glassEffect(.regular.interactive(), in: .circle)
				.accessibilityLabel("Audio output")
		} else if CallAudio.hasReceiver {
			Button(
				calls.audio.isSpeaker ? "Turn speaker off" : "Turn speaker on",
				systemImage: calls.audio.isSpeaker ? "speaker.wave.3.fill" : "speaker.fill"
			) {
				calls.audio.setSpeaker(!calls.audio.isSpeaker)
			}
			.buttonStyle(CallButtonStyle(isOn: calls.audio.isSpeaker))
		}
	}
}

struct MicrophoneButton: View {
	let call: CallSession

	var body: some View {
		Button(
			call.localMedia.microphone ? "Mute" : "Unmute",
			systemImage: call.localMedia.microphone ? "mic.fill" : "mic.slash.fill"
		) {
			call.setMicrophone(!call.localMedia.microphone)
		}
	}
}

struct CallButtonStyle: ButtonStyle {
	/// Things that are turned on have inverted colors.
	var isOn = false
	var color: Color?
	var size = 56.0

	func makeBody(configuration: Configuration) -> some View {
		configuration.label
			.labelStyle(.iconOnly)
			.font(.system(size: size * 0.38, weight: .medium))
			.foregroundStyle(color == nil ? (isOn ? Color(.systemBackground) : .primary) : .white)
			.frame(width: size, height: size)
			.contentShape(.circle)
			.glassEffect(
				(color ?? (isOn ? .primary : nil)).map { .regular.tint($0).interactive() } ?? .regular.interactive(),
				in: .circle
			)
			.hoverEffect(.highlight)
	}
}

private struct AudioRoutePicker: UIViewRepresentable {
	func makeUIView(context: Context) -> AVRoutePickerView {
		let view = AVRoutePickerView()
		view.tintColor = .label
		view.activeTintColor = .label
		return view
	}

	func updateUIView(_ view: AVRoutePickerView, context: Context) {}
}
