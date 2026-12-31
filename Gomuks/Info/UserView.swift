import GomuksKit
import SwiftUI

struct UserView: View {
	let userID: String
	let room: RoomStore?

	@Environment(Session.self) private var session
	@State private var profile: UserProfile?
	@State private var errorMessage: String?
	@State private var isLoading = true

	private var client: Client { session.client }
	private var isSelf: Bool { userID == client.userID }

	var body: some View {
		let displayed = room?.member(userID) ?? profile?.profile
		List {
			Section {
				VStack(spacing: 8) {
					AvatarButton(avatar: AvatarView(userID: userID, profile: displayed, size: 112))
					Text(MatrixID.displayName(userID, displayed)).font(.title2.bold()).multilineTextAlignment(.center)
					Text(userID).font(.subheadline).foregroundStyle(.secondary).textSelection(.enabled)
				}
				.frame(maxWidth: .infinity)
			}
			.listRowBackground(Color.clear)
			if let errorMessage {
				Label(errorMessage, systemImage: "exclamationmark.triangle").foregroundStyle(.red)
			}
			UserProfileSection(userID: userID, room: room, profile: profile, isLoading: isLoading, refresh: load)
			UserActionsSection(userID: userID, room: room)
			UserDevicesSection(userID: userID, room: room)
			if !isSelf {
				MutualRoomsSection(userID: userID)
			}
		}
		.navigationTitle("User")
		.task { await load() }
		.task {
			if let room {
				client.requestMember(userID, in: room)
				try? await client.loadRoomState(room)
			}
		}
	}

	private func load() async {
		isLoading = true
		defer { isLoading = false }
		do {
			profile = try await client.getProfile(userID)
			errorMessage = nil
		} catch is CancellationError {
		} catch {
			errorMessage = error.localizedDescription
		}
	}
}

private struct UserProfileSection: View {
	let userID: String
	let room: RoomStore?
	let profile: UserProfile?
	let isLoading: Bool
	let refresh: () async -> Void

	@Environment(Session.self) private var session
	@State private var isEditingBio = false
	@State private var isChoosingTimeZone = false

	private var isSelf: Bool { userID == session.client.userID }
	private var isBanned: Bool {
		room?.stateEvent(EventType.member, userID)?.content["membership"]?.string == "ban"
	}

	var body: some View {
		Section("Profile") {
			if let profile {
				if let bio = profile.bioHTML {
					RichTextView(text: RichText(html: bio)).blurred(isBanned, revealLabel: "Show bio")
				}
				if isSelf {
					Button(profile.bioHTML == nil ? "Add bio" : "Edit bio") { isEditingBio = true }
						.sheet(isPresented: $isEditingBio) {
							BioEditor(source: profile.bioSource ?? "") { save("_gomuks_bio", $0) }
						}
				}
				if let timeZone = profile.timeZone {
					LabeledContent("Local time") {
						SwiftUI.TimelineView(.periodic(from: .now, by: 1)) { timeline in
							// The time zone of the format would be ignored if it was given to the text.
							Text(timeline.date.formatted(Self.clockFormat(timeZone))).monospacedDigit()
						}
					}
				}
				if isSelf {
					Button {
						isChoosingTimeZone = true
					} label: {
						LabeledContent("Time zone", value: profile.timeZone?.identifier ?? "Not set")
					}
					.foregroundStyle(.primary)
					.sheet(isPresented: $isChoosingTimeZone) {
						TimeZonePicker(selected: profile.timeZone) { save("m.tz", .string($0)) }
					}
				}
				pronouns(profile)
				NavigationLink("Global profile") {
					JSONText(value: profile.raw).navigationTitle("Global profile")
				}
			} else if isLoading {
				ProgressView().frame(maxWidth: .infinity)
			}
			if let room, room.stateEvent(EventType.member, userID) != nil {
				NavigationLink(
					"Member event",
					value: Panel.stateEvent(roomID: room.roomID, type: EventType.member, stateKey: userID)
				)
			}
		}
	}

