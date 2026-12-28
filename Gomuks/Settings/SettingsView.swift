import GomuksKit
import SwiftUI

struct SettingsView: View {
	@Environment(SessionManager.self) private var sessions
	@Environment(Session.self) private var session
	@State private var backendDetails: BackendID?
	@State private var isAddingBackend = false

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
			BackendList(details: $backendDetails, isAdding: $isAddingBackend)
			Section("Preferences") {
				NavigationLink("Account preferences") { PreferenceList(level: .account) }
				NavigationLink("Device preferences") { PreferenceList(level: .device) }
			}
			Section("Notifications") {
				LabeledContent("Status", value: notificationStatus)
				if let url = URL(string: UIApplication.openNotificationSettingsURLString) {
					Link("Open system settings", destination: url)
				}
			}
			Section("Connection") {
				LabeledContent("Backend", value: sessions.backend(session.id)?.address ?? "")
				LabeledContent("Homeserver", value: client.state?.homeserverURL ?? "")
				LabeledContent("Status", value: client.statusDescription)
				Button("Reconnect") { client.reconnect() }
			}
			if client.preferences.bool(.lowBandwidth) {
				Section {
					LabeledContent("Room list cache", value: client.cacheStatus)
					Button("Delete cache", role: .destructive) { Task { await client.deleteCache() } }
				}
			}
			Section("Advanced") {
				NavigationLink("Account data", value: Panel.accountData(roomID: nil))
			}
			RemoveBackendSection(id: session.id)
		}
		.navigationTitle("Settings")
		.navigationDestination(item: $backendDetails) { BackendSettingsView(id: $0) }
		.sheet(isPresented: $isAddingBackend) { LoginView(isAdding: true) }
	}

	private var notificationStatus: String {
		switch sessions.push.status(for: session.id) {
		case .disabled: "Disabled"
		case .connecting: "Connecting"
		case .denied: "Not allowed"
		case .enabled: "Enabled"
		case .failed(let error): error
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
				ForEach(Preference.allCases.filter { $0.levels.contains(level) }) { preference in
					PreferenceRow(preference: preference, level: level, roomID: level.isRoom ? room?.roomID : nil)
				}
			} header: {
				Text(explanation).textCase(nil).font(.footnote).padding(.bottom, 8)
			}
		}
		.navigationTitle(level.isLocal ? "Device preferences" : "Account preferences")
		.navigationSubtitle(room?.meta.displayName ?? "")
		.modifier(Themed(roomID: room?.roomID))
	}
}

private struct PreferenceRow: View {
	let preference: Preference
	let level: PreferenceLevel
	let roomID: String?
	@Environment(Session.self) private var session

	private var value: JSONValue? { session.preferences.value(preference, at: level, roomID: roomID) }
	private var effective: JSONValue { value ?? session.preferences.inherited(preference, at: level, roomID: roomID) }

	var body: some View {
		switch preference.kind {
		case .toggle:
			Toggle(isOn: Binding { effective.bool ?? false } set: { set(.bool($0)) }) { title }
		case .choice(let options):
			HStack {
				title
				Spacer()
				Picker(preference.title, selection: Binding { effective.string ?? "" } set: { set(.string($0)) }) {
					ForEach(options, id: \.self) { Text($0) }
				}
				.labelsHidden()
			}
		case .hiddenFilters:
			HStack {
				title
				Spacer()
				filterMenu
			}
		case .themeColors:
			NavigationLink {
				ThemeColorEditor(preference: preference, level: level, roomID: roomID)
			} label: {
				title
			}
			.accessibilityIdentifier(preference.rawValue)
		}
		if value != nil {
			Button("Use inherited value", systemImage: "arrow.uturn.backward") { set(nil) }
				.font(.subheadline)
		}
	}

	private var filterMenu: some View {
		let hidden = effective.stringArray
		let filters = RoomFilter.general
		let visibleCount = filters.count { !isHidden($0, in: hidden) }
		let summary = switch visibleCount {
		case 0: "None"
		case filters.count: "All"
		default: "\(visibleCount) of \(filters.count)"
		}
		return Menu {
			ForEach(filters, id: \.self) { filter in
				Toggle(
					filter.title(in: session.store), systemImage: filter.icon,
					isOn: Binding { !isHidden(filter, in: hidden) } set: { setHidden(filter, !$0) }
				)
			}
		} label: {
			HStack(spacing: 4) {
				Text(summary)
				Image(systemName: "chevron.up.chevron.down").font(.footnote)
			}
			.fixedSize()
			.foregroundStyle(Color.secondary)
		}
		.accessibilityLabel(preference.title)
		.accessibilityValue(summary)
		.accessibilityIdentifier(preference.rawValue)
	}

	private func isHidden(_ filter: RoomFilter, in hidden: [String]) -> Bool {
		filter.preferenceName.map(hidden.contains) ?? false
	}

	private func setHidden(_ filter: RoomFilter, _ isHidden: Bool) {
		guard let name = filter.preferenceName else {
			return
		}
		// Unknown names may be from other clients, so they're kept.
		let others = effective.stringArray.filter { $0 != name }
		set(.array((isHidden ? others + [name] : others).map(JSONValue.string)))
	}

	private var title: some View {
		VStack(alignment: .leading, spacing: 3) {
			Text(preference.title).fontWeight(value == nil ? .regular : .semibold)
			Text(preference.explanation).font(.footnote).foregroundStyle(.secondary)
		}
		.fixedSize(horizontal: false, vertical: true)
		.padding(.vertical, 2)
	}

	private func set(_ value: JSONValue?) {
		session.perform { try await session.client.setPreference(preference, value, at: level, roomID: roomID) }
	}
}
