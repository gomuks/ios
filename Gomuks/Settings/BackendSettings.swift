import GomuksKit
import SwiftUI

/// The list of backends in the settings, for switching between them and managing them.
struct BackendList: View {
	@Environment(SessionManager.self) private var sessions
	@Binding var details: BackendID?
	@Binding var isAdding: Bool

	var body: some View {
		Section("Backends") {
			ForEach(sessions.backends) { backend in
				HStack {
					Button { sessions.select(backend.id) } label: { BackendLabel(backend: backend) }
						.buttonStyle(.plain)
						.accessibilityAddTraits(backend.id == sessions.current?.id ? .isSelected : [])
					Button("Settings for \(backend.title)", systemImage: "info.circle") { details = backend.id }
						.labelStyle(.iconOnly)
						.buttonStyle(.borderless)
				}
			}
			Button("Add backend", systemImage: "plus") { isAdding = true }
		}
	}
}

private struct BackendLabel: View {
	let backend: BackendProfile
	@Environment(SessionManager.self) private var sessions

	private var session: Session? { sessions.sessions[backend.id] }

	var body: some View {
		HStack(spacing: 12) {
			avatar
			VStack(alignment: .leading) {
				Text(backend.title).font(.headline)
				Text(backend.user?.id ?? backend.address).font(.subheadline).foregroundStyle(.secondary)
				Text(session?.client.statusDescription ?? ConnectionStatus.pausedDescription)
					.font(.footnote)
					.foregroundStyle(.secondary)
			}
			.lineLimit(1)
			Spacer(minLength: 0)
			if let unread = sessions.displayedUnreadCount(of: backend), unread > 0 {
				Text(unread, format: .number).foregroundStyle(.tint).bold()
					.accessibilityLabel("\(unread) unread notifications")
			}
			if backend.id == sessions.current?.id {
				Image(systemName: "checkmark").foregroundStyle(.tint).accessibilityHidden(true)
			}
		}
		.contentShape(.rect)
	}

	/// Showing the list must not cause requests to backends that aren't supposed to be connected.
	@ViewBuilder
	private var avatar: some View {
		let id = backend.user?.id ?? backend.address
		let avatar = AvatarView(id: id, name: backend.title, url: backend.user?.avatarURL)
		if let session, session.isConnected {
			avatar.environment(session)
		} else {
			DiskCachedAvatar(avatar: avatar, storage: BackendStorage(backend.id))
		}
	}
}

/// Shows an avatar without a session, using the fallback if the image hasn't been downloaded before.
private struct DiskCachedAvatar: View {
	let avatar: AvatarView
	let storage: BackendStorage
	@State private var image: UIImage?

	var body: some View {
		Group {
			if let image {
				Image(uiImage: image).resizable().aspectRatio(contentMode: .fill)
			} else {
				avatar.fallback
			}
		}
		.frame(width: avatar.size, height: avatar.size)
		.clipShape(.circle)
		.accessibilityHidden(true)
		.task(id: avatar.request) {
			if let request = avatar.request {
				image = await MediaLoader.diskCachedImage(request, in: storage)?.image
			} else {
				image = nil
			}
		}
	}
}

/// Menu items for switching between backends.
struct BackendPicker: View {
	@Environment(SessionManager.self) private var sessions

	var body: some View {
		ForEach(sessions.backends) { backend in
			// Toggles show a checkmark and support subtitles in menus, unlike the options of a picker.
			Toggle(isOn: Binding { backend.id == sessions.current?.id } set: { _ in sessions.select(backend.id) }) {
				Text(backend.title)
				Text(backend.user?.id ?? backend.address)
			}
		}
	}
}

struct BackendSettingsView: View {
	let id: BackendID
	@Environment(SessionManager.self) private var sessions
	@Environment(\.dismiss) private var dismiss
	@State private var name = ""

	var body: some View {
		// The backend is gone while the screen is being closed after removing it.
		if let backend = sessions.backend(id) {
			List {
				Section("Name") {
					TextField(defaultName(backend), text: $name)
						.onAppear { name = backend.name ?? "" }
						.onChange(of: name) { sessions.setName(name, for: id) }
				}
				Section {
					LabeledContent("Address", value: backend.address)
					if let user = backend.user {
						LabeledContent("Matrix account", value: user.id)
					}
				}
				Section {
					StayConnectedToggle(mode: Binding {
						backend.connectionMode
					} set: {
						sessions.setConnectionMode($0, for: id)
					})
				} footer: {
					StayConnectedToggle.explanation
				}
				Section {
					NotificationsToggle(isOn: Binding {
						backend.allowsNotifications
					} set: { isAllowed in
						Task { await sessions.setAllowsNotifications(isAllowed, for: id) }
					})
				} footer: {
					NotificationsToggle.explanation
				}
				RemoveBackendSection(id: id) { dismiss() }
			}
			.navigationTitle(backend.title)
			.navigationBarTitleDisplayMode(.inline)
		}
	}

	private func defaultName(_ backend: BackendProfile) -> String {
		var backend = backend
		backend.name = nil
		return backend.title
	}
}

struct StayConnectedToggle: View {
	@Binding var mode: BackendProfile.ConnectionMode

	static let explanation = Text("If disabled, the app only connects to this backend while you're using it.")

	var body: some View {
		Toggle("Stay connected", isOn: Binding { mode == .eager } set: { mode = $0 ? .eager : .lazy })
	}
}

struct NotificationsToggle: View {
	@Binding var isOn: Bool

	static let explanation = Text("""
		Notifications are received even when not connected, but they stop if the app hasn't connected to the \
		backend for 30 days.
		""")

	var body: some View {
		Toggle("Notifications", isOn: $isOn)
	}
}

struct RemoveBackendSection: View {
	let id: BackendID
	var onRemove: () -> Void = {}
	@Environment(SessionManager.self) private var sessions
	@State private var isConfirming = false

	var body: some View {
		Section {
			Button("Log out of gomuks backend", role: .destructive) { isConfirming = true }
				.confirmationDialog("Log out of gomuks backend?", isPresented: $isConfirming, titleVisibility: .visible) {
					Button("Log out of backend", role: .destructive) {
						onRemove()
						Task { await sessions.remove(id) }
					}
				} message: {
					Text("This app will forget the backend's address and password. The backend will stay logged into Matrix.")
				}
		} footer: {
			Text("Only disconnects this app. The backend stays logged into Matrix.")
		}
	}
}

extension ConnectionStatus {
	static let pausedDescription = "Not connected"
}

extension Client {
	var statusDescription: String {
		switch status {
		case .paused: ConnectionStatus.pausedDescription
		case .connecting: "Connecting"
		case .connected: syncStatus?.error ?? (isInitialized ? "Connected" : "Loading")
		case .disconnected(let error, _), .failed(let error): error
		}
	}
}