	private static func clockFormat(_ timeZone: TimeZone) -> Date.FormatStyle {
		var format = Date.FormatStyle.dateTime.weekday(.abbreviated).hour().minute(.twoDigits).second(.twoDigits).timeZone()
		format.timeZone = timeZone
		return format
	}

	@ViewBuilder
	private func pronouns(_ profile: UserProfile) -> some View {
		// More detailed pronouns set with other clients can't be represented in the picker.
		if isSelf, profile.pronouns.isEmpty || (profile.pronouns.count == 1 && PronounSet.common.contains(profile.pronouns[0])) {
			Picker("Pronouns", selection: Binding { profile.pronouns.first } set: { set in
				save("io.fsky.nyx.pronouns", set.map { .array([$0.json]) })
			}) {
				Text("Not set").tag(PronounSet?.none)
				ForEach(PronounSet.common, id: \.self) { Text($0.summary).tag(Optional($0)) }
			}
		} else if !profile.pronouns.isEmpty {
			LabeledContent("Pronouns") {
				Text(profile.pronouns.map(\.summary).joined(separator: ", "))
					.blurred(isBanned, revealLabel: "Show pronouns")
			}
		}
	}

	private func save(_ field: String, _ value: JSONValue?) {
		session.perform {
			try await session.client.setProfileField(field, value)
			await refresh()
		}
	}
}

private struct BioEditor: View {
	@State var source: String
	let save: (JSONValue?) -> Void
	@Environment(\.dismiss) private var dismiss

	var body: some View {
		NavigationStack {
			TextEditor(text: $source)
				.padding(.horizontal)
				.navigationTitle("Bio")
				.navigationBarTitleDisplayMode(.inline)
				.toolbar {
					ToolbarItem(placement: .cancellationAction) {
						Button(role: .cancel) { dismiss() }
					}
					ToolbarItem(placement: .confirmationAction) {
						Button(role: .confirm) {
							save(source.isEmpty ? nil : .string(source))
							dismiss()
						}
					}
				}
		}
	}
}

private struct TimeZonePicker: View {
	let selected: TimeZone?
	let select: (String) -> Void
	@Environment(\.dismiss) private var dismiss
	@State private var query = ""

	private var zones: [String] {
		let zones = [TimeZone.current.identifier] + TimeZone.knownTimeZoneIdentifiers.filter { $0 != TimeZone.current.identifier }
		return query.isEmpty ? zones : zones.filter { $0.searchable.contains(query.searchable) }
	}

	var body: some View {
		NavigationStack {
			List(zones, id: \.self) { zone in
				Button {
					select(zone)
					dismiss()
				} label: {
					HStack {
						Text(zone.replacing("_", with: " "))
						Spacer()
						if zone == selected?.identifier {
							Image(systemName: "checkmark").foregroundStyle(.tint)
						}
					}
				}
				.foregroundStyle(.primary)
			}
			.searchable(text: $query)
			.navigationTitle("Time zone")
			.navigationBarTitleDisplayMode(.inline)
			.toolbar {
				ToolbarItem(placement: .cancellationAction) {
					Button(role: .cancel) { dismiss() }
				}
			}
		}
	}
}

private struct UserDevicesSection: View {
	let userID: String
	let room: RoomStore?
	@Environment(Session.self) private var session
	@State private var info: EncryptionInfo?
	@State private var isWorking = false

	private var client: Client { session.client }

	var body: some View {
		if room?.meta.isEncrypted ?? true {
			Section("Security") {
				if let info {
					content(info)
				} else {
					ProgressView().frame(maxWidth: .infinity)
				}
			}
			.task { await run { try await client.getEncryptionInfo(userID) } }
		}
	}

