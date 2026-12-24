import GomuksKit
import SwiftUI

struct SettingsView: View {
	@Environment(Account.self) private var account
	@Environment(Session.self) private var session
	@State private var isConfirmingLogout = false

	private var client: Client { session.client }

	var body: some View {
		List {
			if let state = client.state {
				Section {
					NavigationLink(value: Panel.user(state.userID, roomID: nil)) {
						HStack(spacing: 12) {
							AvatarView(id: state.userID, name: state.displayName, url: state.avatarURL, size: 52)
							VStack(alignment: .leading) {
								Text(state.displayName ?? MatrixID.localpart(state.userID)).font(.headline)
								Text(state.userID).font(.subheadline).foregroundStyle(.secondary)
							}
						}
					}
				}
			}
			Section("Preferences") {
				NavigationLink("Account preferences") { PreferenceList(level: .account) }
				NavigationLink("Device preferences") { PreferenceList(level: .device) }
				if let roomID = session.selectedRoomID, let room = session.store.room(roomID) {
					NavigationLink {
						PreferenceList(level: .roomAccount, room: room)
					} label: {
						LabeledContent("Room preferences (account)", value: room.meta.displayName)
					}
					NavigationLink {
						PreferenceList(level: .roomDevice, room: room)
					} label: {
						LabeledContent("Room preferences (device)", value: room.meta.displayName)
					}
				}
			}
			Section("Connection") {
				LabeledContent("Backend", value: client.connection.server.absoluteString)
				LabeledContent("Homeserver", value: client.state?.homeserverURL ?? "")
				LabeledContent("Status", value: status)
				Button("Reconnect") { client.reconnect() }
			}
			if client.preferences.bool(.lowBandwidth) {
				Section {
					LabeledContent("Room list cache", value: client.cacheStatus)
					Button("Delete cache", role: .destructive) { Task { await client.deleteCache() } }
				}
			}
			Section {
				Button("Log out", role: .destructive) { isConfirmingLogout = true }
					.confirmationDialog("Log out?", isPresented: $isConfirmingLogout, titleVisibility: .visible) {
						Button("Log out", role: .destructive) { Task { await account.logOut() } }
					} message: {
						Text("This only removes the backend login from this device. Your Matrix session stays on the backend.")
					}
			}
		}
		.navigationTitle("Settings")
	}

	private var status: String {
		switch client.status {
		case .connecting: "Connecting"
		case .connected: client.syncStatus?.error ?? (client.isInitialized ? "Connected" : "Loading")
		case .disconnected(let error, _), .failed(let error): error
		}
	}
}

/// Edits the preferences on a single level, with other levels being inherited.
struct PreferenceList: View {
	let level: PreferenceLevel
	var room: RoomStore?
	@Environment(Session.self) private var session

	private var explanation: String {
		switch level {
		case .account: "These apply to all rooms on all of your devices."
		case .device: "These apply to all rooms, but only on this device. They override account preferences."
		case .roomAccount: "These apply to \(room?.meta.displayName ?? "this room") on all of your devices."
		case .roomDevice: "These only apply to \(room?.meta.displayName ?? "this room") on this device."
		}
	}

	var body: some View {
		List {
			Section {
			} footer: {
				Text(explanation)
			}
			ForEach(Preference.allCases.filter { $0.levels.contains(level) }) { preference in
				Section {
					PreferenceRow(preference: preference, level: level, roomID: level.isRoom ? room?.roomID : nil)
				} footer: {
					Text(preference.explanation)
				}
			}
		}
		.listSectionSpacing(.compact)
		.navigationTitle(level.isLocal ? "Device preferences" : "Account preferences")
		.navigationSubtitle(room?.meta.displayName ?? "")
	}
}

private struct PreferenceRow: View {
	let preference: Preference
	let level: PreferenceLevel
	let roomID: String?
	@Environment(Session.self) private var session
	@State private var numberInput = ""

	private var value: JSONValue? { session.preferences.value(preference, at: level, roomID: roomID) }
	private var effective: JSONValue { value ?? session.preferences.resolved(preference, roomID: roomID) }

	var body: some View {
		switch preference.kind {
		case .toggle:
			Toggle(isOn: Binding { effective.bool ?? false } set: { set(.bool($0)) }) { title }
		case .choice(let options):
			Picker(selection: Binding { effective.string ?? "" } set: { set(.string($0)) }) {
				ForEach(options, id: \.self) { Text($0) }
			} label: {
				title
			}
		case .number(let range):
			LabeledContent {
				TextField("", text: $numberInput)
					.keyboardType(.numberPad)
					.multilineTextAlignment(.trailing)
					.onSubmit { saveNumber(range) }
					.onDisappear { saveNumber(range) }
			} label: {
				title
			}
			.onAppear { numberInput = effective.int.map(String.init) ?? "" }
		}
		if value != nil {
			Button("Use inherited value", systemImage: "arrow.uturn.backward") {
				set(nil)
				numberInput = session.preferences.resolved(preference, roomID: roomID).int.map(String.init) ?? ""
			}
			.font(.subheadline)
		}
	}

	private var title: some View {
		Text(preference.title).fontWeight(value == nil ? .regular : .semibold)
	}

	private func saveNumber(_ range: ClosedRange<Int>) {
		if let number = Int(numberInput), range.contains(number), number != effective.int {
			set(.int(Int64(number)))
		}
	}

	private func set(_ value: JSONValue?) {
		session.perform { try await session.client.setPreference(preference, value, at: level, roomID: roomID) }
	}
}