	@ViewBuilder
	private func content(_ info: EncryptionInfo) -> some View {
		if !info.isTracked {
			Text("This user's device list is not being tracked.").foregroundStyle(.secondary)
			Button("Start tracking device list") { start { try await client.trackDevices(userID) } }
				.disabled(isWorking)
		} else {
			if let masterKey = info.masterKey {
				VStack(alignment: .leading, spacing: 4) {
					Label(
						info.isUserTrusted ? "User is verified"
							: info.masterKeyChanged ? "Cross-signing key has changed" : "Trusted on first use",
						systemImage: info.isUserTrusted ? "checkmark.shield.fill"
							: info.masterKeyChanged ? "exclamationmark.shield.fill" : "shield"
					)
					.foregroundStyle(info.isUserTrusted ? .green : info.masterKeyChanged ? .red : .primary)
					Text(masterKey).font(.caption.monospaced()).foregroundStyle(.secondary).textSelection(.enabled)
				}
				if info.masterKeyChanged {
					Button("Accept new key") { start { try await client.trustMasterKey(userID, masterKey) } }
						.disabled(isWorking)
				}
			} else {
				Label("No cross-signing keys", systemImage: "shield.slash")
			}
			if !info.devices.isEmpty {
				DisclosureGroup("^[\(info.devices.count) device](inflect: true)") {
					ForEach(info.devices) { DeviceRow(device: $0, hasMasterKey: info.masterKey != nil) }
				}
			}
		}
		ForEach(info.errors, id: \.self) {
			Label($0, systemImage: "exclamationmark.triangle").foregroundStyle(.red).font(.footnote)
		}
	}

	private func start(_ action: @escaping @MainActor () async throws -> EncryptionInfo) {
		Task { await run(action) }
	}

	private func run(_ action: @MainActor () async throws -> EncryptionInfo) async {
		isWorking = true
		defer { isWorking = false }
		do {
			info = try await action()
		} catch is CancellationError {
		} catch {
			session.errorMessage = error.localizedDescription
		}
	}
}

private struct DeviceRow: View {
	let device: Device
	let hasMasterKey: Bool

	private var icon: (name: String, color: Color) {
		switch device.trustState {
		case .verified, .crossSignedVerified: ("checkmark.shield.fill", .green)
		case .crossSignedTOFU: ("checkmark.shield", .blue)
		case .crossSignedUntrusted, .unverified: ("shield.slash", .orange)
		default: ("exclamationmark.shield.fill", .red)
		}
	}

	var body: some View {
		HStack(alignment: .top) {
			Image(systemName: icon.name).foregroundStyle(icon.color)
			VStack(alignment: .leading, spacing: 2) {
				Text(device.name)
				Text(device.trustState.explanation(hasMasterKey: hasMasterKey)).font(.caption).foregroundStyle(.secondary)
				Text("\(device.deviceID) · \(device.fingerprint)")
					.font(.caption2.monospaced())
					.foregroundStyle(.secondary)
					.textSelection(.enabled)
			}
		}
	}
}

private struct MutualRoomsSection: View {
	let userID: String
	@Environment(Session.self) private var session
	@State private var rooms: [RoomStore]?
	@State private var otherCount = 0
	@State private var errorMessage: String?

	var body: some View {
		Section("Shared rooms") {
			if let rooms {
				if rooms.isEmpty {
					Text("No shared rooms").foregroundStyle(.secondary)
				}
				ForEach(rooms) { room in
					Button {
						session.openRoom(room.roomID)
					} label: {
						HStack {
							AvatarView(room: room.meta, size: 32)
							Text(room.meta.displayName).lineLimit(1)
						}
					}
					.foregroundStyle(.primary)
				}
				if otherCount > 0 {
					Text("and \(otherCount) others").foregroundStyle(.secondary)
				}
			} else if let errorMessage {
				Text(errorMessage).foregroundStyle(.secondary)
			} else {
				ProgressView().frame(maxWidth: .infinity)
			}
		}
		.task {
			do {
				(rooms, otherCount) = try await session.client.getMutualRooms(userID)
			} catch {
				errorMessage = error.localizedDescription
			}
		}
	}
}
